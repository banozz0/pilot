@testable import Dictate
import Testing

/// Whisper reading a whole take as "I" (2026-12-24: 22 s of speech, 3 late stops in 12), on made-up reads: no model.
@Suite("Lost takes")
struct LostTakeTests {
    typealias Read = WhisperTranscriber.Read
    typealias Live = LiveWordsTests
    static let lost = Read(text: "I", tokens: 1, sure: -2.7), whole = Read(text: "Write a short plan", tokens: 80, sure: -0.1)

    /// What a window is typed as, and how many times it was read again; a read not in `then` fails.
    static func read(_ first: Read, _ voiced: Double, then: [Read?]) async throws -> (text: String, again: Int) {
        var count = 0
        let read = try await WhisperTranscriber.best(first, voiced) { _ in
            count += 1
            guard count <= then.count, let read = then[count - 1] else { throw Dictate.DictateError.notRead }
            return read
        }
        return (read.text, count)
    }

    @Test("A read with far too few words for its sound is read again, once more when that is no better")
    func readAgain() async throws {
        #expect(try await Self.read(Self.lost, 17, then: [Self.whole]) == ("Write a short plan", 1))
        for bad in [Read(text: "And the next time", tokens: 40, sure: -2.7), Read(text: "I use Claude, I use Claude,", tokens: 220, sure: -.infinity),
                    Read(text: "I use Claude, Codex, Ghostex", tokens: 9, sure: -0.3),
                    Read(text: "I use Claude, and I use Codex", tokens: 90, sure: -0.3, echo: true), nil] {
            #expect(try await Self.read(Self.lost, 17, then: [bad, Self.whole]) == ("Write a short plan", 2))
        }
    }

    @Test("A long read Whisper only guessed gives way to a sure, whole one, and stays without one")
    func guess() async throws {
        let guess = Read(text: "I use Claude, and I use Claude", tokens: 128, sure: -0.4, guess: true)
        #expect(try await Self.read(guess, 17, then: [Self.whole]) == ("Write a short plan", 1))
        #expect(try await Self.read(guess, 17, then: [Read(text: "On Sunday", tokens: 40, sure: -0.4), nil]) == (guess.text, 2))
    }

    @Test("A short answer is read once, and noise types no line Whisper makes up")
    func shortAnswer() async throws {
        #expect(try await Self.read(Read(text: "I'm", tokens: 2, sure: -0.6), 0.4, then: []) == ("I'm", 0))
        let thanks = Read(text: "Thank you for watching.", tokens: 5, sure: -0.5)
        #expect(try await Self.read(Read(text: "Hm", tokens: 1, sure: -2), 2, then: [thanks, thanks]) == ("Hm", 2))
        // A TV talks on after it.
        let talk = Read(text: "Yes! Right now it opens with an empty list", tokens: 30, sure: -0.2)
        #expect(try await Self.read(Read(text: "Yes.", tokens: 2, sure: -0.3), 6, then: [talk]) == ("Yes.", 1))
        #expect(try await Self.read(Read(text: "Yes", tokens: 1, sure: -0.3), 6, then: [talk]) == (talk.text, 1))
    }

    /// What is typed for `text` once the live `passes` showed their words: the first over `start` seconds of voice with a
    /// pause before each, after `silent` seconds without any, one second more for each after it.
    static func typed(_ text: String, silent: Double = 0, start: Int = 1, passes: [Pass]) async throws -> String {
        let model = Live.Scripted(passes), recording = Recording(keepsRecent: true)
        let second = Live.sound(0.3, loud: 0) + Live.sound(1, loud: 0.2)
        recording.add(Live.sound(silent, loud: 0))
        for _ in 0..<start { recording.add(second) }
        let live = Task { await Dictate.partials(Task { model }, recording) { _ in } }
        for pass in 1...passes.count {
            await Live.until { model.reads.count == pass }
            if pass < passes.count { recording.add(second) }
        }
        try? await Task.sleep(for: .milliseconds(100))
        live.cancel()
        return try await Dictate.text(of: recording.samples(from: 0), by: Live.Scripted([Pass(text: text)]), nil, shown: live.value.shown)
    }

    @Test("Words already shown are typed when the take comes back as next to nothing, however many live passes lost them too")
    func shownWords() async throws {
        let shown = "Write a short plan for the weekend trip and send it to the others", most = "Write a short plan for the trip and send it"
        let lost = Pass(text: "I", doubted: true)
        #expect(try await Self.typed("I", passes: [Pass(text: "Write a"), Pass(text: shown), lost, lost]) == shown)
        #expect(try await Self.typed(most, passes: [Pass(text: "Write a"), Pass(text: shown)]) == most)
        // Over 20 s the first part is written down for good.
        #expect(try await Self.typed("I", start: 17, passes: [Pass(text: shown), Pass(text: "on Friday")]) == shown + " on Friday")
    }

    @Test("Words shown over a cough or music never win over a real short answer")
    func shownNoise() async throws {
        let line = "I use Claude, Codex, Ghostex, Hermes, Pilot, Obsidian and Easy CD."
        #expect(try await Self.typed("Yes.", passes: [Pass(text: line)]) == "Yes.")
        #expect(try await Self.typed("Yes.", passes: [Pass(text: "Mm"), Pass(text: line, doubted: true)]) == "Yes.")
        #expect(try await Self.typed("Yes.", passes: [Pass(text: "Mm"), Pass(text: "Thank you for watching.")]) == "Yes.")
        // After a silence over 20 s, none of it left to read.
        #expect(try await Self.typed("Yes.", silent: 21, passes: [Pass(text: line)]) == "Yes.")
        // Made up in a part written down for good, before the answer.
        #expect(try await Self.typed("Yes.", start: 17, passes: [Pass(text: line, doubted: true), Pass(text: "Yes.")]) == "Yes.")
    }

    @Test("A quiet voice counts as voice, a long pause with breathing in it as none")
    func quietVoice() {
        /// Half seconds of `loud` with as much of a quiet room between them.
        func bursts(_ loud: Float) -> [Float] { (0..<10).flatMap { _ in Live.sound(0.5, loud: loud) + Live.sound(0.5, loud: 0.0008) } }
        // A sine's loudness is its height over the root of 2: words at -38 dB between softer ones at -43 dB, then breathing at -48 dB.
        #expect(Dictate.voiced(bursts(0.018) + bursts(0.01)) > 8)
        #expect(Dictate.voiced(Live.sound(0.2, loud: 0.2) + bursts(0.0056)) == 0)
    }
}
