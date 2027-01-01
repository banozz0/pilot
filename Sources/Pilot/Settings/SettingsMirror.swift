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

    /// Reads every setting once, then follows the main app's changes. The bar's readings, the widgets' pictures and the AI
    /// chat stream on their own, so the page that shows them watches them while it shows (`follow`).
    func start(_ link: SettingsLink, page: AppPage) async {
        self.link = link
        let kinds = ControlWatch.Kind.allCases.filter { $0 != .reading && $0 != .preview && $0 != .chat && $0 != .dock && $0 != .extensions }
        link.watch(kinds.map(\.rawValue), event: { [weak self] event in self?.apply(event) },
                   ended: { linkLog.notice("link: the main app closed the watch") })
        // The extensions' bar items, from the start: no extension runs here.
        wanted.insert(.extensions)
        for kind in wanted { follow(kind, true) }
        // Home's line and what Pilot runs from the start, as the main app says them (the feeds keep them after), read
        // alongside; the workspaces as the main app's tiler last read them, so the open costs it no tiler session (T18).
        async let home = send(ControlRequest(verb: "status", args: ["--part", "line,problems,engine,workspaces,loginItem", "--kept"]))
        let answer = await link.send(ControlRequest(verb: "settings"))
        guard answer.ok, case .array(let entries)? = answer.result else {
            return linkLog.error("link: settings not read: \(answer.error?.message ?? "no answer", privacy: .public)")
        }
        for case .object(let entry) in entries {
            if let key = entry["key"]?.string, let value = entry["value"] { values[key] = value }
        }
        linkLog.notice("link: \(self.values.count) settings read")
        let parts = await home.result?.fields ?? [:]
        adoptState(parts)
        if latest[ControlWatch.Kind.status.rawValue] == nil, let line = parts["line"]?.string {
            let switches = Dictionary(uniqueKeysWithValues: Self.switchKeys.compactMap { key in values[key].map { (key, $0) } })
            let status: [String: JSONValue] = ["event": .string("status"), "line": .string(line), "problems": parts["problems"] ?? .array([]),
                                               "switches": .object(switches)]
            latest[ControlWatch.Kind.status.rawValue] = .object(status)
            Self.shows(line)
            adopt(status)
        }
        // Off the open's path: Keep awake and Text in images' count, read once.
        Task {
            KeepAwake.shared.inPilot()
            let counts = await quiet(ControlRequest(verb: "files"))["imageText"]?.fields ?? [:]
            if let read = counts["read"]?.number, let waiting = counts["waiting"]?.number { ImageTextReader.shared.adopt(read: Int(read), waiting: Int(waiting)) }
        }
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await self?.readState("engine")
            }
        }
        // Extensions lists what the main app has installed: this process's own folder is never read for them.
        if page == .extensions { await listExtensions() }
    }

    @ObservationIgnored private var following: [ControlWatch.Kind: SettingsLink.Watching] = [:]
    /// The kinds the showing pages ask for: kept until the link is up, as the window draws before it.
    @ObservationIgnored private var wanted: Set<ControlWatch.Kind> = []

    /// A page's own watch, held while it shows: Menu bar's strip (`reading`), Widgets' cards (`preview`), AI's chat (`chat`).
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
        // The chat's and the extensions' words never go in the log, and it streams too often for a line each.
        if kind != .preview, kind != .wallpaper, kind != .chat, kind != .dock, kind != .extensions, fields["data"] == nil { linkLog.notice("link: event \(Self.line(event), privacy: .public)") }
        switch kind {
        case .dock:
            DockShownFaces.shared.adopt(fields)
        case .extensions:
            ExtensionBar.shared.adopt(fields)
        case .chat:
            AIChatPanel.shared.model.adopt(fields)
        case .open:
            guard case .array(let words)? = fields["words"] else { return }
            let open = ControlArguments(words.compactMap(\.string))
            DockPageFocus.shared.take(open)
            AppWindowController.shared.open(SettingsRole.place(open), setup: SettingsRole.setup(open))
        case .setting:
            guard let key = fields["key"]?.string, let value = fields["value"] else { return }
            values[key] = value
            // The change reaches the child's own store, so the page bound to it shows it (SettingsForwarder.adopt).
            Task { await SettingsForwarder.adopt(key, value) }
            // The main app has applied it by now: what macOS said to that.
            if key == "launchAtLogin" { Task { _ = await LoginItem.shared.read() } }
        case .binds:
            if case .number(let version)? = fields["version"] { bindsVersion = Int(version) }
        case .store:
            guard let store = fields["name"]?.string else { return }
            if let data = fields["data"]?.string.flatMap({ Data(base64Encoded: $0) }) { StoreSync.adopt(store, data) } else { StoreSync.reload(store) }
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
        case .wallpaper:
            // A theme's sources can be hundreds of images: the line counts them.
            let displays = fields["displays"]?.fields ?? [:]
            linkLog.notice("link: event wallpaper, \(fields["sources"]?.items.count ?? 0) sources, \(displays.count) displays")
            WallpaperSwitch.adopt(fields)
        default:
            latest[name] = event
            // Home's line (statusLine) and problems; the switches the main app flipped reach the child's own stores.
            if kind == .status, let line = fields["line"]?.string {
                Self.shows(line)
                adopt(fields)
            }
            if kind == .workspace { Task { await readState("workspaces") } }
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

    /// A switch card's press (the top bar's, the dock's): `pilot set <key> true|false`; the main app's refusal, nil when it took it.
    func flip(_ key: String, _ on: Bool) async -> String? {
        let answer = await set(key, String(on))
        return answer.ok ? nil : answer.error?.message ?? "Pilot did not answer"
    }

    /// A page's change: `pilot set <key> <value>` in the main app, its answer returned and logged.
    func set(_ key: String, _ value: String) async -> ControlAnswer { await send(ControlRequest(verb: "set", args: [key, value])) }

    /// Any verb a page sends, its answer logged (a poll's, every second while a download runs, is not).
    func send(_ request: ControlRequest, logged: Bool = true) async -> ControlAnswer {
        guard let link else { return .failure(request.id, ControlError(.notReady, "no link to the main app")) }
        let answer = await link.send(request)
        guard logged else { return answer }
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
    /// where no `setting` event says so: the `status` event carries them (WatchFeeds). So too whether a Hyper key was chosen,
    /// which onboarding and `pilot set layerKey` also answer, so an open Binds page stops asking, and what an extra's switch
    /// moves, which only the main app does (Sven, 2026-12-24: Shake to dim, Cursor effects and DMG auto install went off and
    /// never on again, as this process still showed them on).
    static let switchKeys = ["hyper.on", "switch.on", "tiling.on", "launcher.on", "clipboard.recording", PilotSettings.layerKeyChosenKey]
        + SmallTool.allCases.flatMap(\.switchKeys)

    @ObservationIgnored private var ticker: Task<Void, Never>?

    /// A status event's switches into the child's own stores, and its problems' Accessibility into the child's gate.
    private func adopt(_ status: [String: JSONValue]) {
        // Before the switches: Dictation's key coming back offers a tool still hidden here.
        if let hidden = status["hiddenExtras"]?.items { SmallToolSettings.shared.adopt(hidden: hidden.compactMap(\.string)) }
        if let added = status["addedAbilities"]?.items { AbilitySettings.shared.adopt(added: added.compactMap(\.string)) }
        if let awake = status["awake"]?.fields { KeepAwake.shared.adopt(awake) }
        for (key, value) in status["switches"]?.fields ?? [:] where Self.switchKeys.contains(key) {
            // Written only when it moved, as every page reads `values`; the child's store compares for itself.
            if values[key] != value { values[key] = value }
            Task { await SettingsForwarder.adopt(key, value) }
        }
        Engine.shared?.gate.adopt(trusted: !problems.contains { $0.kind == .accessibility })
    }

    /// The tab bar's or Home's Hyper press here: the main app's Hyper key, unless it already reads so.
    func hyperPressed(_ on: Bool) {
        guard values["hyper.on"] != .bool(on) else { return }
        values["hyper.on"] = .bool(on)
        StoreSync.request("set", ["hyper.on", String(on)])
    }

    /// What the main app runs, onto the child's own objects, which run none of it: its key engine and secure input, its
    /// tiler and its login item (`pilot status`' parts), and today's presses from its file. All of them at the open, the
    /// key engine every 3 s (it sends no event), the workspaces at each workspace event.
    private func readState(_ parts: String) async {
        adoptState(await quiet(ControlRequest(verb: "status", args: ["--part", parts])))
    }

    /// The main app's login item, empty without an answer (`LoginItem.read`).
    func loginItem() async -> [String: JSONValue] {
        await quiet(ControlRequest(verb: "status", args: ["--part", "loginItem"]))["loginItem"]?.fields ?? [:]
    }

    private func adoptState(_ parts: [String: JSONValue]) {
        guard let engine = Engine.shared else { return }
        engine.readTodayAgain()
        if let core = parts["engine"]?.fields {
            if case .bool(let armed)? = core["keyEngine"], armed != engine.mainArmed { engine.mainArmed = armed }
            if case .bool(let secure)? = core["secureInput"] { engine.secureInput.adopt(active: secure) }
        }
        if let workspaces = parts["workspaces"]?.fields { adoptWorkspaces(workspaces) }
        if let item = parts["loginItem"]?.fields { LoginItem.shared.adopt(item) }
    }

    /// A read's fields with no line in the log: these come every few seconds.
    private func quiet(_ request: ControlRequest) async -> [String: JSONValue] { (await send(request, logged: false)).result?.fields ?? [:] }

    private func adoptWorkspaces(_ fields: [String: JSONValue]) {
        let occupied = (fields["occupied"]?.items ?? []).compactMap { row -> OccupiedWorkspace? in
            guard let name = row.fields["name"]?.string else { return nil }
            return OccupiedWorkspace(name: name, apps: (row.fields["apps"]?.items ?? []).compactMap(\.string))
        }
        Engine.shared?.observers.tiler.adopt(focused: fields["focused"]?.string, occupied: occupied)
    }

    /// What needs Sven as the main app says it, first first (`pilot status --part problems`' rows).
    var problems: [HomeProblems.Problem] {
        (latest[ControlWatch.Kind.status.rawValue]?.fields["problems"]?.items ?? []).compactMap { row in
            let fields = row.fields
            guard let kind = fields["kind"]?.string.flatMap(HomeProblems.Problem.Kind.init(rawValue:)), let title = fields["title"]?.string else { return nil }
            return HomeProblems.Problem(kind: kind, title: title, detail: fields["detail"]?.string,
                                        place: fields["place"]?.string.flatMap(AppPlace.named), action: fields["action"]?.string)
        }
    }

    private static func shows(_ line: String) { linkLog.notice("home: shows \"\(line, privacy: .public)\" \(SettingsRole.sinceOpen) ms after the open") }

    /// An event or an answer as one JSON line, keys sorted.
    static func line(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "?"
    }
}
