import AppKit
import ImageScale
import OSLog
import PilotCore
import ScreenCaptureKit

/// The zoom box (spec zoom-box; Sven, 2026-12-19: "press alt and click drag ... like a box ... zoom and just focus on
/// that"). The zoom key and a left drag draw an outline, clamped to the display the press went down on (MouseDragTap
/// takes the press); the release widens the box to that display's shape and fills the display with it in a quick zoom.
/// The view stays live on the box, which a scroll zooms round the pointer (spec zoom-box-2, Q689): an SCStream of the
/// box at the display's rate (at most 60 fps), with Pilot's own windows left out so it never films itself, drawn into a
/// non-activating panel that covers only that display. The app presented stays front; the real pointer shows over the
/// zoom at its true place (Q679). Escape (HyperTap.endZoom, SecureHotKeys in a password field), a click on the zoomed
/// display or a quick tap of Hyper zooms out, the zoom in run backwards; a display change, the screen locking, the
/// session switching away, Pilot quitting, a stream that stops and 30 minutes zoom out at once. Space
/// (HyperTap.freezeZoom; Sven, Q680) freezes it: the stream's last frame, copied, is a still the capture editor's pens
/// draw on (ZoomStill, with its toolbar, Select, ⌘C and ⌘S; Escape lets Select's pick go first), the stream stops, and the panel takes the keyboard; a click draws
/// then, and the zoom goes out as soon as the panel loses the keyboard (another app comes to the front). No grant is
/// read and nothing captures before a zoom press (ADR 0012): a press without Screen Recording asks for it the first
/// time, says where to allow it, and zooms nothing. Nothing runs while no zoom is up: the panels, the stream and the
/// Escape are made at the press and let go at zoom out.
@MainActor
final class ZoomBox {
    static let shared = ZoomBox()
    /// A zoom came up (its zoom out) or went (nil): the engine hands it to the tap's Esc and to SecureHotKeys.
    static var onZoomed: ((() -> Void)?) -> Void = { _ in }
    /// A zoom is up and live (its freeze) or not (nil, frozen or gone): the engine hands it to the tap's Space.
    static var onLive: ((() -> Void)?) -> Void = { _ in }
    nonisolated static let log = Logger(subsystem: "dev.banozz.pilot", category: "captures")
    /// The zoom in's length, as Animate windows' feel: under a fifth of a second.
    static let duration: CFTimeInterval = 0.18
    /// Reduce Motion or Low Power Mode is on: the zoom and the board's page jump rather than move or fade.
    static var jumps: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || ProcessInfo.processInfo.isLowPowerModeEnabled }
    /// The longest a zoom stays up.
    static let longest: TimeInterval = 30 * 60
    private let grabber: any ScreenGrabbing
    private let defaults: UserDefaults
    private let tell: @MainActor (String, HUD.TipAction?) -> Void

    /// The box being drawn: its display, that display's frame (global points, top left, y down), where the press went
    /// down, and its outline's panel and shape.
    private var drawing: (display: CGDirectDisplayID, bounds: CGRect, start: CGPoint, panel: NSPanel, shape: CAShapeLayer)?
    /// The zoom up, coming up or going.
    private var zoom: Zoom?

    init(grabber: any ScreenGrabbing = SCScreenGrabber(), defaults: UserDefaults = .pilot(),
         tell: @escaping @MainActor (String, HUD.TipAction?) -> Void = { HUD.tip($0, seconds: $1 == nil ? 3 : 8, action: $1) }) {
        self.grabber = grabber
        self.defaults = defaults
        self.tell = tell
    }

    /// One zoom: its panel over the display, the stream once it runs, its fail-safes.
    @MainActor private final class Zoom {
        let display: CGDirectDisplayID
        /// The display's frame, global points (top left, y down).
        let bounds: CGRect
        /// The box the view shows, which a scroll zooms (global points), and the box the frame drawn was filmed at: they
        /// differ by the growth to whole pixels (filmable), and until the stream's first frame after a scroll comes, the
        /// last frame scaled meanwhile.
        var box: CGRect, filmed: CGRect
        let panel: KeyPanel
        let view: ZoomView
        var stream: SCStream?
        var output: ZoomOutput?
        /// The display's pixels per point and frame rate, for the stream's configuration.
        let scale: CGFloat, rate: Int
        /// The box the stream last took an update for: what it films once that update's frames come.
        var accepted: CGRect
        /// The box the stream was last asked to film, whether that ask is in flight, and each ask, oldest first, until a
        /// frame of its size comes.
        var asked: CGRect
        var updating = false
        var pending: [Ask] = []
        /// The still drawn on, once Space froze the zoom.
        var still: ZoomStill?
        var watches: [Watch] = []
        /// The first frame came and the zoom in ran.
        var shown = false
        var leaving = false

        init(display: CGDirectDisplayID, bounds: CGRect, box: CGRect, panel: KeyPanel, view: ZoomView, scale: CGFloat, rate: Int) {
            self.display = display; self.bounds = bounds; self.box = box; filmed = ZoomBox.filmable(box, in: bounds, scale: scale); asked = box; accepted = box; self.panel = panel; self.view = view
            self.scale = scale; self.rate = rate
        }

        /// The frame size of a box asked for, and whether its update returned.
        struct Ask { let width: Int, height: Int, box: CGRect; var returned = false }

        /// Up and not frozen: frames, scrolls and the stream's updates are its.
        var live: Bool { !leaving && still == nil }

        /// The box filmed, in the panel's view (AppKit's, y up): where its pixels sit on the display.
        var local: CGRect { ZoomBox.local(filmed, in: bounds) }
    }

    // MARK: The box

    /// The zoom key's press at `point` (global points, top left, y down): the outline starts there. Never while a zoom is up.
    func begin(_ point: CGPoint) {
        guard zoom == nil, drawing == nil else { return }
        var id: CGDirectDisplayID = 0, count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &id, &count) == .success, count == 1, let screen = NSScreen.with(displayID: id) else { return }
        let panel = WindowBorderPanel.overlay()
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.setFrame(screen.frame, display: false)
        let view = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        let shape = CAShapeLayer()
        shape.actions = ["path": NSNull()]
        shape.strokeColor = CaptureOverlay.accent().cgColor
        shape.fillColor = CaptureOverlay.accent().withAlphaComponent(0.08).cgColor
        shape.lineWidth = 2
        view.layer?.addSublayer(shape)
        panel.contentView = view
        panel.orderFrontRegardless()
        drawing = (id, CGDisplayBounds(id), point, panel, shape)
    }

    /// The press moved: the outline follows, inside its display.
    func drag(_ point: CGPoint) {
        guard let drawing else { return }
        let box = Self.drawn(from: drawing.start, to: point, in: drawing.bounds)
        drawing.shape.path = CGPath(rect: Self.local(box, in: drawing.bounds), transform: nil)
    }

    /// The release: a box drawn zooms, a click (under 6 pt) does nothing; without Screen Recording it asks and says where.
    func end(_ point: CGPoint) {
        guard let drawing else { return }
        cancel()
        guard SelectionPill.dragged(from: drawing.start, to: point) else { return }
        guard grabber.allowed() else {
            // The capture tool's note that it was asked (PilotCapture.askedKey): one ask for both.
            if !defaults.bool(forKey: PilotCapture.askedKey) {
                defaults.set(true, forKey: PilotCapture.askedKey)
                grabber.ask()
            }
            let (line, action) = ScreenRecordingLine.tell(granted: false)
            return tell(line, action)
        }
        let box = Self.zoomed(Self.drawn(from: drawing.start, to: point, in: drawing.bounds), in: drawing.bounds)
        start(drawing.display, bounds: drawing.bounds, box: box)
    }

    /// A zoom is up, coming up or going on the display holding `point` (global points, top left, y down).
    func covers(_ point: CGPoint) -> Bool { zoom?.bounds.contains(point) ?? false }

    /// The box goes with nothing zoomed: its release went by unseen, or the mouse tap stopped.
    func cancel() {
        drawing?.panel.orderOut(nil)
        drawing = nil
    }

    // MARK: The zoom

    private func start(_ display: CGDirectDisplayID, bounds: CGRect, box: CGRect) {
        guard let screen = NSScreen.with(displayID: display) else { return }
        let panel = KeyPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        MemoryLog.used(.zoom)
        // Live, the keyboard stays with the app presented: clicks reach the panel, keys never do.
        panel.refusesKey = true
        // Its clear room takes clicks too, before the first frame fills it: a clear window passes them on by default.
        panel.ignoresMouseEvents = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let view = ZoomView(frame: CGRect(origin: .zero, size: screen.frame.size))
        view.onClick = { [weak self] in self?.zoomOut() }
        view.onScroll = { [weak self] point, event in self?.scroll(point, event) }
        panel.contentView = view
        let zoom = Zoom(display: display, bounds: bounds, box: box, panel: panel, view: view, scale: screen.backingScaleFactor,
                        rate: min(60, max(screen.maximumFramesPerSecond, 1)))
        view.content.frame = zoom.local
        panel.orderFrontRegardless()
        self.zoom = zoom
        Self.onZoomed { [weak self] in self?.zoomOut() }
        Self.onLive { [weak self] in self?.freeze() }
        let out: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.zoomOut(animated: false) } }
        zoom.watches = [
            Watch.observing(NSApplication.didChangeScreenParametersNotification, out),
            Watch.observing(ScreenEvents.locked, on: DistributedNotificationCenter.default(), out),
            Watch.observing(NSWorkspace.sessionDidResignActiveNotification, on: NSWorkspace.shared.notificationCenter, out),
            Watch.observing(NSApplication.willTerminateNotification, out),
            Watch.after(Self.longest) { [weak self] in self?.zoomOut(animated: false) },
        ]
        Task { await stream(zoom) }
    }

    /// What the stream films: `box` (global points, on whole pixels: filmable) on the display at `zoom`, at the
    /// display's pixels and rate.
    private static func configuration(_ zoom: Zoom, filming box: CGRect) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.sourceRect = box.offsetBy(dx: -zoom.bounds.minX, dy: -zoom.bounds.minY)
        (config.width, config.height) = pixels(box, zoom.scale)
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(zoom.rate))
        config.queueDepth = 3
        config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        return config
    }

    /// The part of `display` (global points) the stream films for `box`: the box grown out to the display's whole pixels,
    /// so the frame is those pixels as they are, never resampled before the layer stretches it (a box off the pixels
    /// softened every zoom; Sven, 2026-12-22, spec zoom-box-3), and the layer laid out from it reaches past the display's
    /// edges, never short of them. The view's box stays exact, so a slow scroll still adds up.
    nonisolated static func filmable(_ box: CGRect, in display: CGRect, scale: CGFloat) -> CGRect {
        let wide = (display.width * scale).rounded(), high = (display.height * scale).rounded()
        // A hair off a whole pixel (floating point) is that pixel, not the next.
        func pixel(_ v: CGFloat, _ origin: CGFloat, _ most: CGFloat, _ round: FloatingPointRoundingRule) -> CGFloat {
            min(max(((v - origin) * scale * 1000).rounded() / 1000, 0).rounded(round), most)
        }
        let x0 = min(pixel(box.minX, display.minX, wide, .down), wide - 1), y0 = min(pixel(box.minY, display.minY, high, .down), high - 1)
        let x1 = max(pixel(box.maxX, display.minX, wide, .up), x0 + 1), y1 = max(pixel(box.maxY, display.minY, high, .up), y0 + 1)
        return CGRect(x: display.minX + x0 / scale, y: display.minY + y0 / scale, width: (x1 - x0) / scale, height: (y1 - y0) / scale)
    }

    /// A frame's size in pixels for `box`.
    nonisolated static func pixels(_ box: CGRect, _ scale: CGFloat) -> (Int, Int) {
        (max(1, Int((box.width * scale).rounded())), max(1, Int((box.height * scale).rounded())))
    }

    /// The box's stream: its own pixels at the display's scale, the layer stretching them over the display.
    private func stream(_ zoom: Zoom) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard self.zoom === zoom, !zoom.leaving else { return }
            guard let display = content.displays.first(where: { $0.displayID == zoom.display }) else { return zoomOut(animated: false) }
            // Pilot's own windows stay out, the settings window's process (ADR 0019) among them.
            let me = Bundle.main.bundleIdentifier
            let pilot = content.applications.filter { $0.processID == getpid() || (me != nil && $0.bundleIdentifier == me) }
            let filter = SCContentFilter(display: display, excludingApplications: pilot, exceptingWindows: [])
            // The box as first drawn: a scroll before the stream runs is asked for once it does (refilm).
            let config = Self.configuration(zoom, filming: zoom.filmed)
            let output = ZoomOutput(frame: { [weak self, weak zoom] surface in
                guard let zoom else { return }
                self?.show(surface, in: zoom)
            }, stopped: { [weak self] error in
                ZoomBox.log.error("zoom box: the stream stopped: \(String(describing: error), privacy: .public)")
                self?.zoomOut(animated: false)
            })
            let stream = SCStream(filter: filter, configuration: config, delegate: output)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: .main)
            try await stream.startCapture()
            // A Space on the first frame, before the stream was stored here, froze a still: the stream ends with it.
            guard self.zoom === zoom, zoom.live else { try? await stream.stopCapture(); return }
            zoom.stream = stream
            zoom.output = output
            refilm(zoom)
        } catch {
            guard self.zoom === zoom, !zoom.leaving else { return }
            Self.log.error("zoom box: the stream did not start: \(String(describing: error), privacy: .public)")
            zoomOut(animated: false)
            if (error as? SCStreamError)?.code == .userDeclined {
                let (line, action) = ScreenRecordingLine.tell(granted: grabber.allowed())
                tell(line, action)
            } else {
                tell("The zoom box did not start: \(error.localizedDescription)", nil)
            }
        }
    }

    /// A frame: drawn over the display, the first one zooming in from the box.
    private func show(_ surface: IOSurface, in zoom: Zoom) {
        guard self.zoom === zoom, zoom.live else { return }
        // The first frame of a box asked for since: from now on the frames show that box. A frame the size of the box
        // filmed may still be that box's until its ask returns, so it waits; a frame of no box known is never drawn.
        let size = (surface.width, surface.height), filmed = Self.pixels(zoom.filmed, zoom.scale)
        if let i = zoom.pending.firstIndex(where: { $0.width == size.0 && $0.height == size.1 }) {
            guard zoom.pending[i].returned || size != filmed else { return }
            zoom.filmed = zoom.pending[i].box
            zoom.pending.removeFirst(i + 1)
            place(zoom)
        } else if size != filmed {
            return
        }
        zoom.view.content.contents = surface
        guard !zoom.shown else { return }
        zoom.shown = true
        Self.move(zoom.view.content, to: Self.placed(zoom))
    }

    /// Space on a live zoom: the frame shown, copied before the stream can reuse its surface, becomes the still drawn on,
    /// and the stream stops; nothing is captured again. Before the first frame, Space does nothing.
    func freeze() {
        guard let zoom, zoom.shown, zoom.live, let surface = zoom.view.content.contents as? IOSurface,
              let frame = Self.image(of: surface, space: CGDisplayCopyColorSpace(zoom.display)) else { return }
        Self.onLive(nil)
        stopStream(zoom)
        // The still is the picture as it shows; a scroll whose frame had not come goes back to the box filmed.
        if Self.filmable(zoom.box, in: zoom.bounds, scale: zoom.scale) != zoom.filmed {
            zoom.box = zoom.filmed
            place(zoom)
        }
        zoom.view.content.contents = frame
        let image = Self.still(frame, placed: zoom.view.content.frame, view: zoom.view.bounds.size, scale: zoom.scale)
        // The capture editor's model, its points the panel's: a line is as thick as in the editor, however far zoomed.
        let tokens = Look.shared.chromeTokens(.hud)
        let model = EditorModel(image: image, scale: CGFloat(image.width) / max(zoom.view.bounds.width, 1),
                                accent: tokens.colors.accent.rgb, dark: tokens.dark, ground: tokens.colors.canvas.rgb)
        model.pick(.pen)
        let still = ZoomStill(frame: zoom.view.bounds, model: model)
        zoom.view.addSubview(still)
        zoom.still = still
        zoom.panel.refusesKey = false
        // Esc lets Select's pick go first, then zooms out (spec zoom-box-2 T8); the still's typing lets it go and sets it back.
        let escape: () -> Void = { [weak self, weak still] in if still?.escape() != true { self?.zoomOut() } }
        zoom.panel.escape = escape
        Self.onZoomed(escape)
        zoom.panel.makeKey()
        zoom.panel.makeFirstResponder(still)
        let panel = ObjectIdentifier(zoom.panel)
        zoom.watches.append(Watch.observing(NSWindow.didResignKeyNotification) { [weak self] note in
            guard let window = note.object as? NSWindow, ObjectIdentifier(window) == panel else { return }
            MainActor.assumeIsolated { self?.zoomOut(animated: false) }
        })
    }

    // MARK: Scroll zoom (spec zoom-box-2 T2)

    /// A scroll on a live zoom (Q689: round the pointer, never a pan): up zooms in and down out, by the event's own
    /// direction, so the spot under the pointer stays under it, between all of the display and an eighth of it. The last
    /// frame scales at once and the stream films the new box; a frozen zoom, or one not shown yet, takes none.
    private func scroll(_ point: CGPoint, _ event: NSEvent) {
        guard let zoom, zoom.shown, zoom.live, event.scrollingDeltaY != 0 else { return }
        let factor = exp(-event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1))
        let b = zoom.bounds, box = zoom.box
        // `point` is in the view (y up); the spot is the box's point it shows.
        let spot = CGPoint(x: box.minX + point.x / b.width * box.width, y: box.minY + (b.height - point.y) / b.height * box.height)
        let next = Self.scrolled(box, by: factor, around: spot, in: b)
        guard next != box else { return }
        zoom.box = next
        place(zoom)
        refilm(zoom)
    }

    /// The frame drawn, laid over the view so its box sits where the view's box puts it; at once, never animated.
    private func place(_ zoom: Zoom) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // A scroll during the zoom in ends it where the scroll puts the frame.
        zoom.view.content.removeAllAnimations()
        zoom.view.content.frame = Self.placed(zoom)
        CATransaction.commit()
    }

    /// Where the frame drawn sits in the view: the box filmed, laid out as the view's box fills the view.
    private static func placed(_ zoom: Zoom) -> CGRect {
        let b = zoom.box, size = zoom.view.bounds.size
        return local(zoom.filmed, in: b).applying(CGAffineTransform(scaleX: size.width / max(b.width, 1), y: size.height / max(b.height, 1)))
    }

    /// The stream films the view's box: one update in flight, the newest box asked for after it. A failed update puts the
    /// view back on the box the stream last took and asks nothing more until the next scroll; nothing here starts or
    /// stops a stream, and its filter (Pilot's own windows left out) stays.
    private func refilm(_ zoom: Zoom) {
        guard self.zoom === zoom, zoom.live, let stream = zoom.stream, !zoom.updating, zoom.asked != zoom.box else { return }
        let box = zoom.box, filmed = Self.filmable(box, in: zoom.bounds, scale: zoom.scale)
        // A step too small to change the pixels filmed asks the stream nothing.
        guard filmed != Self.filmable(zoom.asked, in: zoom.bounds, scale: zoom.scale) else { zoom.asked = box; return }
        let config = Self.configuration(zoom, filming: filmed)
        zoom.asked = box
        zoom.updating = true
        zoom.pending.append(Zoom.Ask(width: config.width, height: config.height, box: filmed))
        // A still screen may send no frame for an ask: the oldest go.
        if zoom.pending.count > 4 { zoom.pending.removeFirst(zoom.pending.count - 4) }
        Task { [weak self, weak zoom] in
            var failed = false
            do {
                try await stream.updateConfiguration(config)
            } catch {
                Self.log.error("zoom box: the stream did not follow the zoom: \(String(describing: error), privacy: .public)")
                failed = true
            }
            guard let zoom else { return }
            zoom.updating = false
            // A frame of the box may have come first and taken its ask already.
            if let i = zoom.pending.lastIndex(where: { $0.box == filmed }) {
                if failed { zoom.pending.remove(at: i) } else { zoom.pending[i].returned = true }
            }
            if !failed { zoom.accepted = box }
            guard zoom.stream === stream, let self else { return }
            guard !failed else {
                guard zoom.live else { return }
                zoom.box = zoom.accepted
                zoom.asked = zoom.accepted
                return place(zoom)
            }
            refilm(zoom)
        }
    }

    /// The frozen still, where the live zoom showed it: `frame` drawn up once with Lanczos (vImage's) to `placed` (the
    /// layer's frame in the view, points, y up, which may reach past the view's edges) and cut to the view, at the
    /// display's pixels (`scale`). Steeper edges than the live zoom's linear stretch, small text closer to the screen's
    /// own, in the frame's colour space; the still, ⌘C and ⌘S are those pixels 1:1 (spec zoom-box-3). Once, at the
    /// freeze, a few milliseconds; no frame of the live zoom takes it (each would cost Pilot a sixth of a core).
    nonisolated static func still(_ frame: CGImage, placed: CGRect, view: CGSize, scale: CGFloat) -> CGImage {
        let width = Int((placed.width * scale).rounded()), height = Int((placed.height * scale).rounded())
        guard let drawn = width == frame.width && height == frame.height ? frame : Resample.image(frame, width: width, height: height) else { return frame }
        // The view's part of it, from the image's top left: the layer's top is `placed.maxY` in the view's y-up points.
        let cut = CGRect(x: (-placed.minX * scale).rounded(), y: ((placed.maxY - view.height) * scale).rounded(),
                         width: (view.width * scale).rounded(), height: (view.height * scale).rounded())
        return drawn.cropping(to: cut) ?? drawn
    }

    /// `surface`'s pixels copied into an image: the stream may draw its next frame into the same surface.
    nonisolated static func image(of surface: IOSurface, space: CGColorSpace) -> CGImage? {
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let data = Data(bytes: surface.baseAddress, count: surface.bytesPerRow * surface.height) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: surface.width, height: surface.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: surface.bytesPerRow,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private func stopStream(_ zoom: Zoom) {
        if let stream = zoom.stream { Task { try? await stream.stopCapture() } }
        zoom.stream = nil
        zoom.output = nil
    }

    /// Zooms out: the stream stops, its last frame shrinks back into the box (at once with `animated` false), then the
    /// panel goes. Every exit comes here; a second call does nothing.
    func zoomOut(animated: Bool = true) {
        guard let zoom, !zoom.leaving else { return }
        zoom.leaving = true
        Self.onZoomed(nil)
        Self.onLive(nil)
        zoom.watches.forEach { $0.cancel() }
        zoom.watches = []
        stopStream(zoom)
        // A frozen zoom's drawing goes; its still shrinks back as the live one does.
        zoom.still?.removeFromSuperview()
        zoom.still = nil
        let close: @MainActor @Sendable () -> Void = { [weak self] in
            zoom.panel.orderOut(nil)
            zoom.view.content.contents = nil
            if self?.zoom === zoom { self?.zoom = nil }
        }
        if animated && zoom.shown { Self.move(zoom.view.content, to: zoom.local, then: close) } else { close() }
    }

    /// The layer to `frame` in a quick zoom, or at once with Reduce Motion or Low Power Mode on.
    private static func move(_ layer: CALayer, to frame: CGRect, then done: (@MainActor @Sendable () -> Void)? = nil) {
        let jump = jumps
        CATransaction.begin()
        CATransaction.setDisableActions(jump)
        CATransaction.setAnimationDuration(jump ? 0 : duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        if let done { CATransaction.setCompletionBlock { MainActor.assumeIsolated { done() } } }
        layer.frame = frame
        CATransaction.commit()
    }

    // MARK: Geometry

    /// The box after a scroll step: `factor` times as wide (under 1 zooms in), `spot` (global) staying where it shows
    /// (fitted).
    nonisolated static func scrolled(_ box: CGRect, by factor: CGFloat, around spot: CGPoint, in display: CGRect) -> CGRect {
        fitted(box.width * factor, in: display) { size in
            CGPoint(x: spot.x - (spot.x - box.minX) * size.width / max(box.width, 1), y: spot.y - (spot.y - box.minY) * size.height / max(box.height, 1))
        }
    }

    /// A box `width` wide in `display`'s shape, never narrower than an eighth of the display (8x is the most zoom) nor
    /// wider than it, at the origin `at` gives for its size, kept inside it.
    private nonisolated static func fitted(_ width: CGFloat, in display: CGRect, at origin: (CGSize) -> CGPoint) -> CGRect {
        let aspect = display.width / max(display.height, 1)
        let width = min(display.width, max(width, display.width / 8)), size = CGSize(width: width, height: width / aspect)
        let o = origin(size)
        return CGRect(x: min(max(o.x, display.minX), display.maxX - size.width), y: min(max(o.y, display.minY), display.maxY - size.height),
                      width: size.width, height: size.height)
    }

    /// The box drawn from `a` to `b`, each kept inside `display` (global points, top left, y down).
    nonisolated static func drawn(from a: CGPoint, to b: CGPoint, in display: CGRect) -> CGRect {
        func inside(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(max(p.x, display.minX), display.maxX), y: min(max(p.y, display.minY), display.maxY))
        }
        let p = inside(a), q = inside(b)
        return CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(p.x - q.x), height: abs(p.y - q.y))
    }

    /// The box as it zooms: widened to `display`'s shape around its centre (fitted).
    nonisolated static func zoomed(_ box: CGRect, in display: CGRect) -> CGRect {
        fitted(max(box.width, box.height * display.width / max(display.height, 1)), in: display) { size in
            CGPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2)
        }
    }

    /// `rect` (global, y down) in a view covering `display` (AppKit's, y up).
    nonisolated static func local(_ rect: CGRect, in display: CGRect) -> CGRect {
        CGRect(x: rect.minX - display.minX, y: display.maxY - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// The zoom's view: one layer holding the stream's latest frame. A click on it, either button, zooms out and reaches no
/// app; a scroll zooms (ZoomBox.scroll) and reaches no app either. The pointer stays the arrow, at its true place.
final class ZoomView: NSView {
    let content = CALayer()
    var onClick: () -> Void = {}
    /// A scroll at a point in the view (y up).
    var onScroll: (CGPoint, NSEvent) -> Void = { _, _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // A new frame swaps in at once; only the frame's own move animates.
        content.actions = ["contents": NSNull()]
        content.contentsGravity = .resize
        content.magnificationFilter = .linear
        layer?.addSublayer(content)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func mouseDown(with event: NSEvent) { onClick() }
    override func rightMouseDown(with event: NSEvent) { onClick() }
    override func scrollWheel(with event: NSEvent) { onScroll(convert(event.locationInWindow, from: nil), event) }
}

/// The zoom's stream: each complete frame's surface, on the main queue it was added on; a stream that stops on its own.
final class ZoomOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let frame: @MainActor (IOSurface) -> Void
    private let stopped: @MainActor (Error) -> Void

    init(frame: @escaping @MainActor (IOSurface) -> Void, stopped: @escaping @MainActor (Error) -> Void) {
        self.frame = frame
        self.stopped = stopped
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let buffer = sample.imageBuffer, let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { return }
        nonisolated(unsafe) let unchecked = surface
        MainActor.assumeIsolated { frame(unchecked) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.stopped(error) } }
    }
}
