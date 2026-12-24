import Foundation
import PilotCore

/// A change to his words he asked for aloud (dictation clean-up T13, T14): "rewrite what I just said, shorter", "turn the
/// selected text into a prompt". One run of the AI picked on AI › Setup, its fallback behind it, through the runner Rewrite
/// uses, with a limit of its own. It answers `done` once, or never after `stop`. Neither the words nor the answer are logged.
@MainActor
final class DictationAsk {
    /// What it reaches outside dictation; a test stands in for it.
    @MainActor struct World {
        /// The AI on AI › Setup, as the pill says it: "Rewriting with Claude…".
        var name: () -> String = { let ai = AISettings.shared.provider; return ai == .claudeCode ? "Claude" : ai.spoken }
        var runner: (@escaping AIFallback.Tell) -> Result<QuickAI.Runner, QuickAI.Failure> = { AISettings.shared.runner(told: $0) }
        /// The selected text, read and written over as Rewrite does it.
        var edit = SelectionEdit()
        /// ⌘C, as Quick fix reads an app whose Edit › Copy is off (Ghostex).
        var pressCopy: () async -> String? = { await SelectedText.focused(accessibility: { nil })?.text }
    }

    /// What it works on, and so where the answer goes.
    enum Work {
        /// Nothing of it is typed yet: the answer is, or these words.
        case take(DictateAnswer)
        case last(DictationLastTake.Take)
        case selection
    }

    enum Outcome: Equatable {
        /// The new words, and the fallback's notice when it was the one that answered.
        case answered(DictateAnswer, told: String?)
        /// Why not, in a tip's words.
        case failed(String)
        /// There was no selected text to read.
        case nothing
    }

    /// Seconds: about four times the slowest test run (7.9 s, 2026-12-23).
    static let limit: TimeInterval = 30
    nonisolated static let noAI = "Rewrite needs an AI", noAnswer = "The AI answered nothing"
    nonisolated static let leftOutClipboard = "The AI left out your clipboard"

    let work: Work
    /// What the pill says while it runs, and of its ✕.
    let line: String, stopLabel: String
    /// The selection it read, when the answer can go over it; nil after a ⌘C.
    private(set) var target: SelectionTarget?
    private var task: Task<Void, Never>?
    private var timer: Watch?
    private var done: ((Outcome) -> Void)?

    /// Runs `ask` on `work`. In a take, his clipboard's places go as a mark, never as what he copied.
    init(_ ask: DictateAnswer.Ask, on work: Work, in world: World, runner: @escaping QuickAI.Runner, heard: AIFallback.Heard,
         after: Watch.After, done: @escaping (Outcome) -> Void) {
        let makesPrompt = ask.kind == DictateAnswer.Ask.prompt, mark = DictatedPrompt.clipboardMark
        line = "\(makesPrompt ? "Writing a prompt" : "Rewriting") with \(world.name())…"
        stopLabel = if case .take = work { "Stop and type your own words" } else { "Stop and change nothing" }
        self.work = work
        self.done = done
        let started = ContinuousClock.now
        timer = after(Self.limit) { [weak self] in self?.end(.failed("No answer in \(Int(Self.limit)) seconds")) }
        task = Task { [weak self] in
            var holdsClipboard = false
            let text: String
            switch work {
            case .take(let words): (text, holdsClipboard) = (words.filled(with: mark), words.holdsClipboard)
            case .last(let take): text = take.text
            case .selection:
                guard let read = await Self.selection(world) else { self?.end(.nothing); return }
                self?.target = read.target
                text = read.text
            }
            guard !Task.isCancelled else { return }
            ailog.notice("dictation ask: \(makesPrompt ? "prompt" : "rewrite", privacy: .public) on the \(ask.on, privacy: .public), \(text.count) characters")
            let prompt = makesPrompt ? DictatedPrompt.prompt(ask.wish, clipboard: holdsClipboard) : DictatedPrompt.rewrite(ask.wish, clipboard: holdsClipboard)
            let outcome: Outcome
            do throws(QuickAI.Failure) {
                let said = SelectionPrompt.answer(try await runner(.dictated(text, prompt: prompt)) { _ in }, for: text)
                let answer = holdsClipboard ? DictateAnswer(said, marked: mark) : DictateAnswer(typed: said)
                outcome = answer.typed.allSatisfy(\.isWhitespace) ? .failed(Self.noAnswer)
                    : holdsClipboard && !answer.holdsClipboard ? .failed(Self.leftOutClipboard) : .answered(answer, told: heard.take()?.line)
                ailog.notice("dictation ask: \(said.count) characters after \(Int((ContinuousClock.now - started).inSeconds * 1000)) ms")
            } catch {
                ailog.notice("dictation ask failed: \(error.message, privacy: .public)")
                outcome = .failed(Self.reason(error))
            }
            self?.end(outcome)
        }
    }

    /// Ends it with no answer: `done` is never called after.
    func stop() {
        done = nil
        end(nil)
    }

    /// The selected text in the app in front, and where it stands when the app lets Pilot write over it.
    private static func selection(_ world: World) async -> (text: String, target: SelectionTarget?)? {
        if let target = await world.edit.capture() { return (target.text, target) }
        // Only where there is no Copy to press: an app that copied nothing has nothing selected.
        guard world.edit.miss != SelectionBox.nothingSelected, let text = await world.pressCopy() else { return nil }
        return (text, nil)
    }

    /// Why it failed, on one line of a tip: a provider's own words where Pilot has no better, as when there is no network.
    static func reason(_ failure: QuickAI.Failure) -> String {
        let said: String? = switch failure { case .failed(let why), .api(_, let why): why; default: nil }
        guard let line = said?.split(whereSeparator: \.isNewline).first else { return failure.title }
        return "\(failure.title) (\(line.prefix(90)))"
    }

    private func end(_ outcome: Outcome?) {
        timer?.cancel()
        task?.cancel()
        (timer, task) = (nil, nil)
        let done = done
        self.done = nil
        if let outcome { done?(outcome) }
    }
}

extension PilotDictation {
    /// The take's words delivered, or handed to the AI when they ask for it: the pill stays and says so until `asked`.
    func ask(_ answer: DictateAnswer, said: String, by take: Take) {
        guard let ask = answer.ask, let work = work(ask, answer, take) else {
            return deliver(answer, said: said, by: take)
        }
        // He dictates again already: an answer would land in the middle of it.
        guard take === current else { return typeOwn(work, "You started a new take", by: take) }
        let heard = AIFallback.Heard()
        switch ai.runner(heard.tell) {
        case .failure(let why):
            ailog.notice("dictation ask: no AI, \(why.message, privacy: .public)")
            typeOwn(work, DictationAsk.noAI, HUD.TipAction(title: "Set up") { AppWindowController.shared.open(.aiSetup) }, by: take)
        case .success(let runner):
            dismissWaitingTip()
            let asking = DictationAsk(ask, on: work, in: ai, runner: runner, heard: heard, after: after) { [weak self] in
                self?.asked($0, answer, said, take)
            }
            self.asking = asking
            show.working(asking.line, stop: asking.stopLabel)
        }
    }

    /// What `ask` works on. Nil when the take is delivered as any other: cancelled, said into a password field, or about the
    /// last take or a selection with another app in front since, or with no last take left.
    private func work(_ ask: DictateAnswer.Ask, _ answer: DictateAnswer, _ take: Take) -> DictationAsk.Work? {
        guard !take.cancelled, !answer.typed.isEmpty, !secureInput() else { return nil }
        if ask.on == DictateAnswer.Ask.take { return .take(answer) }
        guard frontApp() == take.target else { return nil }
        guard ask.on == DictateAnswer.Ask.last else { return .selection }
        return last.current.flatMap { $0.id == take.last ? .last($0) : nil }
    }

    /// ✕, Esc or the next take while the AI works: it is stopped, and his own words are typed if they aren't yet.
    func stopAsking() {
        guard let asking, let take = current else { return }
        asking.stop()
        askEnded()
        typeOwn(asking.work, nil, by: take)
    }

    private func askEnded() {
        asking = nil
        detach()
        show.ended()
    }

    /// The audio kept for the model, which waits while a take is on (collectKept): the take's own helper may have ended
    /// while the AI worked.
    func collectAfterAsk() {
        if current == nil { collectKept(audio: true) }
    }

    /// The AI is done with what `take` asked.
    private func asked(_ outcome: DictationAsk.Outcome, _ words: DictateAnswer, _ said: String, _ take: Take) {
        guard let asking else { return }
        askEnded()
        defer { collectAfterAsk() }
        let answer: DictateAnswer, told: String?
        switch outcome {
        case .answered(let text, let notice): (answer, told) = (text, notice)
        case .failed(let why): return typeOwn(asking.work, why, by: take)
        case .nothing:
            // The words were no ask then, but text.
            return deliver(words, said: said, by: take)
        }
        switch asking.work {
        case .take(let own):
            // Read before the answer goes over the clipboard.
            let words: String = if own.holdsClipboard, case .text(let copied) = clipboard.words(take.copied) { own.filled(with: copied) } else { own.typed }
            guard typeAnswer(answer, said: own.typed, by: take, why: told) else { return }
            let id = last.current?.id
            prefaced(told) {
                tell("Your words are rewritten", 6, HUD.TipAction(title: "Undo") { [weak self] in
                    self?.last.forgiveClick()
                    Task { await self?.change(id, to: words) }
                })
            }
        case .last(let before): Task { await change(before.id, to: answer.typed, spoken: take.target, told: told) }
        case .selection: Task { await write(answer.typed, over: asking.target, told: told) }
        }
    }

    /// The take `id` reads `text` from now; copied when it was sent or changed meanwhile.
    private func change(_ id: UUID?, to text: String, spoken: pid_t? = nil, told: String? = nil) async {
        var outcome = await last.change(to: text, take: id, spoken: spoken)
        if outcome == .sent {
            copy(text)
            outcome = .copied(.edited)
        }
        prefaced(told) { tellChanged(outcome, to: text) }
    }

    /// The selection reads `text` from now; copied when it moved, or when Pilot can't write over it.
    private func write(_ text: String, over target: SelectionTarget?, told: String?) async {
        if secureInput() { return prefaced(told) { tellChanged(.password, to: text) } }
        guard let target else {
            copy(text)
            return prefaced(told) { tell("The new text is copied. Press ⌘V to paste it.", 8, nil) }
        }
        let outcome = await ai.edit.replace(target, with: text)
        prefaced(told) {
            guard case .replaced(let done) = outcome else { return tell("Copied, not typed: the selection isn't as it was. Press ⌘V to paste it.", 8, nil) }
            tell("The selected text is rewritten", 6, HUD.TipAction(title: "Undo") { [weak self] in
                Task {
                    guard let self, await !self.ai.edit.undo(done) else { return }
                    self.copy(target.text)
                    self.tellChanged(.copied(.edited), to: target.text)
                }
            })
        }
    }

    /// No answer: this take's own words are typed, without the ask; the last take or a selection stays as it is. `why`, if he
    /// is told, with `action` beside it.
    private func typeOwn(_ work: DictationAsk.Work, _ why: String?, _ action: HUD.TipAction? = nil, by take: Take) {
        guard case .take(let own) = work else {
            if let why { tell("\(why), so nothing was changed", 5, action) }
            return
        }
        if typeAnswer(own, said: own.typed, by: take, why: why.map { "\($0)." }), let why { tell("\(why), so your own words are typed", 5, action) }
    }

    /// `answer` typed for `take`. False when a tip already says something of it, `why` first: it was not typed, as it is no
    /// new last take then, or what he copied is not in it.
    private func typeAnswer(_ answer: DictateAnswer, said: String, by take: Take, why: String?) -> Bool {
        let before = last.current?.id
        prefaced(why) { deliver(answer, said: said, by: take) }
        guard let typed = last.current, typed.id != before else { return false }
        return typed.hasClipboard || !answer.holdsClipboard
    }
}

extension DictateAnswer {
    /// Words with `mark` where his clipboard goes, read back into their places.
    init(_ text: String, marked mark: String) {
        var words = "", places: [[Int]] = []
        for (i, part) in text.components(separatedBy: mark).enumerated() {
            if i > 0 {
                places.append([words.utf16.count, Self.clipboardWords.utf16.count])
                words += Self.clipboardWords
            }
            words += part
        }
        self.init(typed: words, clipboard: places.isEmpty ? nil : places)
    }

    static let clipboardWords = "my clipboard"

    var holdsClipboard: Bool { clipboard?.isEmpty == false }
}

extension AISettings {
    /// Who gets what is sent to `provider`, as Rewrite by voice's row says it.
    func recipient(_ provider: AIProvider) -> String {
        switch provider {
        case .claudeCode: "Anthropic, through Claude Code"
        case .codex: "OpenAI, through Codex"
        case .anthropicAPI: "Anthropic, with your API key"
        case .openAI: "OpenAI, with your API key"
        case .ollama where ["localhost", "127.0.0.1", "::1"].contains(baseURL(for: .ollama)?.host() ?? ""): "Ollama on this Mac"
        case .ollama: "Ollama at \(address(for: provider))"
        case .openAICompatible: "the server at \(address(for: provider))"
        }
    }
}
