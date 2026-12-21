import AppKit
import Observation
import OSLog
import PilotCore
import SwiftUI

let overviewlog = Logger(subsystem: "dev.banozz.pilot", category: "overview")

/// The workspace overview (spec workspace-overview, look B "Desks"): Hyper+Option+Up shows every kept workspace as a desk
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
    /// The desk under the held window.
    private(set) var target: String?
    @ObservationIgnored let pictures: OverviewPictures
    @ObservationIgnored private let tiler: TilerService
    @ObservationIgnored private let names: @MainActor (String) -> String?
    @ObservationIgnored private let layout: @MainActor (String) -> WorkspaceLayout
    @ObservationIgnored private var panel: KeyPanel?
    @ObservationIgnored private var watches: [Watch] = []
    /// The rest of a drag Escape let go of is ignored, so its release drops nothing.
    @ObservationIgnored private var dragCancelled = false
    /// The last open's measure, for `pilot overview`: ms to the panel on screen, and the stills' own from OverviewPictures.
    @ObservationIgnored private(set) var lastPanelMs: Int?
    /// The open in flight, so a second press while it reads closes nothing that is not there yet.
    @ObservationIgnored private var opening: Task<Void, Never>?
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
        guard tiler.isRunning else {
            Task { await tiler.perform("workspaces.overview") { _ in throw OverviewError.notRunning } }
            return
        }
        let t0 = ContinuousClock.now
        opening = Task { [weak self] in
            guard let self else { return }
            defer { opening = nil }
            do {
                let read = try await read()
                guard !Task.isCancelled else { return }
                show(read.desks, focused: read.focused, started: t0)
            } catch {
                overviewlog.error("overview: \(String(describing: error), privacy: .public)")
            }
        }
    }

    private func show(_ desks: [OverviewDesk], focused: String, started t0: ContinuousClock.Instant) {
        self.desks = desks
        self.focused = focused
        filter = ""
        drag = nil
        target = nil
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
        lastPanelMs = Int((ContinuousClock.now - t0) / .milliseconds(1))
        let scale = screen.backingScaleFactor
        pictures.take(first: Self.widths(spread(), scale: scale), rest: Self.widths(deskTiles(), scale: scale)) { count in
            overviewlog.notice("overview: \(count, privacy: .public) stills in \(self.pictures.lastStillsMs ?? 0, privacy: .public) ms")
        }
        overviewlog.notice("overview: open on \(focused, privacy: .public), \(desks.count, privacy: .public) desks, panel in \(self.lastPanelMs ?? 0, privacy: .public) ms")
    }

    /// Escape: lets go of a held window, else closes.
    func escape() {
        if drag != nil {
            drag = nil
            target = nil
            dragCancelled = true
        } else {
            close()
        }
    }

    func close() {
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
        let hit = Self.desk(at: point, desks: desks.count, room: focusedDesk?.room ?? size, in: size).map { desks[$0].workspace }
        if hit != target { target = hit }
    }

    /// The release: a window held over another desk moves there; the overview reads the desks again and stays open.
    func dropped() {
        defer { dragCancelled = false; drag = nil; target = nil }
        guard !dragCancelled, let id = drag?.id, let to = target else { return }
        Task { await move(id, to: to) }
    }

    /// A drop: window `id` moves to `workspace` (unless it is there already), then the desks are read again.
    func move(_ id: Int, to workspace: String) async {
        guard desks.contains(where: { $0.workspace == workspace }),
              !(desks.first { $0.workspace == workspace }?.windows.contains { $0.id == id } ?? false) else { return }
        await tiler.perform("overview.move:\(id):\(workspace)") { _ in try await moveNow(id, to: workspace) }
    }

    /// Window `id` to `workspace` as the tiler's move does (bound last in its tree); the open overview reads its desks again.
    func moveNow(_ id: Int, to workspace: String) async throws {
        try await tiler.runner.run(.moveWindow(id: id, toWorkspace: workspace))
        overviewlog.notice("overview: window \(id, privacy: .public) moved to \(workspace, privacy: .public)")
        guard isOpen, let read = try? await read() else { return }
        desks = read.desks
    }

    // MARK: Geometry

    /// The focused workspace's windows as drawn under the strip.
    func spread() -> [Int: CGRect] {
        guard let desk = focusedDesk else { return [:] }
        return WorkspaceOverview.spread(desk.places, room: desk.room, in: Self.mainArea(desks: desks.count, room: desk.room, in: size),
                                        gap: Self.tileGap)
    }

    /// Every other desk's windows as a desk draws them, in points.
    func deskTiles() -> [Int: CGRect] {
        let frames = Self.deskFrames(desks.count, room: focusedDesk?.room ?? size, in: size)
        var out: [Int: CGRect] = [:]
        for (desk, frame) in zip(desks, frames) where desk.workspace != focused {
            for (id, unit) in desk.places {
                out[id] = CGRect(x: frame.minX + unit.minX * frame.width, y: frame.minY + unit.minY * frame.height,
                                 width: unit.width * frame.width, height: unit.height * frame.height)
            }
        }
        return out
    }

    /// Each window's still width in pixels: its drawn width at the screen's scale.
    static func widths(_ frames: [Int: CGRect], scale: CGFloat) -> [Int: Int] {
        frames.mapValues { max(16, Int(($0.width * scale).rounded())) }
    }

    static let margin: CGFloat = 34, deskGap: CGFloat = 30, deskMaxWidth: CGFloat = 300, labelRoom: CGFloat = 52, tileGap: CGFloat = 13
    static let fieldWidth: CGFloat = 360

    /// The desks along the top, centred, each the room's shape: 300 pt wide at most, narrower when they would not fit.
    static func deskFrames(_ count: Int, room: CGSize, in size: CGSize) -> [CGRect] {
        guard count > 0, room.width > 0, size.width > 0 else { return [] }
        let free = size.width - 2 * size.width * 0.06 - fieldWidth - deskGap
        let width = max(80, min(deskMaxWidth, (free - CGFloat(count - 1) * deskGap) / CGFloat(count)))
        let height = width * room.height / room.width
        let total = CGFloat(count) * width + CGFloat(count - 1) * deskGap
        let x0 = (size.width - total) / 2
        return (0..<count).map { CGRect(x: x0 + CGFloat($0) * (width + deskGap), y: margin, width: width, height: height) }
    }

    /// The room under the strip and its labels the focused workspace's windows spread over.
    static func mainArea(desks: Int, room: CGSize, in size: CGSize) -> CGRect {
        let strip = deskFrames(desks, room: room, in: size).first?.maxY ?? margin
        let top = strip + labelRoom + 30, side = size.width * 0.09
        return CGRect(x: side, y: top, width: max(0, size.width - 2 * side), height: max(0, size.height - top - 58))
    }

    /// The desk under `point`, grown by half the gap so a drop between two lands on the nearer.
    static func desk(at point: CGPoint, desks: Int, room: CGSize, in size: CGSize) -> Int? {
        deskFrames(desks, room: room, in: size).firstIndex { $0.insetBy(dx: -deskGap / 2, dy: -20).contains(point) }
    }

    /// The screen showing `workspace`, by its display's UUID, else the main screen.
    static func screen(for workspace: String, in shown: [AeroMonitorWorkspace]) -> NSScreen? {
        let uuid = shown.first { $0.workspace == workspace }?.displayUUID
        return NSScreen.screens.first { screen in
            guard let uuid, let id = screen.displayID, let made = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return false }
            return CFUUIDCreateString(nil, made) as String == uuid
        } ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// `pilot overview`: the desks, the matches typed `filter` finds on each, where a window held over each would land,
    /// and the last open's measure. It reads the tiler only: no capture, no Screen Recording read.
    func status(filter: String) async throws -> JSONValue {
        let read = try await read()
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

    enum OverviewError: Error { case notRunning }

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
    }
    #endif
}
