import AppKit
import Carbon.HIToolbox
import Clipboard
import Observation
import OSLog
import PilotCore
import ScreenCaptureKit

/// Talk and mark up (spec talk-and-mark-up, Sven 2026-12-27): one key starts the microphone and puts the drawing tools over
/// the live screen; the same key ends it, and the words and the marked-up pictures go where the text cursor is and stay as
/// one copy in the clipboard list. The screen is never frozen: a drag draws on it, and the toolbar's Click gives the
/// mouse back to the apps until its Draw (Sven, 2026-12-29). Each mark keeps the picture its display showed as it was started. Nothing here runs outside a session: no
/// microphone, no picture, no monitor. A take of its own (pilot-dictate, as PilotDictation's), never dictation's: nothing
/// goes to Recent takes, and it asks no AI. Words, sound and pictures stay on this Mac.
@Observable @MainActor
final class TalkMarkup: ScreenPausing {
    static let shared = TalkMarkup()
    nonisolated static let log = Logger(subsystem: "dev.banozz.pilot", category: "talk")
    /// The most pictures one session keeps; marks past them go on their display's last one.
    static let mostPictures = 20

    /// One mark: its shape and colour, where the words were as it was started, and the picture it is on.
    struct Entry {
        let id: Int, display: CGDirectDisplayID, at: ContinuousClock.Instant
        var heard: String
        var settled = false
        /// Nil while it is being drawn.
        var kind: Mark.Kind?
        var colour: UInt32 = 0
        var page: Int?
    }

    /// A display as a mark was started on it.
    struct Shot: Sendable {
        let display: CGDirectDisplayID, size: CGSize, scale: CGFloat, look: [UInt8], image: CGImage
    }

    /// A shot that is kept, as PNG: 20 of them open would be 300 MB.
    struct Page: Sendable {
        let display: CGDirectDisplayID, size: CGSize, scale: CGFloat, look: [UInt8], png: Data
    }

    /// One session. It goes on by itself once ended, until its words are written down.
    @MainActor final class Take {
        var run: DictateRun?
        var entries: [Entry] = []
        var pages: [Page] = []
        /// The pictures land in the order their marks were started, however long each takes.
        var pictures: Task<Void, Never>?
        var words = ""
        var answer: DictateAnswer?
        var target: TalkMarkupPaste.Place?
        /// The marked-up pictures, drawn while the words are written down; nil for a cancelled session until its Undo.
        var drawn: Task<[Data], Never>?
        var cancelled = false, answered = false
        var nextID = 0
        var failedPicture = false
        var clickTold = false
        /// The recording of the screen (Captures › Also record the screen), once its file is closed.
        var movie: URL?
        private(set) weak var session: TalkMarkup?
        var isLive: Bool { session?.take === self }

        init(session: TalkMarkup) { self.session = session }
    }

    private(set) var take: Take?
    var isLive: Bool { take != nil }
    /// Esc is the session's while it runs (HyperTap.cancelTalk).
    @ObservationIgnored var onLive: @MainActor ((@MainActor () -> Void)?) -> Void = { _ in }

    @ObservationIgnored private let helper: DictateHelper
    @ObservationIgnored private let paste: @MainActor (String, [Data], TalkMarkupPaste.Place?) async -> Void
    @ObservationIgnored private lazy var overlay = TalkMarkupOverlay()
    @ObservationIgnored private var slow: Watch?

    init(helper: DictateHelper = BundledDictateHelper(),
         paste: @escaping @MainActor (String, [Data], TalkMarkupPaste.Place?) async -> Void = { await TalkMarkupPaste(words: $0, pictures: $1).deliver(to: $2) }) {
        self.helper = helper; self.paste = paste
    }

    /// The key: starts a session, or ends the one that runs.
    func toggle() { if isLive { finish() } else { start() } }

    private func start() {
        guard !PilotDictation.shared.isLive else { return HUD.tip("Finish your dictation first, then press the key again.") }
        guard let model = SpeechModels.shared.active else {
            return HUD.tip("Download a speech model first, in Voice › Dictation", seconds: 4, action: PilotDictation.openVoice)
        }
        if let refusal = MicrophoneGrant.shared.refusal(hasInput: MicrophoneGrant.hasInput()) {
            return HUD.tip(refusal.tip, seconds: 4, action: refusal.action)
        }
        guard PilotCapture.shared.permitted() else { return }
        MemoryLog.used(.talkMarkUp)
        let take = Take(session: self)
        take.run = helper.run(["listen", model.folder.path, "--words", "--private"],
                              heard: { [weak self] in self?.heard($0, take) }, ended: { [weak self] in self?.ended($0, take) })
        guard take.run != nil else { return HUD.tip("The speech helper is missing from this build of Pilot", seconds: 4) }
        self.take = take
        onLive { [weak self] in self?.cancel() }
        overlay.open(session: self)
        if CaptureSettingsStore.shared.settings.talkRecords, let display = overlay.display { record(display, .shared, take) }
        TalkMarkupVoice.shared.sync()
        Self.log.notice("talk and mark up: start")
    }

    /// The display he is on, without sound: what he says is written down. Never over a recording of his own.
    private func record(_ display: CGDirectDisplayID, _ store: CaptureSettingsStore, _ take: Take) {
        guard !Recorder.shared.isActive else { return HUD.tip("You are already recording your screen, so Pilot doesn't start a second recording.", seconds: 4) }
        var settings = store.settings
        (settings.audio, settings.countdown) = (.none, 0)
        Recorder.shared.start(.display(display), settings: settings, folder: store.folder(.recording), talk: take)
    }

    /// The tools' window, which a recording leaves out as the pictures do.
    var toolsWindow: CGWindowID? { overlay.toolsNumber }

    /// The key again, or the pill's ✓: it is written down, then pasted.
    func finish() { end(cancelled: false) }

    /// Esc or the pill's ✕: it is still written down, and Undo brings it back.
    func cancel() { end(cancelled: true) }

    /// The screen locked or went to sleep: the session ends, and what it holds is kept, never pasted.
    func pause() { if isLive { finish() } }
    func resume() {}

    private func end(cancelled: Bool) {
        guard let take else { return }
        take.cancelled = cancelled
        take.target = .now
        take.entries.removeAll { $0.kind == nil }
        if !cancelled { take.drawn = draw(take) }
        self.take = nil
        onLive(nil)
        if let line = try? JSONEncoder().encode(DictateBrief(cleanUp: PilotDictation.shared.cleansUp, fixByVoice: false, askAI: false)) {
            take.run?.send(String(decoding: line, as: UTF8.self))
        }
        take.run?.finish()
        // Its own recording alone; a cancelled one is not kept, unless its stream is still starting and has no file.
        if Recorder.shared.talk === take { cancelled && Recorder.shared.phase != .starting ? Recorder.shared.discard() : Recorder.shared.stop() }
        TalkMarkupVoice.shared.sync()
        if cancelled { overlay.close() } else { overlay.writing() }
        // The model normally loads while he speaks; nothing by now means it is being prepared, which can take minutes.
        slow?.cancel()
        slow = cancelled ? nil : Watch.after(4) { if !take.answered { HUD.tip("Pilot is still writing down what you said. It pastes the text when it is ready.", seconds: 5) } }
        Self.log.notice("talk and mark up: \(cancelled ? "cancelled" : "stop", privacy: .public), \(take.entries.count) marks")
    }

    // MARK: The words

    private func heard(_ line: DictateLine, _ take: Take) {
        switch line {
        case .levels(let levels): if take === self.take { overlay.pill.levels(levels) }
        case .partial(let words):
            guard take === self.take else { return }
            take.words = PilotDictation.shared.vocabulary.taught.replaced(words)
            overlay.pill.words(take.words)
            // The live words come a little after they are said: the first ones after a mark hold the word it was drawn at.
            let now = ContinuousClock.now
            for i in take.entries.indices where !take.entries[i].settled && now - take.entries[i].at > .milliseconds(200) {
                take.entries[i].settled = true
                if now - take.entries[i].at < .milliseconds(1500) { take.entries[i].heard = take.words }
            }
        case .inputLost:
            HUD.tip("The microphone was disconnected. Pilot kept what you said and drew.", seconds: 4)
            if take === self.take { finish() }
        case .typed(let answer): take.answer = answer
        case .text(let text): deliver(take.answer?.typed ?? PilotDictation.shared.vocabulary.taught.replaced(text), take)
        case .error(let reason):
            Self.log.error("talk and mark up: \(reason, privacy: .public)")
            switch reason {
            case "microphone": HUD.tip(MicrophoneGrant.offTip, seconds: 4, action: MicrophoneGrant.open)
            case "no input device": HUD.tip(MicrophoneGrant.noInputTip, seconds: 4)
            default: HUD.tip("Pilot could not write down what you said: \(reason)", seconds: 4)
            }
            // What he said is gone; what he drew is not.
            deliver("", take, failed: true)
        // The next session has the model back.
        case .standIn: SpeechModels.shared.active?.prepareInBackground()
        default: break
        }
    }

    private func ended(_ status: Int32, _ take: Take) {
        take.run = nil
        if !take.answered {
            if status != 0 { HUD.tip("The speech helper quit, so what you said is missing.", seconds: 4) }
            deliver("", take, failed: status != 0)
        }
    }

    // MARK: The marks

    /// A mark is started on `display`: its picture is taken now. The mark's id.
    func began(on display: CGDirectDisplayID) -> Int? {
        guard let take else { return nil }
        take.nextID += 1
        let id = take.nextID
        take.entries.append(Entry(id: id, display: display, at: .now, heard: take.words))
        let shot = Task.detached(priority: .userInitiated) { [without = overlay.windowNumbers.union([HUD.tipNumber, Recorder.shared.controlsNumber].compactMap { $0 })] in await SCScreenGrabber().shot(of: display, without: without) }
        let before = take.pictures
        take.pictures = Task { [weak self] in
            await before?.value
            await self?.place(shot.value, id, take)
        }
        return id
    }

    /// The mark is drawn; nil `kind`: too short to be one.
    func drew(_ id: Int, _ kind: Mark.Kind?, colour: UInt32) {
        guard let take, let i = take.entries.firstIndex(where: { $0.id == id }) else { return }
        if let kind { (take.entries[i].kind, take.entries[i].colour) = (kind, colour) } else { take.entries.remove(at: i) }
        overlay.refresh()
    }

    /// A click in Draw, meant for an app under the canvas: once a session, how to reach it.
    func clicked() {
        guard let take, !take.clickTold else { return }
        take.clickTold = true
        HUD.tip("Drag to draw. To use your apps, pick Click on the toolbar.", seconds: 4)
    }

    func undo() {
        guard let take, take.entries.last?.kind != nil else { return }
        take.entries.removeLast()
        overlay.refresh()
    }

    /// The mark's picture came: the display's last one when nothing changed on it since, else a new one.
    private func place(_ shot: Shot?, _ id: Int, _ take: Take) async {
        guard take.entries.contains(where: { $0.id == id }) else { return }
        guard let shot else {
            if !take.failedPicture { HUD.tip("Pilot could not take a picture of the screen for that mark.", seconds: 4) }
            return take.failedPicture = true
        }
        var page = take.pages.lastIndex { $0.display == shot.display }
        if let last = page, take.pages.count < Self.mostPictures, SCScreenGrabber.changed(take.pages[last].look, shot.look) { page = nil }
        if page == nil, let png = await Task.detached(priority: .userInitiated, operation: { PilotCapture.png(shot.image, scale: shot.scale) }).value {
            take.pages.append(Page(display: shot.display, size: shot.size, scale: shot.scale, look: shot.look, png: png))
            page = take.pages.count - 1
            if take.pages.count == Self.mostPictures { HUD.tip("That was the last picture Pilot can add. Your next marks go on this one.", seconds: 5) }
        }
        if let i = take.entries.firstIndex(where: { $0.id == id }) { take.entries[i].page = page }
        if take === self.take { overlay.refresh() }
    }

    /// The marks `display` shows now: those on its newest picture, each with its number. The mark being drawn is the canvas's.
    func shown(on display: CGDirectDisplayID) -> [Mark] {
        guard let take else { return [] }
        let newest = take.pages.lastIndex { $0.display == display }
        return Self.marks(take.entries, size: overlay.size(of: display)) { $0.display == display && ($0.page == nil || $0.page == newest) }
    }

    var count: Int { take?.entries.count { $0.kind != nil } ?? 0 }

    /// Each kept entry as its shape and its number's badge; the numbers count every mark of the session.
    private static func marks(_ entries: [Entry], size: CGSize, where kept: (Entry) -> Bool) -> [Mark] {
        entries.enumerated().flatMap { i, entry -> [Mark] in
            guard let kind = entry.kind, kept(entry) else { return [] }
            return pair(kind, number: i + 1, colour: entry.colour, size: size)
        }
    }

    private static func pair(_ kind: Mark.Kind, number: Int, colour: UInt32, size: CGSize) -> [Mark] {
        let badge = Mark(id: number * 2 + 1, kind: .step(number, at: .zero), colour: colour, size: 4)
        return [Mark(id: number * 2, kind: kind, colour: colour, size: 3),
                Mark(id: badge.id, kind: .step(number, at: TalkMarkUpRules.badge(kind, within: size, diameter: badge.stepDiameter)), colour: colour, size: 4)]
    }

    // MARK: The end

    private func deliver(_ said: String, _ take: Take, failed: Bool = false) {
        guard !take.answered else { return }
        take.answered = true
        // The helper ends a session by itself after ten minutes, or by failing.
        if take === self.take { end(cancelled: false) }
        Task {
            await Recorder.shared.closing?.value
            let marks = take.entries.enumerated().map { (number: $0 + 1, heard: $1.heard) }, movie = take.movie
            let words = await Task.detached(priority: .userInitiated) {
                [TalkMarkUpRules.numbered(said, marks), movie.map { "Screen recording: \($0.path)" }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            }.value
            let pictures = await take.drawn?.value ?? []
            slow?.cancel()
            if self.take == nil { overlay.close() }
            Self.log.notice("talk and mark up: \(said.count) characters, \(marks.count) marks, \(pictures.count) pictures")
            if take.cancelled {
                guard !words.isEmpty || !marks.isEmpty else { return }
                HUD.tip("Cancelled", seconds: 6, action: HUD.TipAction(title: "Undo") {
                    let place = TalkMarkupPaste.Place.now
                    Task { await self.paste(words, self.draw(take).value, place) }
                })
            } else if !words.isEmpty || !pictures.isEmpty {
                await paste(words, pictures, take.target)
            } else if !failed { HUD.tip("You didn't say or draw anything.") }
        }
    }

    /// Each picture with the marks on it, once the last has landed: four at a time.
    private func draw(_ take: Take) -> Task<[Data], Never> {
        Task {
            await take.pictures?.value
            let pages = take.pages.indices.compactMap { i -> (Page, [Mark])? in
                let marks = Self.marks(take.entries, size: take.pages[i].size) { $0.page == i }
                return marks.isEmpty ? nil : (take.pages[i], marks)
            }
            var drawn: [Data] = []
            for start in stride(from: 0, to: pages.count, by: 4) {
                drawn += await withTaskGroup(of: (Int, Data?).self) { group in
                    for i in start..<min(start + 4, pages.count) {
                        let (page, marks) = pages[i]
                        group.addTask(priority: .userInitiated) { (i, Self.picture(page, marks)) }
                    }
                    var some: [(Int, Data?)] = []
                    for await one in group { some.append(one) }
                    return some.sorted { $0.0 < $1.0 }.compactMap(\.1)
                }
            }
            return drawn
        }
    }

    nonisolated private static func picture(_ page: Page, _ marks: [Mark]) -> Data? {
        guard let source = CGImageSourceCreateWithData(page.png as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let marked = ZoomStill.picture(image, marks: marks, scale: page.scale, size: page.size, ground: nil, backing: page.scale, over: true) else { return nil }
        return PilotCapture.png(marked, scale: page.scale)
    }
}

extension SCScreenGrabber {
    /// The longest side a picture keeps, in pixels: what the models read at full size.
    private static let longest: CGFloat = 2576

    /// `display` as it shows now, without Pilot's own drawing windows; nil when macOS gave none.
    func shot(of display: CGDirectDisplayID, without windows: Set<UInt32>) async -> TalkMarkup.Shot? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let shown = content.displays.first(where: { $0.displayID == display }) else { return nil }
            var hidden = content.windows.filter { windows.contains($0.windowID) }
            if await hidesIcons() { hidden += content.desktopIcons() }
            let size = CGSize(width: shown.width, height: shown.height)
            let backing = await MainActor.run { NSScreen.with(displayID: display)?.backingScaleFactor ?? 2 }
            let scale = min(backing, Self.longest / max(size.width, size.height, 1))
            let config = SCStreamConfiguration()
            config.width = Int(size.width * scale)
            config.height = Int(size.height * scale)
            config.showsCursor = false
            config.pixelFormat = kCVPixelFormatType_32BGRA
            let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: shown, excludingWindows: hidden), configuration: config)
            return TalkMarkup.Shot(display: display, size: size, scale: scale, look: Self.look(image), image: image)
        } catch {
            TalkMarkup.log.error("talk and mark up: no picture: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// The picture small and grey, to tell whether the screen changed since the last one.
    private static func look(_ image: CGImage) -> [UInt8] {
        let w = 160, h = 100
        var grey = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &grey, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return [] }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return grey
    }

    /// More than a blinking cursor or the clock: over 0.8% of it looks different.
    static func changed(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return true }
        return zip(a, b).count { abs(Int($0) - Int($1)) > 16 } * 125 > a.count
    }
}
