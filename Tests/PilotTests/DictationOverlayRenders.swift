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

/// Offscreen renders of Dictation › Popup: its rows and preview for each pick, the bubble at one line, at two, over the
/// cursor's line and while the AI works, and the tiny wave at rest and pointed at, on a dark and a light ground.
/// `CFFIXED_USER_HOME=<fresh dir> PILOT_RENDER_DIR=<fresh dir> swift test --filter DictationPopupRenders`
extension SharedLook {
@MainActor
@Suite("Dictation popup renders")
struct DictationPopupRenders {
    @Test("The three popups, and the row that picks one",
          .enabled(if: ClockRenders.env["PILOT_RENDER_DIR"] != nil && ClockRenders.env["CFFIXED_USER_HOME"] != nil))
    func render() async throws {
        let dir = try ClockRenders.dir("dictation-popup")
        testApp()
        let look = Look.shared, saved = (look.style, look.themeID, look.glass)
        look.glass = false
        defer { (look.style, look.themeID, look.glass) = saved }
        func overlay(_ words: String, above: Bool = false, work: String? = nil) async -> DictationOverlay {
            var steps: [@MainActor () -> Void] = []
            let place = DictationCaret.Place(frame: CGRect(origin: .zero, size: DictationBubble.size), above: above)
            let o = DictationOverlay(after: { _, step in steps.append(step); return Watch {} }, shows: false, caret: { place }, setup: { .init(popup: .cursor) })
            o.started(microphone: nil, words: true)
            while o.popup != .cursor { await Task.yield() }
            o.levels([0, 0.05, 0.3, 0.7, 0.9, 0.6, 0.4, 0.8, 1, 0.5, 0.2, 0.35, 0.6, 0.3, 0.9, 0.5, 0.8, 0.4])
            if !words.isEmpty { o.words(words) }
            while !steps.isEmpty { steps.removeFirst()() }
            if let work { o.working(work, stop: "Stop") }
            return o
        }
        let short = await overlay("Can you send me the"), long = await overlay(DictationOverlayTests.long)
        let bubbles = [await overlay(""), short, long, await overlay(DictationOverlayTests.long, above: true),
                       await overlay("Hi", work: "Rewriting with Claude…")]
        let pilots = try PilotDictation.Popup.allCases.map { popup in
            let pilot = try PilotDictationTests.Rig().onDisk().pilot
            (pilot.popup, pilot.whileSpeaking) = (popup, .words)
            return pilot
        }
        for theme in ["tokyo-night", "porcelain"] {
            look.themeID = theme
            let view = HStack(alignment: .top, spacing: 24) {
                VStack(spacing: 16) { ForEach(pilots.indices, id: \.self) { DictationShowsBlock(dictation: pilots[$0]) } }.frame(width: 620)
                    .styled(.page(.voice), look: look)
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(bubbles.indices, id: \.self) { i in
                        // The cursor's line, and the bubble where it stands by it.
                        let above = bubbles[i].bubble?.above == true
                        VStack(alignment: .leading, spacing: 7) {
                            if above { DictationBubble(overlay: bubbles[i]) }
                            HStack(spacing: 0) { Text("Hi"); Rectangle().frame(width: 1.5, height: 15) }.font(.system(size: 13)).foregroundStyle(Theme.text)
                                .fixedSize().frame(width: DictationBubble.inset, alignment: .trailing)
                            if !above { DictationBubble(overlay: bubbles[i]) }
                        }
                    }
                    DictationTinyWave(overlay: short)
                    DictationTinyWave(overlay: short, pointed: true)
                    DictationPill(overlay: short)
                    DictationWordsPill(overlay: long)
                }
            }
            .padding(24).pilotTheme(look: look).background(Theme.background)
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

    @Test("What one pass loses and the next brings back stays where it is, or stands there again at once: no word fades in twice")
    func lostAndBack() {
        func take(_ passes: [String], then last: String) -> (before: [Int], after: [SpokenWord], words: String) {
            let (o, steps) = Self.stepped()
            o.started(microphone: nil, words: true)
            for pass in passes { o.words(pass); steps.drain() }
            let ids = o.shown.map(\.id), words = o.words
            o.words(last)
            return (ids, Array(o.shown), words)
        }
        // Five words and only "I" back; ten that lose their last three.
        let five = take(["I want to go home", "I"], then: "I want to go home")
        #expect(five.words == "I want to go home" && five.after.map(\.id) == five.before)
        let ten = "one two three four five six seven eight nine ten"
        let tail = take([ten, "one two three four five six seven"], then: ten)
        #expect(tail.words == ten && tail.after.map(\.id) == tail.before)
        // He speaks on while three are missing: they go, and are back at once with their own views.
        let middle = take([ten, "one two six seven eight nine ten eleven"], then: "one two three four five six seven eight nine ten eleven")
        #expect(middle.words == "one two six seven eight nine ten eleven")
        #expect(middle.after.map(\.id) == Array(1...11), "\(middle.after)")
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
        #expect(ocrReads(read, "Friday night", ignoringCase: false) && !ocrReads(read, "Hola Alex"), "read: \(read)")
        // Waveform's pill stays the small one; words never reach it.
        let waveform = DictationOverlay(after: { _, _ in Watch {} }, shows: false)
        waveform.started(microphone: nil, words: false)
        waveform.words("Hola")
        #expect(!waveform.showsWords && waveform.words.isEmpty)
    }

    @Test("In the bar the words follow While you speak; the bar alone or off never asks the popup, or only it")
    func popupWords() {
        typealias Setup = DictationOverlay.Setup
        #expect(!Setup(showIn: .topBar, popup: .cursor, words: false, topBarShows: true).showsWords)
        #expect(Setup(showIn: .topBar, popup: .tiny, topBarShows: true).showsWords && Setup(showIn: .both, popup: .tiny, topBarShows: true).showsWords)
        #expect(!Setup(showIn: .topBar, popup: .tiny).showsWords, "the bar is off: the tiny wave shows")
    }

    /// Asks for the text cursor's place, answered when the test says so.
    @MainActor
    final class Asked {
        var waiting: [CheckedContinuation<DictationCaret.Place?, Never>] = []
        func ask() async -> DictationCaret.Place? { await withCheckedContinuation { waiting.append($0) } }
        func answer(_ place: DictationCaret.Place?) async {
            for _ in 0..<10_000 where waiting.isEmpty { await Task.yield() }
            guard !waiting.isEmpty else { Issue.record("nobody asked"); return }
            waiting.removeFirst().resume(returning: place)
            for _ in 0..<20 { await Task.yield() }
        }
    }

    @Test("Beside cursor: nothing until the app says where its cursor is, then the bubble there; the pill for no answer or a late one, and never another take's")
    func besideCursor() async {
        let asked = Asked(), steps = Steps(), place = DictationCaret.Place(frame: CGRect(x: 100, y: 100, width: 316, height: 50))
        let o = DictationOverlay(after: { _, step in steps.waiting.append(step); return Watch {} }, shows: false,
                                 caret: asked.ask, setup: { .init(popup: .cursor, words: false) })
        o.started(microphone: nil, words: true)
        #expect(o.popup == nil && !o.atFoot)
        await asked.answer(place)
        #expect(o.popup == .cursor && o.bubble == place && !o.atFoot)
        o.ended()
        #expect(o.popup == nil && o.bubble == nil)

        o.started(microphone: nil, words: true)
        await asked.answer(nil)
        #expect(o.popup == .pill && o.showsWords, "no cursor: the pill, with the words")

        steps.waiting = []
        o.started(microphone: nil, words: true)
        steps.next()
        #expect(o.popup == .pill)
        await asked.answer(place)
        #expect(o.popup == .pill, "too late: what shows stays")

        o.started(microphone: nil, words: true)
        o.ended()
        o.started(microphone: nil, words: true)
        await asked.answer(place)
        #expect(o.popup == nil, "the answer to a take that is over")
        await asked.answer(nil)
        #expect(o.popup == .pill)
    }

    @Test("The bubble stands under the cursor's line, over it at the foot of its screen, and inside the edges; a rectangle no cursor has places nothing")
    func bubblePlace() {
        let screens = [CGRect(x: 0, y: 40, width: 1440, height: 836), CGRect(x: 1440, y: 0, width: 1920, height: 1080)]
        func place(_ x: CGFloat, _ y: CGFloat) -> DictationCaret.Place? {
            DictationCaret.place(CGRect(x: x, y: y, width: 0, height: 17), screens: screens)
        }
        #expect(place(600, 500) == .init(frame: CGRect(x: 588, y: 443, width: 316, height: 50)))
        #expect(place(600, 90) == .init(frame: CGRect(x: 588, y: 114, width: 316, height: 50), above: true))
        #expect(place(1430, 500)?.frame.maxX == 1432 && place(2, 500)?.frame.minX == 8 && place(1500, 500)?.frame.minX == 1488)
        #expect(place(600, 2000) == nil && place(-50, 500) == nil)

        #expect(DictationCaret.cursor(CGRect(x: 5, y: 5, width: 1, height: 17))?.minX == 5)
        #expect(DictationCaret.cursor(afterLetter: CGRect(x: 10, y: 5, width: 8, height: 17))?.minX == 18)
        for box in [CGRect(x: 0, y: 0, width: 400, height: 30), CGRect(x: 0, y: 900, width: 0, height: 0), CGRect(x: 0, y: 0, width: 0, height: 300)] {
            #expect(DictationCaret.cursor(box) == nil && DictationCaret.cursor(afterLetter: box) == nil)
        }
        #expect(DictationCaret.cursor(afterLetter: CGRect(x: 10, y: 5, width: 0, height: 17)) == nil, "a line break")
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
