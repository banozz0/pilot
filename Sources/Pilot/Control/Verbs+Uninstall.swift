import Foundation
import OSLog
import PilotCore
import WebApps

extension ControlVerbs {
    /// `pilot uninstall --list` (Q423): what General › Uninstall… lists, with sizes, read off the main actor.
    /// Read-only: moving anything to the Trash stays in the panel, under Sven's hands. The panel in the settings process's
    /// window sends its run here (`--trash`, then `--end` after a failure's Done), answered only for that process: Pilot
    /// itself stops what reads the rows, trashes them, and quits or opens again (settings-process, dead buttons).
    func registerUninstall(measure: @escaping @Sendable () -> [UninstallItem] = { Uninstall.measured() }) {
        register(ControlVerb("uninstall", help: "Everything Pilot put on this Mac, grouped, with sizes; removing it is Pilot › Uninstall… only.",
                             usage: "pilot uninstall --list",
                             flags: [.init("list", help: "lists what the Uninstall panel would offer and how big each is", takesValue: false),
                                     .init("trash", help: "the Uninstall panel's run, from the settings process only", takesValue: false),
                                     .init("end", help: "the Uninstall panel's Done after a failure, from the settings process only", takesValue: false)]) { call throws(ControlError) in
            let args = call.arguments()
            if args.has("trash") || args.has("end") {
                guard call.peer?.trusted == true else { throw ControlError(.denied, "pilot uninstall only lists (--list); moving to the Trash is Pilot › Uninstall…") }
                return try await Self.panelRun(ids: args.positional, trash: args.has("trash"), measure: measure)
            }
            guard args.has("list") else {
                throw ControlError(.badValue, "pilot uninstall only lists (--list); moving to the Trash is Pilot › Uninstall…")
            }
            let items = await Task.detached { measure() }.value
            let home = NSHomeDirectory()
            return .object([
                "frees": .string(RemoveList.size(items.filter(\.tickedFirst).reduce(0) { $0 + $1.bytes })),
                "items": .array(items.map { item in
                    .object(["group": .string(item.group.title), "id": .string(item.id), "title": .string(item.title),
                             "detail": item.detail.map(JSONValue.string) ?? .null, "size": .string(RemoveList.size(item.bytes)),
                             "bytes": .number(Double(item.bytes)), "ticked": .bool(item.tickedFirst),
                             "paths": .array((item.urls + item.measured).map { .string(AppConfigs.tilde($0.path(percentEncoded: false), home: home)) })])
                }),
            ])
        })
    }

    /// The panel's run as UninstallModel makes it in Pilot's own window, by its rows' ids: every id is one the panel lists
    /// now, or nothing runs. With no failure (or at `--end`), Pilot quits with itself gone or opens again, after the answer.
    private static func panelRun(ids: [String], trash: Bool, measure: @escaping @Sendable () -> [UninstallItem]) async throws(ControlError) -> JSONValue {
        guard !ids.isEmpty else { throw ControlError(.badValue, "name the rows to move, by id (pilot uninstall --list)") }
        var failures: [String] = []
        if trash {
            let items = await Task.detached { measure() }.value
            let chosen = items.filter { ids.contains($0.id) }
            if let unknown = ids.first(where: { id in !items.contains { $0.id == id } }) { throw ControlError(.badValue, "no row \(unknown); nothing moved") }
            let live = UninstallLive()
            live.before(chosen)
            failures = await Task.detached(priority: .userInitiated) { Uninstall.trash(chosen, using: { _ = try WebAppDirectory.trash($0) }) }.value
            live.after(chosen)
            ulog.notice("uninstall: \(ids.joined(separator: ", "), privacy: .public) to the Trash from the settings process, \(failures.count) failed")
        }
        if failures.isEmpty {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                let live = UninstallLive()
                if ids.contains(UninstallItem.Kind.pilot.id) { live.quit() } else if ids.contains(where: ["clipboard", "extensions", "rest"].contains) { live.relaunch() }
            }
        }
        return .object(["moved": .array(ids.map(JSONValue.string)), "failures": .array(failures.map(JSONValue.string))])
    }
}
