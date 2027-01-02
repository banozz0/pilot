import AppKit
import AVFoundation
import Carbon.HIToolbox
import Clipboard
import OSLog
import PilotCore

private let whisperLog = Logger(subsystem: "dev.banozz.pilot", category: "dictation")

/// One line pilot-dictate prints (Helpers/pilot-dictate, its main.swift says when each comes).
enum DictateLine: Equatable {
    case listening, preparing, loaded, prepared
    /// The model is not ready, so macOS's own speech recognition stands in for it, in the language of this code.
    case standIn(String)
    /// macOS writes the take down now: the text that follows is its own, unless `preparing` comes first. Its audio
    /// stays beside the models, for the model to write down too.
    case byMacOS
    /// The microphone went away mid-take; the take so far follows as text.
    case inputLost
    case progress(Double)
    /// How loud the microphone was, a few readings 0 to 1 per buffer: the pill's waveform.
    case levels([Double])
    /// The words so far, while the pill shows words: never typed.
    case partial(String)
    /// What to type for the take, just before its text.
    case typed(DictateAnswer)
    case text(String)
    /// "Hey Pilot, mark up" was said (TalkMarkupVoice).
    case phrase
    case error(String)

    init?(_ line: String) {
        let word = line.prefix { $0 != " " }, rest = String(line.dropFirst(word.count + 1))
        switch word {
        case "listening": self = .listening
        case "preparing": self = .preparing
        case "standin": guard !rest.isEmpty else { return nil }; self = .standIn(rest)
        case "macos": self = .byMacOS
        case "loaded": self = .loaded
        case "prepared": self = .prepared
        case "input": guard rest == "lost" else { return nil }; self = .inputLost
        case "progress": guard let fraction = Double(rest) else { return nil }; self = .progress(fraction)
        case "level":
            let levels = rest.split(separator: " ").compactMap { Double($0) }
            guard !levels.isEmpty else { return nil }
            self = .levels(levels)
        case "partial": guard let words = try? JSONDecoder().decode(String.self, from: Data(rest.utf8)) else { return nil }; self = .partial(words)
        case "typed": guard let answer = try? JSONDecoder().decode(DictateAnswer.self, from: Data(rest.utf8)) else { return nil }; self = .typed(answer)
        case "text": guard let text = try? JSONDecoder().decode(String.self, from: Data(rest.utf8)) else { return nil }; self = .text(text)
        case "heard": self = .phrase
        case "error": self = .error(rest)
        default: return nil
        }
    }
}

/// What pilot-dictate makes of a take's words (its rules: Helpers/pilot-dictate, CleanUp).
struct DictateAnswer: Codable, Equatable {
    /// The words to type, the replacements made. For a command on the last take, and an ask on it or on the selection, they
    /// are the words as said, for when they are typed after all.
    var typed: String
    /// A command on the last take: that take's whole new text, "" to drop it.
    var change: String?
    /// Where "my clipboard" stands in `typed` and means what he copied: UTF-16 offset and length, in order.
    var clipboard: [[Int]]?
    var ask: Ask?

    /// An ask for the AI: `kind` rewrite or prompt, `on` take, last or selection, `wish` how he wants it.
    struct Ask: Codable, Equatable {
        var kind: String, on: String, wish: String?
        static let prompt = "prompt", take = "take", last = "last"
    }

    /// The words with `text` at every "my clipboard".
    func filled(with text: String) -> String {
        let filled = NSMutableString(string: typed)
        for place in (clipboard ?? []).reversed() where place.count == 2 && place[0] >= 0 && place[1] >= 0 && place[0] + place[1] <= filled.length {
            filled.replaceCharacters(in: NSRange(location: place[0], length: place[1]), with: text)
        }
        return filled as String
    }
}

/// What he copied last himself, for "my clipboard" in a take: read only for a take that says it, never handed to the helper,
/// Recent takes, the log or an AI.
@MainActor struct HisClipboard {
    /// Names the copy, to tell a newer one.
    var id: () -> Int = { PasteBack.id(on: .general) }
    /// The copy `id` named, or the newest for nil.
    var words: (_ id: Int?) -> PasteBack.Words = { PasteBack.words(on: .general, id: $0) }
    /// That copy back on the clipboard where a take covers it.
    var uncover: () -> Void = { PasteBack.uncover(on: .general) }
}

/// What pilot-dictate is told on its stdin before a take ends, one JSON line: the last take as it stands in the field, and
/// the switches. Never an argument: other programs read those.
struct DictateBrief: Codable, Equatable {
    var last: String?
    var cleanUp: Bool, fixByVoice: Bool
    /// Asks for the AI are heard, and leave the words they were said with; false, they are typed as said.
    var askAI = true
}

/// A pilot-dictate at work: `send` puts a line on its stdin, `finish` closes its stdin (a take ends and is written down), `cancel` stops it.
@MainActor
protocol DictateRun: AnyObject {
    var pid: pid_t { get }
    func send(_ line: String)
    func finish()
    func cancel()
}

/// Starts pilot-dictate; the tests pass a fake, so none downloads, records or loads a model.
@MainActor
protocol DictateHelper {
    /// Nil, logged, when the helper is not in the bundle (swift run, the tests) or does not start. Lines and the exit
    /// reach the main actor in the order the helper printed them.
    func run(_ arguments: [String], heard: @escaping @MainActor (DictateLine) -> Void, ended: @escaping @MainActor (Int32) -> Void) -> DictateRun?
    /// Whether this helper already prepared the model in `folder` on this macOS, read without starting it.
    func prepared(_ folder: URL) async -> Bool
}

extension DictateHelper {
    /// Cannot tell: the prepare runs and the helper decides.
    func prepared(_ folder: URL) async -> Bool { false }
}

/// Contents/Helpers/pilot-dictate, built from Helpers/pilot-dictate by Scripts/build-app.sh.
struct BundledDictateHelper: DictateHelper {
    static let path = Bundle.main.bundleURL.appending(path: "Contents/Helpers/pilot-dictate").path

    func run(_ arguments: [String], heard: @escaping @MainActor (DictateLine) -> Void, ended: @escaping @MainActor (Int32) -> Void) -> DictateRun? {
        guard FileManager.default.isExecutableFile(atPath: Self.path) else {
            whisperLog.error("pilot-dictate is not in the bundle")
            return nil
        }
        let command = arguments.first ?? ""
        do {
            let session = try ChildProcess.Session(Self.path, arguments, lines: { line in
                guard let parsed = DictateLine(line) else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { heard(parsed) } }
            }, ended: { status, stderr in
                if status != 0 { whisperLog.error("pilot-dictate \(command, privacy: .public) exited \(status): \(stderr, privacy: .public)") }
                DispatchQueue.main.async { MainActor.assumeIsolated { ended(status) } }
            })
            whisperLog.notice("pilot-dictate \(command, privacy: .public) started, pid \(session.pid)")
            return Run(session: session)
        } catch {
            whisperLog.error("pilot-dictate: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Whether this helper already prepared the model in `folder` on this macOS, read off the main thread without
    /// starting it, so a launch spawns no prepare that would find nothing to do (lean audit 2026-11-05: two 12.5 MiB
    /// children a launch). The helper's own rule, Dictate.isPrepared in Helpers/pilot-dictate: the folder's `prepared`
    /// stamp names this helper's code signature and this macOS build, and every file of that compile is still in Core
    /// ML's cache. In doubt, false, and the helper decides as before.
    func prepared(_ folder: URL) async -> Bool {
        let helper = URL(filePath: Self.path)
        return await Task.detached(priority: .utility) { Self.stamped(folder, helper: helper) }.value
    }

    nonisolated private static func stamped(_ folder: URL, helper: URL) -> Bool {
        var code: SecStaticCode?, info: CFDictionary?
        guard SecStaticCodeCreateWithPath(helper as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, [], &info) == errSecSuccess,
              let hash = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data,
              let os = SystemReader.sysctlString("kern.osversion"),
              let written = try? String(contentsOf: folder.appending(path: "prepared"), encoding: .utf8) else { return false }
        let stamp = hash.map { String(format: "%02x", $0) }.joined() + " " + os
        guard written.hasPrefix(stamp + " "), let parts = Int(written.dropFirst(stamp.count + 1)), parts > 0 else { return false }
        return compiled(in: folder.appending(path: "Library/Caches/pilot-dictate/com.apple.e5rt.e5bundlecache/\(os)")) >= parts
    }

    /// The compile's files in `cache`, Core ML's folder for this macOS build: Dictate.compiled in Helpers/pilot-dictate.
    /// Files, never folders: a full disk takes the files and leaves every folder (2026-12-23). A `.tmp.<pid>` bundle is a
    /// compile cut off.
    nonisolated static func compiled(in cache: URL) -> Int {
        let items = FileManager.default.enumerator(atPath: cache.path)
        var compiled = 0
        while let item = items?.nextObject() as? String {
            if item.contains(".tmp.") { items?.skipDescendants() }
            else if items?.fileAttributes?[.type] as? FileAttributeType == .typeRegular { compiled += 1 }
        }
        return compiled
    }

    final class Run: DictateRun {
        let session: ChildProcess.Session
        init(session: ChildProcess.Session) { self.session = session }
        var pid: pid_t { session.pid }
        func send(_ line: String) { session.send(Data((line + "\n").utf8)) }
        func finish() { session.closeInput() }
        func cancel() { session.stop() }
    }
}

/// The microphone grant: Pilot's own dictation asks for it (onboarding, General, Voice › Dictation),
/// and its child records under it. Read when a page shows it or a take starts, never at launch or polled: Mode lights
/// holds Pilot's dictation, and so this, from the first bar drawn.
@Observable @MainActor
final class MicrophoneGrant {
    static let shared = MicrophoneGrant()

    /// Nil until first read.
    private(set) var status: AVAuthorizationStatus?
    @ObservationIgnored private let read: @MainActor () -> AVAuthorizationStatus
    @ObservationIgnored private let request: @MainActor () async -> Bool

    init(read: @escaping @MainActor () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .audio) },
         request: @escaping @MainActor () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) }) {
        self.read = read
        self.request = request
    }

    var isGranted: Bool { status == .authorized }

    func refresh() {
        let now = read()
        if now != status { status = now }
    }

    /// macOS's own prompt the first time; once answered, the Privacy pane, where only Sven can change it.
    func ask() async {
        refresh()
        if status == .notDetermined { _ = await request() } else if status != .authorized { Self.openSettings() }
        refresh()
    }

    static func openSettings() { SystemModule.pane("com.apple.preference.security?Privacy_Microphone") }

    /// The tip for a press on a Mac with no input device, said by Pilot or by the helper (Q393).
    static let noInputTip = "No microphone connected"

    /// The tip for a take the grant stops, with the pane one click away.
    static let offTip = "Pilot can't listen, because Microphone is off for it"
    static let open = HUD.TipAction(title: "Open") { openSettings() }

    static func hasInput() -> Bool {
        let audio = CoreAudioSystem()
        return audio.defaultDevice(.input).map { id in audio.devices(.input).contains { $0.id == id } } ?? false
    }

    /// Why a take cannot start now, for its tip; nil when it can. The first time, macOS asks.
    func refusal(hasInput: Bool) -> (tip: String, action: HUD.TipAction?)? {
        guard hasInput else { return (Self.noInputTip, nil) }
        refresh()
        switch status {
        case .authorized: return nil
        case .notDetermined:
            Task { await ask() }
            return ("Allow the microphone for Pilot, then press again", nil)
        default: return (Self.offTip, Self.open)
        }
    }
}

/// The speech models Pilot's own dictation offers (story 194; Parakeet and the small Whisper added 2026-10-16, Sven:
/// "download more speech models … Parakeet, the best one"; Parakeet Ultra in place of TDT v3 in 1.0.2, Q719). Each has a
/// folder of its own under Speech, named by its raw value. Measured on Sven's M4 (2026-10-16): see SPEC story 194.
enum SpeechChoice: String, CaseIterable, Sendable {
    case parakeetUltra, whisperTurbo, whisperSmall
    /// Parakeet TDT v3 in Speech/parakeet, which Ultra replaced: never offered or downloaded again, dictated on until
    /// Ultra is on disk, removed on Sven's click.
    case parakeetV3 = "parakeet"

    /// What a page, onboarding and `pilot set` offer.
    static let offered: [SpeechChoice] = [.parakeetUltra, .whisperTurbo, .whisperSmall]

    /// The model this one took the place of, whose files dictation keeps using until this one is on disk.
    var replaces: SpeechChoice? { self == .parakeetUltra ? .parakeetV3 : nil }
    var replacement: SpeechChoice? { Self.allCases.first { $0.replaces == self } }

    var name: String {
        switch self {
        case .parakeetUltra: "Parakeet Ultra"
        case .parakeetV3: "Parakeet TDT v3"
        case .whisperTurbo: "Whisper large-v3 turbo"
        case .whisperSmall: "Whisper small"
        }
    }

    var megabytes: Int {
        switch self {
        case .parakeetUltra: 632
        case .parakeetV3: 469
        case .whisperTurbo: 632
        case .whisperSmall: 214
        }
    }

    var size: String { "\(megabytes) MB" }

    /// What sets it apart, in a few words, with the credit its licence asks for.
    var note: String {
        switch self {
        case .parakeetUltra: "the fastest, best in English · Moondream on NVIDIA's Parakeet, CC BY 4.0, through FluidAudio"
        case .parakeetV3: "the fastest and lightest, best in English · NVIDIA, CC BY 4.0, through FluidAudio"
        case .whisperTurbo: "the most accurate, Spanish and 98 more languages · OpenAI, MIT"
        case .whisperSmall: "a third of the size, best in English · OpenAI, MIT"
        }
    }

    /// Its name to pilot-dictate (Dictate.Model): the engine, then that engine's name for it. The helper writes it into
    /// the folder's ready file last and reads it back from there.
    var helperName: String {
        switch self {
        case .parakeetUltra: "fluidaudio/ultra"
        case .parakeetV3: "fluidaudio/v3"
        case .whisperTurbo: "whisperkit/large-v3-v20240930_turbo_632MB"
        case .whisperSmall: "whisperkit/small_216MB"
        }
    }
}

/// One speech model, downloaded on Sven's click into Application Support, never in the bundle, and deleted from the
/// same page. On disk means downloaded and prepared: the helper writes `ready` last, holding the model's name, so a
/// download cut short never counts.
@Observable @MainActor
final class SpeechModel {
    enum State: Equatable {
        case absent, downloading(Double), preparing, ready
        case failed(String)
    }

    /// Dictate.readyFile in Helpers/pilot-dictate.
    static let readyFile = "ready"
    /// Written as a download starts and gone once it is on disk or cancelled: one left at launch was cut off by a quit,
    /// and starts again (Sven, 2026-10-29: "the download stopped"). Kokoro's folder keeps one too.
    static let downloadingFile = "downloading"

    static func markDownloading(_ folder: URL, _ on: Bool) {
        let marker = folder.appending(path: downloadingFile)
        guard !PilotFolder.refuses(marker, "a speech model's download mark") else { return }
        if on {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: marker.path, contents: nil)
        } else {
            try? FileManager.default.removeItem(at: marker)
        }
    }

    static func wasCutOff(_ folder: URL) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: downloadingFile).path) }

    let choice: SpeechChoice
    let folder: URL
    private(set) var state: State
    /// Whether its folder is there, a download cut short included: what Remove the old v3 files offers to delete.
    private(set) var hasFiles: Bool
    @ObservationIgnored private let helper: DictateHelper
    /// Told when a download leaves the model on disk.
    @ObservationIgnored var onReady: (@MainActor () -> Void)?
    @ObservationIgnored private var run: DictateRun?
    /// A pilot-dictate child runs for this model, a prepare or a download (the starts report, off-until-onboarding T4).
    var helperRunning: Bool { run != nil }
    @ObservationIgnored private var failure: String?
    /// Counts runs, so a stopped one's last lines and exit, which come up to seconds later, never touch the next.
    @ObservationIgnored private var generation = 0

    init(_ choice: SpeechChoice, base: URL, helper: DictateHelper) {
        self.choice = choice
        folder = base.appending(path: choice.rawValue)
        self.helper = helper
        state = Self.onDisk(folder, choice) ? .ready : .absent
        hasFiles = FileManager.default.fileExists(atPath: folder.path)
    }

    var isReady: Bool { state == .ready }

    static func onDisk(_ folder: URL, _ choice: SpeechChoice) -> Bool {
        (try? String(contentsOf: folder.appending(path: readyFile), encoding: .utf8)) == choice.helperName
    }

    /// Fetches and prepares the model; Download again after a failure or a cancel picks up the files already there. One
    /// no longer offered never downloads, nor resumes.
    func download() {
        guard run == nil, !isReady, SpeechChoice.offered.contains(choice) else { return }
        // Models download in Pilot's own process: the settings window's row asks the main app and follows its state.
        if PilotFolder.readOnly { return RemoteModels.press("download", choice.rawValue) }
        failure = nil
        state = .downloading(0)
        Self.markDownloading(folder, true)
        hasFiles = true
        generation += 1
        let mine = generation
        run = helper.run(["download", folder.path, choice.helperName], heard: { [weak self] line in
            if self?.generation == mine { self?.heard(line) }
        }, ended: { [weak self] status in if self?.generation == mine { self?.ended(status) } })
        if run == nil { state = .failed("The speech helper is missing from this build of Pilot.") }
        whisperLog.notice("speech model \(self.choice.rawValue, privacy: .public): download")
    }

    /// At launch: a download a quit cut off goes on from the files already there.
    func resume() {
        if !isReady, !PilotFolder.readOnly, Self.wasCutOff(folder) { download() }
    }

    func cancel() {
        if PilotFolder.readOnly { return RemoteModels.press("cancel", choice.rawValue) }
        let stopping = run
        run = nil
        generation += 1
        stopping?.cancel()
        if !isReady {
            state = .absent
            Self.markDownloading(folder, false)
        }
    }

    /// The settings process's row: the main app's state for this model (`pilot model`), whose download runs there.
    func adopt(_ state: State) {
        guard state != self.state else { return }
        self.state = state
        hasFiles = state != .absent || FileManager.default.fileExists(atPath: folder.path)
        if state == .ready { onReady?() }
    }

    /// Deletes the model's folder; it waits for Download again.
    func remove() {
        if PilotFolder.readOnly { return RemoteModels.press("remove", choice.rawValue) }
        cancel()
        do { try FileManager.default.removeItem(at: folder) } catch { whisperLog.error("speech model: \(String(describing: error), privacy: .public)") }
        state = .absent
        hasFiles = FileManager.default.fileExists(atPath: folder.path)
        whisperLog.notice("speech model \(self.choice.rawValue, privacy: .public): removed")
    }

    /// Reads the folder again after something outside moved it (Uninstall's Trash): gone, it waits for Download again.
    func refresh() {
        state = Self.onDisk(folder, choice) ? .ready : .absent
        hasFiles = FileManager.default.fileExists(atPath: folder.path)
    }

    /// The folder's size on disk in MB, the Neural Engine's compile included; nil once it is gone.
    nonisolated static func megabytes(_ folder: URL) -> Int? {
        let files = FileManager.default
        guard files.fileExists(atPath: folder.path), let walk = files.enumerator(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
        else { return nil }
        var bytes = 0
        for case let file as URL in walk { bytes += (try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0 }
        return bytes / 1_000_000
    }

    /// The Neural Engine's compile of the model lives in its folder (Helpers/pilot-dictate, Dictate), and a new helper, a
    /// new macOS or a compile gone would leave dictation without it for minutes: the helper compiles it again in the
    /// background, a minute after launch and every 10 minutes after while dictation is used (SpeechUpkeep), and as a take
    /// finds it not ready, and does nothing when it already has.
    func prepareInBackground() {
        guard isReady, run == nil else { return }
        nextPrepare = .now + Self.prepareGap
        generation += 1
        let mine = generation
        run = helper.run(["prepare", folder.path], heard: { line in
            if line == .prepared { whisperLog.notice("speech model: prepared for this helper") }
        }, ended: { [weak self] _ in
            guard let self, generation == mine else { return }
            run = nil
        })
        // A prepare still running after half an hour counts as hung and stops; the next look or take starts another. Well
        // over the longest compile seen, 10.4 min on a Mac at a load of 60 (2026-12-23): stopping one throws it away.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.prepareLimit) { [weak self] in
            guard let self, generation == mine, run != nil else { return }
            whisperLog.error("speech model \(self.choice.rawValue, privacy: .public): prepare still running after \(Int(Self.prepareLimit)) s, stopped")
            cancel()
        }
    }

    static let prepareLimit: TimeInterval = 1800
    static let prepareGap = Duration.seconds(3600)
    @ObservationIgnored private var nextPrepare = ContinuousClock.now

    /// `prepareInBackground` unless the helper already prepared this model (DictateHelper.prepared): an unchanged helper
    /// spawns nothing. An hour after the last prepare at the soonest, so a disk that stays full never has it compile again
    /// and again on its own; a take that finds the model not ready prepares it whenever.
    func prepareIfStale() async {
        guard isReady, run == nil, .now >= nextPrepare, !(await helper.prepared(folder)) else { return }
        prepareInBackground()
    }

    private func heard(_ line: DictateLine) {
        switch line {
        case .progress(let fraction): state = .downloading(fraction)
        case .preparing: state = .preparing
        case .error(let reason): failure = reason
        default: break
        }
    }

    private func ended(_ status: Int32) {
        run = nil
        if Self.onDisk(folder, choice) {
            state = .ready
            Self.markDownloading(folder, false)
            onReady?()
        } else {
            state = .failed(failure ?? "The download stopped (exit \(status)). Try again.")
        }
        whisperLog.notice("speech model \(self.choice.rawValue, privacy: .public): download ended \(status)")
    }
}

/// Every speech model and the one in use (`dictation.model`): Sven's pick while on disk. The first model to reach the
/// disk becomes the pick, and after that only Use changes it, so a later download never swaps the model he is used to;
/// with the pick gone, the first one on disk in SpeechChoice's order takes over. A pick of a replaced model (Parakeet v3)
/// becomes its replacement, which dictates on the old files until it is downloaded itself.
@Observable @MainActor
final class SpeechModels {
    static let shared = SpeechModels()
    static let key = "dictation.model"
    static let standardBase = PilotFolder.support.appending(path: "Speech")

    let all: [SpeechModel]
    /// The Speech folder that holds each model's folder, and the takes a quit left (PilotDictation.collectKept).
    let base: URL
    var pick: SpeechChoice? { didSet { defaults.set(pick?.rawValue, forKey: Self.key) } }
    @ObservationIgnored private let defaults: UserDefaults

    init(base: URL = standardBase, helper: DictateHelper = BundledDictateHelper(), defaults: UserDefaults = .pilot()) {
        self.defaults = defaults
        self.base = base
        Self.moveSingleModel(in: base)
        all = SpeechChoice.allCases.map { SpeechModel($0, base: base, helper: helper) }
        let saved = defaults.string(forKey: Self.key).flatMap(SpeechChoice.init)
        pick = saved?.replacement ?? saved
        if let saved, saved.replacement != nil {
            defaults.set(pick?.rawValue, forKey: Self.key)
            whisperLog.notice("speech model: the pick \(saved.rawValue, privacy: .public) moved to \(self.pick?.rawValue ?? "", privacy: .public)")
        }
        for model in all { model.onReady = { [weak self] in self?.settle() } }
        settle()
    }

    func model(_ choice: SpeechChoice) -> SpeechModel { all.first { $0.choice == choice }! }

    /// The models a page lists: all but a replaced one.
    var offered: [SpeechModel] { all.filter { SpeechChoice.offered.contains($0.choice) } }

    /// The model dictation uses: the pick while on disk, the model it replaced while that one is, else the first one on disk.
    var active: SpeechModel? { pick.flatMap(usable) ?? all.first(where: \.isReady) }

    private func usable(_ choice: SpeechChoice) -> SpeechModel? {
        [choice, choice.replaces].compactMap { $0 }.map(model).first(where: \.isReady)
    }

    func remove(_ choice: SpeechChoice) {
        model(choice).remove()
        settle()
    }

    func refresh(_ choice: SpeechChoice) {
        model(choice).refresh()
        settle()
    }

    func prepareIfStale() async { await active?.prepareIfStale() }

    /// At launch: each download a quit cut off, from Settings or setup alike, starts again.
    func resume() { all.forEach { $0.resume() } }

    /// No pick on disk: the first model that is becomes it, or its replacement when it was replaced.
    private func settle() {
        guard pick.flatMap(usable) == nil, let first = all.first(where: \.isReady) else { return }
        pick = first.choice.replacement ?? first.choice
        defaults.set(pick?.rawValue, forKey: Self.key)
    }

    /// Build 53 kept its one model, Whisper large-v3 turbo, in Speech itself: it moves into its own folder with the
    /// name the helper reads now, and its prepared stamp goes so the background prepare checks it once more. Can go once
    /// no Mac has a Build 53 model left (Sven's alone had one).
    static func moveSingleModel(in base: URL) {
        let files = FileManager.default, old = base.appending(path: SpeechModel.readyFile)
        guard files.fileExists(atPath: old.path), !PilotFolder.refuses(old, "Build 53's speech model move") else { return }
        guard (try? String(contentsOf: old, encoding: .utf8)) == "large-v3-v20240930_turbo_632MB" else { return }
        let folder = base.appending(path: SpeechChoice.whisperTurbo.rawValue)
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try files.moveItem(at: base.appending(path: "models"), to: folder.appending(path: "models"))
            try Data(SpeechChoice.whisperTurbo.helperName.utf8).write(to: folder.appending(path: SpeechModel.readyFile))
            try files.removeItem(at: old)
            try? files.removeItem(at: base.appending(path: "prepared"))
            whisperLog.notice("speech model: moved Build 53's Whisper into its own folder")
        } catch {
            whisperLog.error("speech model: moving Build 53's Whisper: \(String(describing: error), privacy: .public)")
        }
    }
}

/// Voice › Words (Q598): the words and replacements Sven taught dictation (DictationWords), in the Speech folder beside
/// the models, where pilot-dictate reads the words for Whisper's prompt. Every change is written at once. The settings process
/// sends each change alone (`value:dictation.words`), which the main app makes to its own list and writes, so a word added elsewhere while the
/// window was open stays; the main app tells the window each change to its list.
@Observable @MainActor
final class DictationVocabulary {
    static let shared = DictationVocabulary()
    static let key = "dictation.words"

    let file: URL
    private(set) var taught: DictationWords
    @ObservationIgnored var mainValue = MainApp.changeRoute

    init(file: URL = DictationWords.file(in: SpeechModels.standardBase)) {
        self.file = file
        taught = DictationWords.read(file)
    }

    /// One edit, as the settings process sends it.
    enum Change: Codable {
        case learn(String), forget(String), replace(String, with: String), unreplace(DictationWords.Replacement)
    }

    func learn(_ word: String) { change(.learn(word)) }
    func forget(word: String) { change(.forget(word)) }
    func replace(_ heard: String, with written: String) { change(.replace(heard, with: written)) }
    func forget(_ replacement: DictationWords.Replacement) { change(.unreplace(replacement)) }

    /// The main app's: one change from the settings process.
    func adopt(_ data: Data) throws { change(try JSONDecoder().decode(Change.self, from: data)) }

    /// Both lists as the settings window is told them: the words, then each replacement's two sides.
    var lists: [[String]] {
        get { [taught.words, taught.replacements.map(\.heard), taught.replacements.map(\.written)] }
        set { taught = DictationWords(words: newValue[0], replacements: zip(newValue[1], newValue[2]).map { .init(heard: $0, written: $1) }) }
    }

    private func change(_ change: Change) {
        var next = taught
        switch change {
        case .learn(let word): next.learn(word)
        case .forget(let word): next.words.removeAll { $0 == word }
        case .replace(let heard, let written): next.replace(heard, with: written)
        case .unreplace(let pair): next.replacements.removeAll { $0 == pair }
        }
        guard next != taught else { return }
        taught = next
        if let mainValue {
            if let data = try? JSONEncoder().encode(change) { mainValue(Self.key, data) }
            return
        }
        do { try next.write(to: file) } catch {
            whisperLog.error("dictation words: not saved: \(String(describing: error), privacy: .public)")
        }
        whisperLog.notice("dictation words: \(next.words.count) words, \(next.replacements.count) replacements")
    }
}

/// Voice › Recent takes (Q599): the last 20 takes' text as the model wrote it, when, how long, by which model and into
/// which app, in one file in Pilot's folder; Clear empties it. No audio is kept, but for a take whose model was still loading
/// at its stop, until it is written down (PilotDictation.collectKept).
@Observable @MainActor
final class DictationTakes {
    static let shared = DictationTakes()

    let file: URL
    private(set) var takes: [DictationTake]

    init(file: URL = PilotFolder.support.appending(path: "dictation-takes.json")) {
        self.file = file
        takes = Self.read(file)
    }

    private static func read(_ file: URL) -> [DictationTake] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: file)).flatMap { try? decoder.decode([DictationTake].self, from: $0) } ?? []
    }

    /// The settings window's, as Voice shows: the takes the main app added since.
    func reload() {
        let now = Self.read(file)
        if now != takes { takes = now }
    }

    func add(_ take: DictationTake) {
        takes = DictationTake.adding(take, to: takes)
        save()
    }

    func clear() {
        // The settings process's Clear: the main app, which keeps the takes, empties its list (`page-press takes-clear`).
        if PilotFolder.readOnly { takes = []; return StoreSync.request("page-press", ["takes-clear"]) }
        takes = []
        try? FileManager.default.removeItem(at: file)
        whisperLog.notice("dictation takes: cleared")
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(takes).write(to: file, options: .atomic)
        } catch {
            whisperLog.error("dictation takes: not saved: \(String(describing: error), privacy: .public)")
        }
    }
}

/// What shows while Pilot dictates (DictationOverlay, Q239): the pill and its toasts. The tests pass a recorder.
@MainActor
protocol DictationShowing: AnyObject {
    /// The ✕, ✓ and Undo the pill and its toast offer.
    func bind(cancel: @escaping @MainActor () -> Void, finish: @escaping @MainActor () -> Void, recover: @escaping @MainActor (String) -> Void)
    /// A take started on this microphone (nil: its name is unknown); `words`: the pill shows the words as they are said.
    func started(microphone: String?, words: Bool)
    func levels(_ levels: [Double])
    /// The words so far, for a pill that shows them.
    func words(_ words: String)
    /// The take ended and is being written down.
    func writing()
    /// The take is written down and the AI works on it: `line` says so, and `stop` what ✕ does now.
    func working(_ line: String, stop: String)
    /// Nothing is recording, being worked on or being written down for Sven any more: the pill goes.
    func ended()
    /// A cancelled take's words: the recover toast holds them for Undo and drops them as it goes.
    func recoverable(_ text: String)
}

/// Pilot's own dictation (story 194): the Dictation binds record the default input in pilot-dictate,
/// a child that lives only while it works, and paste what the speech model wrote down into the app in front through the snippet
/// paste (SnippetPaster). Never into a password field, and never into another app than the one in front when the take
/// ended: that text goes to the clipboard instead.
@Observable @MainActor
final class PilotDictation {
    static let shared = PilotDictation()

    enum State: Equatable { case idle, starting, listening, writing }

    /// What the pill shows while Sven speaks (Sven, 2026-10-17): the waveform, or the words as they are said.
    enum WhileSpeaking: String, CaseIterable, Sendable {
        case waveform, words
        var label: String { self == .waveform ? "Waveform" : "Words" }
    }

    /// Where a take shows (Sven, 2026-11-01): a popup, Pilot's top bar, or both. The top bar while it is off falls back to
    /// the popup.
    enum ShowIn: String, CaseIterable, Sendable {
        case pill, topBar, both
        var label: String {
            switch self {
            case .pill: "Popup"
            case .topBar: "Top bar"
            case .both: "Both"
            }
        }
    }

    /// The popup a take shows (Sven, 2026-12-24: "D tiny wave, or C beside cursor or A normal"): the pill at the bottom of
    /// the screen, his words beside the text cursor, or a small wave with no words.
    enum Popup: String, CaseIterable, Sendable {
        case pill, cursor, tiny
        var label: String {
            switch self {
            case .pill: "Pill"
            case .cursor: "Beside cursor"
            case .tiny: "Tiny wave"
            }
        }
    }

    /// What a take does to the Mac's other sound (T12, dictation clean-up); the helper does it (OtherSound in Helpers/pilot-dictate).
    enum OtherSound: String, CaseIterable, Sendable {
        case leave, lower, mute
        var label: String { self == .leave ? "Leave alone" : rawValue.capitalized }
    }

    static let openVoice = HUD.TipAction(title: "Open") { AppWindowController.shared.open(.voice) }
    static let openTakes = HUD.TipAction(title: "Open") { AppWindowController.shared.open(.voiceTakes) }
    /// Dictate.keptPrefix in Helpers/pilot-dictate: a take's audio or text a quit left beside the models.
    static let keptPrefix = "take-"
    /// macOS as a take's writer, in Voice › Recent takes.
    private static let macOS = "macOS"

    static let whileSpeakingKey = "dictation.whileSpeaking", copyKey = "dictation.copy", pauseMediaKey = "dictation.pauseMedia"
    static let otherSoundKey = "dictation.otherSound"
    /// OtherSound.file in Helpers/pilot-dictate: beside the models while the sound is still to be put back.
    static let soundFile = "other-sound.json"
    static let cleanUpKey = "dictation.cleanUp", fixByVoiceKey = "dictation.fixByVoice", askAIKey = "dictation.askAI"
    static let showInKey = "dictation.showIn", popupKey = "dictation.popup", waveColourKey = "dictation.waveColour", barSideKey = "dictation.barSide"

    private(set) var state = State.idle {
        didSet { takesEscape = isLive || asking != nil }
    }
    /// Starting or listening.
    var isLive: Bool { state == .starting || state == .listening }
    /// The AI works on what `current` asked for (DictationAsk).
    @ObservationIgnored var asking: DictationAsk? {
        didSet { takesEscape = isLive || asking != nil }
    }
    /// Esc is dictation's: it cancels a live take and stops the AI (HyperTap.cancelsDictationOnEscape).
    @ObservationIgnored private var takesEscape = false {
        didSet { if takesEscape != oldValue { onLive(takesEscape) } }
    }
    /// Told as Esc becomes dictation's and as it stops being.
    @ObservationIgnored var onLive: @MainActor (Bool) -> Void = { _ in }
    var whileSpeaking: WhileSpeaking { didSet { defaults.set(whileSpeaking.rawValue, forKey: Self.whileSpeakingKey) } }
    var showIn: ShowIn { didSet { defaults.set(showIn.rawValue, forKey: Self.showInKey) } }
    var popup: Popup { didSet { defaults.set(popup.rawValue, forKey: Self.popupKey) } }
    /// Where in the top bar a take shows (Sven on build 9): left just after Pilot's mark, the centre beside its items, or
    /// right before the status items.
    var barSide: TopBarSide { didSet { defaults.set(barSide.rawValue, forKey: Self.barSideKey) } }
    /// The waveform's colour, saved as "plain", "theme" or "#RRGGBB": nil is Plain (white on the
    /// pill, the bar's own ink in the top bar).
    var waveColour: ColourChoice? { didSet { defaults.set(waveColour?.rawValue ?? ColourChoice.plain, forKey: Self.waveColourKey) } }
    /// A typed take's words are left on the clipboard too. Off, the paste puts Sven's own copy back: the words
    /// pass through the clipboard for half a second and the history skips them.
    var copiesText: Bool { didSet { defaults.set(copiesText, forKey: Self.copyKey) } }
    /// A take pauses what is playing and plays it again after (MediaPause).
    var pausesMedia: Bool { didSet { defaults.set(pausesMedia, forKey: Self.pauseMediaKey) } }
    /// A take turns the Mac's own output down or mutes it, and back after: what Pause media cannot reach.
    var otherSound: OtherSound { didSet { defaults.set(otherSound.rawValue, forKey: Self.otherSoundKey) } }
    /// Clean up what I say: ums, repeats and corrections gone, symbols, addresses, new lines and "my clipboard" written.
    var cleansUp: Bool { didSet { defaults.set(cleansUp, forKey: Self.cleanUpKey) } }
    /// Fix by voice: "correct what I just said with …" and "scratch that" change what was said, in this take or the last.
    var fixesByVoice: Bool { didSet { defaults.set(fixesByVoice, forKey: Self.fixByVoiceKey) } }
    /// Rewrite by voice: "rewrite what I just said" and "turn what I just said into a prompt" go to the AI on AI › Setup.
    var asksAI: Bool { didSet { defaults.set(asksAI, forKey: Self.askAIKey) } }
    /// The microphone records for Pilot: Mode lights' microphone light.
    var isListening: Bool { state == .listening }

    let models: SpeechModels
    /// What Sven taught dictation, and the takes kept for Voice › Recent takes.
    let vocabulary: DictationVocabulary
    let takes: DictationTakes
    @ObservationIgnored private let helper: DictateHelper
    @ObservationIgnored private let microphone: MicrophoneGrant
    @ObservationIgnored private let defaults: UserDefaults
    /// The text, and what stays on the clipboard after; nil: his own copy.
    @ObservationIgnored private let paste: @MainActor (String, String?) -> Void
    @ObservationIgnored let copy: @MainActor (String) -> Void
    @ObservationIgnored let clipboard: HisClipboard
    @ObservationIgnored let ai: DictationAsk.World
    @ObservationIgnored let frontApp: @MainActor () -> pid_t?
    @ObservationIgnored let secureInput: @MainActor () -> Bool
    @ObservationIgnored private let tip: @MainActor (String, TimeInterval, HUD.TipAction?) -> Void
    /// Said in front of the next tip (`prefaced`).
    @ObservationIgnored private var preface: String?
    @ObservationIgnored let after: Watch.After
    @ObservationIgnored let show: DictationShowing
    @ObservationIgnored private let media: MediaPause
    @ObservationIgnored private let microphoneName: @MainActor () -> String?
    /// The Mac has a default input that records: false and a press says so rather than start the helper.
    @ObservationIgnored private let hasMicrophone: @MainActor () -> Bool
    /// The take typed last, for a change to it.
    let last: DictationLastTake
    /// The take the pill shows; nil while idle. A take left to finish in the background is no longer it.
    @ObservationIgnored private(set) var current: Take?
    /// The cancelled take the recover toast offers, with his own words.
    @ObservationIgnored private var cancelled: (answer: DictateAnswer, said: String, copied: Int?)?
    /// The slow-model tip's timer, for the take being written down.
    @ObservationIgnored private var slowTip: Watch?
    /// A lasting tip of ours is up and goes when the take is written down.
    @ObservationIgnored private var waitingTip = false
    /// The one kept take whose audio the model writes down now.
    @ObservationIgnored private var recovering: DictateRun?
    /// The helper putting the sound back (`soundBack`).
    @ObservationIgnored private var soundRun: DictateRun?
    /// Helpers that may have other sound down now: each take with it on, from its start to its helper's end, and `soundRun`.
    @ObservationIgnored private var soundHolds = 0 { didSet { holdsSound(soundHolds > 0) } }
    @ObservationIgnored private let holdsSound: @MainActor (Bool) -> Void

    /// One take, in its own pilot-dictate. Each keeps what it was spoken to, so a take left to finish in the background
    /// (✕ while it is written down, or a press that starts the next one) types or offers its own words when they come and
    /// never touches the take after it (Sven, 2026-10-23: a take whose model compiled again for 2.5 minutes left the next
    /// press refused with "Still writing down the last take").
    @MainActor
    final class Take {
        var run: DictateRun?
        var target: pid_t?
        /// Its helper turns other sound down (`soundHolds`).
        var quiets = false
        /// ✕ ended it: its words go to the recover toast rather than typed.
        var cancelled = false
        var loaded = false
        /// macOS writes it down (DictateLine.byMacOS); the model does again once it is ready (collectKept).
        var byMacOS = false
        /// What to type, once its helper said so.
        var answer: DictateAnswer?
        /// The last take its helper was told of: a command changes that one or none.
        var last: UUID?
        /// What he had copied as it ended: "my clipboard" is that one or none.
        var copied: Int?
        /// It said its text or an error, so an exit after says nothing more.
        var answered = false
        let started = ContinuousClock.now
        var stopped: ContinuousClock.Instant?

        /// Milliseconds since `instant`, for the log.
        func ms(since instant: ContinuousClock.Instant?) -> Int {
            instant.map { Int((ContinuousClock.now - $0).inSeconds * 1000) } ?? -1
        }
    }

    init(models: SpeechModels = .shared, vocabulary: DictationVocabulary = .shared, takes: DictationTakes = .shared,
         helper: DictateHelper = BundledDictateHelper(), microphone: MicrophoneGrant = .shared,
         defaults: UserDefaults = .pilot(),
         paste: @escaping @MainActor (String, String?) -> Void = { SnippetPaster().paste($0, thenCopy: $1, covers: true) },
         copy: @escaping @MainActor (String) -> Void = { PasteBack.copy($0, to: .general) }, clipboard: HisClipboard = HisClipboard(),
         frontApp: @escaping @MainActor () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
         secureInput: @escaping @MainActor () -> Bool = { IsSecureEventInputEnabled() },
         tell: @escaping @MainActor (String, TimeInterval, HUD.TipAction?) -> Void = { HUD.tip($0, seconds: $1, action: $2) },
         after: @escaping Watch.After = Watch.after, ai: DictationAsk.World = .init(), show: DictationShowing = DictationOverlay.shared,
         media: MediaPause = .shared, last: DictationLastTake = DictationLastTake(),
         holdsSound: @escaping @MainActor (Bool) -> Void = { OneVolume.shared.isHeldDown = $0 },
         microphoneName: @escaping @MainActor () -> String? = { let audio = CoreAudioSystem(); return audio.defaultDevice(.input).flatMap(audio.name) },
         hasMicrophone: @escaping @MainActor () -> Bool = MicrophoneGrant.hasInput) {
        self.models = models
        self.vocabulary = vocabulary
        self.takes = takes
        self.helper = helper
        self.microphone = microphone
        self.defaults = defaults
        self.holdsSound = holdsSound
        whileSpeaking = defaults.string(forKey: Self.whileSpeakingKey).flatMap(WhileSpeaking.init) ?? .waveform
        showIn = defaults.string(forKey: Self.showInKey).flatMap(ShowIn.init) ?? .pill
        popup = defaults.string(forKey: Self.popupKey).flatMap(Popup.init) ?? .pill
        barSide = defaults.string(forKey: Self.barSideKey).flatMap(TopBarSide.init) ?? .left
        waveColour = defaults.string(forKey: Self.waveColourKey).flatMap(ColourChoice.init(rawValue:))
        copiesText = defaults.bool(forKey: Self.copyKey)
        pausesMedia = defaults.bool(forKey: Self.pauseMediaKey)
        otherSound = defaults.string(forKey: Self.otherSoundKey).flatMap(OtherSound.init) ?? .leave
        cleansUp = defaults.object(forKey: Self.cleanUpKey) as? Bool ?? true
        fixesByVoice = defaults.object(forKey: Self.fixByVoiceKey) as? Bool ?? true
        asksAI = defaults.object(forKey: Self.askAIKey) as? Bool ?? true
        self.media = media
        self.last = last
        self.paste = paste
        self.copy = copy
        self.clipboard = clipboard
        self.frontApp = frontApp
        self.secureInput = secureInput
        tip = tell
        self.after = after
        self.ai = ai
        self.show = show
        self.microphoneName = microphoneName
        self.hasMicrophone = hasMicrophone
        // The pill's ✓ is a click, but not one into the app.
        show.bind(cancel: { [weak self] in self?.cancel() }, finish: { [weak self] in self?.last.forgiveClick(); self?.finish() },
                  recover: { [weak self] in self?.recover($0) })
    }

    /// The pill's ✓: the take ends and is typed, as a second press of the key does.
    func finish() {
        if state == .starting || state == .listening { stop() }
    }

    /// The pill's ✕: the take ends and is written down, but kept for Undo instead of typed. Cancelled while written
    /// down, the same. Either way it finishes in the background and Pilot is idle at once: the next press starts a take.
    /// Its helper is left to finish rather than stopped, since one compiling the model leaves it compiled for the next.
    /// While the AI works on it, only the AI is stopped, and his own words are typed if they aren't yet.
    func cancel() {
        if asking != nil {
            stopAsking()
            return collectAfterAsk()
        }
        guard let take = current else { return }
        take.cancelled = true
        stop()
        whisperLog.notice("pilot dictation: cancelled, written down in the background for Undo")
        // No "getting ready, your words follow" left up: none will be typed.
        detach()
        show.ended()
    }

    /// The recover toast's Undo: the cancelled take's words typed into the app in front now.
    func recover(_ text: String) {
        if let cancelled, cancelled.answer.typed == text {
            deliver(cancelled.answer, said: cancelled.said, by: nil, copied: cancelled.copied)
        } else { deliver(DictateAnswer(typed: text), said: text, by: nil) }
        cancelled = nil
    }

    /// Put back what I said: the last take in his own words, in its place.
    func putBackSaid() async {
        guard let take = last.current else { return tell("You haven't dictated anything to put back yet", 3, nil) }
        guard take.text != take.said else { return tell("Your last dictation is already in your own words", 3, nil) }
        let outcome = await last.change(to: take.said, take: take.id)
        guard outcome == .sent else { return tellChanged(outcome, to: take.said) }
        copy(take.said)
        tellChanged(.copied(.edited), to: take.said)
    }

    /// Paste last take: the take he said last once more, as it was typed.
    func pasteLast() {
        if let take = last.current, !take.text.isEmpty { type(take.text, said: take.said, hasClipboard: take.hasClipboard); return }
        guard let take = takes.takes.first(where: { !($0.typed ?? $0.text).isEmpty }) else { return tell("You haven't dictated anything to paste yet", 3, nil) }
        let said = vocabulary.taught.replaced(take.text)
        type(take.typed ?? said, said: said)
    }

    /// Dictate with a press; true when it started or stopped a take. A press while the last take is written down starts the
    /// next one; the last one is typed once it is.
    @discardableResult
    func toggle() -> Bool {
        switch state {
        case .idle, .writing: return begin()
        case .starting, .listening: stop(); return true
        }
    }

    /// Dictate while held: the press starts a take, the release ends it.
    func hold(_ down: Bool) {
        if down { _ = begin() } else if state == .starting || state == .listening { stop() }
    }

    /// A take that is still written down goes on in the background, and a new one starts; nothing while one is live.
    private func begin() -> Bool {
        guard !isLive else { return false }
        guard !TalkMarkup.shared.isLive else { tell("Talk and mark up is already listening", 3, nil); return false }
        stopAsking()
        if state == .writing, let take = current {
            whisperLog.notice("pilot dictation: last take still written down (\(take.loaded ? "model loaded" : "model loading", privacy: .public), \(take.ms(since: take.stopped)) ms after its stop), it goes on in the background")
            detach()
            guard start() else { show.ended(); return false }
            tell("Listening. Your last words are typed as soon as they are ready", 3, nil)
            return true
        }
        return start()
    }

    /// How the next take shows, as Voice's Dictation on screen has it.
    func setup(topBarOn: Bool = Engine.shared?.topBar.isOn ?? false) -> DictationOverlay.Setup {
        .init(showIn: showIn, popup: popup, words: whileSpeaking == .words, barSide: barSide, colour: waveColour, topBarShows: topBarOn)
    }

    /// The take the pill shows goes on in the background: Pilot is idle, its tip and timer gone.
    func detach() {
        current = nil
        state = .idle
        dismissWaitingTip()
    }

    private func start() -> Bool {
        guard let model = models.active else {
            tell("Download a speech model first, in Voice › Dictation", 4, Self.openVoice)
            return false
        }
        if let refusal = microphone.refusal(hasInput: hasMicrophone()) {
            tell(refusal.tip, 4, refusal.action)
            return false
        }
        MemoryLog.used(.dictation)
        // A background prepare goes on: the take's helper waits for its compile (Dictate.load's lock) and loads from it,
        // where stopping it threw minutes of compiling away and the take started its own from nothing.
        let words = setup().showsWords, take = Take()
        take.run = helper.run(["listen", model.folder.path] + (words ? ["--words"] : [])
                                + (otherSound == .leave ? [] : ["--sound", otherSound.rawValue]),
                              heard: { [weak self] in self?.heard($0, take) }, ended: { [weak self] in self?.ended($0, take) })
        if take.run != nil, otherSound != .leave { (take.quiets, soundHolds) = (true, soundHolds + 1) }
        guard take.run != nil else {
            tell("The speech helper is missing from this build of Pilot", 4, nil)
            return false
        }
        current = take
        state = .starting
        show.started(microphone: microphoneName(), words: words)
        if pausesMedia { media.started(.dictation) }
        whisperLog.notice("pilot dictation: start")
        return true
    }

    /// Ends the take. A stop before the microphone came up ends an empty one.
    private func stop() {
        guard let take = current, let run = take.run, take.stopped == nil else { return }
        take.target = frontApp()
        take.stopped = .now
        take.copied = clipboard.id()
        let before = last.current.flatMap { $0.text.isEmpty || $0.hasClipboard ? nil : $0 }
        take.last = before?.id
        let brief = DictateBrief(last: before?.text, cleanUp: cleansUp, fixByVoice: fixesByVoice, askAI: asksAI)
        if let line = try? JSONEncoder().encode(brief) { run.send(String(decoding: line, as: UTF8.self)) }
        run.finish()
        // What was playing goes on while the take is written down, once the microphone is done: it records the 0.4 s
        // tail on (Dictate.tail), and through the speakers the music came into the take's end. A take started meanwhile
        // plays it at its own end.
        _ = after(0.5) { [weak self] in
            guard let self, state != .starting, state != .listening else { return }
            media.ended(.dictation)
        }
        state = .writing
        show.writing()
        whisperLog.notice("pilot dictation: stop, model \(take.loaded ? "loaded" : "still loading", privacy: .public)")
        // The model normally loads while Sven speaks; no words by now means the take waits for its compile, or that macOS
        // has a long one to write down, seconds away.
        slowTip = after(4) { [weak self] in
            guard let self, current === take, state == .writing, !take.loaded, !take.byMacOS else { return }
            tellWaiting()
        }
    }

    /// Up until the take is written down.
    private func tellWaiting() {
        waitingTip = true
        tell("\(modelName) is still getting ready, which can take a few minutes. Your recording is safe, and your words will follow.", .infinity, nil)
    }

    private var modelName: String { models.active?.choice.name ?? "The speech model" }

    /// A line from `take`'s helper; one left to finish in the background only answers with its words.
    private func heard(_ line: DictateLine, _ take: Take) {
        if take !== current {
            switch line { case .standIn, .byMacOS, .preparing, .loaded, .typed, .text, .error: break; default: return }
        }
        switch line {
        case .listening: if state == .starting { state = .listening }
        case .preparing:
            take.byMacOS = false
            guard take === current else { return }
            if state == .writing { return tellWaiting() }
            tell("Listening. \(modelName) is getting ready, which can take a few minutes. Your words will follow.", 5, nil)
        case .byMacOS: take.byMacOS = true
        case .standIn(let language):
            whisperLog.notice("pilot dictation: model not ready \(take.ms(since: take.started)) ms after the start, macOS writes this take down")
            // The next take has the model back.
            models.active?.prepareInBackground()
            guard take === current else { return }
            tell("\(state == .writing ? "" : "Listening. ")\(modelName) is still getting ready, so macOS writes down your words this time, in \(Translate.name(language)).", 5, nil)
        case .loaded:
            take.loaded = true
            whisperLog.notice("pilot dictation: model loaded \(take.ms(since: take.started)) ms after the start")
        case .inputLost:
            tell("The microphone was disconnected. Pilot is writing down what you said so far", 3, nil)
            stop()
        case .levels(let levels): show.levels(levels)
        // Replacements once, on the helper's own words: Undo's words come back through deliver already replaced.
        case .partial(let words): show.words(vocabulary.taught.replaced(words))
        case .typed(let answer): take.answer = answer
        case .text(let text):
            take.answered = true
            whisperLog.notice("pilot dictation: text \(take.ms(since: take.stopped)) ms after the stop")
            // A helper that made nothing of it: its words, the replacements made here.
            let said = vocabulary.taught.replaced(text), answer = take.answer ?? DictateAnswer(typed: said)
            guard let change = answer.change, !take.cancelled else {
                keep(text, answer.typed, take)
                return ask(answer, said: said, by: take)
            }
            Task { await self.change(to: change, said: said, raw: text, answer: answer, by: take) }
        case .error(let reason):
            take.answered = true
            switch reason {
            case "microphone": tell(MicrophoneGrant.offTip, 4, MicrophoneGrant.open)
            case "no input device": tell(MicrophoneGrant.noInputTip, 4, nil)
            default: tell("Dictation failed: \(reason)", 4, nil)
            }
        case .progress, .prepared, .phrase: break
        }
    }

    /// The take's words as the model wrote them, and what is typed for them, for Voice › Recent takes.
    private func keep(_ text: String, _ typed: String, _ take: Take) {
        // Words said into a password field are never typed, so never kept either, nor their audio for the model.
        if secureInput() {
            return dropAudio(of: take.run)
        }
        guard !text.isEmpty else { return }
        let seconds = take.stopped.map { ($0 - take.started).inSeconds }
        let app = take.target.flatMap(NSRunningApplication.init(processIdentifier:))?.localizedName
        takes.add(DictationTake(text: text, typed: typed, at: .now, seconds: seconds, model: take.byMacOS ? Self.macOS : models.active?.choice.name, app: app))
    }

    /// `take`'s helper is gone. Each take has its own, so the next press starts a fresh one; one that quit before its
    /// words says so rather than leave the take silently empty.
    private func ended(_ status: Int32, _ take: Take) {
        take.run = nil
        whisperLog.notice("pilot dictation: helper ended \(status), \(take.ms(since: take.stopped)) ms after the stop\(take === self.current ? "" : ", in the background", privacy: .public)")
        if !take.answered, !take.cancelled, status != 0 {
            tell("Dictation stopped because its helper quit (exit \(status)). Press again to dictate.", 4, nil)
        }
        if status != 0 { soundBack() }
        if take.quiets { (take.quiets, soundHolds) = (false, soundHolds - 1) }
        // A take an earlier Pilot left may have been written down meanwhile. A helper that failed leaves its kept audio
        // (Dictate.kept), which gets its one retry now rather than wait for the next launch; so does one macOS wrote down,
        // for the model to write too: macOS leaves out what is said in another language.
        defer { collectKept(audio: true) }
        guard take === current else { return }
        media.ended(.dictation)
        // The pill stays until the AI is done (asked).
        guard asking == nil else { return }
        current = nil
        state = .idle
        dismissWaitingTip()
        show.ended()
    }

    /// The sound a take turned down whose helper died before it put it back: at Pilot's start, and as a helper ends badly.
    /// Another run of the helper does it; nothing starts when nothing was left.
    func soundBack() {
        guard !PilotFolder.readOnly, soundRun == nil,
              FileManager.default.fileExists(atPath: models.base.appending(path: Self.soundFile).path) else { return }
        soundRun = helper.run(["sound-back", models.base.path], heard: { _ in }, ended: { [weak self] _ in
            guard let self, soundRun != nil else { return }
            (soundRun, soundHolds) = (nil, soundHolds - 1)
        })
        if soundRun != nil { soundHolds += 1 }
    }

    /// Takes left beside the models (Helpers/pilot-dictate main.swift; Sven, 2026-10-31: three takes lost while the model
    /// compiled): the text of one written down after Pilot went, and with `audio` the audio of one whose helper is gone or
    /// that macOS wrote down, which the model in use writes down now. Text as each take ends; audio then too and a minute
    /// after launch (Engine), one at a time and never while a take is on, where its load would hold up the take's. Both go
    /// to Voice › Recent takes with a tip, never typed into what is in front by now.
    func collectKept(audio: Bool = false) {
        let files = FileManager.default
        let kept = ((try? files.contentsOfDirectory(at: models.base, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(Self.keptPrefix) }
            .map { (file: $0, at: (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .now) }
            .sorted { $0.at < $1.at }
        // Words are never kept while a password field has the keyboard (keep): the text files wait for the next look.
        // The audio retry goes on whatever it says, since secure input can stay on for hours; a text it brings back
        // then waits as a file too (add(kept:)).
        for (file, at) in kept where file.pathExtension == "txt" && !secureInput() {
            if let text = try? String(contentsOf: file, encoding: .utf8), !text.isEmpty {
                add(kept: text, at: at, by: file.lastPathComponent.hasSuffix(".macos.txt") ? Self.macOS : nil)
            }
            try? files.removeItem(at: file)
        }
        guard audio, recovering == nil, current == nil else { return }
        for (file, at) in kept where file.pathExtension == "wav" {
            guard let pid = pid_t(file.deletingPathExtension().lastPathComponent.dropFirst(Self.keptPrefix.count)),
                  !Self.isHelper(pid) else { continue }
            // No model left to write it down (removed meanwhile): the audio goes rather than wait for one.
            guard let model = models.active else {
                try? files.removeItem(at: file)
                whisperLog.notice("pilot dictation: a take left by helper \(pid) dropped, no speech model on disk")
                continue
            }
            whisperLog.notice("pilot dictation: a take left by helper \(pid) is written down again")
            // One retry: the helper renames the WAV to its own (Dictate.claimed) and takes it away once it answers or fails.
            // Its end here does if it was killed or crashed, under either name, so none waits for a second try in this run
            // and the next one's turn comes; a restart meanwhile leaves it for the next launch.
            recovering = helper.run(["transcribe", model.folder.path, file.path], heard: { [weak self] line in
                if case .text(let text) = line, !text.isEmpty { self?.add(kept: text, at: at, by: model.choice.name) }
            }, ended: { [weak self] status in
                if status != 0 { whisperLog.error("pilot dictation: a kept take could not be written down (exit \(status))") }
                try? files.removeItem(at: file)
                guard let self else { return }
                dropAudio(of: recovering)
                recovering = nil
                if !files.fileExists(atPath: file.path) { collectKept(audio: true) }
            })
            return
        }
    }

    /// The audio `run`'s helper keeps beside the models goes (Dictate.kept).
    private func dropAudio(of run: DictateRun?) {
        if let run { try? FileManager.default.removeItem(at: models.base.appending(path: "\(Self.keptPrefix)\(run.pid).wav")) }
    }

    /// `writer`: the model that just wrote it down; macOS or nil for a text file an earlier helper left.
    private func add(kept text: String, at: Date, by writer: String? = nil) {
        // A password field took the keyboard meanwhile: back beside the models, Sven's alone, for the next look.
        if secureInput() {
            var file = models.base.appending(path: "\(Self.keptPrefix)\(UUID().uuidString).txt")
            FileManager.default.createFile(atPath: file.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? file.setResourceValues(values)
            return
        }
        takes.add(DictationTake(text: text, at: at, model: writer ?? models.active?.choice.name))
        whisperLog.notice("pilot dictation: a kept take, \(text.count) characters, in Recent takes")
        tell(writer.map { "\($0) has written down what you said. Find it in Voice › Recent takes" } ?? "Pilot could not type what you said. Find it in Voice › Recent takes",
             5, Self.openTakes)
    }

    /// Whether `pid` is a pilot-dictate still at work, whose take is its own to answer.
    static func isHelper(_ pid: pid_t) -> Bool { SecureInputMonitor.processName(pid) == "pilot-dictate" }

    func dismissWaitingTip() {
        slowTip?.cancel()
        slowTip = nil
        if waitingTip { waitingTip = false; HUD.dismissTip() }
    }

    /// A command on the last take: that take reads `text` from now, or his words are typed as he said them once he sent it.
    private func change(to text: String, said: String, raw: String, answer: DictateAnswer, by take: Take) async {
        if take === current { dismissWaitingTip() }
        let outcome = await last.change(to: text, take: take.last, spoken: take.target)
        guard outcome != .sent else {
            keep(raw, answer.typed, take)
            return deliver(answer, said: said, by: take)
        }
        keep(raw, text, take)
        let instead = HUD.TipAction(title: "Type it instead") { [weak self, copied = take.copied] in
            self?.deliver(answer, said: said, by: nil, copied: copied)
        }
        tellChanged(outcome, to: text, instead: instead)
    }

    func tell(_ text: String, _ seconds: TimeInterval, _ action: HUD.TipAction?) {
        tip(preface.map { "\($0) \(text)" } ?? text, preface == nil ? seconds : seconds + 3, action)
    }

    /// The tip `tells` gives starts with `line`: a tip takes the place of the one before it, so what he must know is in one.
    func prefaced(_ line: String?, _ tells: () -> Void) {
        preface = line
        tells()
        preface = nil
    }

    /// What a change to the last take came to. `instead`: what a refusal offers, for a command he said.
    func tellChanged(_ outcome: DictationLastTake.Outcome, to text: String, instead: HUD.TipAction? = nil) {
        switch outcome {
        case .changed: tell(text.isEmpty ? "Your last dictation is removed" : "Your last dictation is changed", 6, HUD.TipAction(title: "Undo") { [weak self] in
            Task { await self?.undo() }
        })
        case .copied(let why) where text.isEmpty: tell("Nothing was taken back, because \(why.rawValue)", 8, instead)
        case .copied(let why): tell("Copied instead, because \(why.rawValue). Press ⌘V to paste it.", 8, instead)
        case .password: tell("Nothing was changed, because you're in a password field", 4, nil)
        case .sent: break
        }
    }

    /// The tip's Undo: the last take as it was before its last change.
    private func undo() async {
        let text = last.current?.before ?? ""
        let outcome = await last.undo(clicked: true)
        if outcome != .changed { tellChanged(outcome, to: text) }
    }

    /// The take's words into the app it was spoken to; nil `take`: into the app in front now. `said`: his own words;
    /// `copied`: the copy "my clipboard" means without a take.
    func deliver(_ answer: DictateAnswer, said: String, by take: Take?, copied: Int? = nil) {
        if take == nil || take === current { dismissWaitingTip() }
        if let take, take.cancelled {
            guard !answer.typed.isEmpty else { return }
            cancelled = (answer, said, take.copied)
            return show.recoverable(answer.typed)
        }
        // Words he took back in the same breath leave nothing to type, and nothing to say.
        guard !answer.typed.isEmpty else { return said.isEmpty ? tell("No words heard", 2, nil) : () }
        if secureInput() { return tellSecure() }
        guard let places = answer.clipboard, !places.isEmpty else { type(answer.typed, said: said, into: take?.target); return }
        let words = clipboard.words(take?.copied ?? copied)
        if case .text(let words) = words { type(answer.filled(with: words), said: said, into: take?.target, hasClipboard: true); return }
        // Said as it is, and his own copy is what ⌘V pastes, whatever Copy to clipboard says. A private one never comes back:
        // its app may have cleared it since.
        switch words {
        case .picture, .tooLong: clipboard.uncover()
        default: break
        }
        if type(answer.typed, said: said, into: take?.target, stays: false) { tell(Self.unfilled(words), 6, nil) }
    }

    /// Why "my clipboard" was typed as said.
    static func unfilled(_ words: PasteBack.Words) -> String {
        switch words {
        case .picture: "Your clipboard is a picture. Press ⌘V to paste it."
        case .tooLong(let count): "Your clipboard is too long to type: \(count.formatted(.number.locale(Locale(identifier: "en_GB")))) characters. Press ⌘V to paste it."
        case .isPrivate: "What you copied looks private, so it isn't typed."
        case .changed: "You copied something else since you spoke. Press ⌘V to paste it."
        case .nothing, .text: "You haven't copied any text since Pilot started, so there is nothing to type for “my clipboard”."
        }
    }

    private func tellSecure() { tell("Nothing was typed, because you're in a password field", 3, nil) }

    /// `text` into the app in front, which must be `target` when that is known; else copied. `stays`: Copy to clipboard may
    /// leave it on the clipboard. False when it was not typed.
    @discardableResult
    private func type(_ text: String, said: String, into target: pid_t? = nil, hasClipboard: Bool = false, stays: Bool = true) -> Bool {
        if secureInput() { tellSecure(); return false }
        let front = frontApp()
        if let target, front != target {
            copy(text)
            tell("Your words are copied, because you switched to another app", 4, nil)
            return false
        }
        let spaced = cleansUp && last.wantsSpace(before: text, into: front) ? " " + text : text, keeps = copiesText && stays
        last.typed(text, said: said, into: front, hasClipboard: hasClipboard)
        paste(spaced, keeps ? text : nil)
        whisperLog.notice("pilot dictation: \(text.count) characters pasted\(keeps ? ", left on the clipboard" : "", privacy: .public)")
        return true
    }
}

extension SpeechModel.State {
    /// Downloading or preparing: the row shows Cancel, and a settings process's row reads Pilot's again.
    var isBusy: Bool {
        switch self {
        case .downloading, .preparing: true
        default: false
        }
    }

    /// The state as `pilot model`'s rows say it, the terminal's row too: `state`, then `percent` or `problem`.
    var fields: [String: JSONValue] {
        switch self {
        case .absent: ["state": .string("absent")]
        case .downloading(let fraction): ["state": .string("downloading"), "percent": .number((fraction * 100).rounded())]
        case .preparing: ["state": .string("preparing")]
        case .ready: ["state": .string("ready")]
        case .failed(let why): ["state": .string("failed"), "problem": .string(why)]
        }
    }

    /// Read back from `fields`, as a settings process's row takes Pilot's.
    init?(fields: [String: JSONValue]) {
        switch fields["state"]?.string {
        case "absent": self = .absent
        case "downloading": self = .downloading((fields["percent"]?.number ?? 0) / 100)
        case "preparing": self = .preparing
        case "ready": self = .ready
        case "failed": self = .failed(fields["problem"]?.string ?? "The download stopped. Try again.")
        default: return nil
        }
    }
}
