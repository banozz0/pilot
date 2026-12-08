import Foundation
import Observation
import PilotCore

/// Each workspace's Monitor pick (N7, Sven 2026-10-09): Any, Main or one display. Pilot's own setting, saved in its
/// defaults (WorkspaceMonitors), the one owner of the pins: it hands them to TilerService, which builds the
/// tiler's settings with them. ~/.aerospace.toml is read once as an import on the first launch, to start from what its
/// table pinned; Pilot never writes it.
@Observable @MainActor
final class WorkspaceMonitorStore {
    private let tiler: TilerService
    private let block: PilotBlockStore
    @ObservationIgnored private let defaults: UserDefaults
    private(set) var pins: [String: MonitorPin]
    /// The last failure to hand the engine its pins, shown on the Tiling tab; nil after a clean one.
    private(set) var lastError: String?
    /// The settings process's (ADR 0019): it runs no tiler and its defaults are a throwaway copy, so a pick goes to the main
    /// app as `pilot add|remove monitor-pins`, as the Clipboard page's Never record from goes (live bug, Sven 2026-12-08:
    /// Main picked, the workspace stayed on the 2nd monitor). Nil in the main app.
    @ObservationIgnored var mainApp: (@MainActor (_ verb: String, _ args: [String]) -> Void)? =
        PilotFolder.readOnly ? StoreSync.request : nil

    init(tiler: TilerService, block: PilotBlockStore, defaults: UserDefaults = .pilot()) {
        self.tiler = tiler
        self.block = block
        self.defaults = defaults
        pins = WorkspaceMonitors.pins(in: defaults, carryingFrom: (try? String(contentsOfFile: PilotBlockStore.path, encoding: .utf8)) ?? "",
                                      displays: ConnectedDisplay.current)
        tiler.pins = pins
    }

    /// The workspaces kept (WorkspaceList): the Monitors block draws a row for each.
    var workspaces: [String] { tiler.workspaces }

    /// Pins `workspace` to `pin`, or frees it with nil (Any), saves, and hands the own tiler its new settings; in the
    /// settings process, hands the pick to the main app instead (`mainApp`).
    func set(_ pin: MonitorPin?, for workspace: String) {
        guard pins[workspace] != pin else { return }
        keep(pin, for: [workspace])
        if let mainApp { return mainApp(pin == nil ? "remove" : "add", Self.verbArgs(pin, for: workspace)) }
        Task {
            do {
                try await tiler.settingsChanged(block.block)
                lastError = nil
            } catch {
                lastError = String(describing: error)
                wslog.error("workspace monitors: \(self.lastError ?? "", privacy: .public)")
            }
        }
    }

    /// `monitor-pins`' words for a pick: remove frees the workspace (Any); add names Main, the display by its id, or a
    /// carried-over pin by its name.
    static func verbArgs(_ pin: MonitorPin?, for workspace: String) -> [String] {
        switch pin {
            case nil: ["monitor-pins", workspace]
            case .main: ["monitor-pins", "--workspace", workspace, "--monitor", "main"]
            case .display(let name, let id, _): ["monitor-pins", "--workspace", workspace, "--monitor", id ?? name]
        }
    }

    /// Workspaces just added open on the main display until another is picked (Sven 2026-10-09); one pinned keeps its
    /// pin. Saved only: WorkspaceList hands the tiler the new list and pins at once.
    func openOnMain(_ added: [String]) {
        let unpinned = added.filter { pins[$0] == nil }
        if !unpinned.isEmpty { keep(.main, for: unpinned) }
    }

    /// Each pin under its workspace's new number (Sven's Q233): the deleted one's goes, so the number freed at the end
    /// starts on Main when it is added again. Saved only, as openOnMain.
    func renumber(_ r: WorkspaceRenumber) {
        pins = r.rekeyed(pins)
        tiler.pins = pins
        WorkspaceMonitors.save(pins, in: defaults)
        wslog.notice("workspace monitors renumbered: \(r.renamed.filter { $0.key != $0.value }.map { "\($0.key)→\($0.value)" }.sorted().joined(separator: " "), privacy: .public)")
    }

    private func keep(_ pin: MonitorPin?, for workspaces: [String]) {
        for workspace in workspaces { pins[workspace] = pin }
        tiler.pins = pins
        WorkspaceMonitors.save(pins, in: defaults)
        wslog.notice("workspace \(workspaces.joined(separator: ", "), privacy: .public) monitor: \(pin.map { String(describing: $0) } ?? "any", privacy: .public)")
    }
}
