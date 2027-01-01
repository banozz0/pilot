import AppKit

/// Show desktop (Sven, 2026-10-26 and 2027-01-01): a press puts every window the focused workspace shows away, in its
/// monitor's hide corner, as an unseen workspace's are. What he opens next comes back alone and fills the workspace, the
/// next app beside it; a press then puts those away too, and only a press with none on show brings them all back. Nothing
/// leaves the tree and no weight changes, so every tile, floating place and the focus return as they were; a minimise or
/// an app hide would rebind each window at a new tree index. Each workspace has its own (`Workspace.putAway`), so an app
/// on another display or workspace brings nothing back here. The tiler's focus is never on a window away.
///
/// Here: whether the window macOS focused is his pick, which a focus change alone does not tell. Decided by who made it
/// change (reviews, 2027-01-01): an app coming forward is a pick if his last key was Command-Tab, he clicked it on the Dock
/// or Pilot opened it. Else it is one too (another launcher, Mission Control), unless the app in front before it was
/// hidden or has quit, told up to three seconds later, or Pilot handed the front over. A move inside one app is a pick,
/// unless the window in focus before went.
struct AppFront {
    private(set) var front: pid_t? = nil
    /// The apps that quit or were hidden since the press and have not come forward again, and when each that quit did.
    private var gone: Set<pid_t> = [], quit: [pid_t: ContinuousClock.Instant] = [:]
    /// The app that came to the front and when, until it says which window it has in focus: one too slow to answer has
    /// none for a session. `before`, the app in front until then; nil when he switched or opened it himself.
    private(set) var cameForward: (pid: pid_t, picked: Bool, before: pid_t?, at: ContinuousClock.Instant)? = nil
    /// The app Pilot brings forward for a window already picked, or gives the front back to as a window or panel of its own
    /// closes (Quick Look over the desktop, `back`): no pick. Any app coming forward ends this.
    private var handed: (pid: pid_t, back: Bool)? = nil
    /// The app Pilot opens for him: a pick whatever else is true.
    private var opened: pid_t? = nil
    /// The window macOS last had in focus.
    private var window: UInt32? = nil
    /// The app macOS brought forward while Command-Tab's switcher was open.
    private(set) var cameInSwitcher: pid_t? = nil
    /// The windows away picked lately, each with its app, what was in front before it and when that changed: macOS may tell
    /// only after it that the app or window before went. One with an app before is on show only because its app last came
    /// forward from that one, and not by his hand: `activated` keeps that true, whichever app comes forward.
    private(set) var lastPicks: [(window: UInt32, app: pid_t, before: Before, at: ContinuousClock.Instant)] = []

    enum Before { case app(pid_t), window(UInt32) }

    /// As the app in front quits macOS brings the next one forward first and tells the quit after: 6 to 70 ms in 16 of the 20
    /// in a day's log of one Mac, 0.6 to 2.5 s in the other four, where the log does not say who switched (2027-01-01). So
    /// this only bounds the wait for it; a switch he made himself waits for none.
    static let quitToldWithin = Duration.seconds(3)
    /// The count of his keys at the last change or click: a Command-Tab explains one change, and none once he clicked.
    private var keysUsed: Int? = nil

    init() {}

    /// As of a press with app `front` in front: what that app then says it has in focus is no pick.
    init(pressedIn front: pid_t?) {
        self.front = front
        cameForward = front.map { ($0, false, nil, .now) }
    }

    /// App `pid` came to the front; `frontLeft`, the one before it is seen to have quit or be hidden, whether or not that
    /// was told yet; `keys`, his keys by now (`handKeys`). The app in front again (the screen unlocked) is no pick, nor one
    /// that comes while the switcher is open: he has not let go on any.
    mutating func activated(_ pid: pid_t?, frontLeft: Bool = false, keys: HandKeys? = nil, now: ContinuousClock.Instant = .now) {
        guard let pid else { return }
        defer { gone.remove(pid) }
        guard pid != front else { return }
        let left = frontLeft || front.map(gone.contains) == true
        let his = pid == opened || keys.map { $0.switchesApps && $0.count != keysUsed } == true
        let open = keys?.switcherOpen == true, back = handed?.pid == pid && handed?.back == true
        cameForward = (pid, his || !open && pid != handed?.pid && !left, his ? nil : front, now)
        lastPicks = lastPicks.compactMap { pick in
            guard case .app(let before) = pick.before else { return his && pick.app == pid ? nil : pick }
            if before == pid || his && pick.app == pid { return nil }
            guard pick.app == pid, !left, !back, let front else { return pick }
            return (pick.window, pid, .app(front), now)
        }
        cameInSwitcher = open && !his ? pid : nil
        if !open { keysUsed = keys?.count }
        (front, handed, opened) = (pid, nil, nil)
    }

    /// He let go of the switcher and no other app came forward since: the one that came while it was open, his now.
    mutating func letGo(_ keys: HandKeys?) -> pid_t? {
        guard let pid = cameInSwitcher, pid == front, keys?.switcherOpen != true else { return nil }
        (cameInSwitcher, keysUsed) = (nil, keys?.count)
        return pid
    }

    /// He clicked: a Command-Tab before it made no later change.
    mutating func clicked(_ keys: HandKeys?) { keysUsed = keys?.count }

    /// App `pid` quit, or was hidden. A hide told after the next app came forward takes nothing back: Hide Others right after
    /// a switch tells just that (review 2). Whether macOS tells Command-H's always before is not measured.
    mutating func left(_ pid: pid_t, quits: Bool, now: ContinuousClock.Instant = .now) {
        gone.insert(pid)
        if quits { quit[pid] = now }
    }

    /// Whether app `pid`'s quit is what brought the next app forward at `change`.
    private func quitCaused(_ change: ContinuousClock.Instant, _ pid: pid_t) -> Bool {
        quit[pid].map { $0 - change < Self.quitToldWithin } ?? false
    }

    /// Pilot brings app `pid` forward itself; in front already it sends no event.
    mutating func handed(to pid: pid_t, back: Bool = false) { if pid != front { handed = (pid, back) } }

    /// Pilot opens app `pid` for him, or he clicked it on the Dock, which may be known only after it came forward.
    mutating func opens(_ pid: pid_t) {
        guard pid == front else { opened = pid; return }
        if cameForward?.pid == pid { cameForward?.before = nil }
        lastPicks.removeAll { $0.app == pid }
    }

    /// Whether macOS's focus on window `id` of app `pid` is a pick. The same window told again is none, and an app whose
    /// coming forward was not told yet waits for that. `away`, Show desktop has it away. `isThere`, a window neither closed,
    /// minimised nor hidden.
    mutating func picks(_ id: UInt32, of pid: pid_t, away: Bool, now: ContinuousClock.Instant, isThere: (UInt32) -> Bool) -> Bool {
        guard front == nil || pid == front else { return false }
        let last = window
        window = id
        if let came = cameForward, came.pid == pid {
            cameForward = nil
            guard came.picked, away else { return false }
            guard let before = came.before else { return true }
            guard !quitCaused(came.at, before) else { return false }
            lastPicks.append((id, pid, .app(before), came.at))
            return true
        }
        guard away, let last, last != id, isThere(last) else { return false }
        lastPicks.append((id, pid, .window(last), now))
        return true
    }

    /// The windows picked that were macOS's own move after all: the app before is told to have quit only now, whatever he
    /// went on to since (review 4), or the window before is found closed or minimised only now, as its animation ended,
    /// while the picked one still has the focus. That one within a second: one that goes later was not the cause.
    mutating func takesBack(focused: UInt32?, now: ContinuousClock.Instant, isThere: (UInt32) -> Bool) -> [UInt32] {
        var back: [UInt32] = []
        lastPicks = lastPicks.filter { pick in
            let left = switch pick.before {
                case .app(let pid): quitCaused(pick.at, pid)
                case .window(let before): pick.window == focused && now - pick.at < .seconds(1) && !isThere(before)
            }
            if left { back.append(pick.window) }
            if case .window = pick.before, let focused, focused != pick.window { return false }
            return !left && now - pick.at <= Self.quitToldWithin
        }
        return back
    }
}

@MainActor var appFront = AppFront()

/// How many keys he pressed and binds he ran, and whether the last was Command-Tab: let go, or its switcher still open.
public struct HandKeys: Sendable {
    let count: Int
    let switchesApps, switcherOpen: Bool
    public init(count: Int, switchesApps: Bool, switcherOpen: Bool = false) {
        (self.count, self.switchesApps, self.switcherOpen) = (count, switchesApps, switcherOpen)
    }
}

/// His keys by now, as Pilot's key tap counts them; nil while it may not see every key.
@MainActor public var handKeys: @MainActor () -> HandKeys? = { nil }

extension Workspace {
    /// The windows it lays out, tiled and floating: not one minimised, full screen on its own Space or of a hidden app.
    var laidOutWindows: [Window] {
        children.filter { $0 is TilingContainer || $0 is FloatingWindowsContainer }.flatMap(\.allLeafWindowsRecursive)
    }

    /// Those Show desktop left or brought back.
    var shownWindows: [Window] { laidOutWindows.filter { !$0.isPutAway(on: self) } }

    /// Show desktop has every window away.
    var showsDesktop: Bool { putAway != nil && laidOutWindows.allSatisfy { $0.isPutAway(on: self) } }

    /// None away is nil; the widgets hear the desktop come or go, which it `was` before the change.
    @MainActor
    fileprivate func setPutAway(_ away: Set<UInt32>?, was desktop: Bool) {
        putAway = away?.isEmpty == true ? nil : away
        if desktop != showsDesktop { showDesktopChanged() }
    }

    /// Every window away comes back.
    @MainActor
    func showAll() { if putAway != nil { setPutAway(nil, was: showsDesktop) } }

    /// Focus moves one tile over among those on show, which stand side by side (`layoutShown`).
    @MainActor
    func focusShown(_ direction: CardinalDirection) throws -> Bool {
        let tiles = shownWindows.filter { $0.parent is TilingContainer }
        guard direction.orientation == .h, let at = tiles.firstIndex(where: { $0 == focus.windowOrNil }) else { return false }
        let next = at + direction.focusOffset
        return try tiles.indices.contains(next) && tiles[next].focusWindow()
    }
}

extension Window {
    fileprivate func isPutAway(on workspace: Workspace) -> Bool { workspace.putAway?.contains(windowId) == true }
    var isPutAway: Bool { nodeWorkspace.map(isPutAway) ?? false }
}

/// The press: every window on show goes away; with none on show they all come back, the one last in focus focused again.
@MainActor
func toggleShownDesktop() throws {
    let workspace = focus.workspace
    appFront = AppFront(pressedIn: frontmostPid)
    guard workspace.showsDesktop else {
        workspace.setPutAway(Set(workspace.laidOutWindows.map(\.windowId)), was: false)
        _ = workspace.focusWorkspace() // on none of them: a key for the focused window does nothing out of sight
        return
    }
    workspace.showAll()
    // Back in front too: a click on the desktop left Finder there.
    if let window = workspace.toLiveFocus().windowOrNil {
        _ = try window.focusWindow()
        window.nativeFocus()
    }
}

/// `window` picked on purpose: it comes back alone. The session under way lays it out. Its app coming forward for it then
/// picks no second one.
@MainActor
func showPutAway(_ window: Window) {
    guard let workspace = window.nodeWorkspace, var away = workspace.putAway, away.contains(window.windowId) else { return }
    let desktop = workspace.showsDesktop
    away.remove(window.windowId)
    workspace.setPutAway(away, was: desktop)
    appFront.handed(to: window.app.pid)
}

/// Once a complete refresh knows which windows are left: the window away that macOS has in focus (`native`, read as the
/// refresh began) comes back if it is a pick, and takes the tiler's focus. Before that a closed window still counts as
/// there, and the one macOS went on to would pop up (Sven, 2027-01-01: the earlier windows stay away). True when the
/// tiler's focus changed.
@MainActor
func settlePutAway(_ native: Window?, now: ContinuousClock.Instant = .now) throws -> Bool {
    guard Workspace.anyPutAway || !appFront.lastPicks.isEmpty else { return false }
    for workspace in Workspace.all {
        guard let away = workspace.putAway else { continue }
        let laidOut = Set(workspace.laidOutWindows.map(\.windowId))
        workspace.setPutAway(away.intersection(laidOut), was: laidOut.isSubset(of: away))
    }
    func isThere(_ id: UInt32) -> Bool {
        guard let parent = Window.get(byId: id)?.parent else { return false }
        return !(parent is MacosMinimizedWindowsContainer || parent is MacosHiddenAppsWindowsContainer)
    }
    var moved = false
    for id in appFront.takesBack(focused: native?.windowId, now: now, isThere: isThere) {
        guard let window = Window.get(byId: id), let workspace = window.nodeWorkspace, workspace.laidOutWindows.contains(window) else { continue }
        let desktop = workspace.showsDesktop, focused = focus.windowOrNil == window
        workspace.setPutAway((workspace.putAway ?? []).union([id]), was: desktop)
        tilerLog.notice("show desktop: window \(id, privacy: .public) away again, what was before it had gone")
        if focused, workspace.focusWorkspace() { moved = true }
    }
    guard let native, isThere(native.windowId), !(native.parent is MacosPopupWindowsContainer) else { return moved }
    let id = native.windowId
    guard appFront.picks(id, of: native.app.pid, away: native.isPutAway, now: now, isThere: isThere) else { return moved }
    showPutAway(native)
    tilerLog.notice("show desktop: window \(id, privacy: .public) picked")
    return try native.focusWindow()
}

/// The tiler stops, or its tree goes: nothing is away any more.
@MainActor
func forgetPutAway() {
    for workspace in Workspace.all { workspace.putAway = nil }
}

/// Whether the next press brings the windows back.
@MainActor
public func showsDesktop() -> Bool { focus.workspace.showsDesktop }

/// Pilot's widgets hear the desktop come or go (Q592): the tiler sends no event for it.
@MainActor public var showDesktopChanged: @MainActor () -> Void = {}

/// Whether Show desktop has window `id` away: nothing acts on it out of sight.
@MainActor
public func isPutAway(_ id: Int) -> Bool {
    Workspace.anyPutAway && UInt32(exactly: id).flatMap(Window.get(byId:))?.isPutAway == true
}

/// Whether Show desktop has windows of `workspace` away, whose places nothing changes then.
@MainActor
public func hasWindowsAway(on workspace: String) -> Bool { Workspace.existing(byName: workspace)?.putAway != nil }

/// Every window of `workspace` away comes back: he asked for its whole layout.
@MainActor
public func showAllPutAway(on workspace: String) {
    guard let workspace = Workspace.existing(byName: workspace), workspace.putAway != nil else { return }
    workspace.showAll()
    refreshOnWindowEvent(kAXWindowCreatedNotification)
}

/// Pilot opens `app`, or a page or file in it, or he clicked it on the Dock: its window put away comes back. In front
/// already it sends no event, so here; else as it comes forward, with the window macOS gives it, so two of its windows
/// never come.
@MainActor
public func showPutAway(opening app: @autoclosure () -> URL?) {
    guard Workspace.anyPutAway || !appFront.lastPicks.isEmpty, let path = app()?.standardizedFileURL.path else { return }
    func isApp(_ app: any AbstractApp) -> Bool { (app as? MacApp)?.nsApp.bundleURL?.standardizedFileURL.path == path }
    guard let pid = Workspace.all.lazy.flatMap(\.laidOutWindows).first(where: { isApp($0.app) })?.app.pid else { return }
    showPutAway(opened: pid)
}

@MainActor
private func showPutAway(opened pid: pid_t) {
    appFront.opens(pid)
    if let came = appFront.cameForward, came.pid == pid, came.picked { return } // just came: its window is told next
    if pid == appFront.front { showPutAway { $0.pid == pid } }
}

/// Command came up with the switcher open. Let go on the app macOS brought forward meanwhile (Cmd+Q, then Cmd+Tab before
/// the app was gone), no switch follows to say so: half a second without one does (review 5).
@MainActor
public func switcherLetGo() {
    guard let pid = appFront.cameInSwitcher else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
        MainActor.assumeIsolated { if frontmostPid == pid { showPutAwayLetGoOn(handKeys()) } }
    }
}

@MainActor
func showPutAwayLetGoOn(_ keys: HandKeys?) {
    if let pid = appFront.letGo(keys) { showPutAway(opened: pid) }
}

/// The window the app was last in, else its first one away on a workspace on screen. One not away needs nothing: macOS
/// goes to it.
@MainActor
func showPutAway(of isApp: (any AbstractApp) -> Bool) {
    guard Workspace.anyPutAway else { return }
    let windows = Workspace.all.flatMap(\.laidOutWindows).filter { isApp($0.app) }
    let last = windows.lazy.compactMap { ($0.app as? MacApp)?.lastNativeFocusedWindowId }.first
    guard let window = windows.first(where: { $0.windowId == last })
        ?? windows.first(where: { $0.isPutAway && $0.nodeWorkspace?.isVisible == true }), window.isPutAway else { return }
    showPutAway(window)
    refreshOnWindowEvent(kAXWindowCreatedNotification)
}

/// A click at `point` (top-left origin, as AX) on the Dock icon of an app is his pick of it. The app in front at the press
/// is active already, so its icon activates nothing and no focus event says so (Sven on 1.0.2: the Dock icon left him on
/// the desktop); another's may have come forward before the Dock answers.
@MainActor
func showPutAwayOnDockClick(at point: CGPoint) async {
    guard Workspace.anyPutAway || !appFront.lastPicks.isEmpty, !ownWindowAt(point),
          let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier else { return }
    // Off the main thread: a hung Dock waits out the AX timeout there, not in the key tap.
    guard let clicked = await Task.detached(operation: { dockAppPath(at: point, dock: dock) }).value else { return }
    showPutAway(opening: URL(filePath: clicked))
}

/// Whether one of Pilot's windows is in front at `point` (top-left origin, as AX): a click there was on Pilot (the
/// capture overlay, its toolbar), never on the Dock.
@MainActor
private func ownWindowAt(_ point: CGPoint) -> Bool {
    let top = NSWindow.windowNumber(at: point.withYAxisFlipped, belowWindowWithWindowNumber: 0)
    return NSApp?.windows.contains { $0.windowNumber == top } == true
}

/// The bundle path of the app whose Dock icon is at `point`, nil off one (a folder, the Trash, a minimised window).
/// Asks the Dock itself, never the system-wide element: that hit-tests whatever window is in front, and when it is
/// Pilot's own, AppKit answers in-process on this thread, holding Accessibility's lock while it waits for SwiftUI's,
/// which the main thread holds as it asks Accessibility: Pilot froze, and the key tap with it (T59, build 6).
nonisolated private func dockAppPath(at point: CGPoint, dock: pid_t) -> String? {
    var hit: AXUIElement?
    let app = AXUIElementCreateApplication(dock).withMessagingTimeout()
    guard unsafe AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
          let hit else { return nil }
    var subrole: CFTypeRef?, url: CFTypeRef?
    guard unsafe AXUIElementCopyAttributeValue(hit, kAXSubroleAttribute as CFString, &subrole) == .success,
          subrole as? String == kAXApplicationDockItemSubrole,
          unsafe AXUIElementCopyAttributeValue(hit, kAXURLAttribute as CFString, &url) == .success else { return nil }
    return (url as? URL)?.standardizedFileURL.path
}
