import Foundation
import PilotCore
import Synchronization

/// The chat changes what the user made (Sven, 2026-12-07, release 1.4.6: "shouldnt it be a normal kind of ai, but can also
/// work on pilot itself"). A message about a widget or extension the user made goes to the maker's confined agent
/// (ExtensionMaker.agent: Read, Write and Edit inside one folder, everything else only through `pilot`) with that item's
/// files, the chat's earlier messages and Pilot's helper guide, so "add a Finder picker" edits Photo Frame's own files.
///
/// When: a plain message (no skill's command) with a word of change in it. Which item: one the message names (its title
/// or id, whole words), else the last one made, installed or changed in this chat (AIChatModel.made), until New chat.
/// Only the user's own: a widget Pilot holds as made here, an extension the catalogue does not list (its index read
/// first; when it cannot be read, the message goes to the chat as before), never Pilot's own or the catalogue's.
/// Theme packs need none of this: the chat's agent changes them through `pilot theme set|save|attach` already.
///
/// The fence holds the agent to a fresh copy of the item's folder, never the installed folder itself: an edit there would
/// skip the install's check, and `pilot widget install` refuses a folder Pilot holds. The agent checks the copy and installs
/// it over the original as a new one installs: with no Allow, since it is the user's own (OwnItems); the install reloads it.
struct AIEditTarget: Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case widget, `extension`
        /// Its family in `pilot`: `pilot widget …`, `pilot ext …`.
        var verb: String { self == .widget ? "widget" : "ext" }
        var parent: URL { self == .widget ? WidgetMaker.parent : ExtensionMaker.parent }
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

    /// What the agent is told, the user's words last; `work` is the folder workFolder made.
    func brief(_ work: URL, message: String) -> String {
        let copy = work.appending(path: id, directoryHint: .isDirectory).path
        let steps = switch kind {
        case .widget:
            "run `pilot widget check \(copy)`, then `pilot widget install \(copy)`"
        case .extension:
            "raise the last number of its version in extension.json, run `pilot ext test \(copy) --check` and `pilot ext test \(copy)`, "
                + "then `pilot ext install \(copy)`"
        }
        let from = installed ? "the installed one" : "the one made earlier in this chat"
        return """
        You are changing the user's \(kind.rawValue) "\(title)" (id \(id)). Its files are in \(copy), a copy of \(from), \
        and the only folder your file tools reach. Do not run `pilot \(kind.verb) new`: change these files for the message \
        below, keep its id, then \(steps). The install replaces \(from) with no Allow, since it is the user's own; never \
        claim it changed unless the install answered with it, and say what changed.

        If the message asks nothing of this \(kind.rawValue), leave its files alone and answer it as Pilot's helper, as the \
        guide before the \(kind.rawValue) steps says, changes in Pilot included.

        The user's message:

        \(message)
        """
    }

    // MARK: Which item

    /// The user's own widgets and extensions Pilot holds, read now; an extension still needs `isUsers` before an edit.
    @MainActor static func candidates() -> [AIEditTarget] {
        let store = WidgetStore.live
        let widgets = store.installed().widgets.filter { store.trust(of: $0) == .madeHere && !ReadyWidgets.isReady($0.id) }
        return widgets.map { AIEditTarget(kind: .widget, id: $0.id, title: $0.title, folder: $0.folder, installed: true) }
            + Extension.find().extensions.map { AIEditTarget(kind: .extension, id: $0.id, title: $0.title, folder: $0.folder, installed: true) }
    }

    /// The candidate `message` names, by title or id as whole words (an id's hyphens may be spaces), the longest name
    /// winning.
    static func named(in message: String, among candidates: [AIEditTarget]) -> AIEditTarget? {
        let text = message.lowercased()
        var best: (target: AIEditTarget, length: Int)?
        for target in candidates {
            for name in Set([target.title, target.id, target.id.replacingOccurrences(of: "-", with: " ")]).map({ $0.lowercased() }) where name.count >= 3 {
                guard let range = text.range(of: name) else { continue }
                let before = range.lowerBound == text.startIndex ? nil : text[text.index(before: range.lowerBound)]
                let after = range.upperBound == text.endIndex ? nil : text[range.upperBound]
                guard !(before.map(Self.isWordCharacter) ?? false), !(after.map(Self.isWordCharacter) ?? false) else { continue }
                if name.count > best?.length ?? 0 { best = (target, name.count) }
            }
        }
        return best?.target
    }

    private static func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "-" || c == "_" }

    /// The words that ask for a change, so "what does my Battery widget read?" stays the chat's.
    static let changeWords: Set = ["change", "edit", "add", "remove", "fix", "update", "make", "tweak", "rename", "resize",
                                   "replace", "swap", "adjust", "modify", "rewrite", "redesign", "improve"]

    /// Whether `message` holds one of changeWords, whole, in any case.
    static func asksChange(_ message: String) -> Bool {
        message.lowercased().split { !$0.isLetter }.contains { changeWords.contains(String($0)) }
    }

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

    /// The last widget or extension a `pilot widget|ext new|install` in `calls` made or installed: an install's folder
    /// in Pilot, else the maker's folder it was made in.
    static func made(in calls: [Int: [AIChatModel.Call]]) -> AIEditTarget? {
        for turn in calls.keys.sorted(by: >) {
            for call in (calls[turn] ?? []).reversed() {
                guard let made = PublishOffer.made(call), let folder = made.folder,
                      let kind = Kind.allCases.first(where: { $0.verb == made.noun }) else { continue }
                let title = (kind == .widget ? (try? Widget(folder: folder))?.title : (try? Extension(folder: folder))?.title) ?? made.id
                return AIEditTarget(kind: kind, id: made.id, title: title, folder: folder, installed: made.verb == "install")
            }
        }
        return nil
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
    /// The verbs that make or change a pack.
    static let themeVerbs: Set = ["new", "edit", "save", "set", "attach", "duplicate", "import", "from-wallpaper"]

    /// What one `pilot` call made or changed, read from its answer: its family (`widget`, `ext`, `theme`), its verb, the
    /// item's id and, for a widget or extension, its folder.
    struct Made { let noun: String, verb: String, id: String, folder: URL? }

    /// `call`'s Made; nil for a call that failed, was planned, is still running or changed nothing.
    static func made(_ call: AIChatModel.Call) -> Made? {
        guard !call.failed, let words = words(call.command), words.count >= 2, !words.contains("--plan"),
              let answer = object(call.result) else { return nil }
        let (noun, verb) = (words[0], words[1])
        let id: String? = switch (noun, verb) {
        case ("ext", "install"): answer["installed"]?.string
        case ("ext", "new"), ("widget", "new"), ("widget", "install"): answer["id"]?.string
        case ("theme", _) where themeVerbs.contains(verb): answer["pack"]?.string ?? answer["id"]?.string
        default: nil
        }
        guard let id else { return nil }
        let folder = (answer["made"]?.string ?? answer["folder"]?.string).map { URL(filePath: $0, directoryHint: .isDirectory) }
        return Made(noun: noun, verb: verb, id: id, folder: folder)
    }

    /// `run` with the offer appended to its answer when it made or changed one.
    static func offering(_ run: @escaping AIChatModel.Turn) -> AIChatModel.Turn {
        { request, event throws(QuickAI.Failure) in
            let seen = Seen()
            var reply = try await run(request) { each in
                seen.note(each)
                event(each)
            }
            if let line = seen.offer { reply.answer += (reply.answer.isEmpty ? "" : "\n\n") + line }
            return reply
        }
    }

    /// The offer for the last pack a turn's calls installed, made or changed, or nil.
    static func offer(_ calls: [AIChatModel.Call]) -> String? {
        guard !calls.contains(where: { words($0.command)?.dropFirst().first == "publish" }),
              let last = calls.reversed().lazy.compactMap(made).first(where: { $0.noun == "theme" || $0.verb == "install" }) else { return nil }
        let noun = last.noun == "ext" ? "extension" : last.noun
        return "Want others to have it? Send `/publish \(noun) \(last.id)` and Pilot opens a pull request to its catalogue once you press Allow."
    }

    /// A `pilot …` command's words after `pilot` and its `--json`, as the shell gate reads them; nil for any other row.
    static func words(_ command: String) -> [String]? {
        guard command.hasPrefix("pilot "), var words = AIChat.Gate.words(command) else { return nil }
        if words.first == "--json" { words.removeFirst() }
        return words
    }

    /// A call's answer as a JSON object: `pilot`'s own, or the result inside `pilot --json`'s ControlAnswer.
    static func object(_ result: String?) -> [String: JSONValue]? {
        guard let data = result?.data(using: .utf8) else { return nil }
        if let wrapped = try? JSONDecoder().decode(ControlAnswer.self, from: data), wrapped.id != nil {
            guard wrapped.ok, case .object(let o)? = wrapped.result else { return nil }
            return o
        }
        guard case .object(let o)? = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        return o
    }

    /// The calls a turn ran as they answer, in order; read once the turn is done.
    final class Seen: Sendable {
        private let calls = Mutex<[AIChatModel.Call]>([])

        func note(_ event: AIChat.AgentEvent) {
            calls.withLock { calls in
                switch event {
                case .toolCall(let id, let command): calls.append(AIChatModel.Call(id: id, command: command))
                case .toolResult(let id, let output, let isError):
                    guard let i = calls.lastIndex(where: { $0.id == id }) else { return }
                    calls[i].result = output
                    calls[i].failed = isError
                default: break
                }
            }
        }

        var offer: String? { calls.withLock { PublishOffer.offer($0) } }
    }
}

extension AISettings {
    /// The edit turn for `message` when it asks to change an item the user made (AIEditTarget), on Claude Code; nil when
    /// no item is in play or Claude Code is not installed, so the message goes as before. A message that starts with a
    /// skill's command never is one (`/widget` and `/extension` always make a new one); a plain one is when it holds a
    /// word of change (AIEditTarget.asksChange) and names the item, or else when this chat made one. `fallback` runs
    /// when the item turns out not to be the user's.
    func editTurn(for message: String, made: @autoclosure () -> AIEditTarget?,
                  fallback: Result<AIChatModel.Turn, QuickAI.Failure>) -> Result<AIChatModel.Turn, QuickAI.Failure>? {
        guard AIEditTarget.asksChange(message), !AISkills.all.contains(where: { AISkill.words(after: $0.command, in: message) != nil }),
              let cli = findCLI(),
              let target = AIEditTarget.named(in: message, among: AIEditTarget.candidates()) ?? made(),
              let prompt = editPrompt(target.kind) else { return nil }
        let (model, effort, helpers, style) = (model(for: .claudeCode)?.id, effort(for: .claudeCode), Self.helpers, answerStyle)
        ailog.notice("AI chat: \(target.kind.rawValue, privacy: .public) \(target.id, privacy: .public) to its maker")
        let edit = ExtensionMaker.turn(folder: { try target.workFolder() }, brief: { target.brief($0, message: message) }) { work in
            ExtensionMaker.agent(cli: cli.path, prompt: prompt, helpers: helpers, folder: work, model: model, effort: effort, style: style)
        }
        let run: AIChatModel.Turn = { request, event throws(QuickAI.Failure) in
            guard await target.isUsers() else {
                ailog.notice("AI chat: \(target.id, privacy: .public) is not the user's own, so the message goes as before")
                return try await fallback.get()(request, event)
            }
            var reply = try await edit(request, event)
            let line = "Claude Code worked on a copy of \(target.title)'s files (\(target.kind.rawValue) \(target.id))."
            reply.notice = [reply.notice, line].compactMap { $0 }.joined(separator: " ")
            return reply
        }
        return .success(run)
    }

    /// Each kind's prompt file, written once a launch.
    private static var editPrompts: [AIEditTarget.Kind: URL] = [:]

    /// Pilot's helper guide with the maker's skill after it, in a file of its own outside every maker folder (the agent's
    /// prompt is a file, AIChat.Agent.prompt): the agent answers as the chat does and changes the item as the maker would.
    private func editPrompt(_ kind: AIEditTarget.Kind) -> URL? {
        // Written again when macOS cleared it from the temporary folder.
        if let written = Self.editPrompts[kind], FileManager.default.fileExists(atPath: written.path) { return written }
        guard let guide = Self.guide, let skill = AISkills.all.first(where: { $0.name == kind.rawValue }) else { return nil }
        let file = FileManager.default.temporaryDirectory.appending(path: "pilot-ai-edit-\(kind.rawValue).md")
        let text = guide + "\n\n# Changing a \(kind.rawValue) the user made\n\nHere, unlike the guide above says, you also have Read, Write "
            + "and Edit, for the one folder the user's message names and nothing outside it. These are the \(kind.rawValue) maker's "
            + "steps; follow its section on changing one already made.\n\n" + skill.body + "\n"
        do { try text.write(to: file, atomically: true, encoding: .utf8) } catch { return nil }
        Self.editPrompts[kind] = file
        return file
    }
}
