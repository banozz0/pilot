import AppKit

/// Show desktop (Sven, 2026-10-26): the focused workspace's windows wait in its monitor's hide corner, as an unseen
/// workspace's do, and come back on the next press. Nothing leaves the tree, so every tile, floating place and the focus
/// return as they were; a minimise or an app hide would rebind each window at a new tree index.
struct ShownDesktop {
    let workspace: Workspace
    /// The window focused at the press: focus on another window of the workspace brings them all back. This one is still
    /// the focus, and its app still in front, so picking it again changes nothing: the `endShownDesktop`s below hear it
    /// (Sven, 2026-12-31: it was raised in the corner, off screen, until the next press).
    let focusedAtPress: Window?
    /// The app that came to the front since the press: the window macOS focuses in it next is picked (`updateFocusCache`).
    /// Not read off a focus change alone: an app too slow to answer has no focused window for a session, and its next
    /// answer is no pick.
    var cameForward: pid_t? = nil
    /// The app Pilot gives the front back to as a window or panel of its own closes (Quick Look over the desktop): its
    /// coming forward is no pick. In front already it sends no event, and any other app coming forward first ends this.
    var handedBack: pid_t? = nil

    /// App `pid` came to the front.
    mutating func activated(_ pid: pid_t?) {
        cameForward = pid == handedBack ? nil : pid
        handedBack = nil
    }
}

@MainActor var shownDesktop: ShownDesktop? = nil

/// On: the focused workspace hides. Off: it lays out again, the window focused at the press focused once more.
@MainActor
func toggleShownDesktop() throws {
    if let shown = shownDesktop {
        shownDesktop = nil
        // Back in front too: a click on the desktop left Finder there.
        if let window = shown.focusedAtPress, window.nodeWorkspace === shown.workspace {
            _ = try window.focusWindow()
            window.nativeFocus()
        }
    } else {
        shownDesktop = ShownDesktop(workspace: focus.workspace, focusedAtPress: focus.windowOrNil)
    }
}

/// The workspace whose windows wait in the corner this pass, nil once it ended: its monitor shows another workspace,
/// or another of its windows took focus (a new window, Cmd+Tab to another app). Focus on no window, a click on the
/// desktop, keeps it.
@MainActor
func workspaceShowingDesktop() -> Workspace? {
    guard let shown = shownDesktop else { return nil }
    let focused = focus.windowOrNil
    if !shown.workspace.isVisible || (focused != nil && focused !== shown.focusedAtPress && focused?.nodeWorkspace === shown.workspace) {
        shownDesktop = nil
        return nil
    }
    return shown.workspace
}

/// The workspace Show desktop holds out now, by name, nil when it is off or that workspace is no longer shown: Pilot's
/// widgets show over it (Q592). A read only; the tiler's own refresh ends a stale one.
@MainActor
public func showDesktopWorkspace() -> String? {
    guard let shown = shownDesktop, shown.workspace.isVisible else { return nil }
    return shown.workspace.name
}

/// Whether Show desktop holds window `id` out of sight now. Its app can still be in front, so a key that closes, minimises
/// or makes full screen what is in front asks first (2027-01-01: Close window closed a window nobody saw). One in full
/// screen stays in sight on a Space of its own.
@MainActor
public func isHeldByShowDesktop(_ id: UInt32?) -> Bool {
    guard let id, let shown = shownDesktop, shown.workspace.isVisible, let window = Window.get(byId: id) else { return false }
    return window.nodeWorkspace === shown.workspace && !(window.parent is MacosFullscreenWindowsContainer)
}

/// Pilot's widgets hear Show desktop end on a path that sends no focus event.
@MainActor public var showDesktopEnded: @MainActor () -> Void = {}

/// Show desktop ends with no focus change: the workspace lays out again. True when it was on.
@MainActor @discardableResult
func endShownDesktop() -> Bool {
    guard shownDesktop != nil else { return false }
    shownDesktop = nil
    refreshOnWindowEvent(kAXWindowCreatedNotification)
    showDesktopEnded()
    return true
}

/// `window` picked on purpose, by its id, a focus bind or its app coming forward: one Show desktop holds brings them all
/// back. The session under way lays them out.
@MainActor
func endShownDesktop(picking window: Window) {
    guard let shown = shownDesktop, window.nodeWorkspace === shown.workspace else { return }
    shownDesktop = nil
    showDesktopEnded()
}

/// Pilot opens `app`, or a page or file in it: one with a window Show desktop holds brings them all back.
@MainActor
public func endShownDesktop(opening app: @autoclosure () -> URL?) {
    guard let shown = shownDesktop, let path = app()?.standardizedFileURL.path, shown.holds(appAt: path) else { return }
    endShownDesktop()
}

extension ShownDesktop {
    /// Whether the app whose bundle is at `path` has a window on the workspace.
    @MainActor fileprivate func holds(appAt path: String) -> Bool {
        workspace.allLeafWindowsRecursive.contains { ($0.app as? MacApp)?.nsApp.bundleURL?.standardizedFileURL.path == path }
    }
}

/// A click at `point` (top-left origin, as AX) on the Dock icon of an app with a window Show desktop holds brings them
/// all back. The app in front at the press is active already, so its icon activates nothing and no focus event ends
/// it (Sven on 1.0.2: the Dock icon left him on the desktop).
@MainActor
func endShownDesktopOnDockClick(at point: CGPoint) async {
    guard let shown = shownDesktop, !ownWindowAt(point),
          let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier else { return }
    // Off the main thread: a hung Dock waits out the AX timeout there, not in the key tap.
    guard let clicked = await Task.detached(operation: { dockAppPath(at: point, dock: dock) }).value,
          shownDesktop?.workspace === shown.workspace, shown.holds(appAt: clicked) else { return }
    endShownDesktop()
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
