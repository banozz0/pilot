import AVFoundation
import Clipboard
import Foundation
import Observation
import PilotCore
import Testing
@testable import Pilot

/// Pilot's own dictation (story 194) over a fake pilot-dictate: no test downloads a model, records or pastes for real.
@MainActor
@Suite("Pilot dictation")
struct PilotDictationTests {
    final class FakeRun: DictateRun {
        var finished = false, cancelled = false, sent: [String] = []
        /// No process has this number.
        let pid = pid_t.random(in: 90_000_000...99_999_999)
        func send(_ line: String) { if !finished { sent.append(line) } }
        func finish() { finished = true }
        func cancel() { cancelled = true }
    }

    /// Each start of the helper, with the callbacks the test plays the helper's lines into.
    final class FakeHelper: DictateHelper {
        struct Started {
            let arguments: [String]
            let heard: @MainActor (DictateLine) -> Void
            let ended: @MainActor (Int32) -> Void
            let run: FakeRun
        }
        var started: [Started] = []
        var missing = false

        func run(_ arguments: [String], heard: @escaping @MainActor (DictateLine) -> Void, ended: @escaping @MainActor (Int32) -> Void) -> DictateRun? {
            guard !missing else { return nil }
            let run = FakeRun()
            started.append(Started(arguments: arguments, heard: heard, ended: ended, run: run))
            return run
        }

        var last: Started { started[started.count - 1] }
    }

    /// What the pill and its toasts were told, in order, and the ✕, ✓ and Undo they would press.
    final class FakeShow: DictationShowing {
        var events: [String] = []
        var cancel: @MainActor () -> Void = {}, finish: @MainActor () -> Void = {}, recover: @MainActor (String) -> Void = { _ in }
        func bind(cancel: @escaping @MainActor () -> Void, finish: @escaping @MainActor () -> Void, recover: @escaping @MainActor (String) -> Void) {
            self.cancel = cancel; self.finish = finish; self.recover = recover
        }
        func started(microphone: String?, words: Bool) { events.append("started \(microphone ?? "?")\(words ? " words" : "")") }
        func levels(_ levels: [Double]) { events.append("levels \(levels)") }
        func words(_ words: String) { events.append("words \(words)") }
        func writing() { events.append("writing") }
        func working(_ line: String, stop: String) { events.append("working \(line) \(stop)") }
        func ended() { events.append("ended") }
        func recoverable(_ text: String) { events.append("recoverable \(text)") }
    }

    /// What was asked of the media and the pauses still waiting for their answer.
    final class FakeMedia: MediaControlling {
        var asked: [String] = []
        var answers: [@MainActor (Bool) -> Void] = []
        func pauseIfPlaying(_ done: @escaping @MainActor (Bool) -> Void) { asked.append("pause"); answers.append(done) }
        func play() { asked.append("play") }
    }

    /// A PilotDictation over fakes: its Speech folder fresh in /tmp, the microphone granted, the front app 7. `model` is
    /// Whisper large-v3 turbo's.
    @MainActor
    final class Rig {
        let helper = FakeHelper()
        let base = FileManager.default.temporaryDirectory.appending(path: "speech-\(UUID().uuidString)")
        let defaults = UserDefaults(suiteName: testSuite())!
        var grant = AVAuthorizationStatus.authorized
        var pasted: [String] = [], copied: [String] = [], tips: [String] = []
        /// What each paste leaves on the clipboard after; nil: his own copy.
        var kept: [String?] = []
        /// What he copied last and its number; how often it was put back over a take.
        var hisCopy = PasteBack.Words.nothing, copyID = 1, uncovered = 0
        var front: pid_t = 7
        var secure = false
        /// None is set up unless a test says so, and nothing is selected: never the AI or the apps on this Mac.
        var ai = DictationAsk.World(name: { "Claude" }, runner: { _ in .failure(.missing) }, edit: {
            let record = SelectionEditTests.Record()
            record.menuText = nil
            return SelectionEditTests().edit(record)
        }(), pressCopy: { nil })
        var microphoneConnected = true
        /// What the one volume was told: a take has other sound down.
        var holdsSound = false
        var later: [@MainActor () -> Void] = []
        var cancelledTimers = 0
        let shown = FakeShow()
        /// The app in front, for the last take.
        lazy var last = FakeApp { self.front } secure: { self.secure }
        /// The last tip's button.
        var button: HUD.TipAction?
        let media = FakeMedia()
        lazy var models = SpeechModels(base: base, helper: helper, defaults: defaults)
        var model: SpeechModel { models.model(.whisperTurbo) }
        var folder: URL { model.folder }
        lazy var microphone = MicrophoneGrant(read: { self.grant }, request: { false })
        lazy var takes = DictationTakes(file: base.appending(path: "takes.json"))
        lazy var pilot = PilotDictation(models: models, takes: takes, helper: helper, microphone: microphone, defaults: defaults,
                                        paste: { self.pasted.append($0); self.kept.append($1); self.last.typeIn($0, 0) },
                                        copy: { self.copied.append($0) },
                                        clipboard: HisClipboard(id: { self.copyID }, words: { $0 == nil || $0 == self.copyID ? self.hisCopy : .changed },
                                                                uncover: { self.uncovered += 1 }),
                                        frontApp: { self.front }, secureInput: { self.secure },
                                        tell: { text, _, action in self.tips.append(text); self.button = action },
                                        after: { _, then in self.later.append(then); return Watch { self.cancelledTimers += 1 } },
                                        ai: ai, show: shown, media: MediaPause(media: media), last: DictationLastTake(world: last.world), holdsSound: { self.holdsSound = $0 }, microphoneName: { "AB13X USB Audio (USB)" },
                                        hasMicrophone: { self.microphoneConnected })

        /// A model as the helper leaves it once downloaded and prepared; before `models` is first read, it is on disk
        /// from the start.
        @discardableResult
        func onDisk(_ choice: SpeechChoice = .whisperTurbo) throws -> Rig {
            let folder = base.appending(path: choice.rawValue)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(choice.helperName.utf8).write(to: folder.appending(path: SpeechModel.readyFile))
            return self
        }
    }

    @Test("The helper's lines read back; anything else is ignored")
    func lines() {
        #expect(DictateLine("listening") == .listening && DictateLine("preparing") == .preparing && DictateLine("prepared") == .prepared)
        #expect(DictateLine("standin en") == .standIn("en") && DictateLine("standin") == nil && DictateLine("macos") == .byMacOS)
        #expect(DictateLine("progress 0.42") == .progress(0.42))
        #expect(DictateLine(#"text "Hola, \"Sven\"\nbye""#) == .text("Hola, \"Sven\"\nbye"))
        #expect(DictateLine("error microphone") == .error("microphone"))
        #expect(DictateLine("error no input device") == .error("no input device") && DictateLine("input lost") == .inputLost && DictateLine("input x") == nil)
        #expect(DictateLine("progress lots") == nil && DictateLine("[WhisperKit] loading") == nil && DictateLine("text unquoted") == nil)
        #expect(DictateLine("done") == nil)
        #expect(DictateLine(#"partial "Hola, ma""#) == .partial("Hola, ma") && DictateLine("partial unquoted") == nil)
        #expect(DictateLine("level 0.12 0.40 1.00 0.00") == .levels([0.12, 0.4, 1, 0]) && DictateLine("level") == nil && DictateLine("level x") == nil)
    }

    @Test("Without a model on disk a press says where to download and starts nothing; with one it listens")
    func engineSelection() throws {
        let bare = Rig()
        #expect(bare.pilot.toggle() == false && bare.helper.started.isEmpty)
        #expect(bare.tips == ["Download a speech model first, in Voice › Dictation"])

        let ready = try Rig().onDisk()
        ready.model.prepareInBackground()
        let prepare = ready.helper.last
        #expect(prepare.arguments == ["prepare", ready.folder.path])
        #expect(ready.pilot.toggle() && ready.helper.last.arguments == ["listen", ready.folder.path])
        #expect(!prepare.run.cancelled && ready.model.isReady, "a take leaves the background prepare to finish, its helper waits for that compile")
        // A folder holding another model's name is not this one: not on disk.
        try Data("whisperkit/large-v2".utf8).write(to: ready.folder.appending(path: SpeechModel.readyFile))
        #expect(!SpeechModel.onDisk(ready.folder, .whisperTurbo))
    }

    @Test("Download: progress, then preparing, then ready once the helper wrote ready; a failure keeps its reason; cancel and remove")
    func download() throws {
        let rig = Rig(), model = rig.model
        #expect(model.state == .absent)
        model.download()
        #expect(rig.helper.last.arguments == ["download", rig.folder.path, "whisperkit/large-v3-v20240930_turbo_632MB"])
        #expect(model.state == .downloading(0))
        rig.helper.last.heard(.progress(0.5))
        #expect(model.state == .downloading(0.5))
        rig.helper.last.heard(.preparing)
        #expect(model.state == .preparing)
        _ = try rig.onDisk()
        rig.helper.last.ended(0)
        #expect(model.state == .ready && model.isReady)

        model.remove()
        #expect(model.state == .absent && !FileManager.default.fileExists(atPath: rig.folder.path))

        model.download()
        rig.helper.last.heard(.error("offline"))
        rig.helper.last.ended(1)
        #expect(model.state == .failed("offline"))

        model.download()
        let cancelled = rig.helper.last
        model.cancel()
        cancelled.ended(15)
        #expect(cancelled.run.cancelled && model.state == .absent, "a cancel is not a failure")
        // Download again before the cancelled run's exit arrives: that late exit leaves the new download alone.
        model.download()
        cancelled.heard(.error("killed"))
        cancelled.ended(15)
        rig.helper.last.heard(.progress(0.3))
        #expect(model.state == .downloading(0.3))
        model.cancel()

        rig.helper.missing = true
        model.download()
        #expect(model.state == .failed("The speech helper is missing from this build of Pilot."))
    }

    @Test("A take: listening lights up, the press again ends it, Whisper's text is pasted into the app in front; a press while it is written down starts the next, the last typed into its own app when it comes, and a helper that quits says so")
    func take() throws {
        let rig = try Rig().onDisk(), pilot = rig.pilot
        #expect(pilot.toggle() && pilot.state == .starting && !pilot.isListening)
        rig.helper.last.heard(.listening)
        #expect(pilot.isListening)
        #expect(pilot.toggle() && rig.helper.last.run.finished && pilot.state == .writing && !pilot.isListening)
        rig.helper.last.heard(.loaded)
        rig.helper.last.heard(.text("Hola, mañana a las tres."))
        rig.helper.last.ended(0)
        #expect(rig.pasted == ["Hola, mañana a las tres."] && pilot.state == .idle)
        // Loaded meanwhile: the slow-model tip's timer is cancelled, and would show nothing anyway.
        #expect(rig.cancelledTimers == 1)
        rig.later.forEach { $0() }
        #expect(rig.tips.isEmpty)

        // Pressed again while the take is written down (Sven, 2026-10-23: refused with "Still writing down the last take").
        rig.later = []
        pilot.toggle()
        pilot.toggle()
        let first = rig.helper.last
        rig.front = 9
        #expect(pilot.toggle() && rig.helper.started.count == 3 && pilot.state == .starting)
        #expect(rig.tips == ["Listening. Your last words are typed as soon as they are ready"])
        first.heard(.loaded)
        first.heard(.text("Primero"))
        first.ended(0)
        #expect(rig.pasted.count == 1 && rig.copied == ["Primero"], "spoken to app 7, typed only there")
        #expect(pilot.state == .starting && rig.shown.events.last == "started AB13X USB Audio (USB)")
        // The first take's slow-model tip shows nothing now it is in the background.
        rig.later.forEach { $0() }
        #expect(rig.tips.last == "Your words are copied, because you switched to another app")
        rig.helper.last.heard(.listening)
        pilot.toggle()
        rig.helper.last.ended(9)
        #expect(rig.tips.last == "Dictation stopped because its helper quit (exit 9). Press again to dictate." && pilot.state == .idle)
        // No microphone for the next one: the press says so and the written-down pill goes with it.
        pilot.toggle()
        pilot.toggle()
        rig.microphoneConnected = false
        #expect(!pilot.toggle() && pilot.state == .idle && rig.shown.events.last == "ended")
    }

    @Test("The pill: shown with the microphone's name as a take starts, its waveform fed, ✓ ends the take and types it as a press does")
    func pillFinish() throws {
        let rig = try Rig().onDisk(), pilot = rig.pilot
        #expect(pilot.toggle())
        rig.helper.last.heard(.listening)
        rig.helper.last.heard(.levels([0.1, 0.5]))
        rig.shown.finish()
        #expect(rig.helper.last.run.finished && !rig.helper.last.run.cancelled && pilot.state == .writing)
        rig.shown.finish()
        rig.helper.last.heard(.text("Hola"))
        rig.helper.last.ended(0)
        #expect(rig.pasted == ["Hola"])
        #expect(rig.shown.events == ["started AB13X USB Audio (USB)", "levels [0.1, 0.5]", "writing", "ended"])
    }

    @Test("✕ hands the take's words to the recover toast instead of typing them; Undo types them into the app in front now")
    func cancelRecovers() throws {
        let rig = try Rig().onDisk(), pilot = rig.pilot
        pilot.toggle()
        rig.helper.last.heard(.listening)
        rig.shown.cancel()
        // Written down, not dropped: the helper's stdin closes as for ✓.
        #expect(rig.helper.last.run.finished && !rig.helper.last.run.cancelled)
        #expect(rig.shown.events == ["started AB13X USB Audio (USB)", "writing", "ended"])
        // The slow-model tip's timer is stopped: no "your words will follow" for words that will not be typed.
        #expect(rig.cancelledTimers == 1)
        rig.helper.last.heard(.text("Lo que dije"))
        rig.helper.last.ended(0)
        #expect(rig.pasted.isEmpty && rig.tips.isEmpty)
        #expect(rig.shown.events.last == "recoverable Lo que dije")
        rig.front = 9
        rig.shown.recover("Lo que dije")
        #expect(rig.pasted == ["Lo que dije"] && rig.copied.isEmpty)
    }

    @Test("✕ while the take is written down keeps it too and frees the next press at once; a cancelled take with no words offers nothing; the next take types again")
    func cancelWhileWriting() throws {
        let rig = try Rig().onDisk(), pilot = rig.pilot
        pilot.toggle()
        pilot.toggle()
        let first = rig.helper.last
        // Its model compiling again for minutes (Sven, 2026-10-23): Pilot is idle at once, and a press starts the next take.
        rig.shown.cancel()
        #expect(pilot.state == .idle && !first.run.cancelled)
        #expect(pilot.toggle() && rig.helper.started.count == 2 && rig.tips.isEmpty)
        first.heard(.text(""))
        first.ended(0)
        #expect(rig.tips.isEmpty && !rig.shown.events.contains { $0.hasPrefix("recoverable") })
        #expect(pilot.state == .starting && rig.shown.events.last == "started AB13X USB Audio (USB)", "the first take's end leaves the next one's pill")
        pilot.toggle()
        rig.helper.last.heard(.text("Otra vez"))
        #expect(rig.pasted == ["Otra vez"])
    }

    @Test("Held: the press starts, the release ends; a model still compiling after the release says so")
    func held() throws {
        let rig = try Rig().onDisk(), pilot = rig.pilot
        pilot.hold(true)
        rig.helper.last.heard(.listening)
        pilot.hold(true)
        #expect(rig.helper.started.count == 1, "a repeat press starts nothing more")
        pilot.hold(false)
        #expect(rig.helper.last.run.finished)
        rig.later.forEach { $0() }
        #expect(rig.tips == ["Whisper large-v3 turbo is still getting ready, which can take a few minutes. Your recording is safe, and your words will follow."])
    }

    @Test("A compile macOS purged, its folders left empty, no longer counts as prepared")
    func purgedCompile() throws {
        let cache = FileManager.default.temporaryDirectory.appending(path: "e5-\(UUID().uuidString)")
        let bundle = cache.appending(path: "0DA4/12A2.bundle/H16G.bundle")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        for name in ["H16G.e5", "model.anehash"] { try Data("x".utf8).write(to: bundle.appending(path: name)) }
        #expect(BundledDictateHelper.compiled(in: cache) == 2)
        // Core ML marks each file purgeable, so a full disk takes the files and leaves the folders (2026-12-23).
        try FileManager.default.removeItem(at: bundle.appending(path: "H16G.e5"))
        #expect(BundledDictateHelper.compiled(in: cache) == 1)
    }

    @Test("A press while the model is not ready says so at the start, macOS writes the take down, and the model writes it again into Recent takes")
    func standIn() throws {
        let rig = try Rig().onDisk(), pilot = rig.pilot
        let take = notReady(rig)
        #expect(rig.tips == ["Listening. Whisper large-v3 turbo is still getting ready, so macOS writes down your words this time, in English."])
        #expect(rig.helper.last.arguments == ["prepare", rig.folder.path] && pilot.isListening)
        pilot.toggle()
        take.heard(.byMacOS)
        // A long take still written down 4 s after the stop: macOS has it, so no alert about the model.
        rig.later.forEach { $0() }
        // The audio its helper leaves.
        let audio = rig.base.appending(path: "take-\(take.run.pid).wav")
        try Data("x".utf8).write(to: audio)
        take.heard(.text("Hello"))
        take.ended(0)
        #expect(rig.pasted == ["Hello"] && rig.tips.count == 1)
        let again = rig.helper.last
        #expect(again.arguments.first == "transcribe" && again.arguments.last?.hasSuffix("/take-\(take.run.pid).wav") == true)
        again.heard(.text("Hello, hola"))
        #expect(rig.pasted == ["Hello"], "the model's version is never typed")
        #expect(Set(rig.takes.takes.map { "\($0.model ?? "") | \($0.text)" }) == ["macOS | Hello", "Whisper large-v3 turbo | Hello, hola"])
    }

    @Test("A model that comes up by the stop after all writes the take, and Recent takes names it")
    func modelUpByTheStop() throws {
        let rig = try Rig().onDisk()
        let take = notReady(rig)
        rig.pilot.toggle()
        take.heard(.loaded)
        take.heard(.text("Hello"))
        #expect(rig.takes.takes.map(\.model) == ["Whisper large-v3 turbo"])
    }

    @Test("Words macOS wrote with a password field in front leave nothing behind, their audio neither")
    func standInPassword() throws {
        let rig = try Rig().onDisk()
        let take = notReady(rig), audio = rig.base.appending(path: "take-\(take.run.pid).wav")
        rig.pilot.toggle()
        try Data("x".utf8).write(to: audio)
        take.heard(.byMacOS)
        rig.secure = true
        take.heard(.text("Hello"))
        take.ended(0)
        #expect(!FileManager.default.fileExists(atPath: audio.path) && rig.takes.takes.isEmpty)
        #expect(!rig.helper.started.contains { $0.arguments.first == "transcribe" })
    }

    @Test("Kept takes: macOS's text keeps its name, the audio goes to the model one at a time and never while a take is on, a retry that died goes")
    func keptTakes() throws {
        let rig = try Rig().onDisk(), files = FileManager.default
        for name in ["take-99999991.macos.txt", "take-99999991.wav", "take-99999992.wav"] {
            try Data("Hello".utf8).write(to: rig.base.appending(path: name))
        }
        let audio = { try files.contentsOfDirectory(atPath: rig.base.path).filter { $0.hasSuffix(".wav") } }
        rig.pilot.collectKept(audio: true)
        #expect(rig.takes.takes.map(\.model) == ["macOS"] && rig.helper.started.count == 1)
        rig.pilot.collectKept(audio: true)
        #expect(rig.helper.started.count == 1, "one at a time")
        // The helper takes the WAV under its own number, then dies: that one is not tried again.
        let first = rig.helper.last
        try files.moveItem(atPath: try #require(first.arguments.last), toPath: rig.base.appending(path: "take-\(first.run.pid).wav").path)
        // A take pressed meanwhile: the next retry waits for its end.
        rig.pilot.toggle()
        first.ended(9)
        #expect(try rig.helper.started.count == 2 && audio().count == 1)
        rig.helper.last.ended(0)
        #expect(rig.helper.last.arguments.first == "transcribe" && rig.helper.started.count == 3)
        rig.helper.last.ended(1)
        #expect(try rig.helper.started.count == 3 && audio().isEmpty)
    }

    /// SpeechUpkeep over the rig's fakes, no key on anything unless `keys` says so.
    @Observable @MainActor
    final class Upkeep {
        var off: Set<SpeechUpkeep.Tool> = []
        var keys: Set<SpeechUpkeep.Tool> = []
        let time = SetupKeepAwakeTests.FakeTime()
        let speech: SpeechUpkeep
        init(_ rig: Rig, keys: Set<SpeechUpkeep.Tool> = []) {
            weak var me: Upkeep?
            let time = time
            speech = SpeechUpkeep(models: rig.models, kokoro: KokoroModel(base: rig.base, helper: rig.helper), takes: rig.takes, defaults: rig.defaults,
                                  isOff: { me?.off.contains($0) == true }, hasKey: { me?.keys.contains($0) == true }, now: { time.now }, repeating: time.after)
            me = self
            self.keys = keys
            speech.start()
        }
        var hasTimer: Bool { !time.timers.isEmpty }
    }

    @Test("A model on disk that nothing uses has no timer and no prepare; a key, a take or a download starts them (extras-page T1)")
    func upkeepOnlyInUse() async throws {
        let unused = try Rig().onDisk(), idle = Upkeep(unused)
        await idle.speech.look()
        #expect(!idle.hasTimer && idle.speech.looksAfter.isEmpty && unused.helper.started.isEmpty)
        // Its first take: looked after from here on, and nothing prepared beside the take, which loads the model itself.
        idle.speech.used(.dictation)
        #expect(idle.hasTimer && idle.speech.looksAfter == [.dictation] && unused.helper.started.isEmpty)

        let keyed = try Rig().onDisk(), daily = Upkeep(keyed, keys: [.dictation])
        await daily.speech.look()
        #expect(daily.hasTimer && keyed.helper.last.arguments == ["prepare", keyed.folder.path])
        // Off in Tools › Extras, its bind still there.
        daily.off = [.dictation]
        for _ in 0..<50 where daily.hasTimer { await Task.yield() }
        #expect(!daily.hasTimer && daily.speech.looksAfter.isEmpty)

        let bare = Rig(), fresh = Upkeep(bare)
        bare.model.download()
        try bare.onDisk()
        bare.helper.last.ended(0)
        for _ in 0..<50 where !fresh.hasTimer { await Task.yield() }
        #expect(fresh.speech.looksAfter == [.dictation])
    }

    @Test("Dictation from the menu keeps its model ready for a week after the last take, an older install's take included")
    func upkeepForAWeek() async throws {
        for (days, kept) in [(6.0, true), (8.0, false)] {
            let rig = try Rig().onDisk()
            rig.takes.add(DictationTake(text: "Hello", at: Date(timeIntervalSince1970: 1_000_000 - days * 86400)))
            #expect(Upkeep(rig).hasTimer == kept)
        }
        let rig = try Rig().onDisk(), upkeep = Upkeep(rig)
        upkeep.speech.used(.dictation)
        upkeep.time.pass(SpeechUpkeep.week + 1)
        #expect(!upkeep.hasTimer && upkeep.speech.looksAfter.isEmpty)
    }

    /// A press whose model is not ready: its take, macOS standing in.
    private func notReady(_ rig: Rig) -> FakeHelper.Started {
        rig.pilot.toggle()
        let take = rig.helper.last
        take.heard(.listening)
        take.heard(.standIn("en"))
        return take
    }

    @Test("The helper is told the switches before its take ends, and what it says to type is typed; both texts are kept, and an older takes file loads")
    func tidied() throws {
        let rig = try Rig().onDisk(), pilot = rig.pilot
        #expect(pilot.cleansUp && pilot.fixesByVoice)
        pilot.toggle()
        pilot.toggle()
        let brief = try JSONDecoder().decode(DictateBrief.self, from: Data(try #require(rig.helper.last.run.sent.first).utf8))
        #expect(brief == DictateBrief(last: nil, cleanUp: true, fixByVoice: true) && rig.helper.last.run.sent.count == 1)
        rig.helper.last.heard(try #require(DictateLine(#"typed {"typed":"4"}"#)))
        rig.helper.last.heard(.text("2, my bad, 4"))
        rig.helper.last.ended(0)
        #expect(rig.pasted == ["4"] && rig.takes.takes.map(\.text) == ["2, my bad, 4"] && rig.takes.takes.map(\.typed) == ["4"])

        pilot.cleansUp = false
        pilot.fixesByVoice = false
        #expect(rig.defaults.object(forKey: PilotDictation.cleanUpKey) as? Bool == false)
        pilot.toggle()
        pilot.toggle()
        #expect(try JSONDecoder().decode(DictateBrief.self, from: Data(rig.helper.last.run.sent[0].utf8)) == DictateBrief(last: "4", cleanUp: false, fixByVoice: false))
        rig.helper.last.heard(.text("2, my bad, 4"))
        #expect(rig.pasted == ["4", "2, my bad, 4"] && rig.takes.takes[0].typed == nil)

        let old = rig.base.appending(path: "old.json")
        try Data(#"[{"text":"Hola","at":"2026-12-01T10:00:00Z","id":"7E0C2E0A-3B5C-4F0E-9E57-0E6E8C7B1A11"}]"#.utf8).write(to: old)
        #expect(DictationTakes(file: old).takes.map(\.text) == ["Hola"])
    }

    /// A take whose helper marks "my clipboard" in `typed`.
    private func clipboardTake(_ rig: Rig, _ typed: String, meanwhile: () -> Void = {}) {
        rig.pilot.toggle()
        rig.pilot.toggle()
        meanwhile()
        var places: [[Int]] = [], from = typed.startIndex
        while let found = typed.range(of: "my clipboard", range: from..<typed.endIndex) {
            let at = NSRange(found, in: typed)
            places.append([at.location, at.length])
            from = found.upperBound
        }
        rig.helper.last.heard(.typed(DictateAnswer(typed: typed, clipboard: places)))
        rig.helper.last.heard(.text(typed))
        rig.helper.last.ended(0)
    }

    @Test("My clipboard: what he copied is typed in its place, at every place; Recent takes, the helper and a later take never get it")
    func clipboardFilled() async throws {
        let rig = try Rig().onDisk()
        rig.hisCopy = .text("https://example.com/a?b=1")
        rig.pilot.copiesText = true
        clipboardTake(rig, "É: open my clipboard, then close my clipboard.")
        #expect(rig.pasted == ["É: open https://example.com/a?b=1, then close https://example.com/a?b=1."] && rig.kept == [rig.pasted[0]])
        #expect(rig.takes.takes.map(\.text) == ["É: open my clipboard, then close my clipboard."] && rig.takes.takes[0].typed == nil)
        let kept = try String(contentsOf: rig.takes.file, encoding: .utf8)
        #expect(!kept.contains("example.com") && !rig.tips.contains { $0.contains("example.com") })
        #expect(rig.pilot.last.current?.hasClipboard == true)
        // The next take's helper is told of no last take rather than of one with his copy in it.
        rig.pilot.toggle()
        rig.pilot.toggle()
        let brief = try #require(rig.helper.last.run.sent.first)
        #expect(!brief.contains("example.com") && !brief.contains("last"))
    }

    @Test("My clipboard, not typed: a picture, too long, private, nothing copied, or copied since the take ended: the words stay as said, the tip says why, and ⌘V pastes his own copy")
    func clipboardRefused() throws {
        let rig = try Rig().onDisk()
        rig.pilot.copiesText = true
        let said = "Paste my clipboard."
        let cases: [(PasteBack.Words, String, Int)] = [
            (.picture, "Your clipboard is a picture. Press ⌘V to paste it.", 1),
            (.tooLong(48_200), "Your clipboard is too long to type: 48,200 characters. Press ⌘V to paste it.", 2),
            (.isPrivate, "What you copied looks private, so it isn't typed.", 2),
            (.nothing, "You haven't copied any text since Pilot started, so there is nothing to type for “my clipboard”.", 2),
        ]
        for (words, tip, uncovered) in cases {
            rig.hisCopy = words
            rig.pilot.last.drop()
            clipboardTake(rig, said)
            #expect(rig.pasted.last == said && rig.kept.last == .some(nil) && rig.tips.last == tip && rig.uncovered == uncovered, "\(tip)")
        }
        rig.hisCopy = .text("newer")
        rig.pilot.last.drop()
        clipboardTake(rig, said) { rig.copyID = 2 }
        #expect(rig.pasted.last == said && rig.tips.last == "You copied something else since you spoke. Press ⌘V to paste it.")
        #expect(rig.pasted.count == 5 && !rig.pasted.contains { $0.contains("newer") })
    }

    @Test("My clipboard is not read for a password field; ✕ shows the words as said, and Undo then types what he had copied")
    func clipboardGuards() throws {
        let rig = try Rig().onDisk()
        rig.hisCopy = .text("made-up copy")
        clipboardTake(rig, "Paste my clipboard.") { rig.secure = true }
        #expect(rig.pasted.isEmpty && rig.copied.isEmpty && rig.tips.last == "Nothing was typed, because you're in a password field")
        rig.secure = false
        clipboardTake(rig, "Paste my clipboard.") { rig.front = 8 }
        #expect(rig.pasted.isEmpty && rig.copied == ["Paste made-up copy."])
        rig.front = 7
        rig.pilot.toggle()
        let take = rig.helper.last
        rig.shown.cancel()
        take.heard(.typed(DictateAnswer(typed: "Paste my clipboard.", clipboard: [[6, 12]])))
        take.heard(.text("Paste my clipboard."))
        #expect(rig.shown.events.last == "recoverable Paste my clipboard." && rig.pasted.isEmpty)
        rig.shown.recover("Paste my clipboard.")
        #expect(rig.pasted == ["Paste made-up copy."])
    }

    @Test("Never typed into a password field or another app than the one spoken to; no words, nothing pasted")
    func guards() throws {
        let rig = try Rig().onDisk(), pilot = rig.pilot
        func take(_ text: String, change: () -> Void = {}) {
            pilot.toggle()
            rig.helper.last.heard(.listening)
            pilot.toggle()
            change()
            rig.helper.last.heard(.text(text))
            rig.helper.last.ended(0)
        }
        take("secret") { rig.secure = true }
        rig.secure = false
        take("moved") { rig.front = 8 }
        rig.front = 7
        take("")
        #expect(rig.pasted.isEmpty && rig.copied == ["moved"])
        #expect(rig.tips == ["Nothing was typed, because you're in a password field", "Your words are copied, because you switched to another app",
                             "No words heard"])
    }

    @Test("The microphone: never asked, macOS asks and nothing starts; denied, the tip opens the Privacy pane; the helper's own no too")
    func microphone() throws {
        let rig = try Rig().onDisk(), pilot = rig.pilot
        rig.grant = .notDetermined
        #expect(!pilot.toggle() && rig.helper.started.isEmpty)
        rig.grant = .denied
        #expect(!pilot.toggle() && rig.helper.started.isEmpty)
        #expect(rig.tips == ["Allow the microphone for Pilot, then press again", "Pilot can't listen, because Microphone is off for it"])
        rig.grant = .authorized
        pilot.toggle()
        rig.helper.last.heard(.error("microphone"))
        rig.helper.last.ended(3)
        #expect(rig.tips.last == "Pilot can't listen, because Microphone is off for it" && pilot.state == .idle)
    }

    @Test("No microphone: a press says so and starts nothing, the light stays off; the helper's own no too; one gone mid-take types the take so far")
    func noMicrophone() throws {
        let rig = try Rig().onDisk(), pilot = rig.pilot
        rig.microphoneConnected = false
        #expect(!pilot.toggle() && rig.helper.started.isEmpty && pilot.state == .idle && !pilot.isListening)
        pilot.hold(true)
        pilot.hold(false)
        #expect(rig.helper.started.isEmpty && rig.shown.events.isEmpty)
        #expect(rig.tips == ["No microphone connected", "No microphone connected"])
        rig.microphoneConnected = true
        pilot.toggle()
        rig.helper.last.heard(.error("no input device"))
        rig.helper.last.ended(4)
        #expect(rig.tips.last == "No microphone connected" && pilot.state == .idle && !pilot.isListening)
        pilot.toggle()
        rig.helper.last.heard(.listening)
        rig.helper.last.heard(.inputLost)
        #expect(rig.helper.last.run.finished && pilot.state == .writing && !pilot.isListening)
        rig.helper.last.heard(.text("Hasta aquí"))
        rig.helper.last.ended(0)
        #expect(rig.pasted == ["Hasta aquí"] && pilot.state == .idle)
    }

    @Test("Status lights' privacy light follows Pilot's own listening")
    func statusLight() throws {
        let rig = try Rig().onDisk()
        let lights = StatusLightsTests.Fakes().lights(pilotListening: { rig.pilot.isListening })
        #expect(lights.lights.isEmpty)
        rig.pilot.toggle()
        rig.helper.last.heard(.listening)
        #expect(lights.lights.map(\.title) == ["Pilot dictation"])
        rig.pilot.toggle()
        #expect(lights.lights.isEmpty)
    }

    @Test("Each model downloads into its own folder by the name the helper reads; the first one on disk becomes the pick, a later one does not take it")
    func choices() throws {
        let rig = Rig(), models = rig.models
        #expect(models.active == nil && models.pick == nil)
        #expect(SpeechChoice.offered.map(\.helperName) == ["fluidaudio/ultra", "whisperkit/large-v3-v20240930_turbo_632MB", "whisperkit/small_216MB"])
        models.model(.whisperSmall).download()
        #expect(rig.helper.last.arguments == ["download", rig.base.appending(path: "whisperSmall").path, "whisperkit/small_216MB"])
        try rig.onDisk(.whisperSmall)
        rig.helper.last.ended(0)
        #expect(models.pick == .whisperSmall && models.active?.choice == .whisperSmall)
        #expect(rig.defaults.string(forKey: SpeechModels.key) == "whisperSmall")

        models.model(.parakeetUltra).download()
        try rig.onDisk(.parakeetUltra)
        rig.helper.last.ended(0)
        #expect(models.active?.choice == .whisperSmall, "a later download never swaps the model in use")
        models.pick = .parakeetUltra
        rig.pilot.toggle()
        #expect(rig.helper.last.arguments == ["listen", rig.base.appending(path: "parakeetUltra").path])
        rig.helper.last.ended(0)

        models.remove(.parakeetUltra)
        #expect(models.pick == .whisperSmall && !FileManager.default.fileExists(atPath: rig.base.appending(path: "parakeetUltra").path))
        #expect(models.model(.whisperSmall).isReady, "removing one leaves the others")
    }

    @Test("While you speak at Words: the helper is asked for partials, they reach the pill, and only the take's text is typed")
    func words() throws {
        let rig = try Rig().onDisk(), pilot = rig.pilot
        #expect(pilot.whileSpeaking == .waveform, "Waveform until Sven picks Words")
        pilot.toggle()
        #expect(rig.helper.last.arguments == ["listen", rig.folder.path], "Waveform asks the helper for no partials")
        rig.helper.last.heard(.partial("ignored"))
        rig.helper.last.ended(0)

        pilot.whileSpeaking = .words
        #expect(rig.defaults.string(forKey: PilotDictation.whileSpeakingKey) == "words")
        pilot.toggle()
        #expect(rig.helper.last.arguments == ["listen", rig.folder.path, "--words"])
        rig.helper.last.heard(.listening)
        rig.helper.last.heard(.partial("Hola"))
        rig.helper.last.heard(.partial("Hola, mañana"))
        pilot.toggle()
        rig.helper.last.heard(.text("Hola, mañana a las tres."))
        rig.helper.last.ended(0)
        #expect(rig.pasted == ["Hola, mañana a las tres."])
        #expect(rig.shown.events.suffix(5) == ["started AB13X USB Audio (USB) words", "words Hola", "words Hola, mañana", "writing", "ended"],
                "\(rig.shown.events)")
        // A fresh PilotDictation over the same defaults reads the pick back.
        let again = PilotDictation(models: rig.models, helper: rig.helper, microphone: rig.microphone, defaults: rig.defaults,
                                   paste: { _, _ in }, copy: { _ in }, show: FakeShow())
        #expect(again.whileSpeaking == .words)
    }

    @Test("Popup: the pill until he picks another; beside the cursor always asks the helper for words, the tiny wave never")
    func popup() throws {
        let rig = try Rig().onDisk(), pilot = rig.pilot
        #expect(pilot.popup == .pill)
        func asksWords(_ popup: PilotDictation.Popup, _ speaking: PilotDictation.WhileSpeaking) -> Bool {
            (pilot.popup, pilot.whileSpeaking) = (popup, speaking)
            pilot.toggle()
            defer { rig.helper.last.ended(0) }
            return rig.helper.last.arguments.contains("--words")
        }
        #expect(asksWords(.pill, .words) && !asksWords(.pill, .waveform))
        #expect(asksWords(.cursor, .waveform) && !asksWords(.tiny, .words))
        #expect(rig.defaults.string(forKey: PilotDictation.popupKey) == "tiny")
    }

    @Test("Copy to clipboard: off by default, so the paste puts the user's copy back as before; on, the words stay; the moved-app fallback copies either way")
    func copyToClipboard() throws {
        let rig = try Rig().onDisk(), pilot = rig.pilot
        func take(_ text: String, change: () -> Void = {}) {
            pilot.toggle()
            rig.helper.last.heard(.listening)
            pilot.toggle()
            change()
            rig.helper.last.heard(.text(text))
            rig.helper.last.ended(0)
        }
        #expect(!pilot.copiesText)
        take("uno")
        pilot.copiesText = true
        #expect(rig.defaults.bool(forKey: PilotDictation.copyKey))
        take("dos")
        #expect(rig.pasted == ["uno", " dos"] && rig.kept == [nil, "dos"] && rig.copied.isEmpty)
        // The recover toast's Undo types through the same paste, so it follows the setting too.
        rig.shown.recover("tres")
        #expect(rig.kept.last == "tres")
        pilot.copiesText = false
        take("cuatro") { rig.front = 8 }
        #expect(rig.copied == ["cuatro"] && rig.pasted.count == 3, "the app moved: copied though the setting is off")
    }

    @Test("Other sound: left alone unless picked; a helper that died has the next one put it back, and so does Pilot's start, only when something was left")
    func otherSound() throws {
        let rig = try Rig().onDisk(), pilot = rig.pilot
        #expect(pilot.otherSound == .leave)
        pilot.toggle()
        #expect(rig.helper.last.arguments == ["listen", rig.folder.path])
        rig.helper.last.ended(9)
        pilot.soundBack()
        #expect(rig.helper.started.count == 1 && !rig.holdsSound, "nothing was left down")

        pilot.otherSound = .mute
        #expect(rig.defaults.string(forKey: PilotDictation.otherSoundKey) == "mute")
        pilot.toggle()
        let take = rig.helper.last
        #expect(take.arguments == ["listen", rig.folder.path, "--sound", "mute"] && rig.holdsSound)
        try Data("[]".utf8).write(to: rig.base.appending(path: PilotDictation.soundFile))
        take.ended(9)
        #expect(rig.helper.last.arguments == ["sound-back", rig.base.path])
        pilot.soundBack()
        #expect(rig.helper.started.count == 3 && rig.holdsSound, "one at a time, and still down")
        rig.helper.last.ended(0)
        #expect(!rig.holdsSound)
        pilot.soundBack()
        #expect(rig.helper.last.arguments == ["sound-back", rig.base.path] && rig.helper.started.count == 4)
    }

    @Test("Pause media: off, a take leaves the media alone; on, it pauses what plays and plays it again once the microphone stops, only if it paused it")
    func pauseMedia() throws {
        let rig = try Rig().onDisk(), pilot = rig.pilot
        #expect(!pilot.pausesMedia)
        pilot.toggle()
        pilot.toggle()
        rig.helper.last.ended(0)
        #expect(rig.media.asked.isEmpty)

        pilot.pausesMedia = true
        #expect(rig.defaults.bool(forKey: PilotDictation.pauseMediaKey))
        pilot.toggle()
        rig.media.answers.removeFirst()(true)
        #expect(rig.media.asked == ["pause"])
        pilot.toggle()
        #expect(rig.media.asked == ["pause"], "not while the microphone records the take's tail")
        rig.later.forEach { $0() }
        rig.later = []
        #expect(rig.media.asked == ["pause", "play"], "played again once the microphone stops, not after it is typed")
        rig.helper.last.ended(0)
        #expect(rig.media.asked == ["pause", "play"], "once")

        // Nothing was playing: nothing to play after.
        rig.media.asked = []
        pilot.toggle()
        rig.media.answers.removeFirst()(false)
        pilot.toggle()
        rig.helper.last.ended(0)
        #expect(rig.media.asked == ["pause"])

        // The take ends before the pause answered: it plays again once the answer says it paused.
        rig.media.asked = []
        pilot.toggle()
        pilot.toggle()
        rig.helper.last.ended(0)
        rig.media.answers.removeFirst()(true)
        #expect(rig.media.asked == ["pause", "play"])

        // A take that fails as it starts plays it again too.
        rig.media.asked = []
        pilot.toggle()
        rig.media.answers.removeFirst()(true)
        rig.helper.last.heard(.error("microphone"))
        rig.helper.last.ended(3)
        #expect(rig.media.asked == ["pause", "play"])
    }

    enum Ending: CaseIterable { case stopped, cancelled, crashed, quit, askedAI, lastTake, byMacOS }

    @Test("However a take ends, what it paused plays again, once: before the AI answers, and while macOS or the model still writes", arguments: Ending.allCases)
    func playsAgain(_ ending: Ending) throws {
        let rig = try Rig().onDisk()
        DictationAskTests.ai(rig, nil)
        let pilot = rig.pilot
        pilot.pausesMedia = true
        pilot.toggle()
        rig.media.answers.removeFirst()(true)
        let helper = rig.helper.last
        helper.heard(.listening)
        func ends(_ lines: DictateLine...) {
            pilot.toggle()
            lines.forEach(helper.heard)
            helper.ended(0)
        }
        switch ending {
        case .stopped: ends(.text("Hello"))
        case .cancelled: pilot.cancel()
        case .crashed: helper.ended(9)
        case .quit:
            pilot.toggle()
            helper.ended(9)
        case .askedAI:
            ends(try #require(DictateLine(DictationAskTests.shorter)), .text("as said"))
            #expect(pilot.asking != nil)
        case .lastTake: ends(try #require(DictateLine(#"typed {"typed":"Scratch that.","change":""}"#)), .text("Scratch that."))
        case .byMacOS:
            pilot.toggle()
            helper.heard(.byMacOS)
        }
        rig.later.forEach { $0() }
        #expect(rig.media.asked == ["pause", "play"])
        if pilot.asking != nil { pilot.cancel() }
    }

    @Test("Build 53's single Whisper in Speech itself moves into its own folder, named for the helper, its prepared stamp gone")
    func movesBuild53Model() throws {
        let rig = Rig(), files = FileManager.default
        try files.createDirectory(at: rig.base.appending(path: "models/argmaxinc"), withIntermediateDirectories: true)
        try Data("large-v3-v20240930_turbo_632MB".utf8).write(to: rig.base.appending(path: "ready"))
        try Data("abc".utf8).write(to: rig.base.appending(path: "prepared"))
        #expect(rig.models.active?.choice == .whisperTurbo && rig.models.pick == .whisperTurbo)
        let folder = rig.base.appending(path: "whisperTurbo")
        #expect(files.fileExists(atPath: folder.appending(path: "models/argmaxinc").path))
        #expect(try String(contentsOf: folder.appending(path: "ready"), encoding: .utf8) == "whisperkit/large-v3-v20240930_turbo_632MB")
        #expect(!files.fileExists(atPath: rig.base.appending(path: "ready").path) && !files.fileExists(atPath: rig.base.appending(path: "prepared").path))
    }
}
