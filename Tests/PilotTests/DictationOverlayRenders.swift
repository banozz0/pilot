#if DEBUG
import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// Fixtures of the dictation overlay (Q239) that other suites draw; no panel opens.
@MainActor
enum DictationOverlayRenders {}

extension DictationOverlayRenders {
    /// A take shown in the top bar alone at `side`, `colour` its waveform's, fixture levels, every word revealed: what the
    /// top bar renders draw (Sven on build 9: left, centre or right).
    static func barTake(_ side: TopBarSide, colour: ColourChoice? = .theme, words: String? = nil) -> DictationOverlay {
        var steps: [@MainActor () -> Void] = []
        let o = DictationOverlay(after: { _, step in steps.append(step); return Watch {} }, shows: false,
                                 setup: { .init(showIn: .topBar, barSide: side, colour: colour, topBarShows: true) })
        o.started(microphone: nil, words: words != nil)
        o.levels([0, 0.05, 0.3, 0.7, 0.9, 0.6, 0.4, 0.8, 1, 0.5, 0.2, 0.35, 0.6, 0.3, 0.1, 0, 0.05, 0.2])
        if let words { o.words(words) }
        while !steps.isEmpty { steps.removeFirst()() }
        return o
    }
}

/// Offscreen renders of Rewrite by voice (dictation clean-up T15): its row with Claude picked and Codex behind it, with a key
/// and with no AI set up, and the pill, the words pill and the top bar while the AI works. Opt-in, in a moved home:
/// `CFFIXED_USER_HOME=<fresh dir> PILOT_RENDER_DIR=<fresh dir> swift test --filter DictationAskRenders`
extension SharedLook {
@MainActor
@Suite("Dictation ask renders")
struct DictationAskRenders {
    @Test("Rewrite by voice's row says who gets the words, and the pill says the AI is at work",
          .enabled(if: ClockRenders.env["PILOT_RENDER_DIR"] != nil && ClockRenders.env["CFFIXED_USER_HOME"] != nil))
    func render() async throws {
        let dir = try ClockRenders.dir("dictation-ask")
        testApp()
        let look = Look.shared, saved = (look.style, look.themeID, look.glass)
        look.glass = false
        defer { (look.style, look.themeID, look.glass) = saved }
        func ai(_ provider: AIProvider, _ status: AISettings.CLIStatus) async throws -> AISettings {
            let ai = AISettings(defaults: try #require(UserDefaults(suiteName: testSuite())), keys: AISettingsTests.FakeKeys(), http: AISettingsTests.NoNetwork())
            ai.provider = provider
            ai.checkCLI = { _ in status }
            await ai.refreshCLIs()
            return ai
        }
        let claude = try await ai(.claudeCode, .signedIn(path: "/usr/local/bin/claude"))
        claude.fallback = .codex
        let rows = [claude, try await ai(.claudeCode, .missing)]
        let pilot = try PilotDictationTests.Rig().onDisk().pilot
        func overlay(words: Bool) -> DictationOverlay {
            let o = DictationOverlay(after: { _, _ in Watch {} }, shows: false)
            o.started(microphone: nil, words: words)
            o.working(words ? "Writing a prompt with Claude…" : "Rewriting with Claude…", stop: "Stop and type your own words")
            return o
        }
        let bar = DictationOverlayRenders.barTake(.right, words: "it crashes")
        bar.working("Rewriting with Claude…", stop: "Stop and change nothing")
        for theme in ["tokyo-night", "porcelain"] {
            look.themeID = theme
            let view = VStack(alignment: .leading, spacing: 20) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, ai in
                    KitBlock(title: "Dictation", symbol: "waveform") { AskAIRow(pilot: pilot, ai: ai) }
                }
                DictationPill(overlay: overlay(words: false))
                DictationWordsPill(overlay: overlay(words: true))
                DictationBarItem(overlay: bar).frame(height: 24)
            }
            .frame(width: 720).padding(24).styled(.page(.voice), look: look).pilotTheme(look: look)
            let rep = try #require(snapshot(drawing: view))
            try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(theme).png"))
        }
    }
}
}

/// The overlay's model alone: no panel opens.
@MainActor
@Suite("Dictation overlay")
struct DictationOverlayTests {
    static let long = "Hola Alex, can you send me the notes from this morning's meeting about the launch plan, and then "
        + "book a table for four at the place near the harbour for Friday night"

    /// The overlay's timers, held until the test runs them.
    @MainActor
    final class Steps {
        var waiting: [@MainActor () -> Void] = []
        var delays: [TimeInterval] = []
        /// Seconds since the test began, the overlay's clock.
        var clock: TimeInterval = 0
        /// Runs the next one; false when none waits.
        @discardableResult
        func next() -> Bool {
            guard !waiting.isEmpty else { return false }
            waiting.removeFirst()()
            return true
        }
        func drain() { while next() {} }
    }

    static func stepped() -> (DictationOverlay, Steps) {
        let steps = Steps()
        let start = Date()
        return (DictationOverlay(after: { delay, step in steps.delays.append(delay); steps.waiting.append(step); return Watch {} },
                                 now: { start.addingTimeInterval(steps.clock) }, shows: false), steps)
    }

    @Test("Words come in one by one; a word keeps its place on screen when it is changed or others come before it; ✓ shows them all")
    func wordsStream() {
        let (o, steps) = Self.stepped()
        o.started(microphone: nil, words: true)
        o.words("Hola can")
        #expect(o.revealed == 1 && o.spoken.map(\.text) == ["Hola", "can"])
        steps.next()
        #expect(o.revealed == 2 && !steps.next())
        let first = o.spoken.map(\.id)

        o.words("Hola can you send")
        #expect(Array(o.spoken.map(\.id).prefix(2)) == first && o.revealed == 3, "kept words stay, the first new one shows at once")
        steps.drain()
        #expect(o.revealed == 4)

        // "send" is heard as "sent" and "so" comes in front: the same four views, "so" in place at once, "me" still to come.
        let before = o.spoken.map(\.id)
        o.words("so Hola can you sent me")
        #expect(o.shown.map(\.text) == ["so", "Hola", "can", "you", "sent", "me"] && Array(o.spoken.map(\.id)[1...4]) == before)
        o.writing()
        #expect(o.revealed == 6 && o.words == "so Hola can you sent me", "the take is over: all of it shows")
        o.ended()
        #expect(o.spoken.isEmpty && o.revealed == 0)

        // Whisper turbo's passes, 2.6 s apart: the next pass's 21 new words spread over 0.6 of that, not one lump.
        #expect(DictationOverlay.revealStep(waiting: 30, passGap: nil) == 0.03 && DictationOverlay.revealStep(waiting: 6, passGap: 2.6) == 0.15)
        let (paced, pacedSteps) = Self.stepped()
        paced.started(microphone: nil, words: true)
        paced.words("0")
        pacedSteps.clock += 1.9
        paced.words((0...21).map(String.init).joined(separator: " "))
        #expect(pacedSteps.delays.contains { abs($0 - 0.6 * 1.9 / 20) < 0.0001 }, "\(pacedSteps.delays)")
    }

    @Test("A pass that comes back with a word or two empties nothing; the next one counts")
    func slippedPass() {
        let (o, steps) = Self.stepped()
        o.started(microphone: nil, words: true)
        o.words("one two three four five six seven eight nine ten")
        steps.drain()
        o.words("I")
        #expect(o.shown.count == 10)
        o.words("one two")
        #expect(o.shown.map(\.text) == ["one", "two"], "twice in a row is what the model hears")
    }

    @Test("A word is corrected at once, goes back to a spelling it left only once two passes agree, and the newest one waits with its full stop")
    func settledWord() {
        let (o, steps) = Self.stepped()
        o.started(microphone: nil, words: true)
        func pass(_ words: String) -> String { o.words(words); steps.drain(); return o.words }
        #expect(pass("Okay, open the settings page.") == "Okay, open the settings page")
        #expect(pass("OK, open the settings page now") == "OK, open the settings page now", "no later pass may come: he pauses")
        #expect(pass("Okay, open the settings page now and") == "OK, open the settings page now and")
        #expect(pass("OK, open the settings page now and") == "OK, open the settings page now and")
        #expect(pass("Okay, open the settings page now and then") == "OK, open the settings page now and then")
        #expect(pass("Okay, open the settings page now and go") == "Okay, open the settings page now and go")
    }

    @Test("Words: the pill keeps one size however many words come, the newest in view, the oldest cut at the front")
    func wordsPillLayout() throws {
        testApp()
        func pill(_ words: String) -> DictationOverlay {
            let (o, steps) = Self.stepped()
            o.started(microphone: nil, words: true)
            o.words(words)
            steps.drain()
            return o
        }
        let short = try rendered(DictationWordsPill(overlay: pill("Hola")).pilotTheme())
        let long = try rendered(DictationWordsPill(overlay: pill(Self.long)).pilotTheme())
        let size = { (rep: NSBitmapImageRep) in CGSize(width: rep.pixelsWide / 2, height: rep.pixelsHigh / 2) }
        #expect(size(short) == CGSize(width: DictationWordsPill.width, height: DictationWordsPill.height) && size(long) == size(short),
                "\(size(short)) \(size(long))")
        let read = try recognisedText(in: long).map(\.text).joined(separator: " ")
        #expect(read.contains("Friday night") && !read.contains("Hola Alex"), "read: \(read)")
        // Waveform's pill stays the small one; words never reach it.
        let waveform = DictationOverlay(after: { _, _ in Watch {} }, shows: false)
        waveform.started(microphone: nil, words: false)
        waveform.words("Hola")
        #expect(!waveform.showsWords && waveform.words.isEmpty)
    }

    @Test("A new take keeps a cancelled take's Undo on offer; Undo hands back its words once and closes the toast")
    func recoverSurvivesNextTake() {
        let o = DictationOverlay(after: { _, _ in Watch {} }, shows: false)
        var recovered: [String] = []
        o.bind(cancel: {}, finish: {}, recover: { recovered.append($0) })
        o.recoverable("Lo que dije")
        o.started(microphone: "AB13X USB Audio (USB)", words: false)
        #expect(o.toast == .recover("Lo que dije") && o.phase == .listening)
        o.undo()
        o.undo()
        #expect(recovered == ["Lo que dije"] && o.toast == nil)
        o.started(microphone: "AB13X USB Audio (USB)", words: false)
        #expect(o.toast == .microphone("AB13X USB Audio (USB)"))
    }
}
/// Voice's dictation switches and its takes, one tidied, one that took itself back, one as said, in a dark and a light theme
/// (dictation clean-up T3): `CFFIXED_USER_HOME=<tmp> PILOT_RENDER_DIR=<tmp> swift test --filter DictationTidyRenders`
extension SharedLook {
@MainActor
@Suite("Dictation tidy renders")
struct DictationTidyRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment

    @Test("The switches, and takes with what was typed over what was said", .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil))
    func render() throws {
        testApp()
        let dir = URL(filePath: try #require(Self.env["PILOT_RENDER_DIR"])).appending(path: "dictation-tidy")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let look = Look.shared
        defer { look.themeID = PilotTheme.defaultID }
        let rig = PilotDictationTests.Rig(), at = Date(timeIntervalSince1970: 1_766_000_000)
        rig.takes.add(DictationTake(text: "Ship the notes page first.", at: at, seconds: 3, model: "Parakeet Ultra", app: "Notes"))
        rig.takes.add(DictationTake(text: "Never mind. Scratch that.", typed: "", at: at, seconds: 2, model: "Parakeet Ultra", app: "Notes"))
        rig.takes.add(DictationTake(text: "Um, send it Monday, no wait, Tuesday, to the the whole team, with my clipboard.",
                                    typed: "Send it Tuesday, to the whole team, with my clipboard.", at: at, seconds: 6, model: "Parakeet Ultra", app: "Mail"))
        for theme in ["tokyo-night", "folio"] {
            look.themeID = theme
            let view = VStack(spacing: 16) {
                KitBlock(title: "Dictation", symbol: "waveform") { DictationSwitchRows(pilot: rig.pilot) }
                DictationTakesBlock(takes: rig.takes, vocabulary: DictationVocabulary(file: rig.base.appending(path: "words.json")))
            }
            .padding(20).frame(width: 640)
            try #require(try rendered(view.styled(.page(.voice), look: look).pilotTheme(look: look).background(Theme.background)).representation(using: .png, properties: [:])).write(to: dir.appending(path: "\(theme).png"))
        }
    }
}
}
#endif
