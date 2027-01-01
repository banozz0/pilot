import AppKit

/// Show desktop (Sven, 2026-10-26 and 2027-01-01): a press puts every window the focused workspace shows away, in its
/// monitor's hide corner, as an unseen workspace's are. What he opens next comes back alone and fills the workspace, the
/// next app beside it; a press then puts those away too, and only a press with none on show brings them all back. Nothing
/// leaves the tree and no weight changes, so every tile, floating place and the focus return as they were; a minimise or
/// an app hide would rebind each window at a new tree index. Each workspace has its own (`Workspace.putAway`), so an app
/// on another display or workspace brings nothing back here.
struct PutAway {
    /// The windows away. Any other on the workspace shows, a new one too.
    var windows: Set<UInt32>
    /// The window away that has the focus without being picked: the one in front at the press, or the one macOS went on to
    /// as the shown one closed. Focus on any other window away is a pick.
    var quiet: UInt32?
    /// The window on show last in focus, and when it went (closed, minimised, hidden, moved off): the window macOS focuses
    /// next, by itself, is no pick.
    var lastShown: UInt32? = nil
    var leftAt: ContinuousClock.Instant? = nil
}

/// The app that came to the front, for the window macOS focuses in it next (`updateFocusCache`): a pick, which a focus
/// change alone does not tell. An app too slow to answer has no focused window for a session, and its next answer is no
/// pick; the app in front at the press picked again changes no focus.
struct AppFront {
    var cameForward: (pid: pid_t, picked: Bool)? = nil
    /// The app Pilot gives the front back to as a window or panel of its own closes (Quick Look over the desktop): its
    /// coming forward is no pick. In front already it sends no event, and any other app coming forward first ends this.
    var handedBack: pid_t? = nil

    /// App `pid` came to the front.
    mutating func activated(_ pid: pid_t?) {
        cameForward = pid.map { ($0, $0 != handedBack) }
        handedBack = nil
    }
}

@MainActor var appFront = AppFront()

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
    fileprivate func setPutAway(_ away: PutAway?, was desktop: Bool) {
        putAway = away?.windows.isEmpty == true ? nil : away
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
    fileprivate func isPutAway(on workspace: Workspace) -> Bool { workspace.putAway?.windows.contains(windowId) == true }
    var isPutAway: Bool { nodeWorkspace.map(isPutAway) ?? false }
}

/// The press: every window on show goes away; with none on show they all come back, the one last in focus focused again.
@MainActor
func toggleShownDesktop() throws {
    let workspace = focus.workspace
    appFront = AppFront()
    guard workspace.showsDesktop else {
        // A fresh one each press: nothing from before it counts as a pick after it.
        let windows = Set(workspace.laidOutWindows.map(\.windowId))
        return workspace.setPutAway(PutAway(windows: windows, quiet: focus.windowOrNil?.windowId), was: false)
    }
    workspace.showAll()
    // Back in front too: a click on the desktop left Finder there.
    if let window = workspace.toLiveFocus().windowOrNil {
        _ = try window.focusWindow()
        window.nativeFocus()
    }
}

/// `window` picked on purpose, by its id, its app opened or coming forward: it comes back alone. The session under way
/// lays it out.
@MainActor
func showPutAway(_ window: Window) {
    guard let workspace = window.nodeWorkspace, var away = workspace.putAway, away.windows.contains(window.windowId) else { return }
    let desktop = workspace.showsDesktop
    away.windows.remove(window.windowId)
    (away.quiet, away.lastShown, away.leftAt) = (nil, window.windowId, nil)
    workspace.setPutAway(away, was: desktop)
}

/// Once a complete refresh knows which windows are left: the focus macOS moved to a window away picks it, unless the one
/// on show in focus had just gone. Before that a closed window still counts as there, and the one macOS went on to would
/// pop up (Sven, 2027-01-01: the earlier windows stay away).
@MainActor
func settlePutAway(now: ContinuousClock.Instant = .now) {
    guard Workspace.anyPutAway else { return }
    for workspace in Workspace.all {
        guard var away = workspace.putAway else { continue }
        let laidOut = Set(workspace.laidOutWindows.map(\.windowId)), desktop = laidOut.isSubset(of: away.windows)
        away.windows.formIntersection(laidOut)
        if let last = away.lastShown, !laidOut.contains(last) { (away.lastShown, away.leftAt) = (nil, now) }
        if workspace === focus.workspace, let id = focus.windowOrNil?.windowId, laidOut.contains(id) {
            if !away.windows.contains(id) {
                (away.quiet, away.lastShown) = (nil, id)
            } else if id != away.quiet {
                if let left = away.leftAt, now - left < .seconds(1) {
                    away.quiet = id
                } else {
                    away.windows.remove(id)
                    away.lastShown = id
                }
                away.leftAt = nil
            }
        }
        workspace.setPutAway(away, was: desktop)
    }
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

/// Pilot opens `app`, or a page or file in it: its window put away comes back.
@MainActor
public func showPutAway(opening app: @autoclosure () -> URL?) {
    guard Workspace.anyPutAway, let path = app()?.standardizedFileURL.path else { return }
    showPutAway { ($0 as? MacApp)?.nsApp.bundleURL?.standardizedFileURL.path == path }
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

/// A click at `point` (top-left origin, as AX) on the Dock icon of an app with a window put away brings it back. The app
/// in front at the press is active already, so its icon activates nothing and no focus event says so (Sven on 1.0.2: the
/// Dock icon left him on the desktop).
@MainActor
func showPutAwayOnDockClick(at point: CGPoint) async {
    guard Workspace.anyPutAway, let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
          Workspace.all.contains(where: { $0.laidOutWindows.contains { $0.isPutAway && $0.app.pid == front } }), !ownWindowAt(point),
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
