import AppKit
import PilotCore
import SwiftUI

/// Which widget's settings the Dock page has open: set by a widget's right-click Widget settings…, so the page opens with
/// that widget picked and its settings under the dock (round 4, Sven 2026-11-13: "customise widgets aswell").
@Observable @MainActor
final class DockPageFocus {
    static let shared = DockPageFocus()
    var editing: DockSlot?
    /// The dock picked among the page's docks (DockSet.key); nil is the one on screen.
    var dock: String?
    /// How often a widget was opened here: the page scrolls up to it each time.
    private(set) var opened = 0

    /// The Dock page on the dock on screen, with `slot`'s settings open (none: nothing picked).
    func open(_ slot: DockSlot?) {
        (dock, editing, opened) = (nil, slot, opened + 1)
        AppWindowController.shared.open(AppPlace(.dock), widget: slot?.name ?? "none")
    }

    /// The same in the window's own process, from the open's words (`--widget`).
    func take(_ words: ControlArguments) {
        if let name = words.value("widget") { (dock, editing, opened) = (nil, DockSlot(name: name), opened + 1) }
    }

    /// The widget a search named, picked where it is in the dock; one that is not waits in the tray, as an app does.
    func find(_ words: String, in settings: DockSettings) {
        let words = words.trimmingCharacters(in: .whitespaces)
        editing = words.isEmpty ? nil : settings.showing(settings.shown?.id).widgets.first { $0.widget?.title.localizedCaseInsensitiveContains(words) == true }
        // It is in the dock on screen, and another may be open on the page.
        if editing != nil { dock = nil }
    }

    /// The window opens at `place`, from the launcher or a key, with no widget searched for: Apps and widgets lands on the
    /// tray, not on the settings of a widget picked before.
    func opens(at place: AppPlace?) {
        if place?.section == .dockTray { editing = nil }
    }

    /// The extension whose preferences a widget's settings show: the one it reads, or for Focus timer Pomodoro, which
    /// starts the timer.
    static func settingsID(_ slot: DockSlot) -> String? { slot.widget?.extensionID ?? slot.extensionID }

    /// The widgets whose choices are the dock's own (DockWidgetOptions).
    static let ownSettings: Set<DockWidget> = [.system, .battery, .toggles, .stacks, .clock]

    /// Whether `slot` has settings: choices of its own, or an installed extension's preferences.
    static func hasSettings(_ slot: DockSlot) -> Bool {
        if let widget = slot.widget, ownSettings.contains(widget) { return true }
        return settingsID(slot).map { (try? Extension(folder: Extension.folder.appending(path: $0)))?.preferences.isEmpty == false } ?? false
    }
}

/// What the dock on screen shows in its widgets now, for the Dock page's own: the app's readings where they are read, and
/// in the window's process what the app sends while the page shows. The page starts no reading of its own.
@Observable @MainActor
final class DockShownFaces {
    static let shared = DockShownFaces()
    /// The widgets by name, the apps' own by their app's bundle id, and the app playing now.
    struct Shown: Equatable {
        var bodies: [String: DockWidgetBody] = [:]
        var apps: [String: DockAppSaid] = [:]
        var playing: String?
        /// Why the visualizer hears nothing; the app alone runs one.
        var visualizer: String?
    }
    private(set) var shown = Shown()
    /// `shown`'s, by itself: the faces change each second, and the Look card is drawn again only for this.
    private(set) var visualizerProblem: String?
    /// Where the window runs in the app itself: the faces read again each second, as a clock runs.
    @ObservationIgnored private var reading: Task<Void, Never>?

    /// The page shows, or no longer: nothing is sent to it while it does not.
    func follow(_ on: Bool, _ engine: Engine) {
        if SettingsRole.isOn { return SettingsMirror.shared.follow(.dock, on) }
        reading?.cancel()
        reading = on ? Task { [weak engine] in
            while !Task.isCancelled, let engine {
                show(Self.read(engine))
                try? await Task.sleep(for: .seconds(1))
            }
        } : nil
    }

    static func read(_ engine: Engine) -> Shown {
        let dock = engine.dock, stored = dock.stored
        guard dock.isOn else { return Shown() }
        let sources = DockWidgetSources(sources: engine.barSources, options: stored.options)
        return Shown(bodies: Dictionary(stored.widgetsByWorkspace(picked: Array(dock.picks.values)).map { ($0.name, sources.body($0)) }) { a, _ in a },
                     apps: Dictionary(uniqueKeysWithValues: stored.appWidgets.compactMap { id, widget in said(id, widget).map { (id, $0) } }),
                     playing: NowPlaying.shared.track?.bundle, visualizer: dock.visualizer.problem)
    }
    /// What the widget of the app `id` shows now; nil with nothing to show.
    private static func said(_ id: String, _ widget: DockAppWidget) -> DockAppSaid? {
        let app = DockApp(bundleID: id, url: nil, name: "", pinned: true, pid: nil, windows: 0, front: false), player = NowPlaying.shared
        guard DockAppWidgetView.shows(app, widget) else { return nil }
        var said = DockAppSaid(face: DockAppWidgetView.face(app, widget, now: .now))
        switch widget.kind {
        case .calendar: break
        case .music: if let track = player.track(in: app) { (said.share, said.art) = (track.share(at: .now), cover(track.art)) }
        case .weather: said.symbol = DockAppFace.weather(ExtensionBar.shared.items.first { $0.id == "weather" }?.answer).symbol
        }
        return said
    }
    /// The track's cover, made small once.
    private static var small: (id: String, data: Data)?
    private static func cover(_ id: String?) -> Data? {
        guard let id, let art = NowPlaying.shared.art else { return nil }
        if let small, small.id == id { return small.data }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 96, pixelsHigh: 96, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let fill = 96 / max(1, min(art.size.width, art.size.height)), size = CGSize(width: art.size.width * fill, height: art.size.height * fill)
        art.draw(in: CGRect(x: (96 - size.width) / 2, y: (96 - size.height) / 2, width: size.width, height: size.height))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { return nil }
        small = (id, data)
        return data
    }

    /// The `dock` event's fields, and what the window's process takes from them.
    static func fields(_ shown: Shown) -> [String: JSONValue] {
        func sent(_ faces: [String: some Encodable]) -> JSONValue {
            .object(faces.compactMapValues { (try? JSONEncoder().encode($0)).map { .string(String(decoding: $0, as: UTF8.self)) } })
        }
        return ["faces": sent(shown.bodies), "apps": sent(shown.apps), "playing": .string(shown.playing ?? ""), "visualizer": .string(shown.visualizer ?? "")]
    }
    func adopt(_ fields: [String: JSONValue]) {
        func taken<T: Decodable>(_ key: String) -> [String: T] {
            (fields[key]?.fields ?? [:]).compactMapValues { $0.string.flatMap { try? JSONDecoder().decode(T.self, from: Data($0.utf8)) } }
        }
        func said(_ key: String) -> String? { fields[key]?.string.flatMap { $0.isEmpty ? nil : $0 } }
        show(Shown(bodies: taken("faces"), apps: taken("apps"), playing: said("playing"), visualizer: said("visualizer")))
    }
    private func show(_ now: Shown) {
        if now != shown { shown = now }
        if now.visualizer != visualizerProblem { visualizerProblem = now.visualizer }
    }

    /// A widget that reads nothing: what it says with nothing going on, or its glyph alone.
    static func idle(_ widget: DockWidget, _ options: DockWidgetOptions, now: Date = .now) -> DockWidgetBody {
        switch widget {
        case .focus: .faces([DockFaces.focus(countdown: nil, left: nil, title: nil, paused: false)])
        case .nextEvent: .faces([DockFaces.nextEvent([], now: now)])
        case .timeline: .timeline(DockFaces.timeline([], now: now))
        case .stopwatch: .faces([DockFaces.stopwatch(DockStopwatch(), now: now)])
        case .clock: .faces(Array(DockFaces.clocks(now, look: options.clockLook, zones: [], sun: false, place: nil).prefix(1)))
        case .toggles: .faces(DockFaces.toggles(options.toggles, DockToggleStates()))
        default: .faces([DockFace(glyph: .symbol(widget.symbol), label: "", value: "")])
        }
    }
}

/// The Dock page's own state: the dock it edits, what is picked in it, and a drag while one lasts.
@Observable @MainActor
final class DockPageState {
    let engine: Engine
    let prefs: ExtensionsSettings
    let focus: DockPageFocus
    let extensionBar: ExtensionBar
    /// A render's ground for Glass, which draws nothing offscreen.
    @ObservationIgnored var backing: ((AnyView) -> AnyView)?

    /// The wallpaper under the page's dock, which its glass is toned for.
    var ground: WallpaperStrip.Grid?

    /// The dock picked among the page's docks (DockSet.key); the one on screen until then. The focus's, as a picked widget is.
    var dock: String? {
        get { focus.dock }
        set { (focus.dock, picked) = (newValue, nil) }
    }
    /// The app or divider picked; a widget picked is the focus's, so a right click in the real dock picks it too.
    private var app: String?
    /// A setting's row ringed for a moment, for a search that opened it.
    var ringed: String?

    /// The dock as the drag now would leave it, and what in it is the piece carried; nil at rest.
    private(set) var trial: DockSettings?
    private(set) var hollow: DockItem?
    /// The piece carried is off the dock: letting go takes it out.
    var leaving: Bool { trial != nil && carriesOut }
    private var carriesOut = false
    /// The apps taken out on this visit that the dock itself does not remember (an app added by hand, a named dock's),
    /// by dock, so what was taken out is in the tray to put back.
    private var gone: [String: [DockPin]] = [:]
    /// The macOS Dock's own pins and the apps that run, read as the page shows.
    private(set) var pins: [DockPin] = []
    private(set) var running: [DockRunning] = []

    init(engine: Engine, prefs: ExtensionsSettings, focus: DockPageFocus, extensionBar: ExtensionBar) {
        (self.engine, self.prefs, self.focus, self.extensionBar) = (engine, prefs, focus, extensionBar)
        if focus.dock != nil { focus.dock = nil }
        read()
    }

    func read() {
        let pins = engine.dock.currentPins, running = DockController.runningApps()
        if pins != self.pins { self.pins = pins }
        if running != self.running { self.running = running }
    }

    // MARK: The dock edited

    var settings: DockSettings { engine.dock.settings }
    var set: DockSet? { dock == nil ? settings.shown : settings.sets.first { $0.id == dock } }
    var editing: DockEditing { DockEditing(settings: settings, id: set?.id, pins: pins) }

    /// What the page's dock draws: the settings, or a drag's.
    var drawn: DockEditing { DockEditing(settings: trial ?? settings, id: set?.id, pins: pins) }
    /// Its apps with the running ones' dots. What runs and is not kept shows in the real dock only: there is nothing to move here.
    var apps: [DockApp] {
        let shown = drawn.shown
        return DockController.apps(shown, pins: shown.pinned(pins), running: running, byApp: [:], front: nil).filter(\.pinned)
    }

    var picked: DockItem? {
        get { (focus.editing.map(DockItem.widget) ?? app.map(DockItem.app)).flatMap { editing.items.contains($0) ? $0 : nil } }
        set {
            switch newValue {
            case .widget(let slot): (focus.editing, app) = (slot, nil)
            case .app(let key): (focus.editing, app) = (nil, key)
            case nil: (focus.editing, app) = (nil, nil)
            }
        }
    }

    /// Whether a picked widget has anything to set: choices of its own, or those of the extension it reads.
    func hasForm(_ slot: DockSlot) -> Bool {
        if let widget = slot.widget, DockPageFocus.ownSettings.contains(widget) { return true }
        return DockPageFocus.settingsID(slot) != nil && prefs.loaded
    }

    // MARK: What the tray holds

    /// The apps taken out of this dock, to put back.
    var taken: [DockPin] {
        let editing = editing, kept = Swift.Set(editing.apps.map(\.key)), out = editing.shown.taken(pins)
        return (out + (gone[DockSet.key(editing.id)] ?? []).filter { pin in !out.contains { $0.key == pin.key } }).filter { !kept.contains($0.key) }
    }
    var spare: [DockWidget] { let on = editing.shown.widgets; return DockWidget.allCases.filter { !on.contains(.widget($0)) } }
    /// The installed extensions with a top bar item no widget reads.
    var offered: [Extension] { prefs.rows.map(\.ext).filter { $0.bar != nil && !DockWidget.extensionIDs.contains($0.id) } }
    var spareExtensions: [Extension] { let on = editing.shown.widgets; return offered.filter { !on.contains(.extensionItem($0.id)) } }

    /// What `slot` shows in the page's dock: what the real one shows now, else what it says with nothing going on.
    func face(_ slot: DockSlot) -> DockWidgetBody {
        if let body = DockShownFaces.shared.shown.bodies[slot.name] { return body }
        if let widget = slot.widget { return DockShownFaces.idle(widget, settings.options) }
        let icon = slot.extensionID.flatMap { id in offered.first { $0.id == id }?.icon } ?? ""
        return .faces([DockFace(glyph: icon.isEmpty ? .symbol("puzzlepiece.extension") : .emoji(icon), label: "", value: title(slot))])
    }

    // MARK: Names

    func title(_ slot: DockSlot) -> String {
        if case .extensionItem(let id) = slot, let ext = offered.first(where: { $0.id == id }) { return ext.title }
        return DockWidgetView.title(slot, bar: extensionBar)
    }
    /// What an item is called, on screen and to VoiceOver: a divider by the app it follows, as several may stand in one dock.
    func name(_ item: DockItem) -> String {
        switch item {
        case .widget(let slot): return title(slot)
        case .app(let key):
            let apps = editing.apps
            guard let at = apps.firstIndex(where: { $0.key == key }) else { return "" }
            guard apps[at].divider else { return apps[at].name }
            return apps[..<at].last { !$0.divider }.map { "Divider after \($0.name)" } ?? "Divider"
        }
    }

    // MARK: Edits

    static var settle: Animation? { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : DockDrag.settle }

    /// One edit to the dock, kept only where it changed something.
    private func edit(_ change: (inout DockEditing) -> Void) {
        var editing = editing
        change(&editing)
        withAnimation(Self.settle) { if editing.settings != settings { engine.dock.settings = editing.settings } }
    }

    func add(_ carried: DockCarried) {
        var now: DockItem?
        edit { now = $0.add(carried) }
        if let now { picked = now }
    }

    func step(_ item: DockItem, by: Int) {
        guard let drop = editing.step(item, by: by) else { return NSSound.beep() }
        edit { $0.land(.item(item), drop) }
    }

    func side(_ slot: DockSlot, _ side: TopBarSide) {
        guard editing.shown.side(slot) != side else { return }
        edit { $0.land(.item(.widget(slot)), .widget(side, side == .left ? .max : 0)) }
    }

    /// The widget an app can have in its icon's place, as its right click in the real dock offers it; nil for most apps.
    func appWidget(_ app: DockApp) -> DockAppWidgetKind? {
        app.divider ? nil : app.bundleID.flatMap { settings.appWidgets[$0]?.kind } ?? DockAppWidgetKind.of(app.bundleID, playing: DockShownFaces.shared.shown.playing)
    }
    func setAppWidget(_ size: DockAppWidgetSize, _ kind: DockAppWidgetKind, for app: DockApp) {
        withAnimation(Self.settle) { engine.dock.settings.setWidget(size, kind: kind, for: app) }
    }

    func takeOut(_ item: DockItem) {
        remember(item)
        if picked == item { picked = nil }
        edit { $0.takeOut(item) }
    }

    /// Keeps an app about to go for the tray, unless it is a divider.
    private func remember(_ item: DockItem) {
        let editing = editing
        guard case .app(let key) = item, let app = editing.apps.first(where: { $0.key == key && !$0.divider }), let url = app.url else { return }
        gone[DockSet.key(editing.id), default: []].removeAll { $0.key == key }
        gone[DockSet.key(editing.id), default: []].append(DockPin(bundleID: app.bundleID, url: url, name: app.name))
    }

    /// Finder stays first: it is neither moved nor taken out.
    func moves(_ item: DockItem) -> Bool {
        if case .app(let key) = item { DockSettings.reach(of: key, in: editing.apps) != nil } else { true }
    }

    // MARK: A drag

    /// The dock as it would be with `carried` at `drop`.
    func hover(_ carried: DockCarried, _ drop: DockDrop) {
        var editing = editing
        let now = editing.land(carried, drop)
        withAnimation(Self.settle) { (trial, hollow, carriesOut) = (editing.settings, now, drop == .out && carried.item != nil) }
    }

    func drop(_ carried: DockCarried, _ drop: DockDrop) {
        if drop == .out, let item = carried.item { remember(item) }
        var editing = editing
        let now = editing.land(carried, drop)
        if editing.settings != settings { engine.dock.settings = editing.settings }
        withAnimation(Self.settle) { (trial, hollow) = (nil, nil) }
        if now != nil || carried.item == picked { picked = now }
    }

    func cancel() { withAnimation(Self.settle) { (trial, hollow) = (nil, nil) } }

    // MARK: Docks

    /// One edit to the docks; what is wrong with it, said where it was asked.
    func docks(_ edit: (inout DockSettings) throws -> Void) -> String? {
        var settings = settings
        do {
            try edit(&settings)
            engine.dock.settings = settings
            return nil
        } catch { return (error as? DockSetError)?.description ?? "\(error)" }
    }
}
