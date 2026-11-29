import AppKit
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

    /// Reads every setting once, then follows the main app's changes. The bar's readings and the widgets' pictures stream
    /// on their own, so the page that shows them watches them while it shows (`follow`).
    func start(_ link: SettingsLink, page: AppPage) async {
        self.link = link
        let kinds = ControlWatch.Kind.allCases.filter { $0 != .reading && $0 != .preview }
        link.watch(kinds.map(\.rawValue), event: { [weak self] event in self?.apply(event) },
                   ended: { linkLog.notice("link: the main app closed the watch") })
        for kind in wanted { follow(kind, true) }
        // Home's line from the start, as the main app says it (the `status` feed keeps it after), read alongside.
        async let home = send(ControlRequest(verb: "status", args: ["--part", "line"]))
        let answer = await link.send(ControlRequest(verb: "settings"))
        guard answer.ok, case .array(let entries)? = answer.result else {
            return linkLog.error("link: settings not read: \(answer.error?.message ?? "no answer", privacy: .public)")
        }
        for case .object(let entry) in entries {
            if let key = entry["key"]?.string, let value = entry["value"] { values[key] = value }
        }
        linkLog.notice("link: \(self.values.count) settings read")
        if latest[ControlWatch.Kind.status.rawValue] == nil, case .object(let parts)? = await home.result, let line = parts["line"]?.string {
            latest[ControlWatch.Kind.status.rawValue] = .object(["event": .string("status"), "line": .string(line)])
            Self.shows(line)
        }
        // Extensions lists what the main app has installed: this process's own folder is never read for them.
        if page == .extensions { await listExtensions() }
    }

    @ObservationIgnored private var following: [ControlWatch.Kind: SettingsLink.Watching] = [:]
    /// The kinds the showing pages ask for: kept until the link is up, as the window draws before it.
    @ObservationIgnored private var wanted: Set<ControlWatch.Kind> = []

    /// A page's own watch, held while it shows: Menu bar's strip (`reading`), Widgets' cards (`preview`).
    func follow(_ kind: ControlWatch.Kind, _ on: Bool) {
        if on { wanted.insert(kind) } else { wanted.remove(kind) }
        guard let link, on != (following[kind] != nil) else { return }
        if on {
            following[kind] = link.watch([kind.rawValue], event: { [weak self] event in self?.apply(event) }, ended: {})
        } else {
            following.removeValue(forKey: kind)?.stop()
        }
    }

    /// One pushed event, logged a line each; a picture's bytes are left out of its line.
    func apply(_ event: JSONValue) {
        guard case .object(let fields) = event, let name = fields["event"]?.string, let kind = ControlWatch.Kind(rawValue: name) else { return }
        if kind != .preview { linkLog.notice("link: event \(Self.line(event), privacy: .public)") }
        switch kind {
        case .setting:
            guard let key = fields["key"]?.string, let value = fields["value"] else { return }
            values[key] = value
            // The change reaches the child's own store, so the page bound to it shows it (SettingsForwarder.adopt).
            Task { await SettingsForwarder.adopt(key, value) }
        case .binds:
            if case .number(let version)? = fields["version"] { bindsVersion = Int(version) }
        case .store:
            if let file = fields["name"]?.string { StoreSync.reload(file) }
        case .reading:
            // The strip's stat items read the sampler: here it holds the main app's values and samples nothing.
            if let values = WatchFeeds.values(fields) { SystemSampler.shared.adopt(values) }
        case .preview:
            guard let widget = fields["widget"]?.string else { return }
            let image = fields["png"]?.string.flatMap { Data(base64Encoded: $0) }.flatMap(NSImage.init(data:))
                ?? fields["file"]?.string.flatMap { NSImage(contentsOfFile: $0) }
            if let image { WidgetPreviews.shared.shots[widget] = image }
            let what = fields["png"] != nil ? "png" : fields["file"] != nil ? "file" : "none"
            var bytes = 0
            if case .number(let count)? = fields["bytes"] { bytes = Int(count) }
            linkLog.notice("link: event preview \(fields["placement"]?.string ?? "", privacy: .public) \(widget, privacy: .public) \(what, privacy: .public) \(bytes) bytes, shown \(image != nil)")
        default:
            latest[name] = event
            // Home's line (statusLine); its switches read the child's own stores, which `adopt` keeps.
            if kind == .status, let line = fields["line"]?.string { Self.shows(line) }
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

    /// Home's line as the main app says it (the `status` event), nil before the first: the child's own engine runs no
    /// tiler and reads no secure input, so its own problems are not the main app's.
    var statusLine: String? {
        guard case .object(let fields)? = latest[ControlWatch.Kind.status.rawValue] else { return nil }
        return fields["line"]?.string
    }

    private static func shows(_ line: String) { linkLog.notice("home: shows \"\(line, privacy: .public)\"") }

    /// An event or an answer as one JSON line, keys sorted.
    static func line(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "?"
    }
}
