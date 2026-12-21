import Foundation
@testable import Pilot
import PilotCore
import PilotTiler

/// PILOT_SANDBOX_TILER=<folder> (sandbox E2E): a stand-in for Pilot's tiler, so `pilot workspace move` and a drop on the
/// Workspaces page move a file's windows, never the Mac's. `<folder>/windows.json` is its window list in the tiler's
/// listing shape (`[{"window-id", "app-name", "app-bundle-id", "app-pid", "workspace", "monitor-id", "window-layout",
/// "window-title"}]`, tree order), read at each ask; a move or a swap writes it back as the tiler would place the
/// windows, and every call is a line in `<folder>/commands.log`, its start and stop too. PILOT_SANDBOX_TILER_STOPPED=1 makes
/// it stopped until a start, as Pilot's tiler is before Tiling's switch turns it on.
@MainActor
final class TilerFixture: TilerEngineRunning {
    let folder: URL
    var isRunning = ProcessInfo.processInfo.environment["PILOT_SANDBOX_TILER_STOPPED"] != "1"
    let movesRealWindows = false

    init(folder: URL) { self.folder = folder }

    static func install(_ folder: String?) {
        guard let folder else { return }
        TilerService.standIn = { TilerFixture(folder: URL(filePath: folder)) }
    }

    private var file: URL { folder.appending(path: "windows.json") }

    private func rows() throws -> [[String: Any]] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]] ?? []
    }

    private func log(_ text: String) {
        let log = folder.appending(path: "commands.log")
        let line = Data((text + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: log) { handle.seekToEndOfFile(); handle.write(line); try? handle.close() }
        else { try? line.write(to: log) }
    }

    func run(_ command: AeroCommand) async throws -> String {
        log(command.arguments.joined(separator: " "))
        var rows = try rows()
        let index = { (id: Int) throws in
            guard let i = rows.firstIndex(where: { $0["window-id"] as? Int == id }) else { throw Refused(command: command.arguments) }
            return i
        }
        switch command {
        case .listWindows(let scope):
            let listed: [[String: Any]] = switch scope {
            case .all: rows
            case .workspace(let name): rows.filter { $0["workspace"] as? String == name }
            case .focused, .minimized: []
            }
            return String(decoding: try JSONSerialization.data(withJSONObject: listed), as: UTF8.self)
        case .listVisibleWorkspaces:
            return "[]"
        case .listTiles:
            // Each workspace's windows as even columns of a 1440 × 900 room, in the file's order.
            let names = rows.compactMap { $0["workspace"] as? String }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            let listed = names.map { name in
                let ids = rows.filter { $0["workspace"] as? String == name }.compactMap { $0["window-id"] as? Int }
                return AeroWorkspaceTiles(workspace: name, rootLayout: "h_tiles", width: 1440, height: 900, windows: ids.enumerated().map { i, id in
                    .init(id: id, floating: false, rect: CGRect(x: Double(i) / Double(ids.count), y: 0, width: 1 / Double(ids.count), height: 1))
                })
            }
            return String(decoding: try JSONEncoder().encode(listed), as: UTF8.self)
        case .moveWindow(let id, let workspace, _):
            // The tiler appends a moved window to the workspace's tree.
            var row = rows.remove(at: try index(id))
            row["workspace"] = workspace
            rows.append(row)
        case .swapWindows(let id, let other):
            let (a, b) = (try index(id), try index(other))
            let (wa, wb) = (rows[a]["workspace"], rows[b]["workspace"])
            rows.swapAt(a, b)
            rows[a]["workspace"] = wa
            rows[b]["workspace"] = wb
        default:
            return ""
        }
        try JSONSerialization.data(withJSONObject: rows, options: .prettyPrinted).write(to: file, options: .atomic)
        return ""
    }

    struct Refused: AeroCallRefusal { let command: [String] }

    func events() -> AsyncStream<AeroEvent> { AsyncStream { $0.finish() } }
    func apply(_ settings: TilerSettings) async throws {}
    func setLayouts(_ layouts: [String: WorkspaceLayout]) {}
    func arrange(_ workspace: String, as preset: LayoutPreset) async throws {}
    func start() async throws { log("start"); isRunning = true }
    func stop() { log("stop"); isRunning = false }
}
