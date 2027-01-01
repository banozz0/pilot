import Foundation
import PilotCore

/// Each AeroCommand as its typed call (card agent-bo-95422997, AC2), with what the CLI would print: the `--json`
/// listing for a query, nothing for an action. A call that did nothing throws TilerCallRefused, as the CLI exits 1.
@MainActor
func perform(_ command: AeroCommand) async throws -> String {
    let refused = TilerCallRefused(command: command.arguments)
    func done(_ ok: Bool) throws -> String {
        guard ok else { throw refused }
        return ""
    }
    /// `done` for a call that picks the window it focuses: one Show desktop put away comes back (ShownDesktop.swift).
    func picked(_ ok: Bool) throws -> String {
        let out = try done(ok)
        if let window = focus.windowOrNil { showPutAway(window) }
        return out
    }
    func window(_ id: Int) throws -> Window {
        guard let window = UInt32(exactly: id).flatMap(Window.get(byId:)) else { throw refused }
        return window
    }
    /// The window of a call that changes the tiles' places or shares: refused while Show desktop has some of them away, which
    /// come back as they were.
    func placed(_ id: Int) throws -> Window {
        let window = try window(id)
        guard window.nodeWorkspace?.putAway == nil else { throw refused }
        return window
    }
    func placed(_ name: String) throws -> Workspace {
        let workspace = Workspace.get(byName: name)
        guard workspace.putAway == nil else { throw refused }
        return workspace
    }
    func focused() throws -> Window {
        guard let window = focus.windowOrNil else { throw refused }
        return window
    }
    switch command {
        case .workspace(let name): return try done(focusWorkspace(named: name))
        case .workspaceNext: return try done(focusNextWorkspace(true))
        case .workspacePrevious: return try done(focusNextWorkspace(false))
        case .workspaceBackAndForth: return try done(focusPreviousWorkspace())
        case .moveWindow(let id, let name, let follow): return try done(window(id).moveToWorkspace(Workspace.get(byName: name), focusFollowsWindow: follow))
        case .listWindows(let scope): return try json(await listWindows(TilerWindowScope(scope)).map(\.cliFields))
        case .listVisibleWorkspaces:
            return try json(visibleWorkspaces().map {
                var row: [String: Any] = ["workspace": $0.name, "monitor-id": $0.monitorId, "monitor-name": $0.monitorName,
                                          "workspace-root-container-layout": $0.rootLayout.rawValue]
                if let uuid = $0.displayUUID { row["display-uuid"] = uuid }
                if $0.showingDesktop { row["workspace-showing-desktop"] = true }
                if $0.windowsAway { row["workspace-windows-away"] = true }
                return row
            })
        case .listTiles: return String(decoding: try JSONEncoder().encode(await workspaceTiles()), as: UTF8.self)
        case .focusedWorkspace: return try json([focusedWorkspace().cliFields])
        case .mouseWorkspace: return try json([mouseWorkspace().cliFields])
        case .eval(let commands):
            // A workspace preset (Show desktop): it lays out every window of the workspace, so those away come back first.
            for case .flatten(let name) in commands { Workspace.get(byName: name).showAll() }
            for case .arrange(let name, _, _) in commands { Workspace.get(byName: name).showAll() }
            // AeroSpace's `;`: each runs whatever the one before it did; a fault still ends the session.
            var out = ""
            for command in commands {
                do { out += try await perform(command) } catch is TilerCallRefused {}
            }
            return out
        case .enable(let on): await setTilerEnabled(on); return ""
        case .focus(let direction):
            if focus.workspace.putAway != nil { return try done(focus.workspace.focusShown(CardinalDirection(direction))) }
            return try picked(await focused().focusNeighbor(CardinalDirection(direction)))
        case .focusWindow(let id):
            let target = try window(id)
            // Pilot (dock raise, 2026-11-29): already the focus, the session sees no change and hands nothing to macOS, so
            // a window under another app's stayed there at every click on its Dock icon (Finder under Ghostex). Handed again.
            if focus.windowOrNil === target { target.nativeFocusRaising() }
            return try picked(target.focusWindow())
        case .focusRing(let next): return try picked(focus.workspace.focusRing(from: focus.windowOrNil, next: next))
        case .joinWith(let id, let direction): return try done(placed(id).join(with: CardinalDirection(direction)))
        case .balanceSizes(let name): try placed(name).balanceSizes(); return ""
        case .closeAllButCurrent: try focus.workspace.closeAll(but: focused()); return ""
        case .toggleDesktop: try toggleShownDesktop(); return ""
        case .swap(let id, let direction): return try done(placed(id).swap(CardinalDirection(direction)))
        case .swapWindows(let id, let other):
            try swapWindows(mruDominant: placed(id), placed(other))
            // A workspace that keeps an order keeps the trade too, so its next rebuild does not undo it.
            let (a, b) = (UInt32(id), UInt32(other))
            for (name, kept) in arrangements where kept.order.contains(a) || kept.order.contains(b) {
                arrangements[name]?.order = kept.order.map { $0 == a ? b : $0 == b ? a : $0 }
            }
            return ""
        case .resize(let id, let axis, let step): return try done(placed(id).resize(axis == .width ? .h : .v, by: CGFloat(step)))
        case .flipSplit(let id): return try done(placed(id).flipSplit())
        case .toggleScrolling(let name): return try done(placed(name).setRootLayout(toggling: [.tiles, .scrolling]))
        case .cycleColumnWidth(let id, let forward): return try done(placed(id).cycleColumnWidth(forward: forward))
        case .centreColumn(let id): return try done(placed(id).centreColumn())
        case .maximiseColumn(let id): return try done(placed(id).toggleColumnMaximised())
        case .leaveStack(let id): return try done(placed(id).leaveStack())
        case .setColumnWidth(let id, let points): return try done(placed(id).setColumnWidth(points: CGFloat(points)))
        case .focusMonitor(let direction): return try done(focusMonitor(CardinalDirection(direction)))
        case .moveToMonitor(let id, let direction): return try done(window(id).moveToMonitor(CardinalDirection(direction)))
        case .setFloating(let id, let on): return try done(await window(id).setLayout(on ? .floating : .tiling))
        case .setPinned(let id, let on): return try done(await window(id).setPinned(on))
        case .flatten(let name): try placed(name).flatten(); return ""
        case .setRootLayout(let name, let raw):
            guard let layout = TilerLayout(rawValue: raw) else { throw refused }
            return try done(placed(name).setRootLayout(toggling: [layout]))
        case .move(let id, let direction): return try done(placed(id).move(CardinalDirection(direction)))
        case .arrange(let name, let preset, let ids):
            // A workspace that keeps this preset keeps the order too, so its next rebuild starts from it.
            let order = ids.compactMap(UInt32.init(exactly:)), workspace = try placed(name)
            if var kept = arrangements[name], kept.preset == preset {
                kept.order = order
                try workspace.arrange(kept)
            } else {
                try workspace.arrange(preset, order: order)
            }
            return ""
        case .unminimize(let id): return try picked(await window(id).unminimize())
    }
}

extension Window {
    /// The column holding this window takes `points` of the strip, the inverse of the strip's f × (usable + gap) − gap,
    /// snapped to a width in the settings when it is that one to within a point; false outside a scrolling workspace.
    @MainActor
    fileprivate func setColumnWidth(points: CGFloat) -> Bool {
        guard let (_, column) = scrollingColumn, let monitor = nodeWorkspace?.workspaceMonitor else { return false }
        let gap = CGFloat(ResolvedGaps(gaps: config.gaps, monitor: monitor).inner.horizontal), across = monitor.visibleRectPaddedByOuterGaps.width + gap
        let width = ((points + gap) / across).coerce(in: 0.1 ... 1)
        column.columnWidth = config.scrollingWidths.first { abs($0 - width) * across < 1 } ?? width
        return true
    }
}

private func json(_ rows: [[String: Any]]) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys]), as: UTF8.self)
}

extension CardinalDirection {
    init(_ direction: Direction) {
        self = switch direction {
            case .left: .left
            case .right: .right
            case .up: .up
            case .down: .down
        }
    }
}

extension TilerWindowScope {
    init(_ scope: AeroCommand.WindowScope) {
        self = switch scope {
            case .all: .all
            case .focused: .focused
            case .workspace(let name): .workspace(name)
            case .minimized: .minimized
        }
    }
}

extension TilerWindow {
    /// AeroWindow.format's fields, keyed as the CLI's `--json` prints them.
    var cliFields: [String: Any] {
        var fields: [String: Any] = ["window-id": id, "app-name": appName, "app-bundle-id": bundleId, "app-pid": pid, "workspace": workspace,
                                     "monitor-id": monitorId, "window-layout": layout, "window-title": title, "window-pinned": pinned]
        if shelved { fields["window-shelved"] = true }
        if let group { fields["window-group"] = group }
        return fields
    }
}

extension TilerWorkspace {
    var cliFields: [String: Any] { ["workspace": name, "workspace-root-container-layout": rootLayout.rawValue] }
}
