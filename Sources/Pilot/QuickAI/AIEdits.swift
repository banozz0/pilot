import Foundation
import PilotCore

/// The chat changes what the user made (Sven, 2026-12-07, release 1.4.6: "shouldnt it be a normal kind of ai, but can also
/// work on pilot itself"). A message about a widget or extension the user made goes to the maker's confined agent
/// (ExtensionMaker.agent: Read, Write and Edit inside one folder, everything else only through `pilot`) with that item's
/// files, the chat's earlier messages and Pilot's helper guide, so "add a Finder picker" edits Photo Frame's own files.
///
/// Which item: one the message names (its title or id, whole words), else the last one made, installed or changed in this
/// chat (AIChatModel.made), until New chat. Only the user's own: a widget Pilot holds as made here, an extension the
/// catalogue does not list (its index read first; unread, nothing is edited), never Pilot's own or the catalogue's.
/// Theme packs need none of this: the chat's agent changes them through `pilot theme set|save|attach` already.
///
/// The fence holds the agent to a fresh copy of the item's folder, never the installed folder itself: an edit there would
/// change what a made-here widget runs with no Allow, and `pilot widget install` refuses a folder Pilot holds. The agent
/// checks the copy and installs it over the original, behind the same Allow as a new one; the install reloads it.
struct AIEditTarget: Equatable, Sendable {
    enum Kind: String, Sendable {
        case widget, `extension`
        /// The maker's skill (Packaging/skills/<skill>).
        var skill: String { self == .widget ? WidgetMaker.skill : ExtensionMaker.skill }
        var parent: URL { self == .widget ? WidgetMaker.parent : FileManager.default.temporaryDirectory.appending(path: "pilot-ext") }
    }

    let kind: Kind
    let id: String
    let title: String
    /// Where its files are now: its folder in Pilot's Widgets or Extensions, or a maker's folder from this chat.
    let folder: URL
    /// Pilot holds it, so an install replaces it; false for one made in this chat and not installed yet.
    let installed: Bool

    /// A fresh private folder under the maker's parent with a copy of the item's files in `<folder>/<id>`, the only folder
    /// the agent's file tools reach.
    func workFolder() throws -> URL {
        let work = try ExtensionMaker.folder(in: kind.parent)
        try FileManager.default.copyItem(at: folder, to: work.appending(path: id, directoryHint: .isDirectory))
        return work
    }

    /// What the agent is told before the user's words.
    func brief(_ copy: URL, message: String) -> String {
        let steps = switch kind {
        case .widget:
            "run `pilot widget check \(copy.path)`, then `pilot widget install \(copy.path)`"
        case .extension:
            "raise the last number of its version in extension.json, run `pilot ext test \(copy.path) --check` and `pilot ext test \(copy.path)`, "
                + "then `pilot ext install \(copy.path)`"
        }
        let from = installed ? "the installed one" : "the one made earlier in this chat"
        return """
        You are changing the user's \(kind.rawValue) "\(title)" (id \(id)). Its files are in \(copy.path), a copy of \(from), \
        and the only folder your file tools reach. Do not run `pilot \(kind == .widget ? "widget" : "ext") new`: change these \
        files for the message below, keep its id, then \(steps). The install replaces \(from) after the user's Allow; never \
        claim it changed unless the install answered with it.

        If the message asks nothing of this \(kind.rawValue), leave its files alone and answer it as Pilot's helper, as the \
        guide before the \(kind.rawValue) steps says, changes in Pilot included.

        The user's message:

        \(message.isEmpty ? "(none: say what you can change)" : message)
        """
    }

    /// The reply's line under the answer: who changed what, where.
    var notice: String { "Claude Code worked on a copy of \(title)'s files (\(kind.rawValue) \(id))." }

    // MARK: Which item

    /// The user's own widgets and extensions Pilot holds, read now; an extension still needs `isUsers` before an edit.
    @MainActor static func candidates() -> [AIEditTarget] {
        let store = WidgetStore.live
        let widgets = store.installed().widgets.filter { store.trust(of: $0) == .madeHere && !ReadyWidgets.isReady($0.id) }
        return widgets.map { AIEditTarget(kind: .widget, id: $0.id, title: $0.title, folder: $0.folder, installed: true) }
            + Extension.find().extensions.map { AIEditTarget(kind: .extension, id: $0.id, title: $0.title, folder: $0.folder, installed: true) }
    }

    /// The candidate `message` names, by title or id as whole words (an id's hyphens may be spaces), the longest name
    /// winning; `prefix` only counts a name the message starts with (`/widget photo-frame add a picker`).
    static func named(in message: String, among candidates: [AIEditTarget], prefix: Bool = false) -> AIEditTarget? {
        let text = message.lowercased()
        var best: (target: AIEditTarget, length: Int)?
        for target in candidates {
            for name in Set([target.title, target.id, target.id.replacingOccurrences(of: "-", with: " ")]).map({ $0.lowercased() }) where name.count >= 3 {
                guard let range = text.range(of: name), !prefix || range.lowerBound == text.startIndex else { continue }
                let before = range.lowerBound == text.startIndex ? nil : text[text.index(before: range.lowerBound)]
                let after = range.upperBound == text.endIndex ? nil : text[range.upperBound]
                guard !(before.map(Self.isWordCharacter) ?? false), !(after.map(Self.isWordCharacter) ?? false) else { continue }
                if name.count > best?.length ?? 0 { best = (target, name.count) }
            }
        }
        return best?.target
    }

    private static func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "-" || c == "_" }

    /// Whether `self` may be changed now: a widget still made here, or still in this chat's maker folder; an extension the
    /// catalogue does not list, its index read (kept ten minutes) first, refused when it cannot be read.
    @MainActor func isUsers() async -> Bool {
        guard FileManager.default.fileExists(atPath: folder.path) else { return false }
        switch kind {
        case .widget:
            guard installed else { return true }
            let store = WidgetStore.live
            return store.widget(id).map { store.trust(of: $0) == .madeHere } ?? false
        case .extension:
            let catalogue = ExtensionCatalogueModel.shared
            await catalogue.open()
            guard let index = catalogue.index else { return false }
            return index.entry(id) == nil
        }
    }

    /// The last widget or extension a `pilot widget|ext new|install` in `calls` made or installed and answered with,
    /// in the order the turns ran: an install's folder in Pilot, else the maker's folder it was made in.
    static func made(in calls: [Int: [AIChatModel.Call]]) -> AIEditTarget? {
        var last: AIEditTarget?
        for turn in calls.keys.sorted() {
            for call in calls[turn] ?? [] where !call.failed {
                guard let words = PublishOffer.words(call.command), words.count >= 3,
                      let kind: Kind = words[0] == "widget" ? .widget : words[0] == "ext" ? .extension : nil,
                      words[1] == "new" || words[1] == "install",
                      let answer = PublishOffer.object(call.result) else { continue }
                let id = (answer["installed"] ?? answer["id"])?.string
                let path = (answer["made"] ?? answer["folder"])?.string
                guard let id, let path else { continue }
                let folder = URL(filePath: path, directoryHint: .isDirectory)
                let title = (try? Widget(folder: folder).title) ?? (try? Extension(folder: folder).title) ?? id
                last = AIEditTarget(kind: kind, id: id, title: title, folder: folder, installed: words[1] == "install")
            }
        }
        return last
    }
}

extension AIChatModel {
    /// The last widget or extension this chat made or installed (AIEditTarget.made); New chat forgets it.
    var made: AIEditTarget? { AIEditTarget.made(in: calls) }
}

/// The offer to send what a turn made or changed to Pilot's catalogue (Sven, 2026-12-07): one line after the answer,
/// naming the `/publish` message that starts the existing publish flow, whose Allow is unchanged. Counted from the turn's
/// own `pilot` calls that answered: an extension or widget installed, a theme pack made or changed. Never after a
/// publish, a planned change (`--plan`), or a call denied or failed.
enum PublishOffer {
    /// The verbs that make or change a pack, by family.
    static let themeVerbs: Set = ["new", "edit", "save", "set", "attach", "duplicate", "import", "from-wallpaper"]

    /// `run` with the offer appended to its answer when it made or changed one.
    static func offering(_ run: @escaping AIChatModel.Turn) -> AIChatModel.Turn {
        { request, event throws(QuickAI.Failure) in
            let seen = Seen()
            var reply = try await run(request) { each in
                seen.note(each)
                event(each)
            }
            if let line = seen.offer() { reply.answer += (reply.answer.isEmpty ? "" : "\n\n") + line }
            return reply
        }
    }

    /// The offer for the last pack a turn's calls made or changed, or nil.
    static func offer(_ calls: [(command: String, result: String?, failed: Bool)]) -> String? {
        var last: (noun: String, id: String)?
        for call in calls {
            guard let words = words(call.command), words.count >= 2, !words.contains("--plan") else { continue }
            if words[1] == "publish" { return nil }
            guard !call.failed, let answer = object(call.result) else { continue }
            switch (words[0], words[1]) {
            case ("ext", "install"): if let id = answer["installed"]?.string { last = ("extension", id) }
            case ("widget", "install"): if let id = answer["id"]?.string { last = ("widget", id) }
            case ("theme", let verb) where themeVerbs.contains(verb):
                if let id = (answer["pack"] ?? answer["id"])?.string { last = ("theme", id) }
            default: break
            }
        }
        guard let (noun, id) = last else { return nil }
        return "Want others to have it? Send `/publish \(noun) \(id)` and Pilot opens a pull request to its catalogue once you press Allow."
    }

    /// A `pilot …` command's words after `pilot` and its `--json`, split on spaces; nil for any other command.
    static func words(_ command: String) -> [String]? {
        var words = command.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first, first == "pilot" || first.hasSuffix("/pilot") else { return nil }
        words.removeFirst()
        if words.first == "--json" { words.removeFirst() }
        return words
    }

    /// A call's answer as JSON, when it is an object.
    static func object(_ result: String?) -> [String: JSONValue]? {
        guard let data = result?.data(using: .utf8), case .object(let o)? = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        return o
    }

    /// The calls a turn ran as they answer, in order; read once the turn is done.
    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [String: (command: String, result: String?, failed: Bool)] = [:]
        private var order: [String] = []

        func note(_ event: AIChat.AgentEvent) {
            lock.withLock {
                switch event {
                case .toolCall(let id, let command):
                    calls[id] = (command, nil, false)
                    order.append(id)
                case .toolResult(let id, let output, let isError):
                    calls[id]?.result = output
                    calls[id]?.failed = isError
                default: break
                }
            }
        }

        func offer() -> String? { lock.withLock { PublishOffer.offer(order.compactMap { calls[$0] }) } }
    }
}

extension AISettings {
    /// The edit turn for `message` when it is about an item the user made (AIEditTarget), on Claude Code; nil when no item
    /// is in play or Claude Code is not installed, so the message goes as before. A `/widget` or `/extension` message edits
    /// only the item its words start with; another skill's message is never one; a plain one edits the item it names,
    /// else the one this chat made last. `otherwise` runs when the item turns out not to be the user's.
    func editTurn(for message: String, made: AIEditTarget?,
                  otherwise: @escaping () -> Result<AIChatModel.Turn, QuickAI.Failure>) -> Result<AIChatModel.Turn, QuickAI.Failure>? {
        guard let cli = findCLI() else { return nil }
        let target: AIEditTarget?, words: String
        if let idea = ExtensionMaker.idea(message) ?? WidgetMaker.idea(message) {
            let kind: AIEditTarget.Kind = ExtensionMaker.idea(message) != nil ? .extension : .widget
            target = AIEditTarget.named(in: idea, among: AIEditTarget.candidates().filter { $0.kind == kind }, prefix: true)
            words = idea
        } else if AISkills.all.contains(where: { AISkill.words(after: $0.command, in: message) != nil }) {
            return nil
        } else {
            target = AIEditTarget.named(in: message, among: AIEditTarget.candidates()) ?? made
            words = message
        }
        guard let target, let prompt = editPrompt(target.kind) else { return nil }
        let (model, effort, helpers, style) = (model(for: .claudeCode)?.id, effort(for: .claudeCode), Self.helpers, answerStyle)
        let fallback = otherwise()
        ailog.notice("AI chat: \(target.kind.rawValue, privacy: .public) \(target.id, privacy: .public) to its maker")
        let run: AIChatModel.Turn = { request, event throws(QuickAI.Failure) in
            guard await target.isUsers() else {
                ailog.notice("AI chat: \(target.id, privacy: .public) is not the user's own, so the message goes as before")
                return try await fallback.get()(request, event)
            }
            let work: URL
            do { work = try target.workFolder() } catch { throw .failed("no copy of \(target.title) to work on: \(error.localizedDescription)") }
            var fresh = request
            fresh.session = nil
            fresh.message = target.brief(work.appending(path: target.id, directoryHint: .isDirectory), message: words)
            let agent = ExtensionMaker.agent(cli: cli.path, prompt: prompt, helpers: helpers, folder: work, model: model, effort: effort, style: style)
            var reply = try await agent.turn(fresh, event: event)
            reply.session = nil
            reply.notice = [reply.notice, target.notice].compactMap { $0 }.joined(separator: " ")
            return reply
        }
        return .success(run)
    }

    /// Pilot's helper guide with the maker's skill after it, written once a launch to a file of its own outside every
    /// maker folder (the agent's prompt is a file, AIChat.Agent.prompt): the agent answers as the chat does and changes
    /// the item as the maker would.
    private func editPrompt(_ kind: AIEditTarget.Kind) -> URL? {
        guard let guide = BundledJSON.url("pilot-agent", "md").flatMap({ try? String(contentsOf: $0, encoding: .utf8) }),
              let skill = AISkills.all.first(where: { $0.name == kind.skill }) else { return nil }
        let file = FileManager.default.temporaryDirectory.appending(path: "pilot-ai-edit-\(kind.rawValue).md")
        let text = guide + "\n\n# Changing a \(kind.rawValue) the user made\n\nHere, unlike the guide above says, you also have Read, Write "
            + "and Edit, for the one folder the user's message names and nothing outside it. These are the \(kind.rawValue) maker's "
            + "steps; follow its section on changing one already made.\n\n" + skill.body + "\n"
        if (try? String(contentsOf: file, encoding: .utf8)) != text {
            do { try text.write(to: file, atomically: true, encoding: .utf8) } catch { return nil }
        }
        return file
    }
}
