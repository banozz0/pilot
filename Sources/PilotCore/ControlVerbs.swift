import Foundation

/// Who asked, read off the socket: the Allow prompt names the program (ADR 0013).
public struct ControlPeer: Equatable, Sendable {
    public let pid: pid_t
    public let uid: uid_t
    /// The settings process Pilot spawned itself, its pid and code signature checked as it connected (settings-process
    /// T2): its page's own press is the confirmation, so the Allow gate does not ask it again, for its pages' verbs (`asking`).
    public let trusted: Bool
    public init(pid: pid_t, uid: uid_t, trusted: Bool = false) { self.pid = pid; self.uid = uid; self.trusted = trusted }

    /// The peer as one request sees it: the settings process keeps its trust only for what its pages send (a setting,
    /// a store's bytes, its seed, Record, Look's try-on, the AI chat panel, and each control Pilot runs for its
    /// window: settings-process, dead buttons) and the reads; any other verb from it (shell, keys, a custom theme binding,
    /// which asks in Pilot's own window too) asks Allow as anyone's does.
    public func asking(_ request: ControlRequest) -> ControlPeer {
        trusted && !Self.pageRequest(request.verb, request.args) ? ControlPeer(pid: pid, uid: uid) : self
    }

    static func pageRequest(_ verb: String, _ args: [String]) -> Bool {
        switch verb {
        case "set", "store-write", "settings-seed", "record-key", "status", "get", "list", "settings", "watch", "actions", "help", "schema": true
        // Binds › Mouse's catch on Pilot's tap (speed spec T14), which answers no other caller.
        case "mouse-learn": ["start", "next", "cancel", "access"].contains(args.first)
        // Look: try-on and its end, each stamped with the settings process's mark as its last word (Look.tryOn), Apply and
        // Restore (press), a catalogue theme's Get, a pack's Save (import) and Delete (after its confirm), and the apps that follow.
        case "theme": (args.count == 2 && ["try", "press", "get", "delete"].contains(args[0])) || args == ["end-try"]
            || (args.count == 3 && args[0] == "try" && UInt64(args[2]) != nil) || (args.count == 2 && args[0] == "end-try" && UInt64(args[1]) != nil)
            || (args.first == "follow" && (3...4).contains(args.count)) || (args.first == "import" && (2...3).contains(args.count))
        // Ask AI's panel; AI › Setup's Sign in, Connect and its Cancel, Refresh and Test, which ask anyone else as they always have.
        case "ai": args == ["panel"] || (args.count == 3 && args[0] == "panel" && args[1] == "--text") || args == ["signin"] || args == ["test"]
            || (args.first == "connect" && (args.count == 2 || (args.count == 3 && args[2] == "--cancel")))
            || (args.count == 3 && args[0] == "models" && args[2] == "--refresh")
        // The Clipboard page's: Clear history (its own dialog asks first), a tag's edit and delete, Never record from.
        case "clip": args == ["clear"] || args.first == "tag-edit"
        // Launcher › More's Favourites: one row added, moved or taken out.
        case "add": ["clipboard-ignored", "favourites"].contains(args.first)
        case "remove": ["clipboard-tags", "clipboard-ignored", "favourites"].contains(args.first)
        // Voice's models and Read aloud's voices: Download, Cancel, Remove, and the rows they follow.
        case "model": args.isEmpty || (args.count == 2 && ["download", "cancel", "remove"].contains(args[0]))
        // Extensions' Get and Update, and Uninstall after its confirm.
        case "ext": args.count == 2 && ["get", "remove"].contains(args[0])
        // Widgets' Import, New widget's Save, a catalogue widget's Get, Trust this widget (after its question), Duplicate to
        // edit and Uninstall (after its confirm).
        case "widget": args.count == 2 && ["import", "install", "get", "trust", "duplicate", "uninstall"].contains(args[0])
        // Binds' Conflicts sheet.
        case "conflicts": args == ["--off"] || args == ["--restore"]
        // Update & Clean's Move ticked to Trash, after its Sure?: the list, then the ticked rows' ids.
        case "clean": args == ["list", "--wait"] || (!args.isEmpty && args.allSatisfy(CleanList.isID))
        // General's Uninstall panel, after its confirm.
        case "uninstall": args.first == "--trash" || args.first == "--end"
        // General's Your setup, after its popup.
        case "setup": true
        // A display's Test connection, its switch and rotation, and Restore all; System's Keep awake.
        case "system": args == ["display", "restore-all"] || (args.count == 3 && args[0] == "display" && args[2] == "--test-connection")
            || (args.count == 4 && args[0] == "display" && ["--connected", "--rotate"].contains(args[2])) || args.first == "awake"
        // Home's Restart Pilot's tiler.
        case "run": args == ["engine.restartTiler"]
        // Desktop › Wallpapers's Next and Previous on one screen.
        case "wallpaper": args.count == 3 && ["next", "previous"].contains(args[0]) && args[1] == "--screen"
        // The Dock page's Show, on a workspace with a dock of its own.
        case "dock": args.count == 2 && args[0] == "set"
        // The rest of the pages' presses no other verb makes; it answers only this process.
        case "page-press": true
        default: false
        }
    }
}

/// One request as a verb's handler sees it.
public struct ControlCall: Sendable {
    /// The command's words after the verb, as typed.
    public let words: [String]
    public let cwd: String?
    public let peer: ControlPeer?
    /// The switches the verb declares, so `arguments()` parses them without being told again.
    public let switches: Set<String>
    /// The request's secret, read from the command's stdin; never put in a message, a prompt or a log line.
    public let secret: String?
    /// The request came from Pilot's AI agent (ControlRequest.agent).
    public let agent: Bool

    public init(words: [String], cwd: String? = nil, peer: ControlPeer? = nil, switches: Set<String> = [], secret: String? = nil, agent: Bool = false) {
        self.words = words; self.cwd = cwd; self.peer = peer; self.switches = switches; self.secret = secret; self.agent = agent
    }

    /// The words parsed; `switches`, with the verb's declared ones, are the flags that never take a value.
    public func arguments(switches more: Set<String> = []) -> ControlArguments { ControlArguments(words, switches: switches.union(more)) }
}

/// One thing the pilot command can ask. The handler runs on the main actor; slow work awaits off it, so nothing on
/// this path blocks the tap's run loop.
public struct ControlVerb: Sendable {
    public typealias Handler = @Sendable @MainActor (ControlCall) async throws(ControlError) -> JSONValue
    /// The verb's dry run (ControlPlan): what the call would change, checked as the handler checks it and nothing
    /// changed; nil for a call that is not planned (it asks Allow on its own), which then runs as it is.
    public typealias Planner = @Sendable @MainActor (ControlCall) async throws(ControlError) -> ControlPlan.Draft?
    /// What puts the call's change back, read just before a plan applies it (pilot undo).
    public typealias Inverter = @Sendable @MainActor (ControlCall) async throws(ControlError) -> ControlPlan.Undo

    /// A `--flag` the verb takes: with a value, or bare (a switch, which never takes the next word).
    public struct Flag: Sendable {
        public let name: String
        public let help: String
        public let takesValue: Bool
        public init(_ name: String, help: String, takesValue: Bool = true) { self.name = name; self.help = help; self.takesValue = takesValue }
    }

    public let name: String
    /// One line: what it does.
    public let help: String
    /// "pilot get <key>".
    public let usage: String
    /// Every flag the verb takes; any other is refused with unknown-flag before the handler runs. Nil takes any flag.
    public let flags: [Flag]?
    /// The verb's part of `pilot schema` (its keys, collections, pages), read when asked so it is never stale.
    public let schema: (@Sendable @MainActor () -> JSONValue)?
    /// A short, cheap summary of the part for `pilot schema --index` (the names a caller asks for next); the part
    /// itself is never built there.
    public let index: (@Sendable @MainActor () -> JSONValue)?
    /// `pilot help <verb> <word>`: more about one thing the verb takes, nil when the word means nothing to it.
    public let detail: (@Sendable @MainActor (String) throws(ControlError) -> String?)?
    /// With one, the verb takes `--plan`, and the AI agent's calls are always planned.
    public let plan: Planner?
    /// With none, an applied change of the verb cannot be undone.
    public let inverse: Inverter?
    public let handler: Handler

    public init(_ name: String, help: String, usage: String? = nil, flags: [Flag]? = nil,
                schema: (@Sendable @MainActor () -> JSONValue)? = nil, index: (@Sendable @MainActor () -> JSONValue)? = nil,
                detail: (@Sendable @MainActor (String) throws(ControlError) -> String?)? = nil, plan: Planner? = nil,
                inverse: Inverter? = nil, handler: @escaping Handler) {
        self.name = name; self.help = help; self.usage = usage ?? "pilot \(name)"
        self.flags = plan == nil ? flags : flags.map { $0 + [Flag("plan", help: "collect the change into pilot plan instead of making it", takesValue: false)] }
        self.schema = schema; self.index = index; self.detail = detail; self.plan = plan; self.inverse = inverse; self.handler = handler
    }

    var switches: Set<String> { Set((flags ?? []).filter { !$0.takesValue }.map(\.name)) }

    /// Help's two columns: each name padded to the longest, then its text.
    public static func columns(_ rows: [(name: String, text: String)], prefix: String = "") -> [String] {
        let width = rows.map(\.name.count).max() ?? 0
        return rows.map { prefix + $0.name.padding(toLength: width + 2, withPad: " ", startingAt: 0) + $0.text }
    }

    /// Unknown-flag for the first of `given` not among `known`, naming the ones taken; nil when all are known.
    /// `--json` is the command's own and goes before the verb, so its refusal says so.
    public static func unknownFlag(_ given: Set<String>, known: [String], in place: String) -> ControlError? {
        guard let flag = given.subtracting(known).sorted().first else { return nil }
        let takes = known.isEmpty ? "no flags" : known.map { "--" + $0 }.joined(separator: ", ")
        let json = flag == "json" ? "; --json goes before the verb: pilot --json <verb> …" : ""
        return ControlError(.unknownFlag, "\(place) takes no --\(flag); it takes \(takes)\(json)")
    }
}

/// Every verb the socket answers. Each family registers its own from its module's file, as modules register their
/// actions, so no family edits another's file. The first collection brings `list`, `add` and `remove`, which route to
/// the collections.
@MainActor
public final class ControlVerbs {
    public private(set) var verbs: [String: ControlVerb] = [:]
    var collections: [String: ControlCollection] = [:]
    /// The changes waiting on one Allow (pilot plan).
    public let plan: ControlPlan

    public init(plan: ControlPlan = ControlPlan()) { self.plan = plan }

    /// A second verb on one name is a bug, caught by the first test that builds the registry.
    public func register(_ verb: ControlVerb) {
        precondition(verbs[verb.name] == nil, "control verb \(verb.name) registered twice")
        verbs[verb.name] = verb
    }

    /// The verb named, or unknown-verb.
    public func verb(_ name: String) throws(ControlError) -> ControlVerb {
        guard let verb = verbs[name] else { throw ControlError(.unknownVerb, "no verb \(name); pilot help lists them") }
        return verb
    }

    public var sorted: [ControlVerb] { verbs.values.sorted { $0.name < $1.name } }

    /// The answer to one request: the handler's result, or its typed error. A verb that plans collects the change into
    /// `plan` instead when asked `--plan` or asked by the AI agent; `applying` is a plan's own request, run as it is.
    public func answer(_ request: ControlRequest, peer: ControlPeer?) async -> ControlAnswer {
        await answer(request, peer: peer, applying: false)
    }

    func answer(_ request: ControlRequest, peer: ControlPeer?, applying: Bool) async -> ControlAnswer {
        let peer = peer?.asking(request)
        do throws(ControlError) {
            let verb = try verb(request.verb)
            var words = request.args
            let planning = verb.plan != nil && Self.takePlanFlag(&words)
            let call = ControlCall(words: words, cwd: request.cwd, peer: peer, switches: verb.switches, secret: request.secret,
                                   agent: request.agent == true)
            if let flags = verb.flags, let refusal = ControlVerb.unknownFlag(call.arguments().flags, known: flags.map(\.name), in: "pilot \(verb.name)") {
                throw refusal
            }
            if let planner = verb.plan, !applying, planning || call.agent {
                if let draft = try await planner(call) {
                    var stored = request
                    stored.args = words
                    return .success(request.id, try plan.add(draft, request: stored))
                }
                if planning { throw ControlError(.badRequest, "not planned: this asks Allow on its own; run it without --plan") }
            }
            return .success(request.id, try await verb.handler(call))
        } catch {
            return .failure(request.id, error)
        }
    }

    /// `pilot schema`: every verb with its help, usage, flags (when it declares them) and part.
    public var schema: JSONValue { .object(["verbs": .array(sorted.map { entry($0, "schema", $0.schema?()) })]) }

    /// One verb's entry in `pilot schema`, part included.
    public func schema(verb name: String) throws(ControlError) -> JSONValue {
        let verb = try verb(name)
        return entry(verb, "schema", verb.schema?())
    }

    /// `pilot schema --index`: each verb's entry with its index summary in place of its part (list's names the
    /// collections, open's the pages), so a caller reads only the part it needs next.
    public var schemaIndex: JSONValue {
        .object([
            // A part with no summary is only marked: building it may read live state (the settings read every value).
            "verbs": .array(sorted.map { entry($0, "part", $0.index?() ?? ($0.schema == nil ? nil : .bool(true))) }),
            "next": .string("pilot schema --verb <verb> for one verb's part; pilot schema --collection <name> for one collection; pilot settings --page <page> for one page's settings, a page as open names it; pilot help <verb> in words"),
        ])
    }

    /// A verb's name, help, usage, declared flags, and `part` under `key`.
    private func entry(_ verb: ControlVerb, _ key: String, _ part: JSONValue?) -> JSONValue {
        var entry: [String: JSONValue] = ["name": .string(verb.name), "help": .string(verb.help), "usage": .string(verb.usage)]
        entry["flags"] = verb.flags.map { .array($0.map { .object(["name": .string($0.name), "help": .string($0.help), "value": .bool($0.takesValue)]) }) }
        entry[key] = part
        return .object(entry)
    }
}
