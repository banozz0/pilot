import AppKit
import PilotCore

/// PILOT_SANDBOX_MENUAPPS=<folder> (spec dropdown-panel T1; isolated test runs only): other apps' menu bar items for the
/// sandbox host, never the Mac's. `apps.json` stands in for the running apps and their items, read at each scan:
/// `[{"name", "bundleId"?, "items": ["<label>", …]}]`, in macOS's bar order. A press does nothing and says it did not take.
/// `badges.json` (`{"<bundle id>": "<label>"}`) and `bell.json` (`{"<app name>": <unread rows>}`) stand in for the Dock's
/// badges and the bell's unread rows (T5); without `badges.json` the badges are this Mac's own, read only.
struct SandboxMenuExtras: MenuExtrasReading, AppBadgeReading {
    let folder: URL

    /// The stand-in, when this is an isolated test run with the folder named; else nil.
    static var standIn: SandboxMenuExtras? {
        guard isIsolatedTestRun, let path = ProcessInfo.processInfo.environment["PILOT_SANDBOX_MENUAPPS"], path.hasPrefix("/") else { return nil }
        return SandboxMenuExtras(folder: URL(filePath: path, directoryHint: .isDirectory))
    }

    private struct App: Decodable {
        let name: String
        let bundleId: String?
        let items: [String]
    }

    private var apps: [App] { read("apps.json", or: []) }

    /// One of the folder's files, decoded; `fallback` when it is missing or unreadable.
    private func read<T: Decodable>(_ file: String, or fallback: T) -> T {
        guard let data = try? Data(contentsOf: folder.appending(path: file)) else { return fallback }
        return (try? JSONDecoder().decode(T.self, from: data)) ?? fallback
    }

    /// Each app a made-up pid from 90000 up, in the file's order; never one of the Mac's.
    func running() -> [MenuExtrasApp] {
        apps.enumerated().map { MenuExtrasApp(pid: pid_t(90_000 + $0.offset), name: $0.element.name, bundleId: $0.element.bundleId) }
    }

    func items(of pid: pid_t) throws -> [MenuExtrasRaw]? {
        let all = apps, index = Int(pid) - 90_000
        guard all.indices.contains(index), !all[index].items.isEmpty else { return nil }
        return all[index].items.enumerated().map { i, label in
            MenuExtrasRaw(title: nil, description: label, help: nil, handle: MenuItemHandle("\(pid)/\(i)" as NSString),
                          frame: CGRect(x: 1000 + index * 30 + i * 4, y: 0, width: 24, height: 24))
        }
    }

    func press(_ handle: MenuItemHandle) -> Bool { false }

    /// The badge labels by bundle id (T5); with no `badges.json`, this Mac's own, read as Pilot reads them (a read only).
    func labels() async -> [String: String]? {
        guard FileManager.default.fileExists(atPath: folder.appending(path: "badges.json").path(percentEncoded: false)) else {
            return await LaunchServicesBadges().labels()
        }
        return read("badges.json", or: [:])
    }

    /// The bell's unread rows by app name (T5).
    var bell: [String: Int] { read("bell.json", or: [:]) }
}
