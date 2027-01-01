import AppKit
import Observation
import OSLog
import PilotCore
import ScreenCaptureKit
import SwiftUI

/// A scrolling capture (spec `capture.html` CP11; Sven, build 52: auto-scroll, and upward): Sven drags the
/// part that scrolls; an SCStream watches that area and ScrollStitch adds what scrolls into view, below or above. With
/// Captures › Pilot scrolls for you on, Pilot scrolls it itself, half the area at a time, with scroll-wheel events at the
/// area (never a key, so ADR 0001 holds), until three steps add nothing (the end of the page) or a click; the pointer
/// moved off the area or a scroll of Sven's own hands over to him, so he picks where it ends. Off, he scrolls himself. An
/// accent frame rings the area, everything outside it is dimmed a little on every screen, a small map beside it shows the
/// capture so far (ScrollMap), and a small control under it shows the height so far, Done and Cancel; the capture ends
/// and keeps what it caught at Done, Hyper+D again or Return (the tap takes it, HyperTap.endScrollCapture), three seconds
/// after the last new rows, or at 20,000 pixels, and is then copied and saved like any capture. Cancel or Esc
/// (HyperTap.cancelScrollCapture) throws it away. The stream leaves out the ring, the dimming, the map, the control and
/// the overlays Pilot draws over other apps (the focused window's border), never Pilot's own windows.
@Observable @MainActor
final class ScrollCapture {
    /// The result's height in pixels so far, and how the last frame went.
    private(set) var height = 0
    private(set) var full = false
    /// The capture so far, small.
    private(set) var map: ScrollMap?
    /// What is on screen does not join what was captured: too far on, or the other way.
    private(set) var lost = false
    @ObservationIgnored let area: CGRect
    @ObservationIgnored let display: CGDirectDisplayID
    @ObservationIgnored let scale: CGFloat
    @ObservationIgnored private let size: (width: Int, height: Int)
    /// The stitch lives on the frames' queue; the main actor reads it only through `queue`.
    @ObservationIgnored let queue = DispatchQueue(label: "dev.banozz.pilot.scroll")
    @ObservationIgnored nonisolated(unsafe) private var stitch: ScrollStitch
    @ObservationIgnored private var stream: SCStream?
    @ObservationIgnored private var output: ScrollOutput?
    @ObservationIgnored private var panels: [NSPanel] = []
    @ObservationIgnored private var idle: Task<Void, Never>?
    @ObservationIgnored private var done: ((CGImage?, String?) -> Void)?
    /// Seconds without a new row, after the first, that end it.
    @ObservationIgnored var quiet: Duration = .seconds(3)
    /// Pilot scrolls the area itself, and which way: up for a chat read from the bottom.
    @ObservationIgnored let upward: Bool
    private(set) var scrolling: Bool
    /// The display's frame in global points (top left of the main display, y down), to aim the scroll at the area.
    @ObservationIgnored let displayFrame: CGRect
    /// Posts one scroll of `delta` points where the pointer is; a test's fake feeds the next frame instead.
    @ObservationIgnored var post: @MainActor (Int32) -> Void = { ScrollCapture.postScroll($0) }
    /// Where the pointer is, in global points (top left of the main display, y down); a test's fake moves it.
    @ObservationIgnored var pointer: @MainActor () -> CGPoint = { CGEvent(source: nil)?.location ?? .zero }
    /// Watches clicks and Sven's own scrolling while it runs; off in tests.
    @ObservationIgnored var watchInput = true
    /// A capture started or stopped watching: the app hands it to the tap: Return ends it, Esc cancels it.
    static var onWatching: (ScrollCapture?) -> Void = { _ in }
    /// A pause between two of Pilot's scrolls, for the page to draw and the frame to arrive.
    @ObservationIgnored var settle: Duration = .milliseconds(240)
    @ObservationIgnored private var autoTask: Task<Void, Never>?
    @ObservationIgnored private var monitor: Any?
    /// Frames seen, matched and not, for the log line that ends it.
    @ObservationIgnored nonisolated(unsafe) private var counts = (frames: 0, added: 0, unmatched: 0)
    /// Every frame and scroll on disk, only while `ScrollFrameDump.key` is on.
    @ObservationIgnored nonisolated let dump: ScrollFrameDump?
    /// Frames the stitcher could not place, as the main actor has heard; the auto loop reads it to back off.
    private(set) var misses = 0
    /// How long a frame may stay unjoined before the map says so: past the time Pilot's own scrolling takes to step back.
    @ObservationIgnored var losesAfter: Duration = .milliseconds(500)
    @ObservationIgnored private var losing: Task<Void, Never>?
    /// The map's height in points and its screen's pixels a point, set before the stream starts; nil, no map is drawn.
    @ObservationIgnored nonisolated(unsafe) var mapRoom: (height: CGFloat, scale: CGFloat)?
    /// The map's next drawing is due, and when the last was; the frames' queue's own, as the stitch is.
    @ObservationIgnored nonisolated(unsafe) private var mapWaits = false
    @ObservationIgnored nonisolated(unsafe) private var mapDrawn = DispatchTime.now()
    /// Marks Pilot's own scroll events, so the input watch tells them from Sven's.
    nonisolated static let marker: Int64 = 0x5049_4C54
    nonisolated static let log = Logger(subsystem: "dev.banozz.pilot", category: "captures")

    /// `area` in the display's points; `done` gets the stitched image, or nil and why.
    init(area: CGRect, display: CGDirectDisplayID, scale: CGFloat, displayFrame: CGRect = .zero, auto: Bool = false, upward: Bool = false,
         done: @escaping (CGImage?, String?) -> Void) {
        self.area = area
        self.display = display
        self.scale = scale
        self.displayFrame = displayFrame
        self.upward = upward
        scrolling = auto
        size = (max(1, Int((area.width * scale).rounded())), max(1, Int((area.height * scale).rounded())))
        // The right 20 points: where macOS draws the overlay scroll bar while scrolling.
        stitch = ScrollStitch(width: size.width, height: size.height, ignoredRight: Int(20 * scale))
        self.done = done
        dump = ScrollFrameDump.start(area: area, scale: scale, upward: upward)
    }

    var isRunning: Bool { done != nil }

    /// Rings the area, dims the rest, shows the map and the control, then starts the stream, which leaves all of them and
    /// Pilot's overlays out.
    func start(frame screen: CGRect) async {
        showPanels(on: screen)
        // The picker's outline stays on screen a few frames after it closed; a first frame with it in matched nothing
        // after it and kept the page's footer in the body (Sven, build 58: frames 1 and 2 carried it).
        try? await Task.sleep(for: settle)
        guard isRunning else { return }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard isRunning else { return }
            guard let scDisplay = content.displays.first(where: { $0.displayID == display }) else { return finish(nil, "That display is gone.") }
            let config = SCStreamConfiguration()
            config.sourceRect = area
            config.width = size.width
            config.height = size.height
            config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            config.queueDepth = 5
            config.showsCursor = false
            config.pixelFormat = kCVPixelFormatType_32BGRA
            // The capture's own windows (`panels`, all of them up by now) are left out, and every overlay Pilot draws over
            // other apps that clicks pass through: the focused window's border ran along the area's foot (Sven, build 66).
            // Shown ones only: a panel never shown has no window number. Pilot's own windows in the area are captured.
            let ours = Set((panels + NSApp.windows.filter { $0.isVisible && $0.ignoresMouseEvents }).map { UInt32($0.windowNumber) })
            let icons = CaptureSettingsStore.shared.settings.hideDesktopIcons ? content.desktopIcons() : []
            let filter = SCContentFilter(display: scDisplay, excludingWindows: content.windows.filter { ours.contains($0.windowID) } + icons)
            let output = ScrollOutput { [weak self] pixels, width, height in self?.feed(pixels, width: width, height: height) }
            let stream = SCStream(filter: filter, configuration: config, delegate: output)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: queue)
            try await stream.startCapture()
            guard isRunning else { try? await stream.stopCapture(); return }
            self.stream = stream
            self.output = output
            startWatching()
            if scrolling { scrollForSven() }
        } catch {
            Self.log.error("scrolling capture did not start: \(String(describing: error), privacy: .public)")
            finish(nil, "The scrolling capture did not start: \(error.localizedDescription)")
        }
    }

    /// One frame's pixels, on the frames' queue: stitched, and the control told how tall it is now. A first frame of
    /// another size than asked for (ScreenCaptureKit rounds) sets the stitch's size.
    nonisolated func feed(_ pixels: [UInt8], width: Int? = nil, height frameHeight: Int? = nil) {
        if stitch.isEmpty, let width, let frameHeight, width != stitch.width || frameHeight != stitch.frameHeight {
            stitch = ScrollStitch(width: width, height: frameHeight, ignoredRight: stitch.ignoredRight)
        }
        let added = stitch.add(pixels)
        counts.frames += 1
        if case .appended = added { counts.added += 1 }
        if added == .noMatch { counts.unmatched += 1 }
        let height = stitch.height
        dump?.frame(pixels, width: width ?? stitch.width, height: frameHeight ?? stitch.frameHeight, result: "\(added), \(height) px")
        switch added {
        case .first, .appended: mapSoon()
        case .unchanged, .noMatch, .full: break
        }
        Task { @MainActor in self.progress(added, height: height) }
    }

    /// Draws the map once the frame is done with, at most ten times a second and always after the last new row. On the
    /// frames' queue, where the stitch lives: a copy of it for another would copy every row at the next frame.
    nonisolated private func mapSoon() {
        guard !mapWaits, let room = mapRoom else { return }
        mapWaits = true
        queue.asyncAfter(deadline: mapDrawn + .milliseconds(100)) { [weak self] in
            guard let self else { return }
            mapWaits = false
            guard let made = ScrollMap.draw(stitch, room: room.height, scale: room.scale, upward: upward) else { return }
            mapDrawn = .now()
            Task { @MainActor in if self.isRunning { self.map = made } }
        }
    }

    private func progress(_ added: ScrollStitch.Added, height: Int) {
        guard isRunning else { return }
        self.height = height
        if added == .noMatch {
            if losing == nil {
                losing = Task { @MainActor [losesAfter] in
                    try? await Task.sleep(for: losesAfter)
                    if !Task.isCancelled { self.lost = true }
                }
            }
        } else {
            losing?.cancel()
            losing = nil
            if lost { lost = false }
        }
        switch added {
        case .noMatch: misses += 1
        case .appended:
            idle?.cancel()
            idle = Task { @MainActor [quiet] in
                try? await Task.sleep(for: quiet)
                if !Task.isCancelled { self.end() }
            }
        case .full:
            full = true
            end()
        case .first, .unchanged: break
        }
    }

    /// Done, the key again, the quiet after scrolling, or the limit: the stitched image goes on.
    func end() {
        guard isRunning else { return }
        let stream = self.stream
        teardown()
        Task { @MainActor in
            try? await stream?.stopCapture()
            let image = await withCheckedContinuation { (got: CheckedContinuation<Unchecked<CGImage?>, Never>) in
                queue.async { got.resume(returning: Unchecked(Self.image(self.stitch))) }
            }
            let c = self.counts
            Self.log.notice("scrolling capture: \(image.value?.height ?? 0, privacy: .public) px tall\(self.full ? " (the limit)" : "", privacy: .public), \(c.frames, privacy: .public) frames, \(c.added, privacy: .public) added, \(c.unmatched, privacy: .public) unmatched\(self.upward ? ", upward" : "", privacy: .public)")
            finish(image.value, image.value == nil ? "Nothing was captured." : nil)
        }
    }

    /// Cancel: nothing is kept.
    func cancel() {
        guard isRunning else { return }
        let stream = self.stream
        teardown()
        Task { try? await stream?.stopCapture() }
        finish(nil, "Scrolling capture cancelled.")
    }

    private func teardown() {
        idle?.cancel()
        idle = nil
        losing?.cancel()
        losing = nil
        autoTask?.cancel()
        autoTask = nil
        scrolling = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        // Set before the monitor, which may never come: one capture runs at a time (PilotCapture.run).
        if watchInput { Self.onWatching(nil) }
        panels.forEach { $0.orderOut(nil) }
        panels = []
        stream = nil
        output = nil
    }

    private func finish(_ image: CGImage?, _ why: String?) {
        teardown()
        let done = self.done
        self.done = nil
        done?(image, why)
    }

    // MARK: Pilot scrolls

    /// Scrolls the area half its height at a time and waits for the page; three steps that add nothing are the end of
    /// it. The pointer moved off the area stops it, as Sven's own scroll does (startWatching), and Done, Return, Cancel
    /// or Esc end the capture (HyperTap.endScrollCapture).
    func scrollForSven() {
        scrolling = true
        // Scroll events go to the window under the pointer: it moves to the area's middle once, and is then Sven's. Each
        // step goes where the pointer is (postScroll); one pinned to the middle pulled the pointer back there every step,
        // so Done and Cancel could not be reached (Sven, dev build 3799).
        if watchInput { CGWarpMouseCursorPosition(CGPoint(x: displayFrame.minX + area.midX, y: displayFrame.minY + area.midY)) }
        let onArea = area.offsetBy(dx: displayFrame.minX, dy: displayFrame.minY)
        let sign: Int32 = upward ? 1 : -1
        autoTask = Task { @MainActor [settle] in
            var pace = ScrollPace(area: area.height, scale: scale)
            var still = 0, first = true
            while !Task.isCancelled, isRunning, scrolling {
                // Off the area a step would scroll whatever is under the pointer: Pilot stops and Sven takes it from there.
                // Not before the first step: the warp may not have landed yet.
                if !first, !onArea.contains(pointer()) { return handOver() }
                first = false
                let before = height, missed = misses
                let step = pace.step
                dump?.note("scroll \(step * sign)")
                post(step * sign)
                try? await Task.sleep(for: settle)
                guard !Task.isCancelled, isRunning, scrolling else { return }
                if misses > missed, height == before {
                    // The page went further than the overlap: back to where the last frame matched, then smaller steps.
                    dump?.note("scroll back \(-step * sign)")
                    post(-step * sign)
                    try? await Task.sleep(for: settle)
                    pace.missed()
                    if pace.lost { return end() }
                    continue
                }
                pace.moved(rows: height - before, for: step)
                still = height == before ? still + 1 : 0
                if still >= 3 { return end() }
            }
        }
    }

    /// Sven's own scroll, or the pointer off the area: Pilot stops scrolling and he carries on by hand.
    func handOver() {
        guard scrolling else { return }
        autoTask?.cancel()
        autoTask = nil
        scrolling = false
    }

    /// While it runs: a click elsewhere ends it while Pilot scrolls; Sven's own scroll hands over. A global monitor sees
    /// other apps' events only, so the control's own Done and Cancel stay its own. Esc and Return are the tap's.
    private func startWatching() {
        guard watchInput, monitor == nil else { return }
        Self.onWatching(self)
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
            let ours = event.cgEvent?.getIntegerValueField(.eventSourceUserData) == ScrollCapture.marker
            MainActor.assumeIsolated {
                guard let self else { return }
                switch event.type {
                case .leftMouseDown, .rightMouseDown: if self.scrolling { self.end() }
                case .scrollWheel where !ours: self.handOver()
                default: break
                }
            }
        }
    }

    /// One step of `delta` points where the pointer is now, as a trackpad sends it: small continuous pixel events, marked
    /// as Pilot's. A wheel event not marked continuous is read by apps as lines, ten times or more what was asked, and the
    /// page jumped past the overlap the stitch needs (Sven, build 53: 22 of 23 frames unmatched). Never at a point of
    /// Pilot's own: posted at the HID level, that held the pointer there (dev build 3799).
    static func postScroll(_ delta: Int32) {
        guard let pointer = CGEvent(source: nil)?.location else { return }
        for event in scrollEvents(delta, at: pointer) { event.post(tap: .cghidEventTap) }
    }

    /// The events one step is sent as: continuous, in pixels, at most 30 points each, adding up to `delta`.
    static func scrollEvents(_ delta: Int32, at point: CGPoint) -> [CGEvent] {
        let source = CGEventSource(stateID: .hidSystemState)
        // macOS holds back the real mouse for 0.25 s after each posted event by default, and a step goes out every 240
        // ms: the pointer would barely move while Pilot scrolls (dev build 3799).
        source?.localEventsSuppressionInterval = 0
        var left = delta, events: [CGEvent] = []
        while left != 0 {
            let piece = left > 0 ? min(left, 30) : max(left, -30)
            left -= piece
            guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: piece, wheel2: 0, wheel3: 0) else { continue }
            event.location = point
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.eventSourceUserData, value: marker)
            events.append(event)
        }
        return events
    }

    /// The stitched rows as an image: ScreenCaptureKit's BGRA, top row first.
    nonisolated static func image(_ stitch: ScrollStitch) -> CGImage? {
        guard !stitch.isEmpty else { return nil }
        var whole = stitch
        whole.finish()
        return image(whole.pixels(), width: whole.width, height: whole.height)
    }

    /// BGRA pixels, top row first, as an image.
    nonisolated static func image(_ pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        guard !pixels.isEmpty, let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// The dimming on every screen, the accent ring just outside the area and the map, which clicks and scrolls pass
    /// through; and the control under the area (above it when the area reaches the display's foot). Over the menu bar,
    /// Pilot's top bar and the Dock, under Pilot's panels and tips.
    private func showPanels(on screen: CGRect) {
        let here = NSScreen.with(displayID: display)
        let host = NSHostingView(rootView: ScrollControl(capture: self).styled(.hud).pilotTheme())
        let layout = ScrollLayout(area: area, on: screen, visible: here?.visibleFrame ?? screen, control: host.fittingSize, upward: upward)
        mapRoom = (layout.mapRoom, here?.backingScaleFactor ?? scale)
        let dims = NSScreen.screens.map { one in
            let hole = one.displayID == display ? layout.area.offsetBy(dx: -screen.minX, dy: -screen.minY) : nil
            return Self.panel(one.frame, ScrollDim.view(CGRect(origin: .zero, size: one.frame.size), around: hole))
        }
        let border = Self.panel(layout.ring, NSHostingView(rootView: RoundedRectangle(cornerRadius: 3)
            .strokeBorder(Color(nsColor: CaptureOverlay.accent()), lineWidth: 2)))
        let map = Self.panel(layout.map.frame, NSHostingView(rootView: ScrollMapView(capture: self, leading: layout.map.leading).styled(.hud).pilotTheme()))
        let control = Self.panel(layout.control, host, clicks: true)
        panels = dims + [border, map, control]
        panels.forEach { $0.orderFrontRegardless() }
    }

    /// A see-through window at `frame`, on every Space; clicks and scrolls pass through it unless `clicks`.
    private static func panel(_ frame: CGRect, _ content: NSView, clicks: Bool = false) -> NSPanel {
        let panel = WindowBorderPanel.overlay(clicks: clicks)
        panel.level = NSWindow.Level(rawValue: TopBarWindows.aboveMenuBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = content
        panel.setFrame(frame, display: false)
        return panel
    }
}

/// The stream's frames as tightly packed BGRA rows.
final class ScrollOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let frame: @Sendable ([UInt8], Int, Int) -> Void

    init(frame: @escaping @Sendable ([UInt8], Int, Int) -> Void) { self.frame = frame }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let buffer = sample.imageBuffer, let pixels = Self.rows(buffer) else { return }
        frame(pixels, CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer))
    }

    /// A BGRA pixel buffer's rows without their padding.
    static func rows(_ buffer: CVPixelBuffer) -> [UInt8]? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer), stride = CVPixelBufferGetBytesPerRow(buffer)
        let row = width * 4
        var out = [UInt8](repeating: 0, count: row * height)
        out.withUnsafeMutableBytes { dst in
            for y in 0..<height { dst.baseAddress!.advanced(by: y * row).copyMemory(from: base.advanced(by: y * stride), byteCount: row) }
        }
        return out
    }
}

/// The scrolling capture's control: what to do, the height so far, Done and Cancel.
struct ScrollControl: View {
    @Environment(\.style) private var style
    let capture: ScrollCapture

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.up.and.down.text.horizontal")
            Text(capture.scrolling ? (capture.height == 0 ? "Scrolling for you · move the pointer away to stop" : "\(capture.height.formatted()) px · move the pointer away to stop")
                 : capture.height == 0 ? (capture.upward ? "Scroll up slowly" : "Scroll down slowly") : "\(capture.height.formatted()) px").monospacedDigit()
            Button("Cancel") { capture.cancel() }.buttonStyle(.pilot)
            Button("Done") { capture.end() }.buttonStyle(.pilotPrimary)
        }
        .font(style.font(\.caption))
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background { Capsule().fill(Color(style.colors.panel)) }
        .overlay { Capsule().strokeBorder(Color(style.colors.line)) }
    }
}

/// How far Pilot's auto-scroll asks the page to move each step (build 53). Apps scale a scroll their own way, so the
/// step starts at a quarter of the area, then is set from how far the page really moved to aim at 40 % of the area:
/// enough overlap for the stitch, few steps. A step that lost the overlap is undone and halved; under 2 points the
/// page cannot be followed and the capture ends with what it has.
struct ScrollPace: Equatable {
    /// The area's height in points, and pixels a point (the stitch counts pixel rows).
    let area: CGFloat
    let scale: CGFloat
    private(set) var points: CGFloat
    private(set) var lost = false

    init(area: CGFloat, scale: CGFloat) {
        self.area = area
        self.scale = scale
        points = max(8, area * 0.25)
    }

    var step: Int32 { Int32(points.rounded()) }

    /// The page moved `rows` pixel rows for a step of `asked` points: the next step aims at 40 % of the area.
    mutating func moved(rows: Int, for asked: Int32) {
        guard rows > 0, asked != 0 else { return }
        let perPoint = CGFloat(rows) / scale / CGFloat(abs(asked))
        points = min(area * 0.6, max(2, area * 0.4 / perPoint))
    }

    mutating func missed() {
        points /= 2
        if points < 2 { lost = true }
    }
}

/// Hyper+D's frames on disk, for diagnosis (Sven on builds 54 and 55: the Ghostex chat stitched nothing, and a made-up
/// page does not show why). Off unless `defaults write dev.banozz.pilot captureScrollFrames -bool true`; then each
/// scrolling capture writes every frame it is fed as `0001.png`… and a line per frame and per scroll Pilot posts to
/// `log.txt`, in `~/Pictures/Pilot/Scroll frames <time>/`, at most 400 frames. Off, nothing is made or run.
final class ScrollFrameDump: @unchecked Sendable {
    static let key = "captureScrollFrames"
    let folder: URL
    private let queue = DispatchQueue(label: "dev.banozz.pilot.scroll-dump", qos: .utility)
    private var count = 0
    private let started = Date()

    /// Nil while the defaults key is off.
    static func start(area: CGRect, scale: CGFloat, upward: Bool, defaults: UserDefaults = .pilot(),
                      home: URL = URL(filePath: NSHomeDirectory())) -> ScrollFrameDump? {
        guard defaults.bool(forKey: key) else { return nil }
        let name = "Scroll frames " + CaptureFiles.name(.capture, at: Date()).replacingOccurrences(of: "Capture ", with: "").replacingOccurrences(of: ".png", with: "")
        let dump = ScrollFrameDump(folder: home.appending(path: "Pictures/Pilot/\(name)", directoryHint: .isDirectory))
        dump.note("area \(area) points, scale \(scale), \(upward ? "upward" : "down")")
        return dump
    }

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// One line in `log.txt`, with the milliseconds since the start.
    func note(_ line: String) {
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        queue.async { [folder] in
            let url = folder.appending(path: "log.txt"), data = Data("\(ms) ms  \(line)\n".utf8)
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    /// A frame as a PNG (BGRA, rows top first), and what the stitch made of it.
    func frame(_ pixels: [UInt8], width: Int, height: Int, result: String) {
        count += 1
        guard count <= 400 else { return }
        let n = count
        note(String(format: "frame %04d  %@", n, result))
        queue.async { [folder] in
            guard let provider = CGDataProvider(data: Data(pixels) as CFData),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                  let file = CGImageDestinationCreateWithURL(folder.appending(path: String(format: "%04d.png", n)) as CFURL, "public.png" as CFString, 1, nil)
            else { return }
            CGImageDestinationAddImage(file, image, nil)
            CGImageDestinationFinalize(file)
        }
    }
}
