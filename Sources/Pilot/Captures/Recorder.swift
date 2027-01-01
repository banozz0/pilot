import AppKit
import AVFoundation
import Observation
import OSLog
import PilotCore
import ScreenCaptureKit
import SwiftUI

/// What a recording records (story 192): one display, one window, or an area of a display in its points. Never two
/// displays at once (Sven, 2026-10-16).
enum RecordingSource: Equatable {
    case display(CGDirectDisplayID)
    case area(CGRect, on: CGDirectDisplayID)
    /// One window alone, never its app's others (Sven, 2026-12-12), picked on a display and followed as it moves. `owner`
    /// is its app's process; 0 for Camera only's camera window, which is Pilot's own.
    case window(CGWindowID, owner: pid_t, on: CGDirectDisplayID)

    var display: CGDirectDisplayID {
        switch self {
        case .display(let id), .area(_, let id), .window(_, _, let id): id
        }
    }

    /// The part of its display it records now, in the display's points; nil for all of it, or a window that is gone.
    var part: CGRect? {
        switch self {
        case .display: nil
        case .area(let rect, _): rect
        case .window(let id, _, let display):
            Self.frame(of: id).map { $0.offsetBy(dx: -CGDisplayBounds(display).minX, dy: -CGDisplayBounds(display).minY) }
        }
    }

    /// A window's frame now, in global points from the main display's top left; nil once it is closed.
    nonisolated static func frame(of id: CGWindowID) -> CGRect? {
        let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]]
        return (info?.first?[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
    }

    /// What of the screen a window's recording shows, once the window is at `window`: the file keeps the size it started
    /// with, so a window that grew is shown smaller, whole. `display` keeps it on that display, for a crop of one.
    nonisolated static func view(of window: CGRect, startedAt start: CGSize, on display: CGRect? = nil) -> CGRect {
        guard start.width > 0, start.height > 0 else { return window }
        var k = max(1, window.width / start.width, window.height / start.height)
        if let display { k = min(k, display.width / start.width, display.height / start.height) }
        var view = CGRect(x: window.minX, y: window.minY, width: start.width * k, height: start.height * k)
        if let display {
            view.origin.x = min(max(view.minX, display.minX), display.maxX - view.width)
            view.origin.y = min(max(view.minY, display.minY), display.maxY - view.height)
        }
        return view
    }

    /// The overlay's pick as a source: an area the size of the display is the display; a window is that window alone.
    static func picked(_ result: CaptureOverlay.Result) -> RecordingSource? {
        switch result {
        case .area(let grab, let rect):
            guard rect.width >= 1, rect.height >= 1 else { return nil }
            return rect.size == grab.frame.size ? .display(grab.id) : .area(rect, on: grab.id)
        case .window(let id, let owner, let grab):
            return owner > 0 ? .window(id, owner: owner, on: grab.id) : .display(grab.id)
        case .cancelled, .colour: return nil
        }
    }
}

/// Pilot's screen recorder (spec `capture.html` CP13, CP14; Sven: "as simple as possible: start, pause, resume and stop").
/// An SCStream feeds RecordingWriter on one serial queue; pause and resume are stamped with the host clock the stream
/// stamps its samples with, so the file has no hole. While it records, the top bar shows a red dot, the time, pause and
/// stop (Q162), and the control bar floats at the recorded display's bottom left with stop, pause, restart, delete and
/// the camera (spec `loom-recording.html`, after Loom's). Only the control bar stays out of the recording: Pilot's top
/// bar, its windows and the camera bubble are in it (Sven, build 52). A stream error or a disk under 1 GB free stops it
/// and keeps what was recorded.
@Observable @MainActor
final class Recorder {
    static let shared = Recorder()

    /// Starting covers the Microphone question and the stream starting up: a second press then cancels, never starts a
    /// second stream.
    enum Phase: Equatable { case idle, starting, counting(Int), recording, paused }

    private(set) var phase: Phase = .idle
    /// The control's timer: the same cut as the file's, started at the stream's start.
    private(set) var clock = RecordingClock()
    @ObservationIgnored private var stream: SCStream?
    @ObservationIgnored private var output: RecordingOutput?
    /// The control bar, the one window the stream leaves out, and the count down over the display.
    @ObservationIgnored private var controls: NSPanel?
    @ObservationIgnored private var countdownPanel: NSPanel?
    /// The camera for this recording: a bubble over the screen, or Camera only's window, which is the recording.
    @ObservationIgnored private(set) var camera: CameraStage?
    /// Whether the recording has a bubble, and whether it shows: the control bar's Camera button.
    private(set) var hasBubble = false
    private(set) var cameraOn = false
    /// What the running recording was started with, for Restart.
    @ObservationIgnored private var last: (source: RecordingSource, settings: CaptureSettings, folder: URL)?
    /// The Talk and mark up session the running recording belongs to: it gets the file, in place of what follows a saved
    /// recording. Its tools stay out of the picture, and the pointer is in it, as no one exports it.
    @ObservationIgnored private(set) var talk: TalkMarkup.Take?
    @ObservationIgnored private var diskWatch: Timer?
    @ObservationIgnored private var screenWatch: NSObjectProtocol?
    @ObservationIgnored private var windowWatch: Task<Void, Never>?
    /// The pointer watchers while recording (P71, T29): moves and clicks in other apps and in Pilot's own windows.
    @ObservationIgnored private var clickWatch: [Any] = []
    @ObservationIgnored private var countdown: Task<Void, Never>?
    /// The file being finished after a stop, which quitting waits for.
    @ObservationIgnored private(set) var closing: Task<Void, Never>?
    /// Which start is running: a stop or a second start moves it on, and a start that finds it moved gives up.
    @ObservationIgnored private var session = 0
    @ObservationIgnored var tell: @MainActor (String, HUD.TipAction?) -> Void = { HUD.tip($0, seconds: $1 == nil ? 3 : 8, action: $1) }
    /// Told as a count down starts, with what cancels it, and nil as it ends: the app hands it to the key tap, so Escape
    /// cancels the count whichever app is in front (HyperTap.cancelCountdown).
    @ObservationIgnored var onCounting: ((@MainActor () -> Void)?) -> Void = { _ in }
    /// Whether the control bar, the count down and the camera show; off in tests, which open no window and no camera.
    @ObservationIgnored var showsPanels = true
    /// Microphone's state and its question; a test's fakes.
    @ObservationIgnored var micStatus: @MainActor () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .audio) }
    @ObservationIgnored var askMic: @MainActor () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) }
    /// What follows a saved recording (P71): its thumbnail, the video editor, or the file copied, as Captures › After
    /// capture says; a test's fake.
    @ObservationIgnored var saved: @MainActor (URL) -> Void = { VideoEditor.recorded($0) }
    nonisolated static let log = Logger(subsystem: "dev.banozz.pilot", category: "recording")
    static let minimumFree: Int64 = 1_000_000_000

    var isActive: Bool { phase != .idle }

    /// The recording as the bars and the dropdown say it: its phase, and its time in whole seconds; nil while idle.
    var reading: BarRecording? {
        let seconds = clock.elapsed(at: Self.now()).rounded(.down)
        return switch phase {
        case .idle: nil
        case .starting: .starting
        case .counting(let n): .counting(n)
        case .recording: .recording(seconds)
        case .paused: .paused(seconds)
        }
    }

    #if DEBUG
    /// A render's state: `phase` with `elapsed` seconds on the timer, no stream; `bubble`, a camera bubble that shows.
    func pose(_ phase: Phase, elapsed: Double, bubble: Bool = false) {
        self.phase = phase
        hasBubble = bubble
        cameraOn = bubble
        clock = RecordingClock()
        let now = Self.now()
        _ = clock.place(now - elapsed, track: 0, starts: true)
        if phase == .paused { clock.pause(at: now) }
    }
    #endif

    static func now() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    /// Hyper+Shift+A while recording, starting or counting down; `then` runs once the file is closed (quitting waits on
    /// it), or at once when there is none.
    func stop(then done: (@MainActor () -> Void)? = nil) {
        switch phase {
        case .idle:
            guard let closing else { done?(); return }
            Task { @MainActor in await closing.value; done?() }
        case .starting, .counting:
            session += 1
            countdown?.cancel()
            let isTalks = talk != nil
            end()
            if !isTalks { tell("Recording cancelled.", nil) }
            done?()
        case .recording, .paused:
            finish(reason: nil, then: done)
        }
    }

    /// Hyper+Alt+A, or the control's button.
    func pauseOrResume() {
        guard let output, phase == .recording || phase == .paused else { return }
        let now = Self.now()
        if phase == .recording {
            clock.pause(at: now)
            output.queue.async { output.writer.pause(at: now) }
            phase = .paused
        } else {
            clock.resume(at: now)
            // Where the pointer is now: it may have moved while paused, and a still one sends no moves.
            let at = CGEvent(source: nil)?.location
            output.queue.async {
                output.writer.resume(at: now)
                if let at { output.move(at, time: now) }
            }
            phase = .recording
        }
        Self.log.notice("recording \(self.phase == .paused ? "paused" : "resumed", privacy: .public) at \(RecordingClock.label(self.clock.elapsed(at: now)), privacy: .public)")
    }

    /// Starts recording `source` with `settings`, into `folder`, after the countdown. Microphone is asked here, the first
    /// time Mic is picked, and only then. `camera` is the toolbar's, already showing; without one the recording has none.
    func start(_ source: RecordingSource, settings: CaptureSettings, folder: URL, camera: CameraStage? = nil, talk: TalkMarkup.Take? = nil) {
        guard phase == .idle else { camera?.close(); return }
        guard Self.free(at: folder) ?? Self.minimumFree >= Self.minimumFree else {
            camera?.close()
            return tell("Pilot can't record, because the disk for recordings has less than 1 GB free.", nil)
        }
        session += 1
        let id = session
        phase = .starting
        last = (source, settings, folder)
        self.talk = talk
        MemoryLog.used(.recording)
        use(camera)
        Task { @MainActor in
            let allowed = await micAllowed(settings.audio)
            guard live(id) else { return }
            guard allowed else { return end() }
            if let part = source.part, let screen = NSScreen.with(displayID: source.display) {
                self.camera?.keep(inside: Self.appKit(part, screen: screen))
            }
            showControl(on: source.display)
            // Talk and mark up's Esc ends the session, this with it.
            if talk == nil { onCounting { self.stop() } }
            if settings.countdown > 0 { showCountdown(on: source.display) }
            countdown = Task { @MainActor in
                for n in stride(from: settings.countdown, to: 0, by: -1) {
                    guard live(id) else { return }
                    phase = .counting(n)
                    try? await Task.sleep(for: .seconds(1))
                    if Task.isCancelled { return }
                }
                guard live(id) else { return }
                Self.shut(&countdownPanel)
                phase = .starting
                await begin(source, settings: settings, folder: folder, id: id)
            }
        }
    }

    private func use(_ stage: CameraStage?) {
        camera = stage
        hasBubble = stage?.look == .bubble
        cameraOn = stage != nil
    }

    /// The control bar's Camera: the bubble off and its camera stopped, or back on.
    func toggleCamera() {
        guard let camera, camera.look == .bubble else { return }
        camera.toggle()
        cameraOn = camera.isOn
    }

    /// The control bar's window, which Talk and mark up's pictures leave out.
    var controlsNumber: UInt32? { controls.flatMap { UInt32(exactly: $0.windowNumber) } }

    /// The control bar's Restart: this take dropped, then the same source with the same settings counts down again,
    /// its camera kept on screen.
    func restart() { drop(again: true) }

    /// The control bar's Delete: this take dropped and nothing saved.
    func discard() { drop(again: false) }

    private func drop(again: Bool) {
        guard let last, phase != .idle, phase != .starting else { return }
        session += 1
        countdown?.cancel()
        let stream = self.stream, output = self.output, kept = again ? camera : nil, talk = self.talk
        if again { camera = nil }
        end()
        Self.log.notice("recording \(again ? "restarted" : "deleted", privacy: .public)")
        Task { @MainActor in
            try? await stream?.stopCapture()
            if let output {
                await output.cancel()
                CaptureHistoryStore.shared.forget(output.writer.url)
            }
            if again {
                guard talk?.isLive != false else { kept?.close(); return }
                start(last.source, settings: last.settings, folder: last.folder, camera: kept, talk: talk)
            } else if talk == nil { tell("Recording deleted.", nil) }
        }
    }

    /// `rect` in `screen`'s top-left points as AppKit's global points, bottom left.
    static func appKit(_ rect: CGRect, screen: NSScreen) -> CGRect {
        CGRect(x: screen.frame.minX + rect.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Whether start `id` is still the one running.
    private func live(_ id: Int) -> Bool { session == id && phase != .idle }

    /// Microphone granted, asked now when it never was; else a tip naming where to allow it, and no recording. With no
    /// microphone picked nothing is read or asked.
    private func micAllowed(_ audio: CaptureSettings.Audio) async -> Bool {
        guard audio.mic else { return true }
        switch micStatus() {
        case .authorized: return true
        case .notDetermined:
            if await askMic() { return true }
        default: break
        }
        tell("Pilot can't record, because Microphone is off for it. Allow it, or pick another sound on Captures.",
             MicrophoneGrant.open)
        return false
    }

    /// The stream and the file. After each wait it checks the start is still wanted: one stopped meanwhile stops its
    /// stream and leaves no file.
    private func begin(_ source: RecordingSource, settings: CaptureSettings, folder: URL, id: Int) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard live(id) else { return }
            guard let display = content.displays.first(where: { $0.displayID == source.display }) else { throw Problem.displayGone }
            // Only the control bar stands out of the recording; Pilot's top bar, with its red dot, its windows and the
            // camera bubble are in it.
            let controlsID = controls.map { CGWindowID($0.windowNumber) }
            // And the desktop icons, when Captures › Hide desktop icons is on.
            let toolsID = talk?.session?.toolsWindow
            let mine = content.windows.filter { $0.windowID == controlsID || $0.windowID == toolsID } + (settings.hideDesktopIcons ? content.desktopIcons() : [])
            // The display's own pixels, or its points (Captures › Resolution).
            let scale = settings.recordResolution == .points ? 1 : NSScreen.with(displayID: display.displayID)?.backingScaleFactor ?? 2
            let fps = settings.recordFPS == 30 ? 30 : 60
            let filter: SCContentFilter
            var points = CGSize(width: display.width, height: display.height)
            // The recorded frame in the global top-left space the pointer's places are in (P71).
            var frame = CGDisplayBounds(display.displayID)
            let config = SCStreamConfiguration()
            // The display a window's recording is cut from, when the bubble is in it.
            var crops: CGRect?
            switch source {
            case .display:
                filter = SCContentFilter(display: display, excludingWindows: mine)
            case .window(let windowID, _, _):
                guard let window = content.windows.first(where: { $0.windowID == windowID }) else { throw Problem.windowGone }
                let seen = window.frame.intersection(frame)
                if hasBubble, let bubble = content.windows.first(where: { $0.windowID == camera?.windowID }), !seen.isEmpty {
                    // A window's own capture has no room for the bubble: the display with those two alone, cut to the window.
                    filter = SCContentFilter(display: display, including: [window, bubble])
                    config.sourceRect = seen.offsetBy(dx: -frame.minX, dy: -frame.minY)
                    crops = frame
                    frame = seen
                } else {
                    filter = SCContentFilter(desktopIndependentWindow: window)
                    config.ignoreShadowsSingleWindow = true
                    frame = window.frame
                }
                points = frame.size
            case .area(let rect, _):
                filter = SCContentFilter(display: display, excludingWindows: mine)
                config.sourceRect = rect
                points = rect.size
                frame = rect.offsetBy(dx: frame.minX, dy: frame.minY)
            }
            let size = RecordingWriter.encodable(CGSize(width: points.width * scale, height: points.height * scale))
            config.width = Int(size.width)
            config.height = Int(size.height)
            config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
            config.queueDepth = 8
            // T29: the pointer stays out of the pixels; its places, clicks and shapes go on the track and the export draws
            // it (R1–R4). Clicks are not marked either: Apple's showMouseClicks "will not be affected by showsCursor" and
            // "currently applies when pixelFormat is set to BGRA" (SCStream.h, SDK 27.2), so on these 420v frames it never
            // drew; the editor's Click ring (R4) does.
            config.showsCursor = talk != nil
            config.showMouseClicks = false
            config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            config.capturesAudio = settings.audio.system
            config.excludesCurrentProcessAudio = true
            config.sampleRate = 48_000
            config.channelCount = 2
            config.captureMicrophone = settings.audio.mic
            // The toolbar's microphone; nil is the system's input.
            if settings.audio.mic, let mic = settings.micID { config.microphoneCaptureDeviceID = mic }

            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = CaptureFiles.freeURL(.recording, in: folder, at: Date())
            let writer = try RecordingWriter(url: url, size: size, fps: fps, quality: settings.recordQuality.level,
                                             system: settings.audio.system, mic: settings.audio.mic)
            CaptureHistoryStore.shared.note(url, recording: source)
            // Captures › Show clicks starts this recording's Click ring on (R4).
            if talk == nil { writer.drawsPointer(frame: frame.size, look: PointerLook(clickRing: settings.showClicks)) }
            let shapes = PointerShapes()
            if let shape = shapes.read(at: Self.now(), force: true) { writer.shape(shape) }
            let output = RecordingOutput(writer: writer, frame: frame) { [weak self] error in
                Task { @MainActor in self?.finish(reason: nil, error: error) }
            }
            let stream = SCStream(filter: filter, configuration: config, delegate: output)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
            if settings.audio.system { try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.queue) }
            if settings.audio.mic { try stream.addStreamOutput(output, type: .microphone, sampleHandlerQueue: output.queue) }
            try await stream.startCapture()
            guard live(id) else {
                // Stopped while the stream started: no recording, no file.
                try? await stream.stopCapture()
                await output.cancel()
                return
            }
            self.stream = stream
            self.output = output
            clock = RecordingClock()
            _ = clock.place(Self.now(), track: 0, starts: true)
            phase = .recording
            onCounting(nil)
            watchPointer(output, shapes: shapes)
            watchDisk(folder)
            watchDisplay(display.displayID)
            if case .window(let windowID, _, _) = source { watchWindow(windowID, from: frame, crop: crops, config: config, stream: stream, output: output) }
            Self.log.notice("recording \(String(describing: source), privacy: .public) at \(Int(size.width))×\(Int(size.height)), sound \(settings.audio.rawValue, privacy: .public), \(fps) fps, quality \(settings.recordQuality.rawValue, privacy: .public)")
        } catch {
            guard live(id) else { return }
            Self.log.error("recording did not start: \(String(describing: error), privacy: .public)")
            end()
            tell((error as? SCStreamError)?.code == .userDeclined ? "Screen Recording is off for Pilot. Allow it in Privacy & Security, then press the key again."
                 : "The recording did not start: \(error.localizedDescription)", nil)
        }
    }

    enum Problem: Error, LocalizedError {
        case displayGone, windowGone

        var errorDescription: String? {
            switch self {
            case .displayGone: "That display is gone."
            case .windowGone: "That window is gone."
            }
        }
    }

    /// Stops the stream and closes the file, whatever stopped it; what was recorded is kept. One tip says how it ended:
    /// `reason` when Pilot stopped it on its own (the disk, the display), the stream's error when it stopped by itself.
    private func finish(reason: String?, error: Error? = nil, then done: (@MainActor () -> Void)? = nil) {
        guard let output, phase == .recording || phase == .paused else { done?(); return }
        let stream = self.stream
        let stopped = Self.now(), talk = self.talk
        let length = clock.elapsed(at: stopped)
        end()
        if let error { Self.log.error("recording stopped by the stream: \(String(describing: error), privacy: .public)") }
        if let reason { Self.log.notice("recording stopped: \(reason, privacy: .public)") }
        closing = Task { @MainActor in
            try? await stream?.stopCapture()
            do {
                let seconds = try await output.close(at: stopped)
                let url = output.writer.url
                Self.log.notice("recording saved: \(url.lastPathComponent, privacy: .public), \(RecordingClock.label(seconds), privacy: .public)")
                let pointer = output.writer.pointer
                // Written before the editor can open on it, off the main thread. The prune keeps the track of every
                // recording still in a folder Pilot saved one to: a drawn track is its only pointer.
                let folders = CaptureHistoryStore.shared.recordingFolders()
                if talk == nil { await Task.detached(priority: .userInitiated) { try? pointer.save(for: url, in: VideoEditor.pointerFolder, alsoIn: folders) }.value }
                let head = reason.map { "Recording stopped because \($0), and saved" } ?? (error == nil ? "Recording saved" : "Recording stopped and saved")
                // The thumbnail, the editor or the copy says it was saved; a recording that stopped on its own says why.
                if reason != nil || error != nil {
                    tell("\(head) · \(RecordingClock.label(seconds))", HUD.TipAction(title: "Edit video") { VideoEditor.open(url) })
                }
                if let talk { talk.movie = url } else { saved(url) }
            } catch {
                Self.log.error("recording not saved after \(RecordingClock.label(length), privacy: .public): \(String(describing: error), privacy: .public)")
                tell(error.localizedDescription, nil)
            }
            closing = nil
            done?()
        }
    }

    private func end() {
        phase = .idle
        onCounting(nil)
        stream = nil
        output = nil
        countdown = nil
        diskWatch?.invalidate()
        diskWatch = nil
        if let screenWatch { NotificationCenter.default.removeObserver(screenWatch) }
        screenWatch = nil
        windowWatch?.cancel()
        windowWatch = nil
        clickWatch.forEach(NSEvent.removeMonitor)
        clickWatch = []
        Self.shut(&controls)
        Self.shut(&countdownPanel)
        camera?.close()
        use(nil)
        last = nil
        talk = nil
    }

    private static func shut(_ panel: inout NSPanel?) {
        panel?.orderOut(nil)
        panel = nil
    }

    /// The pointer while recording (P71, T29): its moves and clicks, for the editor's zoom and for the export to draw it,
    /// and its shape when it changes. Watched by NSEvent monitors only while the stream runs (never the bind tap, ADR
    /// 0001), stamped with the host clock the frames are, and placed on the writer's queue. The frames can't carry the
    /// moves any more: with the pointer out of them, a pointer moving over a still screen makes none.
    private func watchPointer(_ output: RecordingOutput, shapes: PointerShapes) {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let seen: (NSEvent) -> Void = { event in
            guard let at = event.cgEvent?.location else { return }
            let now = Self.now()
            let click = clicks.contains(NSEvent.EventTypeMask(type: event.type))
            let shape = shapes.read(at: now, force: click)
            output.queue.async {
                if let shape { output.writer.shape(shape) }
                if click { output.click(at, time: now) } else { output.move(at, time: now) }
            }
        }
        let kinds = clicks.union([.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged])
        clickWatch = [NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: seen),
                      NSEvent.addLocalMonitorForEvents(matching: kinds) { seen($0); return $0 }].compactMap { $0 }
    }

    /// Every 10 s, give or take 2 (story 142: a lean timer wakes with the others).
    private func watchDisk(_ folder: URL) {
        diskWatch = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkDisk(folder) }
        }
        diskWatch?.tolerance = 2
    }

    private func checkDisk(_ folder: URL) {
        guard let free = Self.free(at: folder), free < Self.minimumFree else { return }
        finish(reason: "less than 1 GB is free")
    }

    /// The recorded display unplugged: stop and keep what was recorded, rather than wait on the stream's own error.
    private func watchDisplay(_ id: CGDirectDisplayID) {
        screenWatch = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                                             queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard !NSScreen.screens.contains(where: { $0.displayID == id }) else { return }
                self?.finish(reason: "its display is gone")
            }
        }
    }

    /// The recorded window followed, its frame read ten times a second off the main thread: the pointer is placed on it
    /// where it is now, and a recording cut from a display (`crop`) takes its cut and the camera bubble along. Closed, the
    /// recording stops and is kept.
    private func watchWindow(_ id: CGWindowID, from start: CGRect, crop: CGRect?, config: SCStreamConfiguration, stream: SCStream, output: RecordingOutput) {
        windowWatch = Task { @MainActor [weak self] in
            var last = start
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100), tolerance: .milliseconds(20))
                let window = await Task.detached { RecordingSource.frame(of: id) }.value
                guard let self, !Task.isCancelled else { return }
                guard let window else { return finish(reason: "its window closed") }
                // A cut shows only what is on its display; with none of the window there, it stays where it was.
                let seen = crop.map(window.intersection) ?? window
                let view = RecordingSource.view(of: seen, startedAt: start.size, on: crop)
                guard !seen.isEmpty, view != last else { continue }
                last = view
                output.queue.async { output.frame = view }
                guard let crop else { continue }
                config.sourceRect = view.offsetBy(dx: -crop.minX, dy: -crop.minY)
                do { try await stream.updateConfiguration(config) } catch {
                    Self.log.error("recording: the moved window was not followed: \(String(describing: error), privacy: .public)")
                }
                if let display = self.last?.source.display, let screen = NSScreen.with(displayID: display) {
                    camera?.keep(inside: Self.appKit(config.sourceRect, screen: screen))
                }
            }
        }
    }

    static func free(at folder: URL) -> Int64? {
        var probe = folder
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 { probe.deleteLastPathComponent() }
        return (try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    /// The control bar at the recorded display's bottom left, made before the stream so the stream leaves it out.
    private func showControl(on display: CGDirectDisplayID) {
        guard controls == nil else { return }
        controls = show(RecordingControlBar(recorder: self), on: display) { screen, _ in
            CGPoint(x: screen.visibleFrame.minX + 16, y: screen.visibleFrame.minY + 24)
        }
    }

    /// The count down big in the middle of the recorded display; it goes before the stream starts.
    private func showCountdown(on display: CGDirectDisplayID) {
        guard countdownPanel == nil else { return }
        countdownPanel = show(RecordingCountdown(recorder: self), on: display) { screen, size in
            CGPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2)
        }
        countdownPanel?.ignoresMouseEvents = true
    }

    /// `view` in a recording panel on `display` (the main screen when it is gone), placed by `origin`; nil in a test.
    private func show(_ view: some View, on display: CGDirectDisplayID, origin: (NSScreen, CGSize) -> CGPoint) -> NSPanel? {
        guard showsPanels, let screen = NSScreen.with(displayID: display) ?? NSScreen.main else { return nil }
        let panel = RecordingPanel(view.styled(.hud).pilotTheme())
        panel.setFrameOrigin(origin(screen, panel.frame.size))
        panel.orderFrontRegardless()
        return panel
    }
}

/// The stream's samples into the writer, on the writer's own queue; a stream that stops on its own reports it.
final class RecordingOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let writer: RecordingWriter
    let queue = DispatchQueue(label: "dev.banozz.pilot.recording")
    /// The recorded frame in global top-left points, which the pointer's places are made fractions of; a recorded window's
    /// moves with it. Set on the queue.
    var frame: CGRect
    private let stopped: @Sendable (Error) -> Void
    /// When a move was last kept, host seconds: at most 120 a second.
    private var lastMove = -Double.infinity
    /// Whether the pointer's first place is on the track: read with the first frame, since a still one sends no moves.
    private var seeded = false

    init(writer: RecordingWriter, frame: CGRect, stopped: @escaping @Sendable (Error) -> Void) {
        self.writer = writer
        self.frame = frame
        self.stopped = stopped
    }

    /// A click at `at` (global top-left points) at host `time`; on the queue.
    func click(_ at: CGPoint, time: Double) { writer.point(fraction(at), at: time, click: true) }

    /// The pointer moved to `at` (global top-left points) at host `time`; on the queue. At most 120 a second kept: a
    /// minute of steady moving is a few hundred kilobytes of track.
    func move(_ at: CGPoint, time: Double) {
        guard time - lastMove >= 1.0 / 120 else { return }
        lastMove = time
        writer.point(fraction(at), at: time, click: false)
    }

    private func fraction(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - frame.minX) / max(frame.width, 1), y: (p.y - frame.minY) / max(frame.height, 1))
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen:
            // Only frames with new pixels; an idle frame repeats the last.
            guard let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
                  let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
            writer.append(sample, .video)
            // The pointer's place with the first frame; the monitors send each move after it (T29).
            if !seeded, let at = CGEvent(source: nil)?.location {
                seeded = true
                move(at, time: sample.presentationTimeStamp.seconds)
            }
        case .audio: writer.append(sample, .system)
        case .microphone: writer.append(sample, .mic)
        @unknown default: return
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { stopped(error) }

    /// Finishes the file at host time `stop`, after every sample already queued.
    func close(at stop: Double) async throws -> Double {
        let writer = self.writer
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in queue.async { done.resume() } }
        return try await writer.finish(at: stop)
    }

    /// Drops the file: a recording stopped before it began.
    func cancel() async {
        let writer = self.writer
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in queue.async { writer.cancel(); done.resume() } }
    }
}

/// The system pointer's shape while recording (T29): read at most 5 times a second, and at once on a click; a shape seen
/// before comes from the cache, so only a new one is drawn into a PNG. macOS 27 still answers `currentSystemCursor`,
/// which Apple marks deprecated and says will one day be nil (NSCursor.h): then every shape is the arrow.
@MainActor
final class PointerShapes {
    /// Pixels a point the PNG is drawn at: enough for R2's 3× on a Retina recording.
    static let scale: CGFloat = 6
    private var cache: [Int: CursorTrack.Shape] = [:]
    private var lastRead = -Double.infinity
    private var lastKey: Int?
    private var warned = false

    /// The pointer's shape when it differs from the last one read; nil when it is the same or it is too soon to look.
    func read(at now: Double, force: Bool = false) -> CursorTrack.Shape? {
        guard force || now - lastRead >= 0.2 else { return nil }
        lastRead = now
        let system = Self.system()
        let cursor = system ?? NSCursor.arrow
        if system == nil, !warned {
            warned = true
            Recorder.log.notice("recording: the system pointer's shape is not readable; the export draws the arrow")
        }
        let image = cursor.image
        var hasher = Hasher()
        hasher.combine(cursor.hotSpot.x)
        hasher.combine(cursor.hotSpot.y)
        hasher.combine(image.size.width)
        hasher.combine(image.size.height)
        if let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil)?.dataProvider?.data { hasher.combine(pixels as Data) }
        let key = hasher.finalize()
        guard key != lastKey else { return nil }
        lastKey = key
        if let known = cache[key] { return known }
        guard let shape = Self.shape(cursor) else { return nil }
        cache[key] = shape
        return shape
    }

    /// `NSCursor.currentSystem`, reached by name: Apple deprecates it with no replacement for another app's pointer.
    private static func system() -> NSCursor? {
        NSCursor.perform(NSSelectorFromString("currentSystemCursor"))?.takeUnretainedValue() as? NSCursor
    }

    /// `cursor` as a track keeps it: a PNG at `scale` pixels a point, its size and hot spot in points.
    static func shape(_ cursor: NSCursor) -> CursorTrack.Shape? {
        let size = cursor.image.size
        guard size.width >= 1, size.height >= 1,
              let ctx = CGContext(data: nil, width: Int((size.width * scale).rounded(.up)), height: Int((size.height * scale).rounded(.up)),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        cursor.image.draw(in: CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let picture = ctx.makeImage(), let png = NSBitmapImageRep(cgImage: picture).representation(using: .png, properties: [:]) else { return nil }
        return CursorTrack.Shape(png: png, scale: Double(scale), size: size, hot: cursor.hotSpot)
    }
}

/// The recording's control in the top bar (Q162): a red dot, the time, pause or resume, and stop. While counting down
/// it shows the count. The floating control bar is `RecordingControlBar`.
struct RecordingControl: View {
    @Environment(\.style) private var style
    let recorder: Recorder

    var body: some View {
        HStack(spacing: 6) {
            switch recorder.phase {
            case .idle: EmptyView()
            case .starting:
                Circle().fill(Color.red.opacity(0.5)).frame(width: 8, height: 8)
                Text("Starting…")
            case .counting(let n):
                Circle().fill(Color.red).frame(width: 8, height: 8)
                Text("Recording in \(n)").monospacedDigit()
            case .recording, .paused:
                Circle().fill(recorder.phase == .paused ? Color(style.colors.text3) : .red).frame(width: 8, height: 8)
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    Text(RecordingClock.label(recorder.clock.elapsed(at: Recorder.now()))).monospacedDigit()
                }
                Button { recorder.pauseOrResume() } label: { Image(systemName: recorder.phase == .paused ? "play.fill" : "pause.fill") }
                    .buttonStyle(.plain).help(recorder.phase == .paused ? "Resume" : "Pause")
                Button { recorder.stop() } label: { Image(systemName: "stop.fill") }
                    .buttonStyle(.plain).help("Stop and save")
            }
        }
        .font(style.font(\.caption))
        .padding(.horizontal, 8)
    }
}
