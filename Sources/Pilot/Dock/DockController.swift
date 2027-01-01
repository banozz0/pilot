import AppKit
import Observation
import OSLog
import PilotCore

let docklog = Logger(subsystem: "dev.banozz.pilot", category: "dock")

/// The docks' actions (DockSet), each bindable, none with a default key: Next dock, and Show dock for All and each set,
/// by the set's id so a bind outlives a rename; a set made after launch is found by `dynamic`, as the rings are.
@MainActor
enum DockActions {
    nonisolated static let nextID = "dock.nextSet", showPrefix = "dock.set:"

    static func register(into registry: inout ActionRegistry, dock: DockController) {
        try? registry.register(Action(id: nextID, label: "Next dock", module: .apps, keywords: "dock set switch") { [weak dock] in dock?.settings.showNext() })
        for id in [DockSet.allID] + dock.settings.sets.map(\.id) { if let action = dynamic(showPrefix + id, dock: dock) { try? registry.register(action) } }
    }

    static func dynamic(_ id: String, dock: DockController) -> Action? {
        guard id.hasPrefix(showPrefix) else { return nil }
        let setID = String(id.dropFirst(showPrefix.count))
        let set = dock.settings.sets.first { $0.id == setID }
        guard setID == DockSet.allID || set != nil else { return nil }
        return Action(id: id, label: "Show dock: \(set?.name ?? DockSet.all)", module: .apps, keywords: "dock set") { [weak dock] in
            guard let dock else { return }
            dock.pick(setID == DockSet.allID ? nil : setID)
        }
    }
}

/// The dock's window on screen, behind a protocol so tests and the sandbox never draw on the screen.
@MainActor
protocol DockPanels: AnyObject {
    func show()
    func hide()
    /// Keeps the dock out of sight while its screen is on a fullscreen Space, made and placed, and brings it back.
    func cover(_ covered: Bool)
    /// The other screens the dock stands on, by display UUID, and whether it is in sight there now.
    func mirror(_ screens: [String: Bool])
    /// The screens changed: each window back to the foot of its own.
    func place()
}

/// A screen the dock stands on, as the tiler and the window server name it.
struct DockScreen: Equatable {
    let name: String
    let id: String
}

/// The dock as one screen shows it (Sven, 2026-12-12): the one of the workspace that screen shows, whichever workspace is
/// worked on, or the one on all workspaces. The pill on that screen draws and edits this one, so a right-click, a drag or a
/// pick there changes the dock under the pointer; a switch on another screen redraws nothing here.
@Observable @MainActor
final class DockPlace {
    @ObservationIgnored let dock: DockController
    /// The workspace its screen shows; nil while the tiler is off.
    @ObservationIgnored fileprivate(set) var workspace: String?
    /// The dock shown, by its id; nil is All.
    fileprivate(set) var shown: String?

    fileprivate init(_ dock: DockController) { self.dock = dock }

    /// The settings as its dock shows them; a write edits that dock.
    var settings: DockSettings {
        get { dock.stored.showing(shown) }
        set { dock.stored = newValue.saved }
    }

    func keep(_ app: DockApp) {
        guard let url = app.url else { return }
        dock.keep(DockPin(bundleID: app.bundleID, url: url, name: app.name), in: shown)
    }
    /// Out of this dock alone; the macOS Dock's list is never written.
    func unpin(_ app: DockApp) { settings.unpin(app.key, dock: dock.currentPins) }
    /// Add divider: after `app` when it is a pin, else last among the pins (DockSettings.addDivider).
    func addDivider(after app: DockApp) {
        let settings = settings
        self.settings.addDivider(after: app.key, among: DockController.apps(settings, pins: settings.pinned(dock.currentPins), running: dock.running, byApp: [:], front: nil))
    }
    func removeDivider(_ key: String) { settings.removeDivider(key) }
    /// Docks on its right-click: `name` picked for the workspace its screen shows.
    func show(_ name: String) { dock.show(name, on: workspace) }
}

/// Pilot's dock (spec Projects/Pilot/specs/pilot-dock.html; look A, Sven 2026-11-13, Q199, Q200): off by default. On saves
/// the macOS Dock's auto-hide, makes the tiler keep the dock's room at the foot of every screen, turns the Dock's
/// auto-hide on and shows the pill; off undoes each. Quitting puts Sven's auto-hide back (PilotApp); the next launch hides
/// the Dock again while the switch is on.
@Observable @MainActor
final class DockController {
    static let switchKey = "dock.switch", settingsKey = "dock.settings"

    @ObservationIgnored private let defaults: UserDefaults
    /// The Dock's auto-hide; the sandbox puts a file in its place (DockFixture).
    @ObservationIgnored var autohide: any DockAutohide
    /// The Dock's reveal delay, so it never rises at the screen's foot under the pill; the sandbox puts a file in its place.
    @ObservationIgnored var delay: any DockRevealDelay = DefaultsDockDelay()
    /// The Dock's pins; the sandbox reads a copy of its preferences.
    @ObservationIgnored var readPins: @MainActor () -> [DockPin]
    @ObservationIgnored var writeRoom: DockSwitch.WriteRoom
    @ObservationIgnored var panels: any DockPanels
    /// The tiler's name for the main screen, the one with the visualizer and the notifications' bell.
    @ObservationIgnored var screen: @MainActor () -> String? = { NSScreen.screens.first?.localizedName }
    /// The main screen as the window server's Spaces layout names it (TopBarGeometry.fullscreen).
    @ObservationIgnored var screenID: @MainActor () -> String? = { NSScreen.screens.first?.displayUUID }
    /// The other screens, where the dock stands too.
    @ObservationIgnored var others: @MainActor () -> [DockScreen] = {
        NSScreen.screens.dropFirst().compactMap { screen in screen.displayUUID.map { DockScreen(name: screen.localizedName, id: $0) } }
    }
    /// The workspace each monitor shows now (TilerService.onVisible); none while the tiler is off.
    @ObservationIgnored private var visible: [AeroMonitorWorkspace] = []
    /// Each screen's dock: the main one's under BarWallpapers.main, another's under its display UUID.
    @ObservationIgnored private var places: [String: DockPlace] = [:]
    /// The other screens it stands on and whether it is in sight there now (DockPanels.mirror).
    @ObservationIgnored private(set) var mirrors: [String: Bool] = [:]
    /// The other screens whose own Space is fullscreen (`readSpaces`).
    @ObservationIgnored private var fullscreens: Set<String> = []
    /// Out of sight, with the visualizer off, while the dock's screen is on a fullscreen Space (as the top bar).
    private(set) var covered = false

    /// Saved after each switch, so a relaunch shows the dock and off still puts back the auto-hide it found.
    private(set) var state: DockSwitch {
        didSet { defaults.set(try? JSONEncoder().encode(state), forKey: Self.switchKey) }
    }
    /// What is saved: every dock, and the one on all workspaces.
    fileprivate(set) var stored: DockSettings {
        didSet {
            guard stored != oldValue else { return }
            let data = try? JSONEncoder().encode(stored)
            defaults.set(data, forKey: Self.settingsKey)
            if let data, !SettingsRole.isOn { told(data, taking) }
            // A dock picked over a workspace's own goes once the workspace is given another, or that dock is deleted.
            if stored.byWorkspace != oldValue.byWorkspace || stored.sets.count != oldValue.sets.count {
                picks = picks.filter { workspace, picked in
                    stored.tied(workspace) == oldValue.tied(workspace) && (picked.id == nil || stored.sets.contains { $0.id == picked.id })
                }
            }
            settle()
            if stored.size != oldValue.size || stored.placement != oldValue.placement { follow() }
            if stored.size != oldValue.size || stored.visualizer != oldValue.visualizer { listen() }
        }
    }
    /// The main app's: each change goes to the settings window too, which edits a copy of its own; not one it just sent.
    @ObservationIgnored var told: @MainActor (_ data: Data, _ itsOwn: Bool) -> Void = { StoreSync.changed(DockController.settingsKey, $0, itsOwn: $1) }
    @ObservationIgnored private var taking = false
    /// The visualizer runs in the app alone: the settings window's own copy of the dock drew a second set of bars.
    @ObservationIgnored var playsHere = !SettingsRole.isOn
    /// The docks picked by hand on a workspace that has its own, by workspace, until a monitor shows it no more. Never saved.
    private(set) var picks: [String: DockSettings.Here] = [:]
    /// The dock of the workspace worked on, when it has its own or one was picked over it.
    private(set) var here: DockSettings.Here?
    /// The settings as the workspace worked on shows them, which the Dock page, the keys, the launcher and `pilot dock` read
    /// and change; a screen's pill has its own (DockPlace).
    var settings: DockSettings {
        get { stored.standing(here) }
        set { save(newValue, on: workspace) }
    }
    /// The workspace worked on, by the tiler's own event (TilerService.onFocused); nil while the tiler is off.
    @ObservationIgnored private var workspace: String?
    /// The settings process's: a dock picked over a workspace's own is in no save, so it goes to the main app as
    /// `pilot dock set` (MainApp.route).
    @ObservationIgnored var mainApp = MainApp.route
    /// The visualizer (rice round): on while the dock shows and its switch is on.
    let visualizer: DockVisualizer
    /// The macOS Dock's own pins, as last read.
    private(set) var dockPins: [DockPin] = []
    private(set) var running: [DockRunning] = []
    private(set) var busy = false
    /// The last refusal, shown on the Menu bar page; nil after a clean switch.
    private(set) var problem: String?
    @ObservationIgnored private var written: [PilotBlock.BarInset]?
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []
    @ObservationIgnored private var screensWatch: Watch?
    /// NSWorkspace's own list of running apps, followed while the dock shows.
    @ObservationIgnored private var runningWatch: NSKeyValueObservation?
    /// The running apps as the dock reads them; the sandbox's stays the real Mac's.
    @ObservationIgnored var readRunning: @MainActor () -> [DockRunning] = { DockController.runningApps() }

    init(defaults: UserDefaults = .pilot(), autohide: any DockAutohide = SystemEventsAutohide.dock, readPins: @escaping @MainActor () -> [DockPin] = DockPins.readLive,
         writeRoom: @escaping DockSwitch.WriteRoom, panels: any DockPanels, visualizer: DockVisualizer = DockVisualizer()) {
        self.defaults = defaults
        self.visualizer = visualizer
        self.autohide = autohide
        self.readPins = readPins
        self.writeRoom = writeRoom
        self.panels = panels
        state = defaults.data(forKey: Self.switchKey).flatMap { try? JSONDecoder().decode(DockSwitch.self, from: $0) } ?? .off
        stored = defaults.data(forKey: Self.settingsKey).flatMap { try? JSONDecoder().decode(DockSettings.self, from: $0) } ?? DockSettings()
    }

    var isOn: Bool { state.isOn }

    /// The room the tiler keeps at the foot of every screen.
    var room: [PilotBlock.BarInset] {
        guard screen() != nil else { return [] }
        return stands.map(\.screen.name).map { PilotBlock.BarInset(monitor: $0, height: stored.room) }
    }

    /// At launch with the switch left on: the Dock hides again and the pill shows. Off, the dock reads nothing.
    func start() {
        guard state.isOn else { return }
        busy = true
        Task {
            defer { busy = false }
            do { state = try await state.resumed(autohide: autohide, delay: delay) } catch {
                problem = String(describing: error)
                docklog.error("dock resume: \(String(describing: error), privacy: .public)")
            }
            shown()
            follow()
            AfterCommit.observe(repeats: false) { docklog.notice("dock drawn \(Int(-SettingsRole.started.timeIntervalSinceNow * 1000), privacy: .public) ms after Pilot started") }
        }
    }

    /// On screen: the pins read, the running apps followed as apps launch and quit, the pill shown, unless its screen is
    /// on a fullscreen Space now.
    private func shown() {
        dockPins = readPins()
        followRunning()
        readSpaces()
        panels.show()
        spread()
        listen()
        // A display plugged in, gone or rearranged; none at all is the displays asleep.
        screensWatch = Watch.observing(NSApplication.didChangeScreenParametersNotification) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.screen() != nil else { return }
                self.follow()
                self.readSpaces()
                self.stand()
                self.spread()
                self.panels.place()
            }
        }
        // Only the workspace's centre posts Space changes: entering or leaving fullscreen, or a swipe to another Space.
        tokens.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.readSpaces()
                self?.spread()
            }
        })
    }

    /// The screens on a fullscreen Space now, read as a Space or a display changes, never on a workspace switch.
    private func readSpaces() {
        let spaces = DisplaySpaces.layout()
        fullscreens = Set(others().map(\.id).filter { TopBarGeometry.fullscreen($0, spaces: spaces) })
        cover(state.isOn && TopBarGeometry.fullscreen(screenID(), spaces: spaces))
    }

    /// The dock `screen` shows: BarWallpapers.main or a display's UUID.
    func place(_ screen: String) -> DockPlace {
        if let place = places[screen] { return place }
        let place = DockPlace(self)
        places[screen] = place
        stand()
        return place
    }

    /// Every screen the dock stands on, the main one first: its name, its dock, and whether that is out of sight now.
    var screens: [(name: String, place: DockPlace, hidden: Bool)] {
        stands.map { key, screen in
            (screen.name, place(key), key == BarWallpapers.main ? !isOn || covered : mirrors[key] != true)
        }
    }

    /// What the apps' own widgets read on the screens standing now (spec dock-widgets); a screen unplugged since
    /// keeps its place but counts no more. No place is made here.
    var widgetKindsShown: Set<DockAppWidgetKind> {
        Self.widgetKinds(stored, shown: Self.standing(places, screens: stands.map(\.key)).map(\.shown), pins: dockPins, running: running)
    }

    /// The places of the screens standing now, in their order: a place outlives its unplugged screen.
    static func standing<Place>(_ places: [String: Place], screens: [String]) -> [Place] { screens.compactMap { places[$0] } }

    /// The kinds of the apps' own widgets on the docks `shown` (each a dock's id, nil for All): each one's pins
    /// and the running apps, which every dock shows after its pins.
    static func widgetKinds(_ settings: DockSettings, shown: [String?], pins: [DockPin], running: [DockRunning]) -> Set<DockAppWidgetKind> {
        guard !settings.appWidgets.isEmpty else { return [] }
        let pinned = shown.flatMap { settings.showing($0).pinned(pins).compactMap(\.bundleID) }
        return Set((pinned + running.compactMap(\.bundleID)).compactMap { settings.appWidgets[$0]?.kind })
    }

    /// Those screens by their place's key.
    private var stands: [(key: String, screen: DockScreen)] {
        [(BarWallpapers.main, DockScreen(name: screen() ?? "", id: screenID() ?? ""))] + others().map { ($0.id, $0) }
    }

    /// A monitor shows another workspace.
    func see(_ now: [AeroMonitorWorkspace]) {
        visible = now
        stand()
    }

    /// Each screen on the workspace its monitor shows, by the display's UUID, or its name where the tiler gave none.
    private func stand() {
        for place in places.values { place.workspace = nil }
        for (key, screen) in stands {
            let shown = visible.first { $0.displayUUID == screen.id } ?? visible.first { $0.displayUUID == nil && $0.monitorName == screen.name }
            places[key]?.workspace = shown?.workspace
        }
        settle()
    }

    /// The dock of the workspace worked on and each screen's, set only where it changes, so a switch redraws one pill at
    /// most. A pick over a workspace's own dock goes once no screen shows that workspace.
    private func settle() {
        let shown = Set(places.values.compactMap(\.workspace) + [workspace].compactMap { $0 })
        if picks.keys.contains(where: { !shown.contains($0) }) { picks = picks.filter { shown.contains($0.key) } }
        let now = dock(of: workspace)
        if now != here { here = now }
        for (key, place) in places {
            let id = stored.standing(dock(of: place.workspace)).shown?.id
            guard id != place.shown else { continue }
            place.shown = id
            docklog.notice("dock: \(key, privacy: .public) on workspace \(place.workspace ?? "none", privacy: .public) shows \(place.settings.shownName, privacy: .public)")
        }
    }

    /// The dock `workspace` shows when it is not the one on all workspaces: picked over its own, or its own.
    private func dock(of workspace: String?) -> DockSettings.Here? { workspace.flatMap { picks[$0] } ?? stored.tied(workspace) }

    /// `new`, changed on `workspace` (`standing`): all saved but a dock picked over its own.
    private func save(_ new: DockSettings, on workspace: String?) {
        let was = dock(of: workspace)
        stored = new.saved
        if new.here != was, let picked = new.here { pick(picked, over: workspace) }
    }

    private func pick(_ picked: DockSettings.Here, over workspace: String?) {
        guard let workspace else { return }
        picks[workspace] = picked
        settle()
    }

    /// The dock on the other screens, out of sight on one whose own Space is fullscreen.
    private func spread() {
        let next = Dictionary(others().map { ($0.id, !fullscreens.contains($0.id)) }) { $1 }
        guard next != mirrors else { return }
        mirrors = next
        panels.mirror(next)
    }

    /// Whether the dock's screen is on a fullscreen app's Space (or Split View's) now, read fresh. The pill and the bars
    /// join every Space, and `.fullScreenNone` only stops them going fullscreen themselves, so they showed over a
    /// fullscreen app (Sven on build 2564).
    var fullscreen: Bool { TopBarGeometry.fullscreen(screenID(), spaces: DisplaySpaces.layout()) }

    /// Hides the pill and the visualizer on a fullscreen Space and brings them back off it; the tiler's room stays.
    private func cover(_ now: Bool) {
        guard now != covered else { return }
        covered = now
        panels.cover(now)
        listen()
        docklog.notice("dock \(now ? "hidden on" : "back off", privacy: .public) a fullscreen Space")
    }

    /// The visualizer on while the dock shows and its switch is on, its bars as tall as the size makes them.
    private func listen() {
        guard playsHere else { return }
        let tallest = CGFloat(settings.size.tallestBar)
        if tallest != visualizer.tallest {
            visualizer.set(false)
            visualizer.tallest = tallest
        }
        visualizer.set(state.isOn && settings.visualizer && !covered)
    }

    /// The visualizer's switch: on asks macOS for System Audio Recording Only now, on this press, by starting a tap for
    /// a moment (the first start asks); never at launch. Pressed in the settings window, the app asks as the change
    /// reaches it (SettingsForwarder's `set`), and that window does not.
    func setVisualizer(_ on: Bool) async {
        settings.visualizer = on
        if on, playsHere { await visualizer.ask() }
    }

    /// The running apps, followed through NSWorkspace's own list (KVO, as Apple documents it), not read inside the launch
    /// and quit notifications: those can come before the list has the new app, so an app opened that is not kept never
    /// showed until the next launch or quit (Sven on build 2459). An app coming forward reads it again too, for an app
    /// that turns into a regular one after it launched.
    private func followRunning() {
        refreshRunning()
        runningWatch = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.refreshRunning() } }
        }
        let centre = NSWorkspace.shared.notificationCenter
        tokens = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didActivateApplicationNotification].map { name in
            centre.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refreshRunning() } }
        }
    }

    /// The running apps read again; set only when they changed, so a steady list redraws nothing.
    func refreshRunning() {
        let now = readRunning()
        if now != running { running = now }
    }

    private func hidden() {
        tokens.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        tokens = []
        runningWatch?.invalidate()
        runningWatch = nil
        screensWatch?.cancel()
        screensWatch = nil
        (covered, mirrors) = (false, [:])
        panels.hide()
        visualizer.set(false)
    }

    static func runningApps() -> [DockRunning] {
        // Pilot's own policy from NSApp: it turns regular only while a window of its is open (DockIcon), and its entry in
        // NSWorkspace's list can still read the old one then.
        let me = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.filter {
            ($0.processIdentifier == me ? NSApp.activationPolicy() : $0.activationPolicy) == .regular && !$0.isTerminated
        }.map {
            DockRunning(bundleID: $0.bundleIdentifier, url: $0.bundleURL, name: $0.localizedName ?? $0.bundleURL?.deletingPathExtension().lastPathComponent ?? "App",
                        pid: $0.processIdentifier)
        }
    }

    func set(_ on: Bool) {
        guard on != state.isOn, !busy else { return }
        busy = true
        problem = nil
        // The settings process's switch: the dock and the macOS Dock's auto-hide are Pilot's (`set dock.on`), and this copy
        // shows what it answered.
        if PilotFolder.readOnly {
            Task {
                defer { busy = false }
                problem = await SettingsMirror.shared.flip("dock.on", on)
                if problem == nil { state.isOn = on }
            }
            return
        }
        let room = room
        Task {
            defer { busy = false }
            do {
                state = on ? try await state.switchedOn(room, autohide: autohide, delay: delay, writeRoom: writeRoom)
                    : try await state.switchedOff(room: room, autohide: autohide, delay: delay, writeRoom: writeRoom)
            } catch {
                problem = String(describing: error)
                docklog.error("dock \(on ? "on" : "off", privacy: .public): \(String(describing: error), privacy: .public)")
                return
            }
            written = on ? room : nil
            if on { shown() } else { hidden() }
            docklog.notice("dock \(on ? "on" : "off", privacy: .public), room \(room.map { "\($0.monitor) \($0.height)" }.joined(separator: ", "), privacy: .public)")
        }
    }

    /// Quitting: Sven's auto-hide goes back, the switch stays on for the next launch. Never throws: quit goes on.
    func restoreForQuit() async {
        do { try await state.restoredForQuit(autohide: autohide, delay: delay) } catch {
            docklog.error("dock quit: \(String(describing: error), privacy: .public)")
        }
    }

    /// Keep in Dock, in the dock `id`, shown or not (nil is All): the app joins Pilot's own pins, never the macOS Dock's list.
    func keep(_ pin: DockPin, in id: String?) {
        let pins = currentPins
        settings.on(id) { $0.keep(pin, dock: pins) }
    }

    /// The shown dock's pins and dividers in their order, for a new dock made from it.
    var shownPins: [DockApp] { pinList(settings.shown?.id) }

    /// The dock `id`'s pins and dividers in their order, shown or not; nil is All.
    func pinList(_ id: String?, dock pins: [DockPin]? = nil) -> [DockApp] {
        let view = settings.showing(id)
        return Self.apps(view, pins: view.pinned(pins ?? currentPins), running: [], byApp: [:], front: nil)
    }

    /// The dock `name` picked by hand for `workspace`: over its own until no screen shows it, else for all workspaces. A name
    /// no dock has is logged and changes nothing.
    func show(_ name: String, on workspace: String?) {
        do throws(DockSetError) {
            var settings = stored.standing(dock(of: workspace))
            try settings.show(name)
            save(settings, on: workspace)
        } catch { docklog.error("dock show \(name, privacy: .public): \(error.description, privacy: .public)") }
    }

    /// A dock picked by hand, by its set's id (nil is All), for the workspace worked on.
    func pick(_ id: String?) {
        settings.pick(id)
        if here != nil { mainApp?("dock", ["set", id ?? DockSet.all]) }
    }

    /// Another workspace is worked on. With one screen that is the one it shows, known before the tiler lists its monitors.
    func land(on workspace: String?) {
        self.workspace = workspace
        if others().isEmpty { places[BarWallpapers.main]?.workspace = workspace }
        settle()
    }

    /// A workspace deleted: each dock's workspaces follow their new numbers.
    func renumber(_ r: WorkspaceRenumber) {
        let picked = r.rekeyed(picks)
        workspace = workspace.map(r.new)
        for place in places.values { place.workspace = place.workspace.map(r.new) }
        stored.byWorkspace = r.rekeyed(stored.byWorkspace)
        picks = picked
        settle()
    }

    /// The settings process's copy (StoreSync), which never says what a workspace shows for now: a dock it has just made
    /// shows where one is worked on that has its own.
    func take(_ sent: DockSettings) {
        let made = sent.sets.first { set in !stored.sets.contains { $0.id == set.id } }
        taking = true
        stored = sent.saved
        taking = false
        if let made, here != nil { pick(.init(id: made.id), over: workspace) }
    }

    /// The settings process's: what the main app holds after a change there, in the real dock say.
    func adopt(_ held: DockSettings) { stored = held.saved }

    /// The Dock's pins as last read, or read now while the dock is off.
    var currentPins: [DockPin] { dockPins.isEmpty ? readPins() : dockPins }

    /// The icons: pins, then the other running apps, each run in Pilot's own order (`settings.order`, drag-reorder), each
    /// with its windows from Pilot's tiler (`byApp`, by bundle id).
    static func apps(_ settings: DockSettings, pins: [DockPin], running: [DockRunning], byApp: [String: [AeroWindow]], front: String?) -> [DockApp] {
        settings.arranged(DockApps.list(pins: pins, running: running, windows: byApp.mapValues(\.count), front: front))
    }

    /// The observers dump's line.
    var line: String {
        "dock: \(state.isOn ? "on" : "off"), saved autohide \(state.savedAutohide.map(String.init) ?? "none"), saved delay "
            + (state.delaySaved == true ? state.savedDelay.map { String($0) } ?? "absent" : "none") + ", size \(settings.size.rawValue), room "
            + room.map { "\($0.monitor) \($0.height)" }.joined(separator: ", ") + ", widgets " + settings.widgets.map(\.name).joined(separator: " ")
            + ", \(settings.placement.rawValue), tint \(settings.tint.rawValue), visualizer \(settings.visualizer ? "on" : "off")"
    }

    /// While on, the room follows the size; the block is written only when it changed.
    private func follow() {
        guard state.isOn else { return }
        let room = room
        guard room != written else { return }
        written = room
        Task {
            do { try await writeRoom(room) } catch {
                written = nil
                problem = DockError.room(error).description
                docklog.error("dock room: \(String(describing: error), privacy: .public)")
            }
        }
    }
}

/// The dock's window: a borderless, non-activating panel at the foot of its screen, centred, as wide as the pill; on every
/// Space but a fullscreen app's (`cover`). The main screen's holds one more for each other screen (`mirror`).
@MainActor
final class DockWindow: DockPanels {
    private var panel: TopBarPanel?
    /// The dock's screen is on a fullscreen Space: the panel stays made and placed, out of sight.
    private var covered = false
    /// The pill's view; set once the controller it draws exists (Engine).
    var make: () -> NSView = { NSView() }
    /// Where the pill stands: on the screen's bottom edge, or over it (rice round).
    var placement: () -> DockPlacement = { .attached }
    /// Its screen: the main one, or another's (`mirror`).
    var screen: () -> NSScreen? = { NSScreen.screens.first }
    /// The window for another screen, by its display UUID; set with `make`.
    var makeMirror: ((String) -> DockWindow)?
    private var mirrors: [String: DockWindow] = [:]
    /// The pill's drag to rearrange, driven by the window's left button (TopBarPanel.drag).
    weak var drag: DockDrag?

    /// One above the Dock's own level, so its auto-hidden slide-up shows under the pill, not over it.
    static let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)

    func show() {
        if panel == nil {
            // Its first frame from the box's own size, as BarPanel.keyPanel's: a host left at zero would wait on a
            // geometry report from inside a zero-size window. The window is clear: the pill draws its own glass or solid
            // ground (DockBacking), so the box can grow above it for magnified icons.
            let host = make()
            host.frame.size = host.fittingSize
            let panel = TopBarWindows.panel(host, level: Self.level)
            panel.title = "Pilot dock"
            drag?.host = host
            panel.drag = drag
            self.panel = panel
            fit(host.frame.size)
        }
        guard let panel else { return }
        panel.appearance = Look.shared.appearance(for: .topBar)
        if !covered, !panel.isVisible { panel.orderFrontRegardless() }
        NotificationPanels.dockMoved()
    }

    func cover(_ covered: Bool) {
        self.covered = covered
        guard let panel else { return }
        if covered { panel.orderOut(nil) } else if !panel.isVisible { panel.orderFrontRegardless() }
        NotificationPanels.dockMoved()
    }

    func mirror(_ screens: [String: Bool]) {
        for (id, window) in mirrors where screens[id] == nil {
            window.hide()
            mirrors[id] = nil
        }
        for (id, inSight) in screens {
            let made = mirrors[id]
            guard let window = made ?? makeMirror?(id) else { continue }
            window.cover(!inSight)
            guard made == nil else { continue }
            mirrors[id] = window
            window.show()
        }
    }

    func place() {
        if let box { fit(box) }
        mirrors.values.forEach { $0.place() }
    }

    /// The widest the pill may be: its screen less DockPill.sideMargin each side.
    static func widest(on screen: NSScreen?) -> CGFloat { (screen?.frame.width ?? 1440) - 2 * DockPill.sideMargin }

    func hide() {
        mirror([:])
        panel?.orderOut(nil)
        panel = nil
        fitted = nil
        covered = false
        NotificationPanels.dockMoved()
    }

    private var fitted: NSRect?
    /// The size last fitted, for a screen that changed under it.
    private var box: CGSize?

    /// The box reports its size as its icons and widgets change and as a hover grows it; the window follows, centred at
    /// the foot of the screen, its bottom edge where the pill's is, so a taller box grows upward only.
    func fit(_ size: CGSize) {
        box = size
        guard let panel, let screen = screen(), size.width > 0 else { return }
        // The pill is held to DockWindow.widest(); only a hover's box at the widest can reach past the screen: held to it.
        // On whole pixels of the screen, the nearest: rounded up, a box 1738.4 wide asked for 1739 where AppKit held the
        // window at 1738 (build 2480's launch crash, TopBarPanel.snapBack).
        let scale = screen.backingScaleFactor
        let width = min((size.width * scale).rounded() / scale, screen.frame.width)
        let frame = NSRect(x: (screen.frame.midX - width / 2).rounded(), y: screen.frame.minY + DockSize.margin(placement()),
                           width: width, height: (size.height * scale).rounded() / scale)
        guard frame != fitted else { return }
        fitted = frame
        panel.pin(frame)
        NotificationPanels.dockMoved()
    }
}

/// The sandbox's window: nothing on screen.
@MainActor
final class DockNoWindow: DockPanels {
    func show() {}
    func hide() {}
    func cover(_ covered: Bool) {}
    func mirror(_ screens: [String: Bool]) {}
    func place() {}
}
