import Foundation
import Observation
import PilotCore

/// The settings process's copy of the main app's settings (settings-process T2): filled from `settings` at open and kept
/// by `watch`, so a page reads the store shape it binds to today while the main app stays the one truth (ADR 0013: its
/// stores watch nothing). Its setters send the verb and show the main app's answer; the change itself comes back as a
/// `setting` event. Each page task adds its own part beside this base (`SettingsMirror+<area>.swift`).
@MainActor
@Observable
final class SettingsMirror {
    static let shared = SettingsMirror()

    /// Every setting's value, by key (`pilot settings`' keys).
    private(set) var values: [String: JSONValue] = [:]
    /// The binds' version from the last `binds` event: a page reads `list binds` again when it moves.
    private(set) var bindsVersion = 0
    /// The last event of each other kind (look, status, workspace, reading, preview), for the page that shows it.
    private(set) var latest: [String: JSONValue] = [:]
    @ObservationIgnored private var link: SettingsLink?

    /// Reads every setting once, then follows the main app's changes: the bar's readings only on Menu bar and the widgets'
    /// pictures only on Widgets, the two kinds that stream on their own.
    func start(_ link: SettingsLink, page: AppPage) async {
        self.link = link
        let kinds = ControlWatch.Kind.allCases.filter {
            switch $0 {
            case .reading: page == .menuBar
            case .preview: page == .widgets
            default: true
            }
        }
        link.watch(kinds.map(\.rawValue), event: { [weak self] event in self?.apply(event) },
                   ended: { linkLog.notice("link: the main app closed the watch") })
        let answer = await link.send(ControlRequest(verb: "settings"))
        guard answer.ok, case .array(let entries)? = answer.result else {
            return linkLog.error("link: settings not read: \(answer.error?.message ?? "no answer", privacy: .public)")
        }
        for case .object(let entry) in entries {
            if let key = entry["key"]?.string, let value = entry["value"] { values[key] = value }
        }
        linkLog.notice("link: \(self.values.count) settings read")
        // Extensions lists what the main app has installed: this process's own folder is never read for them.
        if page == .extensions { await listExtensions() }
    }

    /// One pushed event, logged a line each; a picture's bytes are left out of its line.
    func apply(_ event: JSONValue) {
        guard case .object(let fields) = event, let name = fields["event"]?.string, let kind = ControlWatch.Kind(rawValue: name) else { return }
        linkLog.notice("link: event \(kind == .preview ? name : Self.line(event), privacy: .public)")
        switch kind {
        case .setting:
            if let key = fields["key"]?.string, let value = fields["value"] { values[key] = value }
        case .binds:
            if case .number(let version)? = fields["version"] { bindsVersion = Int(version) }
        default:
            latest[name] = event
            // Home's Key binds card and its line, as the main app's state says them.
            if kind == .status, case .bool(let on)? = fields["keyBinds"] {
                linkLog.notice("home: Key binds \(on ? "on" : "off", privacy: .public), \(fields["line"]?.string ?? "", privacy: .public)")
            }
        }
    }

    /// The main app's installed extensions, by id, for the Extensions page.
    private(set) var extensions: [String] = []

    private func listExtensions() async {
        let answer = await send(ControlRequest(verb: "list", args: ["extensions"]))
        guard case .array(let rows)? = answer.result else { return }
        extensions = rows.compactMap { row in if case .object(let fields) = row { fields["id"]?.string } else { nil } }
        linkLog.notice("link: extensions \(self.extensions.joined(separator: ", "), privacy: .public)")
    }

    /// A page's change: `pilot set <key> <value>` in the main app, its answer returned and logged.
    func set(_ key: String, _ value: String) async -> ControlAnswer { await send(ControlRequest(verb: "set", args: [key, value])) }

    /// Any verb a page sends, its answer logged.
    func send(_ request: ControlRequest) async -> ControlAnswer {
        guard let link else { return .failure(request.id, ControlError(.notReady, "no link to the main app")) }
        let answer = await link.send(request)
        linkLog.notice("link: \(request.verb, privacy: .public) \(request.args.joined(separator: " "), privacy: .private) answered \(Self.said(answer), privacy: .public)")
        return answer
    }

    /// An answer in words: `ok` (with its result, when asked), or its error's code and message.
    static func said(_ answer: ControlAnswer, result: Bool = false) -> String {
        guard answer.ok else { return "\(answer.error?.code.rawValue ?? "error"): \(answer.error?.message ?? "")" }
        return result ? "ok \(answer.result.map(line) ?? "")" : "ok"
    }

    /// An event or an answer as one JSON line, keys sorted.
    static func line(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "?"
    }
}
