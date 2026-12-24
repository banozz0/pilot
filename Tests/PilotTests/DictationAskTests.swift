import Foundation
import PilotCore
import Synchronization
import Testing
@testable import Pilot

/// Rewrite by voice (dictation clean-up T13, T14) over PilotDictationTests' fakes and an AI that answers what the test says:
/// nothing here reaches a real one. The limit only ends a wait that never comes: in a full run the main thread is held
/// 70 s and more by the other suites, and these wait behind them (as AIChatAgentTests).
@MainActor
@Suite("Dictation ask", .timeLimit(.minutes(5)))
struct DictationAskTests {
    typealias Rig = PilotDictationTests.Rig

    /// An AI that answers `answer`; nil: it never does, until it is stopped. `meanwhile` happens while it works.
    final class Asked: Sendable {
        let answer: Result<String, QuickAI.Failure>?, notice: AIFallback.Notice?
        let meanwhile: @MainActor @Sendable () -> Void
        /// The jobs it got.
        let jobs = Mutex<[QuickAI.Job]>([])
        var texts: [String] { jobs.withLock { $0.map(\.text) } }
        var prompts: [String] { jobs.withLock { $0.map { $0.prompt(at: .current) } } }

        init(_ answer: Result<String, QuickAI.Failure>?, _ notice: AIFallback.Notice?, _ meanwhile: @escaping @MainActor @Sendable () -> Void) {
            self.answer = answer; self.notice = notice; self.meanwhile = meanwhile
        }

        func run(_ job: QuickAI.Job, _ tell: AIFallback.Tell) async throws(QuickAI.Failure) -> String {
            jobs.withLock { $0.append(job) }
            await meanwhile()
            guard let answer else {
                try? await Task.sleep(for: .seconds(600))
                throw .cancelled
            }
            if let notice { tell(notice) }
            return try answer.get()
        }

        func runner(_ tell: @escaping AIFallback.Tell) -> QuickAI.Runner {
            { job, _ throws(QuickAI.Failure) in try await self.run(job, tell) }
        }
    }

    /// `rig` with such an AI, called Claude.
    @discardableResult
    static func ai(_ rig: Rig, _ answer: Result<String, QuickAI.Failure>?, notice: AIFallback.Notice? = nil,
                   meanwhile: @escaping @MainActor @Sendable () -> Void = {}) -> Asked {
        let asked = Asked(answer, notice, meanwhile)
        rig.ai.runner = { tell in Result.success(asked.runner(tell)) }
        return asked
    }

    /// A take that ends with `line`, its helper gone as a real one is right after. `stopped`: what happens after the stop.
    static func take(_ rig: Rig, _ line: String, said: String = "as said", stopped: () throws -> Void = {}) throws {
        rig.pilot.toggle()
        rig.pilot.toggle()
        try stopped()
        rig.helper.last.heard(try #require(DictateLine(line)))
        rig.helper.last.heard(.text(said))
        rig.helper.last.ended(0)
    }

    static func until(_ done: @MainActor () -> Bool) async {
        while !done(), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)) }
    }

    /// A click on the last tip's button, counted as any click is.
    static func press(_ rig: Rig) {
        rig.last.touches?.clicks += 1
        rig.button?.run()
    }

    static let shorter = #"typed {"typed":"Move it to Friday, the hall is taken.","ask":{"kind":"rewrite","on":"take","wish":"shorter"}}"#

    @Test("Asked on this take, his words before the ask go to the AI, the pill says so and stays, and the answer is typed; Recent takes keeps his words")
    func answered() async throws {
        let rig = try Rig().onDisk(), asked = Self.ai(rig, .success("Move it to Friday.\n"))
        try Self.take(rig, Self.shorter, said: "Move it to Friday, the hall is taken. Rewrite what I just said, shorter.")
        #expect(rig.pilot.state == .writing && rig.shown.events.last == "working Rewriting with Claude… Stop and type your own words" && rig.pasted.isEmpty)
        await Self.until { rig.pilot.state == .idle }
        #expect(rig.pasted == ["Move it to Friday."] && rig.shown.events.last == "ended")
        #expect(asked.texts == ["Move it to Friday, the hall is taken."] && asked.prompts[0].hasSuffix("The request: shorter"))
        #expect(rig.takes.takes.first?.text == "Move it to Friday, the hall is taken. Rewrite what I just said, shorter.")

        let prompt = try Rig().onDisk(), askedPrompt = Self.ai(prompt, .success("Fix it."))
        try Self.take(prompt, #"typed {"typed":"it crashes, fix it","ask":{"kind":"prompt","on":"take"}}"#)
        #expect(prompt.shown.events.last == "working Writing a prompt with Claude… Stop and type your own words")
        await Self.until { prompt.pilot.state == .idle }
        #expect(prompt.pasted == ["Fix it."] && askedPrompt.prompts == [DictatedPrompt.prompt(nil)])
    }

    @Test("Any failure types his own words without the ask, and a tip gives the reason; no other AI is asked by itself",
          arguments: [(Result<String, QuickAI.Failure>.success(" \n"), DictationAsk.noAnswer),
                      (.failure(.failed("API Error: fetch failed\nmore")), "Claude Code failed (API Error: fetch failed)"), (.failure(.signedOut), "Claude Code is not signed in"),
                      (.failure(.failed("You've hit your usage limit")), "Claude Code failed (You've hit your usage limit)"),
                      (.failure(.bothFailed(.usage, first: .claudeCode, second: .codex, .timedOut)), "Claude Code is out of usage. Codex did not answer in time")])
    func failures(_ answer: Result<String, QuickAI.Failure>, _ reason: String) async throws {
        let rig = try Rig().onDisk()
        Self.ai(rig, answer)
        try Self.take(rig, Self.shorter)
        await Self.until { rig.pilot.state == .idle }
        #expect(rig.pasted == ["Move it to Friday, the hall is taken."] && rig.tips.last == "\(reason), so your own words are typed", "\(rig.tips)")
    }

    @Test("When the fallback answered, the tip says so, copied or typed")
    func fallback() async throws {
        let rig = try Rig().onDisk(), notice = AIFallback.Notice(answered: .codex, first: .claudeCode, reason: .usage)
        Self.ai(rig, .success("Friday."), notice: notice)
        try Self.take(rig, Self.shorter)
        await Self.until { rig.pilot.state == .idle }
        #expect(rig.pasted == ["Friday."] && rig.tips == ["\(notice.line) Your words are rewritten"])

        let copied = try Rig().onDisk()
        Self.ai(copied, .success("Friday."), notice: notice) { copied.front = 8 }
        try Self.take(copied, Self.shorter)
        await Self.until { copied.pilot.state == .idle }
        #expect(copied.copied == ["Friday."] && copied.tips == ["\(notice.line) Dictation copied: the app you spoke to is no longer in front"])

        let long = try Rig().onDisk()
        Self.ai(long, .success("Fix it.\n\nContext:\n- It crashes."), notice: notice)
        try await Self.typed(long, shares: false)
        try Self.take(long, Self.onLast)
        await Self.until { !long.tips.isEmpty }
        #expect(long.last.copied.count == 1 && long.tips.last?.hasPrefix("\(notice.line) Copied, not typed") == true, "\(long.tips)")
    }

    @Test("A take whose audio waits for the model, macOS having written it down, gets its turn once the AI is done or stopped")
    func keptAudio() async throws {
        for answer in [.success("Friday."), nil] as [Result<String, QuickAI.Failure>?] {
            let rig = try Rig().onDisk()
            Self.ai(rig, answer)
            try Self.take(rig, Self.shorter) { try Data("x".utf8).write(to: rig.base.appending(path: "take-\(rig.helper.last.run.pid).wav")) }
            #expect(rig.helper.started.count == 1, "none while the take is on")
            if answer == nil { rig.shown.cancel() }
            await Self.until { rig.pilot.state == .idle }
            #expect(rig.helper.started.count == 2 && rig.helper.last.arguments.first == "transcribe")
        }
    }

    @Test("After 30 seconds, at ✕ or Esc, and as the next take starts, the AI is stopped and his own words are typed, once")
    func stopped() async throws {
        let late = try Rig().onDisk()
        Self.ai(late, nil)
        try Self.take(late, Self.shorter)
        late.later.last?()
        #expect(late.pasted == ["Move it to Friday, the hall is taken."] && late.pilot.state == .idle)
        #expect(late.tips.last == "No answer in 30 seconds, so your own words are typed")

        let cancelled = try Rig().onDisk()
        Self.ai(cancelled, nil)
        var takesEscape: [Bool] = []
        cancelled.pilot.onLive = { takesEscape.append($0) }
        try Self.take(cancelled, Self.shorter)
        #expect(takesEscape == [true, false, true], "Esc is Pilot's again while the AI works")
        cancelled.shown.cancel()
        #expect(cancelled.pasted == ["Move it to Friday, the hall is taken."] && cancelled.pilot.state == .idle)
        #expect(takesEscape.last == false && !cancelled.shown.events.contains { $0.hasPrefix("recoverable") } && cancelled.shown.events.last == "ended")

        let next = try Rig().onDisk()
        Self.ai(next, nil)
        try Self.take(next, Self.shorter)
        #expect(next.pilot.toggle() && next.pasted == ["Move it to Friday, the hall is taken."])
        #expect(next.pilot.state == .starting && next.shown.events.last?.hasPrefix("started") == true && next.helper.started.count == 2)
    }

    @Test("Another app in front by the time it answers: copied, never typed there; a password field: neither, and nothing said into one goes to the AI")
    func elsewhere() async throws {
        let rig = try Rig().onDisk()
        Self.ai(rig, .success("Friday."))
        try Self.take(rig, Self.shorter)
        rig.front = 8
        await Self.until { rig.pilot.state == .idle }
        #expect(rig.pasted.isEmpty && rig.copied == ["Friday."])

        let field = try Rig().onDisk(), asked = Self.ai(field, .success("Friday."))
        field.secure = true
        try Self.take(field, Self.shorter)
        #expect(field.pilot.state == .idle && asked.texts.isEmpty && field.pasted.isEmpty && field.copied.isEmpty)
        field.secure = false
        try Self.take(field, Self.shorter)
        field.secure = true
        await Self.until { field.pilot.state == .idle }
        #expect(field.pasted.isEmpty && field.copied.isEmpty)
    }

    @Test("No AI set up, or Rewrite by voice off: his words are typed and nothing is asked; without an AI a tip says where to set one up")
    func noAI() throws {
        let rig = try Rig().onDisk()
        try Self.take(rig, Self.shorter)
        #expect(rig.pasted == ["Move it to Friday, the hall is taken."] && rig.tips == ["\(DictationAsk.noAI), so your own words are typed"] && rig.button?.title == "Set up" && rig.pilot.state == .idle)

        let elsewhere = try Rig().onDisk()
        try Self.take(elsewhere, Self.shorter) { elsewhere.front = 8 }
        #expect(elsewhere.copied == ["Move it to Friday, the hall is taken."] && elsewhere.pasted.isEmpty)
        #expect(elsewhere.tips == ["\(DictationAsk.noAI). Dictation copied: the app you spoke to is no longer in front"])

        let off = try Rig().onDisk()
        #expect(off.pilot.asksAI)
        off.pilot.asksAI = false
        off.pilot.toggle()
        off.pilot.toggle()
        let brief = try JSONDecoder().decode(DictateBrief.self, from: Data(try #require(off.helper.last.run.sent.first).utf8))
        #expect(!brief.askAI && off.defaults.object(forKey: PilotDictation.askAIKey) as? Bool == false)
    }

    @Test("What he copied stays out of what the AI gets: a mark stands for it, and an answer that lost the mark is no answer; Undo puts his words back with it")
    func clipboardMark() async throws {
        let line = #"typed {"typed":"the log says my clipboard, fix it","clipboard":[[13,12]],"ask":{"kind":"prompt","on":"take"}}"#
        #expect(DictateAnswer("👍 Fix [my clipboard].", marked: DictatedPrompt.clipboardMark) == DictateAnswer(typed: "👍 Fix my clipboard.", clipboard: [[7, 12]]))
        let rig = try Rig().onDisk(), asked = Self.ai(rig, .success("Fix [my clipboard]."))
        rig.hisCopy = .text("oops")
        try Self.take(rig, line)
        await Self.until { rig.button != nil }
        #expect(asked.texts == ["the log says [my clipboard], fix it"] && asked.prompts[0].contains("Keep [my clipboard] exactly"))
        #expect(rig.pasted == ["Fix oops."] && rig.last.field.value == "Fix oops.")
        await rig.last.settle()
        Self.press(rig)
        await Self.until { rig.last.field.value != "Fix oops." }
        #expect(rig.last.field.value == "the log says oops, fix it")

        let lost = try Rig().onDisk()
        Self.ai(lost, .success("Fix it."))
        lost.hisCopy = .text("oops")
        try Self.take(lost, line)
        await Self.until { lost.pilot.state == .idle }
        #expect(lost.pasted == ["the log says oops, fix it"] && lost.tips.last == "\(DictationAsk.leftOutClipboard), so your own words are typed")
    }

    // MARK: The last take and the selected text (T14)

    static let monday = "Meet at 3 on Monday.", friendlier = "Shall we meet at 3 on Monday?"
    static let onLast = #"typed {"typed":"Make my last sentence friendlier.","ask":{"kind":"rewrite","on":"last","wish":"friendlier"}}"#
    static let onSelection = #"typed {"typed":"Rewrite the selected text.","ask":{"kind":"rewrite","on":"selection"}}"#
    static let long = String(repeating: "We could meet on Monday at three. ", count: 20) + "Fine?"

    /// `words` typed by the take before, into an app that shares its text or one that shares none (Ghostex).
    static func typed(_ rig: Rig, _ words: String = monday, shares: Bool) async throws {
        rig.last.shares = shares
        try take(rig, "typed " + String(decoding: JSONEncoder().encode(DictateAnswer(typed: words)), as: UTF8.self))
        await rig.last.settle()
    }

    @Test("The last take is rewritten where it stands, in an app with text and in Ghostex, and Undo puts it back", arguments: [true, false])
    func lastTake(shares: Bool) async throws {
        let rig = try Rig().onDisk(), asked = Self.ai(rig, .success(Self.friendlier))
        try await Self.typed(rig, shares: shares)
        try Self.take(rig, Self.onLast)
        #expect(rig.shown.events.last == "working Rewriting with Claude… Stop and change nothing")
        await Self.until { rig.button != nil }
        #expect(asked.texts == [Self.monday] && rig.last.field.value == Self.friendlier && rig.pasted.count == 1 && rig.pilot.state == .idle)
        Self.press(rig)
        await Self.until { rig.last.field.value == Self.monday }
        #expect(rig.last.copied.isEmpty && rig.copied.isEmpty)
    }

    @Test("A long last take is rewritten in an app with text, and Undo puts it back; in Ghostex it stays and the new text is copied", arguments: [true, false])
    func longLastTake(shares: Bool) async throws {
        let rig = try Rig().onDisk()
        Self.ai(rig, .success(Self.friendlier))
        try await Self.typed(rig, Self.long, shares: shares)
        try Self.take(rig, Self.onLast)
        await Self.until { rig.tips.count == 1 }
        #expect(rig.last.field.value == (shares ? Self.friendlier : Self.long) && rig.last.copied == (shares ? [] : [Self.friendlier]), "\(rig.tips)")
        guard shares else { return }
        Self.press(rig)
        await Self.until { rig.last.field.value == Self.long }
        #expect(rig.last.copied.isEmpty)
    }

    enum Hand: CaseIterable { case edits, typesOnInGhostex, sendsInGhostex }

    @Test("Text that changed while the AI worked is left alone and the answer copied", arguments: Hand.allCases)
    func changedMeanwhile(_ hand: Hand) async throws {
        let rig = try Rig().onDisk(), app = rig.last
        Self.ai(rig, .success(Self.friendlier)) {
            switch hand {
            case .edits: app.field.value = "Meet at 5."
            case .typesOnInGhostex: app.hand(" ok")
            case .sendsInGhostex: app.press()
            }
        }
        try await Self.typed(rig, shares: hand == .edits)
        try Self.take(rig, Self.onLast)
        await Self.until { !rig.tips.isEmpty }
        #expect(!app.field.value.contains("Shall") && app.deletes == 0 && app.copied + rig.copied == [Self.friendlier], "\(rig.tips)")
    }

    @Test("Undo after this take was rewritten puts his own words there; in Ghostex, over three lines, they are copied", arguments: [true, false])
    func undoThisTake(shares: Bool) async throws {
        let rig = try Rig().onDisk(), prompt = "Fix it.\n\nContext:\n- It crashes.\n- Since today."
        rig.last.shares = shares
        Self.ai(rig, .success(prompt))
        try Self.take(rig, #"typed {"typed":"it crashes since today, fix it","ask":{"kind":"prompt","on":"take"}}"#)
        await Self.until { rig.button != nil }
        await rig.last.settle()
        #expect(rig.last.field.value == prompt)
        Self.press(rig)
        await Self.until { rig.tips.count == 2 }
        #expect(rig.last.field.value == (shares ? "it crashes since today, fix it" : prompt), "\(rig.tips)")
        #expect(rig.last.copied == (shares ? [] : ["it crashes since today, fix it"]))
    }

    @Test("Selected text is written over and Undo puts it back; one that moved is left alone and the answer copied")
    func selection() async throws {
        let record = SelectionEditTests.Record(), rig = try Rig().onDisk(), asked = Self.ai(rig, .success("The fox."))
        rig.ai.edit = SelectionEditTests().edit(record)
        try Self.take(rig, Self.onSelection)
        await Self.until { rig.button != nil }
        #expect(asked.texts == ["teh fox"] && record.pastes == ["The fox."] && rig.pasted.isEmpty && rig.copied.isEmpty)
        Self.press(rig)
        await Self.until { record.steps.last == "undo" }

        let moved = SelectionEditTests.Record(), other = try Rig().onDisk()
        Self.ai(other, .success("The fox.")) { moved.menuText = "something else" }
        other.ai.edit = SelectionEditTests().edit(moved)
        try Self.take(other, Self.onSelection)
        await Self.until { !other.tips.isEmpty }
        #expect(moved.pastes.isEmpty && moved.copied == ["The fox."] && other.pasted.isEmpty)
    }

    @Test("In Ghostex the selected text is read by ⌘C and the answer copied; with nothing selected his words are typed as said")
    func selectionInGhostex() async throws {
        let record = SelectionEditTests.Record(), rig = try Rig().onDisk(), asked = Self.ai(rig, .success("The fox."))
        rig.ai.edit = SelectionEditTests().edit(record)
        rig.ai.edit.world.menuCopy = { _ in .noCopy }
        rig.ai.pressCopy = { "teh fox" }
        try Self.take(rig, Self.onSelection)
        await Self.until { !rig.tips.isEmpty }
        #expect(asked.texts == ["teh fox"] && rig.copied == ["The fox."] && record.pastes.isEmpty && rig.pasted.isEmpty)

        let none = try Rig().onDisk(), unasked = Self.ai(none, .success("The fox."))
        try Self.take(none, Self.onSelection, said: "Rewrite the selected text.")
        await Self.until { !none.pasted.isEmpty }
        #expect(none.pasted == ["Rewrite the selected text."] && unasked.texts.isEmpty && none.tips.isEmpty && none.pilot.state == .idle)
    }

    @Test("A failure, ✕, and no AI set up leave the last take and the selection as they are, and type nothing")
    func untouched() async throws {
        for line in [Self.onLast, Self.onSelection] {
            for answer in [.failure(.timedOut), nil] as [Result<String, QuickAI.Failure>?] {
                let record = SelectionEditTests.Record(), rig = try Rig().onDisk()
                Self.ai(rig, answer)
                rig.ai.edit = SelectionEditTests().edit(record)
                try await Self.typed(rig, shares: true)
                try Self.take(rig, line)
                if answer == nil { rig.shown.cancel() }
                await Self.until { rig.pilot.state == .idle }
                #expect(rig.last.field.value == Self.monday && rig.pasted.count == 1 && record.pastes.isEmpty && rig.copied.isEmpty)
                #expect(rig.tips == (answer == nil ? [] : ["\(QuickAI.Failure.timedOut.title), so nothing was changed"]))
            }
            let none = try Rig().onDisk()
            try await Self.typed(none, shares: true)
            try Self.take(none, line)
            #expect(none.tips == ["\(DictationAsk.noAI), so nothing was changed"] && none.pasted.count == 1 && none.pilot.state == .idle)
        }
    }
}
