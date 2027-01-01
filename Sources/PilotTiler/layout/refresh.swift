// Vendored from AeroSpace (MIT, nikitabobko/AeroSpace) at 74a1bf17: Sources/AppBundle/layout/refresh.swift
import AppKit

@MainActor
private var activeRefreshTask: Task<(), any Error>? = nil

#if DEBUG
/// Pilot: complete refreshes asked for so far, for tests to count what a drag costs.
@MainActor var completeRefreshesScheduled = 0
#endif

/// `laidOut`: the session that asks has just laid every workspace out, so this one lays them out again only when its
/// refresh changed what layout reads (LayoutShape).
@MainActor
func scheduleCancellableCompleteRefreshSession(
    _ event: RefreshSessionEvent,
    optimisticallyPreLayoutWorkspaces: Bool = false,
    laidOut: Bool = false,
) {
    #if DEBUG
    completeRefreshesScheduled += 1
    #endif
    activeRefreshTask?.cancel()
    activeRefreshTask = Task.startUnstructured { @MainActor in
        try checkCancellation()
        await runHeavyCompleteRefreshSession(
            event,
            assumeCancellable: true,
            optimisticallyPreLayoutWorkspaces: optimisticallyPreLayoutWorkspaces,
            laidOut: laidOut,
        )
    }
}

/// Pilot (W50): the apps a window just left (closed, minimised, or the app quit), and when that was told. The next session
/// looks at these alone and lays out, before it waits for every other app to answer (layOutWithoutLeft). Kept here and not
/// on the session: what comes with a close (focus, another app in front, the mouse going up) cancels one and starts the next.
@MainActor var leftApps: [pid_t: ContinuousClock.Instant] = [:]
/// What was laid out before they left, for the next session too when one is cancelled between taking a window out and laying
/// out.
@MainActor private var shapeBeforeLeft: LayoutShape?

@MainActor
func runHeavyCompleteRefreshSession(
    _ event: RefreshSessionEvent,
    assumeCancellable: Bool,
    layoutWorkspaces shouldLayoutWorkspaces: Bool = true,
    optimisticallyPreLayoutWorkspaces: Bool = false,
    laidOut: Bool = false,
) async {
    let state = signposter.beginInterval(#function, "event: \(event) axTaskLocalAppThreadToken: \(axTaskLocalAppThreadToken?.idForDebug)")
    defer { signposter.endInterval(#function, state) }
    if !isTilerEnabled { return }
    if isUnitTest, !MacApp.refreshesInTests { return } // Pilot: refresh() asks the real apps for their windows, and a test would lay them out
    let res = await Result {
        try await withFaultBoundary { try await $refreshSessionEvent.withValue(event) {
            var shape = laidOut ? LayoutShape() : nil
            gcMonitors() // Pilot: before the focused window registers, on a workspace still shown (live bug 2026-10-15)
            let nativeFocused = try await getNativeFocusedWindow(.cancellable)
            try updateFocusCache(nativeFocused)

            if shouldLayoutWorkspaces && optimisticallyPreLayoutWorkspaces { try await layoutWorkspaces() }
            // After it: an app that lost a window may be slow to answer, and a switch to another app waits for none.
            if shouldLayoutWorkspaces, let laid = try await layOutWithoutLeft() { shape = laid }

            try await refreshModel_nonCancellable()
            try await refresh()
            gcMonitors()

            try await normalizeLayoutReason()
            if try settlePutAway(nativeFocused) { await checkOnFocusChangedCallbacks_nonCancellable() } // Pilot (Show desktop)
            if shouldLayoutWorkspaces && (shape == nil || shape != LayoutShape()) { try await layoutWorkspaces() }
        } }
    }
    endRefreshSession(res, assumeCancellable: assumeCancellable)
}

/// Pilot (W50): the others take a gone window's room now: only the apps in `leftApps` are asked, by the same steps as the
/// complete refresh after it, which lays out again only if it finds something new. What was laid out; nil when nothing
/// was, or a slow app's window was skipped. While Show desktop has windows away the complete refresh does it alone: who
/// left decides there what comes back (settlePutAway).
@MainActor
private func layOutWithoutLeft() async throws -> LayoutShape? {
    let left = leftApps
    guard !left.isEmpty else { shapeBeforeLeft = nil; return nil }
    var laid: LayoutShape?
    if !Workspace.anyPutAway, appFront.lastPicks.isEmpty {
        let before = shapeBeforeLeft ?? LayoutShape(), skips = slowAppSkips
        shapeBeforeLeft = before
        try await refreshModel_nonCancellable()
        var asked: Set<pid_t> = []  // no window of theirs had gone, so one may be minimised
        for pid in left.keys where MacWindow.allWindows.contains(where: { $0.macApp.pid == pid && $0.parent is TilingContainer }) {
            if try await !refresh(only: pid) { asked.insert(pid) }
        }
        try await normalizeLayoutReason(of: asked)
        if LayoutShape() != before {
            try await layoutWorkspaces()
            if slowAppSkips == skips { laid = LayoutShape() }
            if let told = left.values.min() {
                tilerLog.notice("re-tile: laid out \(Int((ContinuousClock.now - told) / .milliseconds(1)), privacy: .public) ms after a window went")
            }
        }
    }
    leftApps = leftApps.filter { left[$0.key] != $0.value } // one told meanwhile stays for the next session
    shapeBeforeLeft = nil
    return laid
}

/// Pilot (W50): refresh() for one app; whether a window of it had gone. One no longer registered has quit.
@MainActor
private func refresh(only pid: pid_t) async throws -> Bool {
    let app = MacApp.allAppsMap[pid]
    let alive = try await app?.refreshAndGetAliveWindowIds(frontmostAppBundleId: NSWorkspace.shared.frontmostApplication?.bundleIdentifier) ?? []
    let gone = MacWindow.allWindows.filter { $0.macApp.pid == pid && !alive.contains($0.windowId) }
    for window in gone { try window.garbageCollect(skipClosedWindowsCache: false) }
    if let app { try await registerWindows(of: app, alive) }
    return !gone.isEmpty
}

/// Pilot (perf-round; Sven on combined-5: a swap sometimes lagged): what a complete refresh can change that layout reads,
/// so the refresh a command, a drop or a swap asks for after laying everything out lays it out again only when the
/// refresh found something new. Before, every one of them laid every window out twice: each window's frame written
/// again (a size, a move and a size through AX, Pilot's own window relaid by AppKit), its glide's job re-queued.
@MainActor
struct LayoutShape: Equatable {
    /// Each window the engine knows, with the node it hangs from and the workspace it is on.
    let windows: [UInt32: [ObjectIdentifier]]
    let focused: UInt32?
    /// The windows Show desktop has away.
    let away: Set<UInt32>
    /// Each display's frame and the workspace it shows.
    let displays: [String]
    let enabled: Bool

    init() {
        windows = Dictionary(uniqueKeysWithValues: MacWindow.allWindows.map { window in
            (window.windowId, [window.parent.map(ObjectIdentifier.init), window.nodeWorkspace.map(ObjectIdentifier.init)].compactMap { $0 })
        })
        focused = focus.windowOrNil?.windowId
        away = Workspace.anyPutAway ? Workspace.all.reduce(into: []) { $0.formUnion($1.putAway ?? []) } : []
        displays = monitorInfos.map { "\($0.rect) \($0.visibleRect) \($0.activeWorkspace.name)" }
        enabled = isTilerEnabled
    }
}

@MainActor
func endRefreshSession(_ res: Result<Void, any Error>, assumeCancellable: Bool) {
    switch res {
        case .success(()): break
        case .failure(let err as CancellationError): checkSoft(assumeCancellable, "Non cancellable refresh session was canceled: \(err) (\(type(of: err)))")
        case .failure(is TilerFault): break // reported and recovered at the boundary
        // Pilot (card agent-bo-95423039): a slow app is no fault; it was logged where it stalled, and the next session asks
        // again. Recovering here unparked every window and dropped the tree every few minutes.
        case .failure(is AxTimeout): break
        case .failure(let err): // AeroSpace died here: anything but cancellation is a bug
            _ = fault("Illegal error: \(err)")
            recoverFromFault()
    }
}

@MainActor
func runLightSession<T>(
    _ event: RefreshSessionEvent,
    _: RunSessionGuard,
    body: @MainActor () async throws -> T,
) async throws -> T {
    let state = signposter.beginInterval(#function, "event: \(event) axTaskLocalAppThreadToken: \(axTaskLocalAppThreadToken?.idForDebug)")
    defer { signposter.endInterval(#function, state) }
    activeRefreshTask?.cancel() // Give priority to runSession
    activeRefreshTask = nil
    let skips = slowAppSkips
    return try await withFaultBoundary { try await $refreshSessionEvent.withValue(event) {
        gcMonitors() // Pilot: as in the heavy session
        let nativeFocused = try await getNativeFocusedWindow(.cancellable)
        try updateFocusCache(nativeFocused)
        let focusBefore = focus.windowOrNil

        try await refreshModel_nonCancellable()
        let result = try await body()
        try await refreshModel_nonCancellable()

        let focusAfter = focus.windowOrNil

        if !event.isFocusFollowsMouse { try await layoutWorkspaces() }
        if focusBefore != focusAfter {
            focusAfter?.nativeFocus() // syncFocusToMacOs
        }
        switch event {
            // Pilot: a live swap's preview, a held gap or a mouse resize changed only the tree; the release refreshes once
            case .focusFollowsMouse, .dragPreview, .gapResize, .mouseResize: break
            // Pilot (perf-round): laid out above, unless a slow app's window was skipped, which the refresh lays out
            default: scheduleCancellableCompleteRefreshSession(event, laidOut: slowAppSkips == skips)
        }
        return result
    } }
}

struct RunSessionGuard: Sendable {
    @MainActor
    static var isServerEnabled: RunSessionGuard? { isTilerEnabled ? forceRun : nil }
    static let forceRun = RunSessionGuard()
    private init() {}
}

@MainActor
func refreshModel_nonCancellable() async throws {
    if refreshSessionEvent?.isFocusFollowsMouse == true {
        await checkOnFocusChangedCallbacks_nonCancellable()
    } else {
        Workspace.garbageCollectUnusedWorkspaces()
        await checkOnFocusChangedCallbacks_nonCancellable()
        try normalizeContainers()
    }
}

/// Pilot (card agent-bo-95423039): a slow app's new windows wait for the next session; the other apps' register now.
@MainActor
func registerWindows(of app: MacApp, _ windowIds: [UInt32]) async throws {
    try await skippingSlowApp {
        for windowId in windowIds {
            try await MacWindow.getOrRegister(windowId: windowId, macApp: app)
        }
    }
}

/// Pilot (card agent-bo-95423039): a slow app's window stays where it is until the next session; the others hide now. A
/// window sliding out of a space switch hides as its glide lands (spaceSlide.swift); `slide`, the display just left
/// this workspace. `away`, only the windows Show desktop has away: never one on show, nor full screen on its own Space.
@MainActor
func hideInCorner(_ workspace: Workspace, _ corner: OptimalHideCorner, slide: SpaceSlide? = nil, away: Bool = false) async throws {
    if let slide { workspace.slideOut(slide, hidingIn: corner) }
    for window in workspace.allLeafWindowsRecursive where !isSlidingOut(window) && (!away || window.isPutAway) {
        try await skippingSlowApp { try await (window as? MacWindow)?.hideInCorner(corner) }
    }
}

@MainActor
private func refresh() async throws {
    // Garbage collect terminated apps and windows before working with all windows
    let mapping = try await MacApp.refreshAllAndGetAliveWindowIds(frontmostAppBundleId: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    let aliveWindowIds = mapping.values.flatMap(id).toSet()
    windowHomes.alive = aliveWindowIds // Pilot (Q437): a home found by title is never a live window's

    for window in MacWindow.allWindows {
        if !aliveWindowIds.contains(window.windowId) {
            try window.garbageCollect(skipClosedWindowsCache: false)
        }
    }
    for (app, windowIds) in mapping {
        try await registerWindows(of: app, windowIds)
    }

    // Garbage collect workspaces after apps, because workspaces contain apps.
    Workspace.garbageCollectUnusedWorkspaces()
}

func refreshObs(_: AXObserver, ax: AXUIElement, notif: CFString, _: UnsafeMutableRawPointer?) {
    let notif = notif as String
    refreshOnWindowEvent(notif, left: [kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification].contains(notif) ? ax.pid : nil)
}

/// Pilot: also what Pilot's own windows post (OwnApp). `left`, the app a window of which closed or was minimised.
func refreshOnWindowEvent(_ notif: String, left pid: pid_t? = nil) {
    Task.startUnstructured { @MainActor in
        if !isTilerEnabled { return }
        if let pid { windowLeft(pid) }
        scheduleCancellableCompleteRefreshSession(.ax(notif))
    }
}

@MainActor func windowLeft(_ pid: pid_t) { leftApps[pid] = .now }

@MainActor private var minimiseWatch: Task<Void, any Error>? = nil

/// Pilot (W50): `window` may be going to the Dock. macOS tells of a minimise only once its animation has ended
/// (NSWindow's _finishMinimizeToDock), but the window says it is minimised from the start (_prepareToMinimize): asked a
/// few times over the next 0.3 s, the others take its room while it shrinks.
@MainActor func watchMinimise(of window: Window?) {
    minimiseWatch?.cancel()
    guard isTilerEnabled, let window, window.parent is TilingContainer else { return }
    minimiseWatch = Task { @MainActor in
        for _ in 0 ..< 10 {
            guard window.parent is TilingContainer else { return }
            if try await window.isMacosMinimized(.cancellable) { return refreshOnWindowEvent(kAXWindowMiniaturizedNotification, left: window.app.pid) }
            try await Task.sleep(for: .milliseconds(30))
        }
    }
}

/// Pilot (W50): Command-M was pressed.
@MainActor public func focusedMayMinimise() { watchMinimise(of: focus.windowOrNil) }
/// Pilot (W50): Pilot minimised this window.
@MainActor public func minimised(_ window: UInt32) { watchMinimise(of: MacWindow.allWindowsMap[window]) }

/// Pilot (W50): a click let go at `point`, where a tile of `workspace` has its yellow button.
@MainActor func clickMayMinimise(at point: CGPoint, in workspace: Workspace) {
    guard let tile = try? point.findWindowRecursively(in: workspace.rootTilingContainer, virtual: false),
          let rect = tile.lastAppliedLayoutPhysicalRect, point.x < rect.minX + 80, point.y < rect.minY + 40 else { return }
    watchMinimise(of: tile)
}

enum OptimalHideCorner {
    case bottomLeftCorner, bottomRightCorner
}

@MainActor
private func layoutWorkspaces() async throws {
    if !isTilerEnabled {
        forgetPutAway() // Pilot: off, every window back on screen
        for workspace in Workspace.all {
            try workspace.allLeafWindowsRecursive.forEach { try ($0 as? MacWindow)?.unhideFromCorner() }
            try await workspace.layoutWorkspace(unhidingColumns: true) // Unhide tiling windows from corner
        }
        forgetShownWorkspaces() // Pilot: back on, the tiler slides nothing until a switch
        announceStages() // Pilot: the Window shelf hides
        return publishGaps()
    }
    // Pilot (spec omarchy-ideas T1): pinned windows move to the workspace their monitor shows before any hiding below,
    // so none is ever parked
    let carried = try carryPinnedWindows()
    try arrangeAutoWorkspaces() // Pilot: auto layouts rebuild in memory first (card agent-bo-95422997, AC3)
    let monitors = monitorInfos
    let slides = spaceSlides(monitors) // Pilot (space-switch slide), before the unhiding below
    var monitorToOptimalHideCorner: [CGPoint: OptimalHideCorner] = [:]
    for monitor in monitors {
        monitorToOptimalHideCorner[monitor.rect.topLeftCorner] = optimalHideCorner(of: monitor, among: monitors)
    }

    // to reduce flicker, first unhide visible workspaces, then hide invisible ones
    let found = tiledFrames() // Pilot (speed T35): before any pass moves a window
    // Pilot (perf-round): Pilot's own windows take their frames once every display's windows have theirs
    try await OwnApp.lastInPass {
        for monitor in monitors {
            let workspace = monitor.activeWorkspace
            if workspace.putAway != nil { // Pilot (Show desktop): those away wait in the corner, never sliding
                try await hideInCorner(workspace, monitorToOptimalHideCorner[monitor.rect.topLeftCorner] ?? .bottomRightCorner, away: true)
                try workspace.shownWindows.forEach { try ($0 as? MacWindow)?.unhideFromCorner() }
                try await workspace.layoutShown(slide: slides[workspace], found: found)
                continue
            }
            try workspace.allLeafWindowsRecursive.forEach { try ($0 as? MacWindow)?.unhideFromCorner() }
            try await workspace.layoutWorkspace(slide: slides[workspace], found: found)
        }
    }
    for workspace in Workspace.all where !workspace.isVisible {
        let corner = monitorToOptimalHideCorner[workspace.workspaceMonitor.rect.topLeftCorner] ?? .bottomRightCorner
        try await hideInCorner(workspace, corner, slide: slides[workspace])
    }
    publishGaps() // Pilot: the gaps' handles (card agent-bo-95423035)
    announceStages() // Pilot: the Window shelf (ADR 0015)
    windowHomes.record(Workspace.all.flatMap(\.allLeafWindowsRecursive)) // Pilot (Q437): for the next launch
    raiseWithoutFocus(carried)
}

/// Pilot (spec omarchy-ideas T1, Q96): each pinned window carried to a new workspace comes up over its tiles, its app
/// left in the back; a click on a tile covers it again until the next switch. A beat after the pass, so the focus
/// hand-off to the new workspace's window (which activates its app) lands first. Off the main thread on fresh AX
/// elements with the engine's timeout, since the app's own AX thread is MacApp's.
@MainActor
private func raiseWithoutFocus(_ windows: [Window]) {
    for case let window as MacWindow in windows {
        let pid = window.app.pid, windowId = window.windowId
        // Pilot's own (OwnApp) through AppKit: AX into its own process off the main thread deadlocks it (T59).
        guard pid != myPid else {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                NSApp.windows.first { $0.windowNumber == Int(windowId) }?.orderFrontRegardless()
            }
            continue
        }
        Task.detached {
            try? await Task.sleep(for: .milliseconds(250))
            let app = AXUIElementCreateApplication(pid).withMessagingTimeout()
            guard let ax = app.get(Ax.windowsAttr)?.first(where: { $0.windowId == windowId })?.ax else { return }
            AXUIElementPerformAction(ax.withMessagingTimeout(), kAXRaiseAction as CFString)
        }
    }
}

/// The bottom corner of `monitor` a hidden window peeks out of, the one fewer other monitors touch (AeroSpace's
/// layoutWorkspaces); Pilot's hidden scrolling columns hide there too.
func optimalHideCorner(of monitor: MonitorInfo, among monitors: [MonitorInfo]) -> OptimalHideCorner {
    let xOff = monitor.width * 0.1
    let yOff = monitor.height * 0.1
    // brc = bottomRightCorner
    let brc1 = monitor.rect.bottomRightCorner + CGPoint(x: 2, y: -yOff)
    let brc2 = monitor.rect.bottomRightCorner + CGPoint(x: -xOff, y: 2)
    let brc3 = monitor.rect.bottomRightCorner + CGPoint(x: 2, y: 2)

    // blc = bottomLeftCorner
    let blc1 = monitor.rect.bottomLeftCorner + CGPoint(x: -2, y: -yOff)
    let blc2 = monitor.rect.bottomLeftCorner + CGPoint(x: xOff, y: 2)
    let blc3 = monitor.rect.bottomLeftCorner + CGPoint(x: -2, y: 2)

    func contains(_ monitor: MonitorInfo, _ point: CGPoint) -> Int { monitor.rect.contains(point) ? 1 : 0 }
    let important = 10

    return monitors.sumOfInt { contains($0, blc1) + contains($0, blc2) + important * contains($0, blc3) } <
        monitors.sumOfInt { contains($0, brc1) + contains($0, brc2) + important * contains($0, brc3) }
        ? .bottomLeftCorner
        : .bottomRightCorner
}

@MainActor
private func normalizeContainers() throws {
    // Can't do it only for visible workspace because most of the commands support --window-id and --workspace flags
    for workspace in Workspace.all {
        try workspace.normalizeContainers()
    }
}
