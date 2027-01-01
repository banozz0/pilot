import Clipboard
import AppKit
import ImageIO
import ImageScale
import Observation
import OSLog
import PilotCore
import ScreenCaptureKit
import UniformTypeIdentifiers

/// The capture settings, saved as they change: the engine the capture keys use and the two folders (Q157, Q163).
@Observable @MainActor
final class CaptureSettingsStore {
    static let shared = CaptureSettingsStore()

    var settings: CaptureSettings { didSet { save() } }
    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "capture.settings"

    init(defaults: UserDefaults = .pilot()) {
        self.defaults = defaults
        settings = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(CaptureSettings.self, from: $0) } ?? .default
    }

    func folder(_ kind: CaptureKind) -> URL { settings.folder(kind) }

    private func save() {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: Self.key) }
    }
}

/// Pilot's own capture (spec `capture.html` CP2, CP3): a press grabs every display at once through ScreenCaptureKit,
/// then full screen saves the one under the pointer, while area and window lay the frozen stills out to pick from. The
/// result is copied and saved to the captures folder. Nothing here asks Screen Recording, or its state, before a press
/// (ADR 0012, amended 2026-10-16). Every capture logs how long the grab took from the press, the targets being 17 ms and
/// 165 ms; an overlay's line, at its close, adds the window list, the overlay shown, its first frame and its first
/// tracked pointer move (capture-lag).
@MainActor
final class PilotCapture {
    static let shared = PilotCapture()

    /// `qr` is Read a QR code's screen area (QRCodes): Capture text's overlay, its codes shown in a panel.
    enum Request: String { case area, window, fullScreen, record, scroll, scrollUp, ocr, qr, repeatArea, delayed, subject, colour }

    let grabber: any ScreenGrabbing
    let store: CaptureSettingsStore
    private let defaults: UserDefaults
    /// The image and file a capture produced; the app copies, saves and tips, a test records.
    var deliver: @MainActor (CGImage, CGFloat) -> Void
    /// Says what happened in one line; the app's HUD tip.
    var tell: @MainActor (String, HUD.TipAction?) -> Void
    /// Where a capture or a colour is copied; a test's own board.
    var pasteboard: NSPasteboard = .general
    /// Reads text and codes (Hyper+X, the editor's Read text); a fake in tests.
    var reader: any LineReading = CaptureText.standard
    /// Cuts the subject out (Capture subject, P72); a fake in tests.
    var subjects: any SubjectCutting = CaptureText.subjects
    private(set) var overlay: CaptureOverlay?
    /// False in tests: the overlay is made, never put on Sven's screen.
    var overlaysVisible = true
    /// How long a grab may take before the press is given up, so a hung ScreenCaptureKit never leaves the keys dead.
    var grabTimeout: Duration = .seconds(5)
    /// A delayed capture's tick (CP10); a test's is short.
    var delayStep: Duration = .seconds(1)
    /// The delayed capture counting down, which its key again cancels.
    private(set) var counting: Task<Void, Never>?
    private static let lastAreaKey = "capture.lastArea"
    /// The screen the area just delivered was cut from (P77), for the save to hand to the history, which keeps it for
    /// uncrop while the capture's thumbnail or editor is up. Matched by the capture's picture itself (an id could be
    /// reused by a later picture), taken by its own save only: another capture saved meanwhile leaves it be.
    private var pendingScreen: (image: CGImage, grab: CaptureGrab)?

    /// The last area captured, on its display, kept across launches: Hyper+Alt+S takes it again.
    var lastArea: LastArea? {
        get { defaults.data(forKey: Self.lastAreaKey).flatMap { try? JSONDecoder().decode(LastArea.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.lastAreaKey) }
    }
    /// Records what the overlay picks for Hyper+Shift+A (story 192).
    let recorder: Recorder
    private var grabbing = false
    /// Which press is grabbing; a grab that answers after its press was given up is dropped.
    private var attempt = 0
    nonisolated static let log = Logger(subsystem: "dev.banozz.pilot", category: "captures")
    static let askedKey = "capture.askedScreenRecording"

    init(grabber: any ScreenGrabbing = SCScreenGrabber(), store: CaptureSettingsStore = .shared, defaults: UserDefaults = .pilot(),
         recorder: Recorder = .shared,
         deliver: (@MainActor (CGImage, CGFloat) -> Void)? = nil,
         tell: @escaping @MainActor (String, HUD.TipAction?) -> Void = { HUD.tip($0, seconds: $1 == nil ? 3 : 8, action: $1) }) {
        self.grabber = grabber
        self.store = store
        self.recorder = recorder
        self.defaults = defaults
        self.tell = tell
        self.deliver = { _, _ in }
        self.deliver = deliver ?? { [unowned self] image, scale in Task { await self.saveAndEdit(image, scale: scale) } }
    }

    /// A capture key pressed. A second press while the overlay shows closes it, so a key never leaves it up; the record
    /// key while a recording runs or counts down stops it. `taken` runs once a full screen's still is grabbed (the
    /// keyboard lock's Screenshot, whose screen hides the thumbnail). `box` is the mode Capture tool opens the capture box
    /// in (pilot-ui-redesign T23); none given, the press captures at once, as every specific capture bind does.
    func run(_ request: Request, box: CaptureBox? = nil, taken: (@MainActor () -> Void)? = nil) {
        if let overlay { return overlay.close() }
        if let timing {
            timing.cancel()
            self.timing = nil
            return tell("Capture cancelled.", nil)
        }
        if request == .record, recorder.isActive { return recorder.stop() }
        if request == .scroll || request == .scrollUp, let scrolling { return scrolling.end() }
        var box = box
        // A recording counts down as Recording › Count down first says, until the box's T changes it.
        if box?.what == .record { box?.timer = store.settings.countdown }
        // The box's Scroll goes down and its Text copies, whichever mode it ends in.
        if box != nil { scrollingUp = false; readingCodes = false }
        if request == .scroll || request == .scrollUp { scrollingUp = request == .scrollUp }
        if request == .ocr || request == .qr { readingCodes = request == .qr }
        if request == .delayed { return delayed() }
        if request == .repeatArea, lastArea == nil { return tell("You haven't captured an area yet. Drag one with Hyper+S first.", nil) }
        guard !grabbing, permitted() else { return }
        MemoryLog.used(.capture)
        // A tip still showing (the last capture's, a countdown's) is not part of the screen Sven means to capture.
        HUD.dismissTip()
        grabbing = true
        attempt += 1
        let mine = attempt, start = ContinuousClock.now
        Task { @MainActor [grabTimeout] in
            try? await Task.sleep(for: grabTimeout)
            guard grabbing, attempt == mine else { return }
            Self.log.error("capture \(request.rawValue, privacy: .public): the grab took over \(Self.ms(grabTimeout), privacy: .public) ms, given up")
            attempt += 1
            grabbing = false
            tell("The screen did not answer. Press the key again.", nil)
        }
        // The window list is read beside the grab, off the main actor, for the overlay alone (capture-lag: read after it,
        // on the main actor, it held the overlay back by up to 60 ms). The overlay shows on the stills and the list lands
        // in it after (feel audit F7: waiting for it held the overlay back 40 to 116 ms a press).
        // Repeat area and a full screen bind take the still at once; every other press puts the overlay up.
        let direct = request == .repeatArea || (request == .fullScreen && box == nil)
        Task { @MainActor [grabber] in
            async let stills = grabber.displays()
            async let listed: [CaptureSelection.Window] = direct ? [] : ((try? await grabber.windows()) ?? [])
            do {
                let grabs = try await stills
                guard attempt == mine else { return }
                grabbing = false
                let grabbed = ContinuousClock.now - start
                guard !grabs.isEmpty else { return tell("Nothing was captured, because no display answered.", nil) }
                if request == .repeatArea, let last = lastArea {
                    // The same rectangle on the same display; the display under the pointer when that one is gone.
                    let grab = grabs.first { $0.id == last.display } ?? Self.underPointer(grabs)
                    Self.log.notice("capture repeatArea: grab \(Self.ms(grabbed), privacy: .public) ms")
                    return finish(.area(grab, last.rect.intersection(CGRect(origin: .zero, size: grab.frame.size))))
                }
                if request == .fullScreen, box == nil {
                    let grab = Self.underPointer(grabs)
                    Self.log.notice("capture fullScreen: grab \(Self.ms(grabbed), privacy: .public) ms")
                    deliver(grab.image, grab.scale)
                    taken?()
                    return
                }
                let hyper = Engine.shared?.hyperHeld == true
                // One line as the overlay closes, every time from the press: how soon it showed, drew and followed the pointer.
                let shown = show(grabs, mode: request == .window ? .window : .area, purpose: Self.purpose(request), box: box) { t in
                    func since(_ at: ContinuousClock.Instant?) -> String { at.map { "\(Self.ms($0 - start)) ms" } ?? "none" }
                    let move = t.move.map { "\(since($0.at)) (\($0.source)); key panel \($0.key ? "yes" : "no"), Pilot active \($0.active ? "yes" : "no")" } ?? "none"
                    Self.log.notice("capture \(request.rawValue, privacy: .public): grab \(Self.ms(grabbed), privacy: .public) ms, windows \(since(t.windows), privacy: .public), shown \(since(t.shown), privacy: .public), first frame \(since(t.frame), privacy: .public), first move \(move, privacy: .public), first mouse-moved event \(since(t.event), privacy: .public), Hyper held at show \(hyper ? "yes" : "no", privacy: .public)")
                }
                // Into the overlay just shown, never one a close and a new press put up meanwhile.
                let windows = await listed
                shown.land(windows)
            } catch {
                guard attempt == mine else { return }
                grabbing = false
                failed(error)
            }
        }
    }

    /// A delayed capture (CP10): a count of Captures › Delay seconds in a tip, then the frozen overlay as Hyper+S's, so
    /// a menu or a hover state opened meanwhile is in it. Its key again cancels the count.
    private func delayed() {
        if let counting {
            counting.cancel()
            self.counting = nil
            return tell("Capture cancelled.", nil)
        }
        let seconds = max(1, store.settings.delay)
        tell("Capturing in \(seconds)…", nil)
        counting = Task { @MainActor [delayStep] in
            for n in stride(from: seconds - 1, through: 0, by: -1) {
                try? await Task.sleep(for: delayStep)
                if Task.isCancelled { return }
                if n > 0 { tell("Capturing in \(n)…", nil) }
            }
            counting = nil
            run(.area)
        }
    }

    /// The box's timer: "Capturing in n…" in a tip each second for `seconds`; false when the task was cancelled meanwhile.
    private func countDown(_ seconds: Int) async -> Bool {
        for n in stride(from: seconds, to: 0, by: -1) {
            tell("Capturing in \(n)…", nil)
            try? await Task.sleep(for: delayStep)
            if Task.isCancelled { return false }
        }
        return true
    }

    /// Screen Recording granted, else Pilot's own line on why with Allow (the first time) or where to allow it (after).
    /// Asked only here, at a press.
    func permitted() -> Bool {
        if grabber.allowed() { return true }
        if defaults.bool(forKey: Self.askedKey) {
            tell("Screen Recording is off for Pilot. Allow it in Privacy & Security, then press the key again.",
                 HUD.TipAction(title: "Open") { PermissionDragPanel.openScreenRecording() })
        } else {
            tell("Pilot needs Screen Recording to capture your screen. It captures only when you press a capture key.",
                 HUD.TipAction(title: "Allow…") { [self] in askFirstTime() })
        }
        return false
    }

    /// Onboarding's Allow, which counts as a capture press (ADR 0012, amended 2026-10-28): macOS's prompt the first
    /// time, the pane with the drag helper after.
    func askScreenRecording() {
        guard !grabber.allowed() else { return }
        if defaults.bool(forKey: Self.askedKey) { return PermissionDragPanel.openScreenRecording() }
        askFirstTime()
    }

    /// macOS's prompt, remembered as asked so the next press says where to allow it.
    private func askFirstTime() {
        defaults.set(true, forKey: Self.askedKey)
        grabber.ask()
    }

    private func failed(_ error: Error) {
        Self.log.error("capture: \(String(describing: error), privacy: .public)")
        if (error as? SCStreamError)?.code == .userDeclined {
            // Granted but refused: macOS applies a fresh grant only once Pilot reopens (Sven, Build 71).
            if grabber.allowed() {
                tell("Quit and reopen Pilot. Screen Recording works after that.",
                     HUD.TipAction(title: "Quit & Reopen") { PermissionDragPanel.relaunch() })
            } else {
                tell("Screen Recording is off for Pilot. Allow it in Privacy & Security, then press the key again.",
                     HUD.TipAction(title: "Open") { PermissionDragPanel.openScreenRecording() })
            }
        } else {
            tell("The capture failed: \(error.localizedDescription)", nil)
        }
    }

    static func purpose(_ request: Request) -> CaptureOverlay.Purpose {
        switch request {
        case .record: .record
        case .scroll, .scrollUp: .scroll
        case .ocr, .qr: .ocr
        case .subject: .subject
        case .colour: .colour
        default: .capture
        }
    }

    @discardableResult
    /// The overlay on the stills; its windows land after (CaptureOverlay.land).
    private func show(_ grabs: [DisplayGrab], mode: CaptureSelection.Mode, purpose: CaptureOverlay.Purpose,
                      box: CaptureBox? = nil, tracked: ((CaptureOverlay.Tracking) -> Void)? = nil) -> CaptureOverlay {
        let overlay = CaptureOverlay(grabs: grabs, windows: [], mode: mode, purpose: purpose, box: box, visible: overlaysVisible) { [weak self] outcome in
            guard let self else { return }
            // The box's letters may have changed what the pick is for: the mode it ends in decides; the windows as landed.
            let box = self.overlay?.box, purpose = self.overlay?.purpose ?? purpose, windows = self.overlay?.windows ?? []
            self.overlay = nil
            // A recording's box timer is its count down, off included; any other capture waits it out, then takes the screen.
            if purpose == .record { return self.take(outcome, purpose: purpose, windows: windows, countdown: box?.timer) }
            guard let box, box.timer > 0, outcome.picked else { return self.take(outcome, purpose: purpose, windows: windows) }
            self.after(box.timer, outcome, purpose: purpose, windows: windows)
        }
        overlay.tracked = tracked
        self.overlay = overlay
        overlay.show()
        return overlay
    }

    /// What a pick ends in, for what it was for. `countdown` is the box's timer, which a recording counts down first.
    private func take(_ outcome: CaptureOverlay.Result, purpose: CaptureOverlay.Purpose, windows: [CaptureSelection.Window], countdown: Int? = nil) {
        if let take = areaTaker(purpose) {
            if case .area(let grab, let rect) = outcome { take(grab, rect) }
        } else if purpose == .record {
            if let source = RecordingSource.picked(outcome) {
                var settings = store.settings
                if let countdown { settings.countdown = countdown }
                recorder.start(source, settings: settings, folder: store.folder(.recording))
            } else if case .area = outcome {
                tell("Nothing was recorded, because the area is too small. Drag a bigger one.", nil)
            }
        } else {
            // The windows go with an area's screen, so its crop snaps to their edges (C3).
            finish(outcome, windows: windows)
        }
    }

    /// The capture box's timer (Q257) counting down before a capture.
    private(set) var timing: Task<Void, Never>?

    /// The box's timer: a count in a tip, then the screen grabbed again, so the capture is the screen after the wait, in
    /// the area or window picked on the frozen one. Any capture key cancels the count.
    private func after(_ seconds: Int, _ outcome: CaptureOverlay.Result, purpose: CaptureOverlay.Purpose, windows: [CaptureSelection.Window]) {
        // An area keeps only its display and rectangle through the wait, so the frozen still is let go now.
        var area: (display: CGDirectDisplayID, rect: CGRect)?
        if case .area(let frozen, let rect) = outcome { area = (frozen.id, rect) }
        let window = area == nil ? outcome : nil
        timing = Task { @MainActor in
            guard await countDown(seconds) else { return }
            timing = nil
            HUD.dismissTip()
            if let window { return take(window, purpose: purpose, windows: windows) }
            guard let area, let grabs = try? await grabber.displays(), !grabs.isEmpty else {
                return tell("The screen did not answer. Press the key again.", nil)
            }
            take(.area(grabs.first { $0.id == area.display } ?? Self.underPointer(grabs), area.rect), purpose: purpose, windows: windows)
        }
    }

    /// What takes the area a text, scrolling or subject pick ends with; nil for the purposes that take more than an area.
    private func areaTaker(_ purpose: CaptureOverlay.Purpose) -> ((DisplayGrab, CGRect) -> Void)? {
        switch purpose {
        case .ocr: read
        case .scroll: scroll
        case .subject: cutSubject
        default: nil
        }
    }

    /// Reads an area's text and codes onto the pasteboard (Hyper+X), off the main thread; nothing is saved.
    private func read(_ grab: DisplayGrab, _ rect: CGRect) {
        guard let cut = grab.crop(rect) else { return tell("Nothing was read, because the area is too small. Drag a bigger one.", nil) }
        let codes = readingCodes
        Task { @MainActor in
            let lines = await Self.read(cut, scale: grab.scale, with: reader)
            if codes { return QRCodes.show(lines, from: "that area") }
            if !lines.isEmpty {
                pasteboard.clearContents()
                pasteboard.setString(ReadLines.copied(lines), forType: .string)
            }
            Self.log.notice("capture text: \(lines.count, privacy: .public) lines")
            tell(CaptureText.said(lines), nil)
        }
    }

    /// Capture subject (P72): the area's subjects with the background made transparent, copied and saved as any
    /// capture; Vision runs in pilot-text, off the main thread. An area with none says so and saves nothing.
    private func cutSubject(_ grab: DisplayGrab, _ rect: CGRect) {
        guard let cut = grab.crop(rect) else { return tell("Nothing was captured, because the area is too small. Drag a bigger one.", nil) }
        tell("Cutting out the subject…", nil)
        // Encoded at once, so the display's still is let go before the helper's run, which can take a minute on a new build.
        let scale = grab.scale, png = Self.encoding(cut, scale: scale)
        Task { @MainActor in
            let start = ContinuousClock.now
            let image = await Self.subject(of: png, with: subjects)
            Self.log.notice("capture subject: \(image.map { "\($0.width)×\($0.height)" } ?? "none", privacy: .public), \(Self.ms(ContinuousClock.now - start), privacy: .public) ms")
            guard let image else { return tell("Pilot found no person or thing to cut out in that area.", nil) }
            HUD.dismissTip()
            deliver(image, scale)
        }
    }

    /// `image` framed in Every capture's `look` (C11) and encoded as PNG, off the main thread: a blurred look over a 5K
    /// capture takes a while.
    static func framedPNG(_ image: CGImage, scale: CGFloat, look: Backdrop) -> Task<Data?, Never> {
        let still = Unchecked(image)
        return Task.detached(priority: .userInitiated) { MarkupRenderer.framed(still.value, look, scale: scale).flatMap { png($0, scale: scale) } }
    }

    /// `image` encoded as PNG off the main thread, holding it only until it is encoded.
    static func encoding(_ image: CGImage, scale: CGFloat) -> Task<Data?, Never> {
        let still = Unchecked(image)
        return Task.detached(priority: .userInitiated) { png(still.value, scale: scale) }
    }

    /// The subjects of the picture `png` encodes, on a clear background and cropped to them, decoded off the main thread.
    static func subject(of png: Task<Data?, Never>, with cutter: any SubjectCutting) async -> CGImage? {
        guard let png = await png.value, let out = await cutter.subject(in: png) else { return nil }
        return await Task.detached(priority: .userInitiated) {
            CGImageSourceCreateWithData(out as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }.map(Unchecked.init)
        }.value?.value
    }

    /// `image`'s lines and codes, encoded and read off the main thread.
    static func read(_ image: CGImage, scale: CGFloat, with reader: any LineReading) async -> [ReadLine] {
        guard let png = await encoding(image, scale: scale).value else { return [] }
        return await reader.lines(in: png)
    }

    /// The scrolling capture under way, which Hyper+D again ends.
    private(set) var scrolling: ScrollCapture?
    /// The next scrolling capture goes up (Capture scrolling, upward).
    private var scrollingUp = false
    /// The next text read is Read a QR code's: its codes go to a panel, not the pasteboard.
    private var readingCodes = false

    /// Starts a scrolling capture of `rect` on `grab`'s display; its stitched image is copied and saved as any capture.
    private func scroll(_ grab: DisplayGrab, _ rect: CGRect) {
        let area = rect.intersection(CGRect(origin: .zero, size: grab.frame.size)).integral
        guard area.width >= 8, area.height >= 8 else { return tell("Nothing was captured, because the area is too small. Drag a bigger one.", nil) }
        let capture = ScrollCapture(area: area, display: grab.id, scale: grab.scale, displayFrame: grab.frame, auto: store.settings.autoScroll,
                                    upward: scrollingUp) { [weak self] image, why in
            guard let self else { return }
            self.scrolling = nil
            if let image { self.deliver(image, grab.scale) } else if let why { self.tell(why, nil) }
        }
        scrolling = capture
        guard overlaysVisible else { return }
        let screen = NSScreen.screens.first { $0.displayID == grab.id }?.frame ?? CGRect(origin: .zero, size: grab.frame.size)
        Task { await capture.start(frame: screen) }
    }

    /// The overlay is done: it has closed itself; take what it picked.
    private func finish(_ outcome: CaptureOverlay.Result, windows: [CaptureSelection.Window] = []) {
        overlay = nil
        switch outcome {
        case .cancelled: break
        case .area(let grab, let rect):
            guard let image = grab.crop(rect) else {
                return tell("Nothing was captured, because the area is too small. Drag a bigger one.", nil)
            }
            lastArea = LastArea(display: grab.id, rect: rect)
            pendingScreen = Self.screen(of: image, cutFrom: grab, rect, keep: store.settings.afterCapture != .copy,
                                        windows: CaptureSelection.windows(windows, on: grab.frame).map(\.frame))
                .map { (image, $0) }
            deliver(image, grab.scale)
        case .window(let id, _, let grab):
            Task { @MainActor in
                do { deliver(try await grabber.window(id, scale: grab.scale), grab.scale) } catch { failed(error) }
            }
        case .colour(let hex):
            pasteboard.clearContents()
            pasteboard.setString(hex, forType: .string)
            tell("Copied \(hex)", nil)
        }
    }

    /// The display the pointer is on, else the first.
    static func underPointer(_ grabs: [DisplayGrab]) -> DisplayGrab {
        let p = NSEvent.mouseLocation
        let primary = NSScreen.screens.first?.frame.height ?? 0
        let flipped = CGPoint(x: p.x, y: primary - p.y)
        return grabs.first { $0.frame.contains(flipped) } ?? grabs[0]
    }

    nonisolated static func ms(_ d: Duration) -> Int { Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000) }

    // MARK: Output

    /// The screen an area capture was cut from, as uncrop needs it: none for the whole display (there is nothing round
    /// it), or when nothing follows the capture (After capture: Copy) to show it in.
    static func screen(of image: CGImage, cutFrom grab: DisplayGrab, _ rect: CGRect, keep: Bool, windows: [CGRect] = []) -> CaptureGrab? {
        let size = CGSize(width: grab.image.width, height: grab.image.height)
        let pixels = CaptureSelection.pixels(rect, scale: grab.scale, within: size)
        guard keep, pixels.size != size, Int(pixels.width) == image.width, Int(pixels.height) == image.height else { return nil }
        return CaptureGrab(image: grab.image, taken: pixels, scale: grab.scale, windows: windows, display: grab.frame.origin)
    }

    /// Every capture: copied and saved, then what Captures › After capture says (build 54): a thumbnail in the corner,
    /// the editor at once, or the copy alone with its tip. An area's screen is kept beside it for uncrop (P77). With a look
    /// on every capture (C11) the copy is framed in it; the file stays the capture as taken.
    func saveAndEdit(_ image: CGImage, scale: CGFloat) async {
        let after = store.settings.afterCapture
        var screen: CaptureGrab?
        if let pending = pendingScreen, pending.image === image { screen = pending.grab; pendingScreen = nil }
        let file = await save(image, scale: scale, tip: after == .copy, frame: BackdropLibrary.shared.everyCapture?.backdrop)
        if let screen, let file { CaptureHistoryStore.shared.keepGrab(screen, for: file) }
        let still = Unchecked(image)
        let follow: @MainActor () -> Void = { [afterCapture] in afterCapture(still.value, scale, file, after) }
        if let holdAfter { holdAfter(follow) } else { follow() }
    }

    /// Set while something covers the screen (the keyboard lock's Screenshot): it gets what follows a saved capture, the
    /// thumbnail or the editor, to run once the screen is clear.
    var holdAfter: (@MainActor (@escaping @MainActor () -> Void) -> Void)?

    /// What follows a saved capture; a test's records it.
    var afterCapture: @MainActor (CGImage, CGFloat, URL?, CaptureSettings.AfterCapture) -> Void = { image, scale, file, after in
        let look = BackdropLibrary.shared.everyCapture?.backdrop
        switch after {
        case .thumbnail: CaptureThumbnails.show(image, scale: scale, file: file, capture: .shared, look: look)
        case .editor: CaptureEditor.show(image, scale: scale, file: file, capture: .shared, backdrop: look)
        case .copy: break
        }
    }


    /// Copies the capture and saves it as PNG in the captures folder, its DPI set from its scale so it opens at its size;
    /// the file, or nil when it was not saved. The encoding and the write run off the main thread, where the Hyper tap's
    /// run loop source is; the pasteboard and the tip come back to it. No tip when the editor opens instead. `frame` is
    /// Every capture's look (C11): the copy is framed in it, the file is not.
    @discardableResult
    func save(_ image: CGImage, scale: CGFloat, tip: Bool = true, frame: Backdrop? = nil) async -> URL? {
        let folder = store.folder(.capture), still = Unchecked(image)
        // The framed copy draws while the file is written.
        let framing = frame.map { Self.framedPNG(image, scale: scale, look: $0) }
        let saved = await Task.detached(priority: .userInitiated) { Self.encodeAndWrite(still.value, scale: scale, in: folder) }.value
        guard let png = saved.png else { tell("Pilot could not turn the capture into a picture file.", nil); return nil }
        let copy = await framing?.value
        pasteboard.clearContents()
        pasteboard.setData(copy ?? png, forType: .png)
        switch saved.file {
        case .success(let url):
            Self.log.notice("capture saved: \(url.lastPathComponent, privacy: .public), \(image.width)×\(image.height)")
            CaptureHistoryStore.shared.note(url, kind: .capture)
            if tip {
                tell("Copied, and saved to \(Self.shortPath(folder))", HUD.TipAction(title: "Show") {
                    NSWorkspace.shared.revealShowing([url])
                })
            }
            return url
        case .failure(let error):
            Self.log.error("capture not saved: \(error.localizedDescription, privacy: .public)")
            tell("Copied, but not saved. \(error.localizedDescription)", nil)
            return nil
        }
    }

    /// `png` written next to `file` as its name plus `suffix` ("Capture … edited.png"), or under a new capture name in
    /// `folder` when there is no file; never over another file. Off the main thread.
    nonisolated static func write(_ png: Data, near file: URL?, in folder: URL, suffix: String) -> URL? {
        guard let file else { return try? encodeAndWrite(png: png, in: folder).get() }
        return ImageFiles.write(png, in: file.deletingLastPathComponent(), stem: file.deletingPathExtension().lastPathComponent, suffix: suffix, ext: "png")
    }

    /// The PNG, and the file it went to: never over another file, the next free name taken when one appears meanwhile.
    nonisolated static func encodeAndWrite(_ image: CGImage, scale: CGFloat, in folder: URL) -> (png: Data?, file: Result<URL, Error>) {
        guard let png = png(image, scale: scale) else { return (nil, .failure(CocoaError(.fileWriteUnknown))) }
        return (png, encodeAndWrite(png: png, in: folder))
    }

    nonisolated static func encodeAndWrite(png: Data, in folder: URL) -> Result<URL, Error> {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var tries = 0
            while true {
                let url = CaptureFiles.freeURL(.capture, in: folder, at: Date())
                do {
                    try png.write(to: url, options: .withoutOverwriting)
                    return .success(url)
                } catch CocoaError.fileWriteFileExists where tries < 5 {
                    tries += 1
                }
            }
        } catch {
            return .failure(error)
        }
    }

    nonisolated static func png(_ image: CGImage, scale: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        let dpi = 72 * scale
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// `~/Pictures/Pilot` as "Pictures/Pilot"; a folder outside home as its full path.
    static func shortPath(_ url: URL) -> String {
        let home = NSHomeDirectory() + "/"
        var path = url.path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path.hasPrefix(home) ? String(path.dropFirst(home.count)) : path
    }
}
