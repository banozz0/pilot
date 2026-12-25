import AppKit
import Observation
import OSLog
import PilotCore
import SwiftUI

let overviewlog = Logger(subsystem: "dev.banozz.pilot", category: "overview")

/// The workspace overview (spec workspace-overview, look B "Desks"): Left Option+Up shows every kept workspace as a desk
/// along the top and the focused one's windows spread out under it as Pilot tiled them. Typing filters by app name or
/// title and counts each desk's matches; the arrows move a selection between the windows and Return opens it; ⌘1 to ⌘9
/// show another workspace's windows here, the same number again goes there. A window dragged onto a desk moves there; a
/// click on a window focuses it, a click on a desk goes to that workspace, and either closes it. Esc or the same key
/// closes it too; until then the tiler is asked for nothing, so Sven stays where he was. Nothing runs at rest:
/// the panel is made on the press and goes at close with every still (OverviewPictures).
@Observable @MainActor
final class OverviewController {
    private(set) var desks: [OverviewDesk] = []
    /// The workspace Sven is on, and the one whose windows show under the desks.
    private(set) var focused = ""
    private(set) var shown = ""
    var filter = "" { didSet { if filter != oldValue { filtered() } } }
    /// The window the arrows are on and Return opens; nil with none to open.
    private(set) var selected: Int? { didSet { lane = nil } }
    /// The row or column the last arrow kept (WorkspaceOverview.next).
    @ObservationIgnored private var lane: WorkspaceOverview.Lane?
    /// The workspace shown when the filter does not ask for another: the focused one, then the last ⌘ number's.
    @ObservationIgnored private var picked = ""
    /// The window that had the focus at the open.
    @ObservationIgnored private var entry: Int?
    /// Says the selection to VoiceOver: the keyboard stays in the filter field, so its cursor does not follow.
    @ObservationIgnored var say: @MainActor (String) -> Void = { _ in }
    /// The window a drag holds and where the pointer is, in the overview's space; nil with none.
    private(set) var drag: (id: Int, at: CGPoint)?
    /// The desk under the held window, and how that desk would take it.
    private(set) var target: String?
    private(set) var landing: (places: [Int: CGRect], slot: CGRect)?
    @ObservationIgnored let pictures: OverviewPictures
    @ObservationIgnored private let tiler: TilerService
    @ObservationIgnored private let names: @MainActor (String) -> String?
    @ObservationIgnored private let layout: @MainActor (String) -> WorkspaceLayout
    @ObservationIgnored private let focusedWindow: @MainActor () -> Int?
    @ObservationIgnored private var panel: KeyPanel?
    @ObservationIgnored private var watches: [Watch] = []
    @ObservationIgnored private var keys: Any?
    /// The rest of a drag Escape let go of is ignored, so its release drops nothing.
    @ObservationIgnored private var dragCancelled = false
    /// Text typed during a drag, applied at its release.
    @ObservationIgnored private var typedInDrag = false
    /// The mouse holds a window, or did until Escape: the workspace shown stays, or the drag's view goes and its release
    /// never comes.
    private var holding: Bool { drag != nil || dragCancelled }
    /// The open the Tiling watch belongs to: a watch from an earlier open ends when it fires.
    @ObservationIgnored private var generation = 0
    /// The last open's measure, for `pilot overview`: ms to the panel on screen, and the stills' own from OverviewPictures.
    @ObservationIgnored private(set) var lastPanelMs: Int?
    /// The open in flight, so a second press while it reads closes nothing that is not there yet.
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var openingId: UUID?
    /// Where the overview is drawn: its screen's size, for the strip and the spread.
    private(set) var size: CGSize = .zero

    var isOpen: Bool { panel != nil }

    init(tiler: TilerService, names: @escaping @MainActor (String) -> String?, layout: @escaping @MainActor (String) -> WorkspaceLayout,
         focusedWindow: @escaping @MainActor () -> Int? = { nil }, pictures: OverviewPictures = OverviewPictures()) {
        self.tiler = tiler
        self.names = names
        self.layout = layout
        self.focusedWindow = focusedWindow
        self.pictures = pictures
    }

    // MARK: Reading

    /// Every kept workspace as a desk, from one window listing and one tile listing, and the focused workspace.
    func read() async throws -> (desks: [OverviewDesk], focused: String) {
        let runner = tiler.runner
        let windows = try await runner.windows(.all)
        let tiles = try AeroWorkspaceTiles.parse(try await runner.run(.listTiles))
        let focused = (try? await runner.focusedWorkspace())??.workspace ?? tiler.focused ?? tiler.workspaces.first ?? "1"
        let kept = tiler.workspaces
        let names = Dictionary(uniqueKeysWithValues: kept.compactMap { ws in self.names(ws).map { (ws, $0) } })
        let layouts = Dictionary(uniqueKeysWithValues: kept.map { ($0, layout($0)) })
        return (WorkspaceOverview.desks(kept: kept, windows: windows, tiles: tiles, names: names, layouts: layouts), focused)
    }

    var focusedDesk: OverviewDesk? { desks.first { $0.workspace == focused } }
    var shownDesk: OverviewDesk? { desks.first { $0.workspace == shown } }

    // MARK: Open and close

    /// The key's press: opens it, or closes it when open.
    func toggle() {
        if isOpen || opening != nil { return close() }
        guard tiler.isRunning else { return tiler.notRunning("workspaces.overview") }
        let t0 = ContinuousClock.now
        let entry = focusedWindow()
        let id = UUID()
        openingId = id
        opening = Task { [weak self] in
            guard let self else { return }
            defer { if openingId == id { opening = nil } }
            await tiler.perform("workspaces.overview") { _ in
                let read = try await read()
                guard !Task.isCancelled else { return }
                show(read.desks, focused: read.focused, entry: entry, started: t0)
            }
        }
    }

    private func show(_ desks: [OverviewDesk], focused: String, entry: Int?, started t0: ContinuousClock.Instant) {
        if isOpen { close() }
        begin(desks, focused: focused, entry: entry)
        guard let screen = Self.screen(for: focused, in: tiler.perMonitor) else { return }
        size = screen.frame.size
        MemoryLog.used(.overview)
        let panel = KeyPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.onlyClosesOnEscape = true
        panel.escape = { [weak self] in self?.escape() }
        // Each key comes here before the menus and the filter field; one not taken goes to the field, which takes the
        // keyboard back first (HUD.searchKey). Not showSearchPanel: its handler is not told a held key's repeats.
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak panel] event in
            let taken = MainActor.assumeIsolated {
                HUD.searchKey(event, in: panel, handle: { _, _, _ in
                    // An input method composing a word keeps its arrows and Return.
                    (panel?.firstResponder as? NSTextView)?.hasMarkedText() != true && self?.press(event) == true
                }, keepsSearch: { true }, onlyPanel: true, log: { _ in })
            }
            return taken ? nil : event
        }
        say = { [weak panel] text in
            guard let panel else { return }
            NSAccessibility.post(element: panel, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        panel.contentView = NSHostingView(rootView: OverviewView(model: self).styled(.overlay).pilotTheme())
        panel.setFrame(screen.frame, display: false)
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
        let out: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.close() } }
        watches = [
            Watch.observing(NSApplication.didChangeScreenParametersNotification, out),
            Watch.observing(ScreenEvents.locked, on: DistributedNotificationCenter.default(), out),
            Watch.observing(NSWorkspace.sessionDidResignActiveNotification, on: NSWorkspace.shared.notificationCenter, out),
            Watch.observing(NSApplication.willTerminateNotification, out),
        ]
        generation += 1
        followTiler(generation)
        lastPanelMs = Int((ContinuousClock.now - t0) / .milliseconds(1))
        saySelected()
        let wanted = stillWidths(scale: screen.backingScaleFactor)
        pictures.take(first: wanted.first, rest: wanted.rest) { count in
            overviewlog.notice("overview: \(count, privacy: .public) stills in \(self.pictures.lastStillsMs ?? 0, privacy: .public) ms")
        }
        overviewlog.notice("overview: open on \(focused, privacy: .public), \(desks.count, privacy: .public) desks, panel in \(self.lastPanelMs ?? 0, privacy: .public) ms")
    }

    /// The state an open starts from: these desks, the focused workspace's windows showing, the focused one selected.
    private func begin(_ desks: [OverviewDesk], focused: String, entry: Int?) {
        self.desks = desks
        self.focused = focused
        self.entry = entry
        (shown, picked) = (focused, focused)
        filter = ""
        letGo()
        selected = start
    }

    /// Tiling switched off (or the tiler stopped) while open: the tiler's focus goes, and the overview closes with it.
    private func followTiler(_ open: Int) {
        withObservationTracking { _ = tiler.focused } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.isOpen, self.generation == open else { return }
                if self.tiler.focused == nil { self.close() } else { self.followTiler(open) }
            }
        }
    }

    /// Escape: lets go of a held window, else closes.
    func escape() {
        if drag != nil {
            letGo()
            dragCancelled = true
        } else {
            close()
        }
    }

    func close() {
        dragCancelled = false
        typedInDrag = false
        opening?.cancel()
        opening = nil
        watches.forEach { $0.cancel() }
        watches = []
        keys.map(NSEvent.removeMonitor)
        keys = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        pictures.release()
        say = { _ in }
        desks = []
        selected = nil
        letGo()
    }

    /// The drag is over: the next one counts, and what was typed during this one applies.
    private func released() {
        dragCancelled = false
        letGo()
        guard typedInDrag else { return }
        typedInDrag = false
        filtered()
    }

    /// No window is held.
    private func letGo() {
        drag = nil
        target = nil
        landing = nil
    }

    // MARK: The keyboard

    /// ⌘ and a workspace's number: true shows that workspace's windows and goes there on the same number again; false
    /// goes there at once (the coordinator's default for Sven's "go or show", 2026-12-21).
    static let numberShowsFirst = true

    /// A key press the overview takes before its filter field: a bare arrow, Return or Enter, ⌘ with a digit. False
    /// leaves it to the field (typing, Backspace, ⌘A).
    func press(_ event: NSEvent) -> Bool {
        let code = Int64(event.keyCode)
        // An arrow's event also carries the keypad and function flags.
        switch event.modifierFlags.intersection([.command, .option, .control, .shift]) {
        case []:
            switch code {
            case KeyCode.leftArrow: step(.left)
            case KeyCode.rightArrow: step(.right)
            case KeyCode.upArrow: step(.up)
            case KeyCode.downArrow: step(.down)
            case KeyCode.returnKey, KeyCode.keypadEnter: if !event.isARepeat { submit() }
            default: return false
            }
        case .command:
            guard let digit = KeyNames.names[code], ("1"..."9").contains(digit) else { return false }
            // Held down, it shows the workspace and goes no further.
            if !event.isARepeat { number(digit) }
        default: return false
        }
        return true
    }

    /// An arrow: the selection goes to the next window that way as drawn, among the filter's matches; at the edge it stays.
    func step(_ way: Direction) {
        guard !holding, let selected, let order = shownDesk?.reading(filter) else { return }
        guard let next = WorkspaceOverview.next(way, from: selected, lane: lane, in: spread(), order: order) else { return }
        self.selected = next.id
        lane = next.lane
        saySelected()
    }

    /// ⌘ and `workspace`'s number: its windows show here; already showing, it goes there. A number with no desk does nothing.
    func number(_ workspace: String) {
        guard !holding, desks.contains(where: { $0.workspace == workspace }) else { return }
        guard Self.numberShowsFirst, workspace != shown else { return go(workspace) }
        picked = workspace
        look(at: workspace)
    }

    /// Return: the selected window opens; with none because the shown workspace is empty, it goes there.
    func submit() {
        guard !holding else { return }
        if let selected { focus(selected) }
        else if shownDesk?.windows.isEmpty == true { go(shown) }
    }

    /// The text changed: the first match is selected, on the picked workspace, else on the first that has one, which shows.
    private func filtered() {
        guard !holding else { return typedInDrag = true }
        // A word being typed may pass through several workspaces: pictures for the one it stays on.
        look(at: WorkspaceOverview.shown(matching: filter, in: desks, picked: picked), picturesAfter: .milliseconds(150))
    }

    /// `workspace`'s windows show under the desks, the selection where it starts; VoiceOver hears what changed, and a
    /// workspace not shown before has its pictures taken at that size.
    private func look(at workspace: String, picturesAfter delay: Duration = .zero) {
        let before = (shown, selected)
        shown = workspace
        selected = start
        if before != (shown, selected) { saySelected(naming: before.0 != shown) }
        guard before.0 != shown, let panel else { return }
        let wanted = stillWidths(scale: panel.backingScaleFactor)
        pictures.retake(first: wanted.first, rest: wanted.rest, after: delay)
    }

    /// Where the selection starts on the shown workspace: the window that had the focus, with nothing typed, else the first match.
    private var start: Int? {
        let order = shownDesk?.reading(filter) ?? []
        return filter.isEmpty && entry.map(order.contains) == true ? entry : order.first
    }

    private func saySelected(naming: Bool = false) {
        let window = shownDesk?.windows.first { $0.id == selected }
        let words = [naming ? shownDesk?.spoken : nil, window?.spoken].compactMap { $0 }
        if !words.isEmpty { say(words.joined(separator: ". ")) } else if !filter.isEmpty { say("No matches") }
    }

    // MARK: Presses

    /// A click on a window: it takes the focus, which brings its workspace, and the overview closes.
    func focus(_ id: Int) {
        close()
        Task { await tiler.perform("overview.focus:\(id)") { try await $0.run(.focusWindow(id: id)) } }
    }

    /// A click on a desk: its workspace shows and the overview closes.
    func go(_ workspace: String) {
        close()
        if workspace != focused { tiler.go(workspace, from: "overview") }
    }

    /// The pointer moved with window `id` held, at `point` in the overview's space.
    func dragged(_ id: Int, to point: CGPoint) {
        guard !dragCancelled else { return }
        drag = (id, point)
        let hit = deskFrames.firstIndex { $0.insetBy(dx: -Self.deskGap / 2, dy: -20).contains(point) }.map { desks[$0] }
        guard hit?.workspace != target else { return }
        target = hit?.workspace
        landing = hit.flatMap { $0.workspace == shown ? nil : $0.landing(of: id) }
    }

    /// The release: a window held over another desk moves there; the overview reads the desks again and stays open.
    func dropped() {
        defer { released() }
        guard !dragCancelled, let id = drag?.id, let to = target else { return }
        Task { await move(id, to: to) }
    }

    /// A drop: window `id` moves to `workspace` (unless it is there already), then the desks are read again.
    func move(_ id: Int, to workspace: String) async {
        guard let desk = desks.first(where: { $0.workspace == workspace }), !desk.windows.contains(where: { $0.id == id }) else { return }
        await tiler.perform("overview.move:\(id):\(workspace)") { _ in _ = try await moveNow(id, to: workspace) }
    }

    /// Window `id` to `workspace` as the tiler's move does (bound last in its tree), then the desks read again, which the
    /// open overview shows.
    @discardableResult
    func moveNow(_ id: Int, to workspace: String) async throws -> (desks: [OverviewDesk], focused: String) {
        try await tiler.runner.run(.moveWindow(id: id, toWorkspace: workspace))
        overviewlog.notice("overview: window \(id, privacy: .public) moved to \(workspace, privacy: .public)")
        let read = try await read()
        if isOpen { reread(read.desks) }
        return read
    }

    /// The desks after a move. A selected window that went to another desk leaves the selection to the filter, which may
    /// show the workspace its match is on now, or to where it starts.
    func reread(_ desks: [OverviewDesk]) {
        self.desks = desks
        lane = nil
        // Grabbed again before its move was read back: its tile goes, and the release with it.
        if let id = drag?.id, shownDesk?.windows.contains(where: { $0.id == id }) != true { released() }
        guard let selected else { return self.selected = start }
        if shownDesk?.windows.contains(where: { $0.id == selected }) == true { return }
        self.selected = nil
        filtered()
    }

    // MARK: Geometry

    /// The shown workspace's windows as drawn under the strip.
    func spread() -> [Int: CGRect] {
        guard let desk = shownDesk else { return [:] }
        return WorkspaceOverview.spread(desk.places, room: desk.room, in: Self.mainArea(below: deskFrames, in: size), gap: Self.tileGap)
    }

    /// The desks along the top, as drawn now.
    var deskFrames: [CGRect] { Self.deskFrames(desks.count, room: focusedDesk?.room ?? size, in: size) }

    /// Every other desk's windows as a desk draws them, in points.
    func deskTiles() -> [Int: CGRect] {
        var out: [Int: CGRect] = [:]
        for (desk, frame) in zip(desks, deskFrames) where desk.workspace != shown {
            for (id, unit) in desk.places { out[id] = OverviewDesk.lay(unit, in: frame) }
        }
        return out
    }

    /// The stills to take: the shown workspace's windows, then every other desk's, by pixels wide.
    private func stillWidths(scale: CGFloat) -> (first: [Int: Int], rest: [Int: Int]) {
        (Self.widths(spread(), scale: scale), Self.widths(deskTiles(), scale: scale))
    }

    /// Each window's still width in pixels: its drawn width at the screen's scale.
    static func widths(_ frames: [Int: CGRect], scale: CGFloat) -> [Int: Int] {
        frames.mapValues { max(16, Int(($0.width * scale).rounded())) }
    }

    static let margin: CGFloat = 34, deskGap: CGFloat = 30, deskMaxWidth: CGFloat = 300, labelRoom: CGFloat = 52, tileGap: CGFloat = 13
    static let fieldWidth: CGFloat = 360
    /// The least room a desk's label needs to show a name beside its number.
    static let nameRoom: CGFloat = 96

    /// The room a desk's label row may take: the step from one desk to the next, less a hair, so labels never meet.
    static func labelRoom(_ desk: CGRect) -> CGFloat { desk.width + deskGap - 6 }

    /// The desks along the top, centred, each the room's shape: 300 pt wide at most, narrower when they would not fit.
    static func deskFrames(_ count: Int, room: CGSize, in size: CGSize) -> [CGRect] {
        guard count > 0, room.width > 0, size.width > 0 else { return [] }
        let free = size.width - 2 * size.width * 0.06 - fieldWidth - deskGap
        // No floor: on a narrow screen with many desks they shrink rather than push the field off the edge.
        let width = max(1, min(deskMaxWidth, (free - CGFloat(count - 1) * deskGap) / CGFloat(count)))
        let height = width * room.height / room.width
        // The strip centred, moved left only as far as the field after it needs to stay 6 % in from the right edge.
        let total = CGFloat(count) * width + CGFloat(count - 1) * deskGap
        let x0 = max(0, min((size.width - total) / 2, size.width * 0.94 - fieldWidth - deskGap - total))
        return (0..<count).map { CGRect(x: x0 + CGFloat($0) * (width + deskGap), y: margin, width: width, height: height) }
    }

    /// The room under the strip of `desks` and its labels the shown workspace's windows spread over.
    static func mainArea(below desks: [CGRect], in size: CGSize) -> CGRect {
        let strip = desks.first?.maxY ?? margin
        let top = strip + labelRoom + 30, side = size.width * 0.09
        return CGRect(x: side, y: top, width: max(0, size.width - 2 * side), height: max(0, size.height - top - 58))
    }

    /// The screen showing `workspace`, by its display's UUID, else the main screen.
    static func screen(for workspace: String, in shown: [AeroMonitorWorkspace]) -> NSScreen? {
        let uuid = shown.first { $0.workspace == workspace }?.displayUUID
        return NSScreen.screens.first { uuid != nil && $0.freshDisplayUUID == uuid } ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// `pilot overview`: the desks, the matches typed `filter` finds on each, where a window held over each would land,
    /// and the last open's measure, from `read` or a fresh read. It reads the tiler only: no capture, no Screen Recording read.
    func status(filter: String, read given: (desks: [OverviewDesk], focused: String)? = nil) async throws -> JSONValue {
        let read: (desks: [OverviewDesk], focused: String)
        if let given { read = given } else { read = try await self.read() }
        let rect: (CGRect) -> JSONValue = { r in
            .array([r.minX, r.minY, r.width, r.height].map { .number(($0 * 1000).rounded() / 1000) })
        }
        return .object([
            "open": .bool(isOpen), "focused": .string(read.focused),
            "matching": .number(Double(read.desks.reduce(0) { $0 + $1.matches(filter) })),
            "desks": .array(read.desks.map { desk in
                let places = desk.places, landing = desk.landing(of: -1)
                return .object([
                    "workspace": .string(desk.workspace), "name": .string(desk.name), "layout": .string(desk.rootLayout),
                    "preset": desk.preset.map { .string($0.rawValue) } ?? .null,
                    "matches": .number(Double(desk.matches(filter))),
                    "windows": .array(desk.windows.map { w in
                        .object(["id": .number(Double(w.id)), "app": .string(w.appName), "title": .string(w.title),
                                 "match": .bool(w.matches(filter)), "floating": .bool(w.floating),
                                 "tile": places[w.id].map(rect) ?? .null])
                    }),
                    "dropSlot": rect(landing.slot),
                ])
            }),
            "lastOpen": .object(["panelMs": lastPanelMs.map { .number(Double($0)) } ?? .null,
                                 "stills": .number(Double(pictures.lastStills)),
                                 "stillsMs": pictures.lastStillsMs.map { .number(Double($0)) } ?? .null,
                                 "heldNow": .number(Double(pictures.held)), "heldKB": .number(Double(pictures.heldKB))]),
        ])
    }

    #if DEBUG
    /// The renders' and tests' overview, with no tiler or panel: these desks on a screen of `size`, `entry` the window
    /// with the focus, typed `filter`, window `drag` held at `at` over `target`.
    func seed(_ desks: [OverviewDesk], focused: String, size: CGSize, entry: Int? = nil, filter: String = "", drag: (id: Int, at: CGPoint)? = nil, target: String? = nil) {
        self.size = size
        begin(desks, focused: focused, entry: entry)
        self.filter = filter
        self.drag = drag
        self.target = target
        landing = drag.flatMap { held in desks.first { $0.workspace == target }.map { $0.landing(of: held.id) } }
    }
    #endif
}
