import Foundation
import OSLog
import PilotCore

private let watchLog = Logger(subsystem: "dev.banozz.pilot", category: "control")

/// The socket's one push (settings-process T2, ADR 0013's amendment): `pilot watch` holds its connection open and gets
/// one answer line per change under its request's id, `{"event":<kind>,…}`, until it closes. The main app's stores watch
/// nothing, so this is how the settings process keeps its pages true. Every kind is declared here; the page tasks emit
/// and read them, and none adds one elsewhere.
@MainActor
final class ControlWatch {
    static let shared = ControlWatch()

    enum Kind: String, CaseIterable {
        case setting, binds, look, status, workspace, reading, preview, store, wallpaper, chat, open, progress, dock, extensions

        var help: String {
            switch self {
            case .setting: "a setting changed: key, value"
            case .binds: "the binds changed: version (read them with pilot list binds)"
            case .look: "the look changed: theme, style, layers"
            case .status: "Home's or General's lines changed: part, value"
            case .workspace: "the focused workspace changed: workspace"
            case .reading: "the bar's readings for Menu bar's preview, at most one a second"
            case .preview: "a widget's or the bar's picture: a PNG under the 1 MiB line cap, or a file in Pilot's folder"
            case .store: "a store was written: name (the settings process reads its file again), and the bar's, the dock's, the stars', the theme favourites', Your menu's and the overlay picks' with their data"
            case .wallpaper: "the wallpapers changed: sources, displays (each screen's image by display UUID)"
            case .chat: "the AI chat changed: turns, streaming, state, commands; only the settings process Pilot spawned, which draws the AI page"
            case .open: "an open named a place while the window's process is open: words (--page, --tab, --setup), which it moves to"
            case .progress: "a catalogue theme's Get, Update or Apply while it runs: themes (each working tile's words by id, Getting 2 of 5…)"
            case .extensions: "the extensions' bar items changed: items (each one's id, title, icon and what it says, as JSON); only the settings process Pilot spawned, as their words stay in the bar"
            case .dock: "what the dock's widgets show, for the Dock page's own dock; only the settings process Pilot spawned, as a widget can show your day"
            }
        }

        /// Streams only to the settings process Pilot spawned, never in a bare `watch`: the AI conversation, which the AI
        /// agent's own `pilot` may not read either.
        var spawnedOnly: Bool { self == .chat || self == .dock || self == .extensions }
        /// Goes to a new watcher once, after its answer: a settings process that started before an apply holds the old
        /// wallpapers, or the bar, the dock and the lists as they were a moment before, and holds no extension's bar item; the AI page shows the
        /// conversation so far at once.
        var pushedOnStart: Bool { self == .wallpaper || self == .chat || self == .store || self == .extensions }
    }

    /// A watcher's own writer, which writes on its connection's queue and never on the main actor.
    struct Watcher {
        let kinds: Set<Kind>
        let push: @Sendable (JSONValue) -> Void
    }

    private var watchers: [Int: Watcher] = [:]
    private var next = 0
    /// The binds' change count since launch: a `binds` event carries it, the client reads the binds again.
    private(set) var bindsVersion = 0

    /// `spawned`: the settings process Pilot spawned, the one that is sent the bar, the dock and the lists as it signs up; to any other watcher a
    /// `store` event says a write.
    func add(_ kinds: Set<Kind>, spawned: Bool = false, push: @escaping @Sendable (JSONValue) -> Void) -> Int {
        next += 1
        watchers[next] = Watcher(kinds: kinds, push: push)
        watchLog.notice("watch: client \(self.next) watching \(Self.names(kinds).joined(separator: ","), privacy: .public)")
        WatchFeeds.update(watched)
        for kind in kinds where kind.pushedOnStart && (kind != .store || spawned) {
            Task { @MainActor in for fields in WatchFeeds.now(kind) { push(Self.event(kind, fields)) } }
        }
        return next
    }

    /// Every kind some client watches: the state feeds run only for these (WatchFeeds).
    private var watched: Set<Kind> { watchers.values.reduce(into: []) { $0.formUnion($1.kinds) } }

    /// A watcher whose connection closed, or that fell too far behind, is dropped.
    func remove(_ id: Int) {
        guard watchers.removeValue(forKey: id) != nil else { return }
        watchLog.notice("watch: client gone (\(id))")
        WatchFeeds.update(watched)
    }

    /// One event to every watcher of its kind.
    func emit(_ kind: Kind, _ fields: [String: JSONValue] = [:]) {
        let event = Self.event(kind, fields)
        for watcher in watchers.values where watcher.kinds.contains(kind) { watcher.push(event) }
    }

    private static func event(_ kind: Kind, _ fields: [String: JSONValue]) -> JSONValue {
        .object(fields.merging(["event": .string(kind.rawValue)]) { _, new in new })
    }

    /// The events a request the socket answered makes: a `set` names its key and new value, read back; a bind change
    /// bumps the binds' version. The state feeds (WatchFeeds) follow the rest themselves, and are read again here for
    /// what observation cannot see (a stand-in tiler's file).
    func answered(_ request: ControlRequest, _ answer: ControlAnswer) {
        guard answer.ok, !watchers.isEmpty else { return }
        // A verb that only reads changes nothing to send (and `workspace` reads the tiler again first, below). A theme verb's
        // changes all reach their feeds: Look's by observation, a wallpaper's by its notice (speed spec T4: every theme verb,
        // each try too, read every feed again).
        if !Self.reads.contains(request.verb), request.verb != "workspace", request.verb != "theme" { WatchFeeds.recheck() }
        switch request.verb {
        case "set":
            guard let key = ControlArguments(request.args).positional.first, let value = try? SettingsSchema.live.get(key) else { return }
            emit(.setting, ["key": .string(key), "value": value])
        case "bind", "unbind", "import":
            bumpBinds()
        case "add", "remove":
            if ["binds", "mouse", "key-swaps"].contains(request.args.first ?? "") { bumpBinds() }
        case "workspace":
            // A move or a rule changes where windows sit: its answer's windows go out at once (a tiler that has not read
            // its focus yet reads none back), and the tiler is read again for the focused workspace's feed.
            if case .object(let result)? = answer.result { emit(.workspace, ["windows": result["windows"] ?? .null, "presets": result["presets"] ?? .null]) }
            Task { @MainActor in
                await Engine.shared?.observers.tiler.refreshOccupied()
                WatchFeeds.recheck()
            }
        default: break
        }
    }

    /// Verbs that change nothing.
    private static let reads: Set<String> = ["get", "settings", "settings-seed", "list", "status", "help", "schema", "ping", "version",
                                             "actions", "keys", "conflicts", "log", "guide", "report", "watch", "key", "mouse-learn", "record-key"]

    func bumpBinds() {
        bindsVersion += 1
        emit(.binds, ["version": .number(Double(bindsVersion))])
    }

    nonisolated static func names(_ kinds: Set<Kind>) -> [String] { kinds.map(\.rawValue).sorted() }

    /// A watch's first answer: the kinds it streams.
    nonisolated static func ack(_ kinds: Set<Kind>) -> JSONValue { .object(["watching": .array(names(kinds).map(JSONValue.string))]) }

    /// The kinds a `watch` asks for, every kind but the spawned-only ones when it names none; unknown names a kind that is
    /// not one, and a spawned-only kind is refused to any caller but the settings process Pilot spawned (`trusted`).
    static func kinds(_ words: [String], trusted: Bool) throws(ControlError) -> Set<Kind> {
        let names = words.flatMap { $0.split(separator: ",").map(String.init) }.filter { !$0.isEmpty }
        guard !names.isEmpty else { return Set(Kind.allCases.filter { !$0.spawnedOnly }) }
        return Set(try names.map { name throws(ControlError) in
            guard let kind = Kind(rawValue: name) else {
                throw ControlError(.badValue, "no event \(name); events: \(Kind.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            if kind.spawnedOnly, !trusted { throw ControlError(.denied, "\(name) streams only to the settings process Pilot spawned") }
            return kind
        })
    }
}

extension ControlVerbs {
    /// `pilot watch`: answered by the socket's connection itself, which keeps it open (ControlSocket); asked any other
    /// way it says what it would stream.
    func registerWatch() {
        let kinds = ControlWatch.Kind.allCases
        register(ControlVerb("watch", help: "Streams Pilot's changes, one line each, until you stop it: \(kinds.map(\.rawValue).joined(separator: ", ")).",
                             usage: "pilot watch [<event>…]", flags: [],
                             schema: { .object(["events": .array(kinds.map { .object(["name": .string($0.rawValue), "help": .string($0.help)]) })]) },
                             detail: { word in ControlWatch.Kind(rawValue: word).map { "\($0.rawValue): \($0.help)" } }) { call throws(ControlError) in
            ControlWatch.ack(try ControlWatch.kinds(call.words, trusted: call.peer?.trusted == true))
        })
    }
}
