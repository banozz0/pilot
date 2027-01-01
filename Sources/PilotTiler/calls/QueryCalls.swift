import AppKit
import PilotCore

// The list-windows and list-workspaces answers Pilot reads today (AeroWindow, AeroWorkspace in PilotCore), as values
// instead of `--format` JSON.

/// One window, with what `AeroWindow.format` asks for.
public struct TilerWindow: Equatable, Sendable {
    public let id: UInt32
    public let appName: String
    public let bundleId: String
    public let pid: Int32
    public let workspace: String
    public let monitorId: Int
    /// format.swift `toLayoutResult`: h_tiles, h_scrolling, floating, macos_native_fullscreen and so on.
    public let layout: String
    public let title: String
    /// A pinned pop-out (spec omarchy-ideas T1).
    public var pinned = false
    /// On a Stage workspace (ADR 0015): waiting in the hide corner, off the stage, for the Window shelf.
    public var shelved = false
    /// On a Stage workspace, the first window of the joined group it is in; nil for a window alone or elsewhere.
    public var group: UInt32? = nil
}

/// A workspace with its monitor and root layout.
public struct TilerWorkspace: Equatable, Sendable {
    public let name: String
    public let monitorId: Int
    public let monitorName: String
    public let rootLayout: TilerLayout
    public var displayUUID: String? = nil
    /// Show desktop has every window of it away.
    public var showingDesktop = false
    /// Show desktop has some of its windows away: the Window shelf hides there, over the app brought back too.
    public var windowsAway = false
}

public enum TilerWindowScope: Equatable, Sendable {
    /// `minimized`: the windows macOS holds minimized (ADR 0015's shelf lists them on the workspace they left).
    case all, focused, workspace(String), minimized
}

/// ListWindowsCommand.swift.
@MainActor
func listWindows(_ scope: TilerWindowScope) async throws -> [TilerWindow] {
    let windows: [Window] = switch scope {
        case .all: Workspace.all.flatMap(\.allLeafWindowsRecursive)
        case .focused: focus.windowOrNil.asList()
        // `focused` is the focused workspace, as AeroSpace's `--workspace focused` reads; taken as a name it was an empty
        // workspace of that name, and float or tile workspace floated nothing (build 2300).
        case .workspace(let name): (name == "focused" ? focus.workspace : Workspace.get(byName: name)).allLeafWindowsRecursive
        case .minimized: macosMinimizedWindowsContainer.children.filterIsInstance(of: Window.self)
    }
    var monitorIds: [Workspace: Int] = [:] // the monitor sort runs once per workspace, not per window
    func monitorId(of workspace: Workspace?) -> Int {
        guard let workspace else { return 0 }
        if let id = monitorIds[workspace] { return id }
        let id = workspace.workspaceMonitor.monitorId_oneBased ?? 0
        monitorIds[workspace] = id
        return id
    }
    var staged: [Workspace: Set<ObjectIdentifier>] = [:] // a stage's groups on it, once per workspace
    func stage(of window: Window, on workspace: Workspace?) -> (shelved: Bool, group: UInt32?) {
        guard let workspace, let root = try? workspace.rootTilingContainer, root.layout == .stage else { return (false, nil) }
        let on = staged[workspace] ?? root.stagedIds
        staged[workspace] = on
        return root.shelving(window, staged: on)
    }
    var result: [TilerWindow] = []
    for window in windows {
        let workspace = window.nodeWorkspace
        let (shelved, group) = stage(of: window, on: workspace)
        result.append(TilerWindow(
            id: window.windowId,
            appName: window.app.name ?? "",
            bundleId: window.app.rawAppBundleId ?? "",
            pid: window.app.pid,
            workspace: workspace?.name ?? window.minimizedFrom ?? "",
            monitorId: monitorId(of: workspace),
            layout: try layoutDescription(of: window),
            title: try await window.getTitle(.cancellable),
            pinned: window.isPinned,
            shelved: shelved,
            group: group,
        ))
    }
    return result
}

/// Pilot (workspace overview): each workspace's windows as last laid out, as fractions of its monitor's visible room
/// (AeroWorkspaceTiles in PilotCore). A shown workspace's tiled windows give the frame layout set; a hidden one's keep
/// only the tile it was laid out in as if with no inner gaps (hiding clears the frame), which is what its desk draws. A
/// floating window is read from AX on a shown workspace and has no tile on a hidden one. Reads only.
@MainActor
func workspaceTiles() async -> [AeroWorkspaceTiles] {
    var result: [AeroWorkspaceTiles] = []
    for workspace in Workspace.all {
        let room = workspace.workspaceMonitor.visibleRect, shown = workspace.isVisible
        func fraction(_ r: Rect?) -> CGRect? {
            guard let r, room.width > 0, room.height > 0 else { return nil }
            return CGRect(x: (r.topLeftX - room.topLeftX) / room.width, y: (r.topLeftY - room.topLeftY) / room.height,
                          width: r.width / room.width, height: r.height / room.height)
        }
        guard let root = try? workspace.rootTilingContainer else { continue }
        // Show desktop's brought-back apps fill the room: one still away has no tile under them.
        let partly = workspace.putAway != nil && !workspace.showsDesktop
        var tiles = root.allLeafWindowsRecursive.map { window in
            AeroWorkspaceTiles.Tile(id: Int(window.windowId), floating: false,
                                    rect: partly && window.isPutAway ? nil : fraction(shown ? window.lastAppliedLayoutPhysicalRect ?? window.lastAppliedLayoutVirtualRect
                                                         : window.lastAppliedLayoutVirtualRect))
        }
        for window in (try? workspace.floatingWindowsContainer)?.children.filterIsInstance(of: Window.self) ?? [] {
            let rect = shown && !window.isPutAway ? (try? await window.getAxRect(.cancellable)) ?? nil : nil
            tiles.append(AeroWorkspaceTiles.Tile(id: Int(window.windowId), floating: true, rect: fraction(rect)))
        }
        result.append(AeroWorkspaceTiles(workspace: workspace.name, rootLayout: TilerLayout(root).rawValue,
                                         width: room.width, height: room.height, windows: tiles))
    }
    return result
}

/// ListWorkspacesCommand.swift, `--monitor all --visible`.
@MainActor
func visibleWorkspaces() throws -> [TilerWorkspace] {
    try sortedMonitorInfos.map { try $0.activeWorkspace.info() }
}

/// `list-workspaces --focused`.
@MainActor
func focusedWorkspace() throws -> TilerWorkspace {
    try focus.workspace.info()
}

/// `list-workspaces --monitor mouse --visible`: where a dragged window was released.
@MainActor
func mouseWorkspace() throws -> TilerWorkspace {
    try mouseLocation.monitorApproximation.activeWorkspace.info()
}

extension Workspace {
    @MainActor fileprivate func info() throws -> TilerWorkspace {
        let monitor = workspaceMonitor
        // The snapshot's native screen index is distinct from the tiler's sorted monitor number. Refuse stale
        // snapshots rather than borrowing a same-named monitor's UUID; never cache identity by the numeric handle.
        let screen = NSScreen.screens.enumerated().first {
            $0.offset + 1 == monitor.monitorAppKitNsScreenScreensId && $0.element.localizedName == monitor.name
                && $0.element.frame.monitorFrameNormalized() == monitor.rect
        }?.element
        let uuid = (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .flatMap { CGDisplayCreateUUIDFromDisplayID($0.uint32Value)?.takeRetainedValue() }
            .map { CFUUIDCreateString(nil, $0) as String }
        return TilerWorkspace(
            name: name,
            monitorId: monitor.monitorId_oneBased ?? 0,
            monitorName: monitor.name,
            rootLayout: try TilerLayout(rootTilingContainer),
            displayUUID: uuid,
            showingDesktop: showsDesktop,
            windowsAway: putAway != nil,
        )
    }
}

@MainActor
private func layoutDescription(of window: Window) throws -> String {
    guard let parent = window.parent else { return "NULL-PARENT" }
    return switch try getChildParentRelation(child: window, parent: parent) {
        case .tiling(let container): TilerLayout(container).rawValue
        case .floatingWindow: "floating"
        case .macosNativeFullscreenWindow: "macos_native_fullscreen"
        case .macosNativeHiddenAppWindow: "macos_native_window_of_hidden_app"
        case .macosNativeMinimizedWindow: "macos_native_minimized"
        case .macosPopupWindow: "NULL-WINDOW-LAYOUT"
        case .rootTilingContainer, .shimContainerRelation: try raiseFaultT("A window as \(parent)'s container")
    }
}
