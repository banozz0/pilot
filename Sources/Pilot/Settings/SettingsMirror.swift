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
        async let home = send(ControlRequest(verb: "status", args: ["--part", "line,problems"]))
        let answer = await link.send(ControlRequest(verb: "settings"))
        guard answer.ok, case .array(let entries)? = answer.result else {
            return linkLog.error("link: settings not read: \(answer.error?.message ?? "no answer", privacy: .public)")
        }
        for case .object(let entry) in entries {
            if let key = entry["key"]?.string, let value = entry["value"] { values[key] = value }
        }
        linkLog.notice("link: \(self.values.count) settings read")
        if latest[ControlWatch.Kind.status.rawValue] == nil, case .object(let parts)? = await home.result, let line = parts["line"]?.string {
            let switches = Dictionary(uniqueKeysWithValues: Self.switchKeys.compactMap { key in values[key].map { (key, $0) } })
            let status: [String: JSONValue] = ["event": .string("status"), "line": .string(line), "problems": parts["problems"] ?? .array([]),
                                               "switches": .object(switches)]
            latest[ControlWatch.Kind.status.rawValue] = .object(status)
            Self.shows(line)
            adopt(status)
        }
        await readState(full: true)
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await self?.readState(full: false)
            }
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
            // Home's line (statusLine) and problems; the switches the main app flipped reach the child's own stores.
            if kind == .status, let line = fields["line"]?.string {
                Self.shows(line)
                adopt(fields)
                Task { await readState(full: false) }
            }
            if kind == .workspace { Task { await readWorkspaces() } }
            if kind == .look { Look.shared.adoptPack(fields["pack"]?.string) }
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

    // MARK: The main app's running state (dead-buttons fix, Sven's QA of 2026-11-29)

    /// The switches Home's tiles and the tab bar's Hyper cap show, which the main app also flips from its keys and menu,
    /// where no `setting` event says so: the `status` event carries them (WatchFeeds).
    static let switchKeys = ["hyper.on", "switch.on", "tiling.on", "launcher.on", "clipboard.recording"]

    @ObservationIgnored private var ticker: Task<Void, Never>?

    /// A status event's switches into the child's own stores, and its problems' Accessibility into the child's gate.
    private func adopt(_ status: [String: JSONValue]) {
        for (key, value) in status["switches"]?.fields ?? [:] where Self.switchKeys.contains(key) {
            values[key] = value
            Task { await SettingsForwarder.adopt(key, value) }
        }
        Engine.shared?.gate.adopt(trusted: !problems.contains { $0["kind"]?.string == "accessibility" })
    }

    /// The tab bar's or Home's Hyper press here: the main app's Hyper key, unless it already reads so.
    func hyperPressed(_ on: Bool) {
        guard values["hyper.on"] != .bool(on) else { return }
        values["hyper.on"] = .bool(on)
        StoreSync.request("set", ["hyper.on", on ? "true" : "false"])
    }

    /// What the main app runs, onto the child's own objects, which run none of it: its key engine and secure input, its
    /// tiler, login item, Keep awake and Text in images' count (`full`, at the open), and today's presses from its file.
    /// Read at the open, at each status event, and every 3 s while the window shows; the workspaces at each workspace event.
    private func readState(full: Bool) async {
        guard let engine = Engine.shared else { return }
        engine.readTodayAgain()
        let parts = full ? "engine,workspaces,loginItem" : "engine"
        let fields = await quiet(ControlRequest(verb: "status", args: ["--part", parts]))
        if let core = fields["engine"]?.fields {
            if case .bool(let armed)? = core["keyEngine"], armed != engine.mainArmed { engine.mainArmed = armed }
            if case .bool(let secure)? = core["secureInput"] { engine.secureInput.adopt(active: secure) }
        }
        if let workspaces = fields["workspaces"]?.fields { adoptWorkspaces(workspaces) }
        if let item = fields["loginItem"]?.fields { LoginItem.shared.adopt(item) }
        guard full else { return }
        KeepAwake.shared.inPilot()
        if let counts = await quiet(ControlRequest(verb: "files"))["imageText"]?.fields,
           case .number(let read)? = counts["read"], case .number(let waiting)? = counts["waiting"] {
            ImageTextReader.shared.adopt(read: Int(read), waiting: Int(waiting))
        }
    }

    private func readWorkspaces() async {
        if let workspaces = await quiet(ControlRequest(verb: "status", args: ["--part", "workspaces"]))["workspaces"]?.fields {
            adoptWorkspaces(workspaces)
        }
    }

    /// A read's fields with no line in the log: these come every few seconds.
    private func quiet(_ request: ControlRequest) async -> [String: JSONValue] { (await link?.send(request))?.result?.fields ?? [:] }

    private func adoptWorkspaces(_ fields: [String: JSONValue]) {
        let occupied = (fields["occupied"]?.items ?? []).compactMap { row -> OccupiedWorkspace? in
            guard let name = row.fields["name"]?.string else { return nil }
            return OccupiedWorkspace(name: name, apps: (row.fields["apps"]?.items ?? []).compactMap(\.string))
        }
        Engine.shared?.observers.tiler.adopt(focused: fields["focused"]?.string, occupied: occupied)
    }

    /// What needs Sven as the main app says it, first first (`pilot status --part problems`' rows).
    var problems: [[String: JSONValue]] {
        guard case .object(let fields)? = latest[ControlWatch.Kind.status.rawValue], case .array(let rows)? = fields["problems"] else { return [] }
        return rows.compactMap { if case .object(let row) = $0 { row } else { nil } }
    }

    private static func shows(_ line: String) { linkLog.notice("home: shows \"\(line, privacy: .public)\"") }

    /// An event or an answer as one JSON line, keys sorted.
    static func line(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "?"
    }
}
