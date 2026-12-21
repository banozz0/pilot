import AppKit
import Observation
import OSLog
import PilotCore
import SwiftUI

let overviewlog = Logger(subsystem: "dev.banozz.pilot", category: "overview")

/// The workspace overview (spec workspace-overview, look B "Desks"): Left Option+Up shows every kept workspace as a desk
/// along the top and the focused one's windows spread out under it as Pilot tiled them. Typing filters by app name or
/// title and counts each desk's matches; a window dragged onto a desk moves there; a click on a window focuses it, a
/// click on a desk goes to that workspace, and either closes it. Esc or the same key closes it too. Nothing runs at rest:
/// the panel is made on the press and goes at close with every still (OverviewPictures).
@Observable @MainActor
final class OverviewController {
    private(set) var desks: [OverviewDesk] = []
    private(set) var focused = ""
    var filter = ""
    /// The window a drag holds and where the pointer is, in the overview's space; nil with none.
    private(set) var drag: (id: Int, at: CGPoint)?
    /// The desk under the held window, and how that desk would take it.
    private(set) var target: String?
    private(set) var landing: (places: [Int: CGRect], slot: CGRect)?
    @ObservationIgnored let pictures: OverviewPictures
    @ObservationIgnored private let tiler: TilerService
    @ObservationIgnored private let names: @MainActor (String) -> String?
    @ObservationIgnored private let layout: @MainActor (String) -> WorkspaceLayout
    @ObservationIgnored private var panel: KeyPanel?
    @ObservationIgnored private var watches: [Watch] = []
    /// The rest of a drag Escape let go of is ignored, so its release drops nothing.
    @ObservationIgnored private var dragCancelled = false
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
         pictures: OverviewPictures = OverviewPictures()) {
        self.tiler = tiler
        self.names = names
        self.layout = layout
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

    // MARK: Open and close

    /// The key's press: opens it, or closes it when open.
    func toggle() {
        if isOpen || opening != nil { return close() }
        guard tiler.isRunning else { return tiler.notRunning("workspaces.overview") }
        let t0 = ContinuousClock.now
        let id = UUID()
        openingId = id
        opening = Task { [weak self] in
            guard let self else { return }
            defer { if openingId == id { opening = nil } }
            await tiler.perform("workspaces.overview") { _ in
                let read = try await read()
                guard !Task.isCancelled else { return }
                show(read.desks, focused: read.focused, started: t0)
            }
        }
    }

    private func show(_ desks: [OverviewDesk], focused: String, started t0: ContinuousClock.Instant) {
        if isOpen { close() }
        self.desks = desks
        self.focused = focused
        filter = ""
        drag = nil
        target = nil
        landing = nil
        guard let screen = Self.screen(for: focused, in: tiler.perMonitor) else { return }
        size = screen.frame.size
        let panel = KeyPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.onlyClosesOnEscape = true
        panel.escape = { [weak self] in self?.escape() }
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
        let scale = screen.backingScaleFactor
        pictures.take(first: Self.widths(spread(), scale: scale), rest: Self.widths(deskTiles(), scale: scale)) { count in
            overviewlog.notice("overview: \(count, privacy: .public) stills in \(self.pictures.lastStillsMs ?? 0, privacy: .public) ms")
        }
        overviewlog.notice("overview: open on \(focused, privacy: .public), \(desks.count, privacy: .public) desks, panel in \(self.lastPanelMs ?? 0, privacy: .public) ms")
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
            drag = nil
            target = nil
            landing = nil
            dragCancelled = true
        } else {
            close()
        }
    }

    func close() {
        dragCancelled = false
        opening?.cancel()
        opening = nil
        watches.forEach { $0.cancel() }
        watches = []
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        pictures.release()
        desks = []
        drag = nil
        target = nil
        landing = nil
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

    /// Return while filtering: the first match, on this workspace first.
    func submit() {
        guard !filter.isEmpty, let id = WorkspaceOverview.first(matching: filter, in: desks, focused: focused) else { return }
        focus(id)
    }

    /// The pointer moved with window `id` held, at `point` in the overview's space.
    func dragged(_ id: Int, to point: CGPoint) {
        guard !dragCancelled else { return }
        drag = (id, point)
        let hit = deskFrames.firstIndex { $0.insetBy(dx: -Self.deskGap / 2, dy: -20).contains(point) }.map { desks[$0] }
        guard hit?.workspace != target else { return }
        target = hit?.workspace
        landing = hit.flatMap { $0.workspace == focused ? nil : $0.landing(of: id) }
    }

    /// The release: a window held over another desk moves there; the overview reads the desks again and stays open.
    func dropped() {
        defer { dragCancelled = false; drag = nil; target = nil; landing = nil }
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
        if isOpen { desks = read.desks }
        return read
    }

    // MARK: Geometry

    /// The focused workspace's windows as drawn under the strip.
    func spread() -> [Int: CGRect] {
        guard let desk = focusedDesk else { return [:] }
        return WorkspaceOverview.spread(desk.places, room: desk.room, in: Self.mainArea(below: deskFrames, in: size), gap: Self.tileGap)
    }

    /// The desks along the top, as drawn now.
    var deskFrames: [CGRect] { Self.deskFrames(desks.count, room: focusedDesk?.room ?? size, in: size) }

    /// Every other desk's windows as a desk draws them, in points.
    func deskTiles() -> [Int: CGRect] {
        var out: [Int: CGRect] = [:]
        for (desk, frame) in zip(desks, deskFrames) where desk.workspace != focused {
            for (id, unit) in desk.places { out[id] = OverviewDesk.lay(unit, in: frame) }
        }
        return out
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

    /// The room under the strip of `desks` and its labels the focused workspace's windows spread over.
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
    /// The renders' overview, with no tiler or panel: these desks on a screen of `size`, typed `filter`, window `drag`
    /// held at `at` over `target`.
    func seed(_ desks: [OverviewDesk], focused: String, size: CGSize, filter: String = "", drag: (id: Int, at: CGPoint)? = nil, target: String? = nil) {
        self.desks = desks
        self.focused = focused
        self.size = size
        self.filter = filter
        self.drag = drag
        self.target = target
        landing = drag.flatMap { held in desks.first { $0.workspace == target }.map { $0.landing(of: held.id) } }
    }
    #endif
}
