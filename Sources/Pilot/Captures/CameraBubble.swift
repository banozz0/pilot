import AppKit
@preconcurrency import AVFoundation
import OSLog
import PilotCore
import SwiftUI

// The camera in a recording (spec `loom-recording.html`, after Loom's camera bubble): a round bubble over a screen
// recording, or a window of the camera alone for Camera only. Both are Pilot windows on screen, so the screen stream
// records them as it records any window: no second track and no compositing. The camera runs only while the toolbar
// shows one or a recording uses it, started and stopped on its own queue so the main thread and the key tap never wait.

/// A camera or microphone on this Mac by its device id and name, listed without opening any.
struct RecordingDevice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String

    /// The cameras: built in, plugged in and Continuity Camera (a Mac mini has only the last two).
    nonisolated static func cameras() -> [RecordingDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video,
                                         position: .unspecified).devices.map { RecordingDevice(id: $0.uniqueID, name: $0.localizedName) }
    }

    /// The microphones, the system's input first.
    nonisolated static func microphones() -> [RecordingDevice] {
        let all = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
        let first = AVCaptureDevice.default(for: .audio)?.uniqueID
        return all.sorted { a, b in a.uniqueID == first && b.uniqueID != first }.map { RecordingDevice(id: $0.uniqueID, name: $0.localizedName) }
    }
}

/// One camera's session: started on its own queue, its preview drawn by the bubble's layer.
final class CameraFeed: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "dev.banozz.pilot.camera")
    /// The frames drawn in a look, only while one is picked; the queue's own.
    private var frames: (look: CameraLook, frames: CameraFrames)?
    nonisolated static let log = Logger(subsystem: "dev.banozz.pilot", category: "camera")

    /// Starts `deviceID`'s camera, or the first one found; `ready` runs on the main thread with whether it runs.
    func start(_ deviceID: String?, ready: @escaping @MainActor @Sendable (Bool) -> Void) {
        let session = session
        queue.async {
            // The picked camera by its id; a search only when it is gone.
            let device = deviceID.flatMap(AVCaptureDevice.init(uniqueID:))
                ?? RecordingDevice.cameras().first.flatMap { AVCaptureDevice(uniqueID: $0.id) }
            guard let device, let input = try? AVCaptureDeviceInput(device: device) else {
                Self.log.error("camera: none to start")
                return DispatchQueue.main.async { ready(false) }
            }
            session.beginConfiguration()
            session.inputs.forEach(session.removeInput)
            if session.canAddInput(input) { session.addInput(input) }
            session.commitConfiguration()
            session.startRunning()
            let running = session.isRunning
            Self.log.notice("camera \(running ? "started" : "did not start", privacy: .public)")
            DispatchQueue.main.async { ready(running) }
        }
    }

    /// The camera in `look` onto `screen`, one frame at a time; nothing is drawn or made for a plain look, whose view is
    /// the session's preview.
    func draw(_ look: CameraLook, on screen: AVSampleBufferVideoRenderer?) {
        nonisolated(unsafe) let screen = screen
        queue.async { [self] in
            if let frames, frames.look == look { frames.frames.screen = screen; return }
            if look.isPlain, frames == nil { return }
            session.beginConfiguration()
            session.outputs.forEach(session.removeOutput)
            frames = nil
            if !look.isPlain {
                let made = CameraFrames(look, on: queue)
                made.screen = screen
                if session.canAddOutput(made.output) { session.addOutput(made.output) }
                frames = (look, made)
                Self.log.notice("camera background \(look.background.rawValue, privacy: .public), filter \(look.filter.rawValue, privacy: .public)")
            }
            session.commitConfiguration()
        }
    }

    /// Stops the camera; its light goes out once the session has stopped.
    func stop() {
        queue.async { [self] in
            frames = nil
            guard session.isRunning || !session.inputs.isEmpty else { return }
            session.stopRunning()
            session.beginConfiguration()
            session.outputs.forEach(session.removeOutput)
            session.inputs.forEach(session.removeInput)
            session.commitConfiguration()
            Self.log.notice("camera stopped")
        }
    }
}

/// What a camera view shows: the live feed in a look, or a picture (a render's fixture, so no test opens a camera).
enum CameraPicture {
    case feed(CameraFeed, CameraLook)
    case still(NSImage)
}

/// The camera's pixels, mirrored as a person sees themself, filling the view.
struct CameraView: NSViewRepresentable {
    let picture: CameraPicture

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        switch picture {
        case .feed(let feed, let look) where look.isPlain:
            feed.draw(look, on: nil)
            let layer = AVCaptureVideoPreviewLayer(session: feed.session)
            layer.videoGravity = .resizeAspectFill
            view.layer = layer
        case .feed(let feed, let look):
            let layer = AVSampleBufferDisplayLayer()
            layer.videoGravity = .resizeAspectFill
            feed.draw(look, on: layer.sampleBufferRenderer)
            view.layer = layer
        case .still(let image):
            let layer = CALayer()
            layer.contents = image
            layer.contentsGravity = .resizeAspectFill
            view.layer = layer
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let connection = (view.layer as? AVCaptureVideoPreviewLayer)?.connection, connection.isVideoMirroringSupported else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = true
    }
}

/// The bubble: a circle or a rounded square of the camera with S, M and L on hover; dragged anywhere by itself.
struct CameraBubbleView: View {
    let picture: CameraPicture
    let size: CaptureSettings.BubbleSize
    var shape = CaptureSettings.BubbleShape.circle
    /// A forced hover, for a render.
    var hovering = false
    var resize: (CaptureSettings.BubbleSize) -> Void = { _ in }
    /// Runs once a drag of the bubble lets go.
    var moved: () -> Void = {}
    /// The bubble's mirroring is read again once its feed runs: a new view picks the connection up.
    var generation = 0
    @State private var hover = false

    var body: some View {
        let d = CGFloat(size.diameter)
        let outline = RoundedRectangle(cornerRadius: shape == .circle ? d / 2 : d * 0.22, style: shape == .circle ? .circular : .continuous)
        ZStack(alignment: .bottom) {
            CameraView(picture: picture).id(generation)
                .frame(width: d, height: d)
                .clipShape(outline)
                .overlay { outline.strokeBorder(.white.opacity(0.85), lineWidth: 3) }
            if hover || hovering {
                HStack(spacing: 4) {
                    ForEach(CaptureSettings.BubbleSize.allCases, id: \.self) { s in
                        Button { resize(s) } label: {
                            Text(s.rawValue.prefix(1).uppercased()).font(.system(size: 11, weight: .semibold)).frame(width: 22, height: 22)
                                .foregroundStyle(s == size ? Color.black : Color.white)
                                .background(Circle().fill(s == size ? Color.white : Color.black.opacity(0.55)))
                        }
                        .buttonStyle(.plain).help("\(s.rawValue.capitalized) bubble")
                    }
                }
                .padding(.bottom, d < 150 ? 6 : 12)
            }
        }
        .frame(width: d, height: d)
        .onHover { hover = $0 }
        .modifier(RecordingDrag(ended: moved))
    }
}

/// Camera only: the camera alone in a 16:9 window with round corners, the recording's whole picture.
struct CameraWindowView: View {
    let picture: CameraPicture
    var generation = 0
    static let size = CGSize(width: 960, height: 540)

    var body: some View {
        CameraView(picture: picture).id(generation)
            .frame(width: Self.size.width, height: Self.size.height)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .modifier(RecordingDrag())
    }
}

/// Moves the view's window with a drag anywhere on it, from the pointer's place on screen (the view moves with the
/// window, so its own coordinates would shake); `ended` runs once the drag lets go.
struct RecordingDrag: ViewModifier {
    var ended: () -> Void = {}
    @State private var start: (window: NSWindow, mouse: CGPoint, origin: CGPoint)?

    func body(content: Content) -> some View {
        content.gesture(DragGesture(minimumDistance: 2)
            .onChanged { _ in
                let mouse = NSEvent.mouseLocation
                // The panel under the pointer as the drag starts, held to its end: a fast drag leaves its frame.
                if start == nil, let window = NSApp.windows.first(where: { ($0 as? RecordingPanel)?.draggable == true && $0.isVisible && $0.frame.contains(mouse) }) {
                    start = (window, mouse, window.frame.origin)
                }
                guard let start else { return }
                start.window.setFrameOrigin(CGPoint(x: start.origin.x + mouse.x - start.mouse.x, y: start.origin.y + mouse.y - start.mouse.y))
            }
            .onEnded { _ in
                start = nil
                ended()
            })
    }
}

/// The recording's own floating windows (the toolbar, the bubble, the camera window, the count down and the control
/// bar): borderless, on every Space, above other apps, never making Pilot the active app.
final class RecordingPanel: NSPanel {
    var takesKeys = false
    /// Whether RecordingDrag may move it: never the picker's, which covers the whole display under the others.
    var draggable = true
    override var canBecomeKey: Bool { takesKeys }

    convenience init(_ view: some View, takesKeys: Bool = false) {
        let host = NSHostingView(rootView: AnyView(view))
        host.frame.size = host.fittingSize
        self.init(contentRect: host.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.takesKeys = takesKeys
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isReleasedWhenClosed = false
        contentView = host
    }

    /// The content's new size, kept around the same centre.
    func refit() {
        guard let host = contentView else { return }
        let size = host.fittingSize, old = frame
        setFrame(CGRect(x: old.midX - size.width / 2, y: old.midY - size.height / 2, width: size.width, height: size.height), display: true)
    }
}

/// The camera for one recording or one toolbar: its feed and its window, a bubble or Camera only's window. Made on a
/// press, closed on close, stop, delete or a start that fails; nothing of it stays.
@MainActor
final class CameraStage {
    enum Look { case bubble, window }

    private(set) var look: Look
    private let feed = CameraFeed()
    private(set) var panel: RecordingPanel?
    private let store: CaptureSettingsStore
    private var generation = 0
    /// Whether the camera shows; the control bar's Camera button turns it off and on while recording.
    private(set) var isOn = true

    private init(_ look: Look, store: CaptureSettingsStore) {
        self.look = look
        self.store = store
    }

    /// The camera's grant, asked now when it never was; else a tip naming where to allow it.
    static func allowed(status: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video),
                        ask: () async -> Bool = { await AVCaptureDevice.requestAccess(for: .video) }) async -> Bool {
        switch status {
        case .authorized: return true
        case .notDetermined: if await ask() { return true }
        default: break
        }
        HUD.tip("Camera is off for Pilot. Allow it in Privacy & Security, or pick No camera.", seconds: 8,
                action: HUD.TipAction(title: "Open") { SystemModule.pane(StatusLights.cameraPane) })
        return false
    }

    /// The camera shown as `look` on `screen`, once it is allowed; nil when it is not or no camera is found. A Mac with
    /// no camera is never asked for one: a recording there goes on without the bubble, and no tip shows.
    static func open(_ look: Look, on screen: NSScreen, store: CaptureSettingsStore = .shared) async -> CameraStage? {
        guard await Task.detached(operation: { !RecordingDevice.cameras().isEmpty }).value else {
            CameraFeed.log.notice("camera: none on this Mac, no bubble")
            return nil
        }
        guard await allowed() else { return nil }
        let stage = CameraStage(look, store: store)
        guard await stage.start(on: screen) else {
            stage.close()
            HUD.tip("No camera to show: plug one in, or pick No camera.")
            return nil
        }
        return stage
    }

    private func start(on screen: NSScreen) async -> Bool {
        let running = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            feed.start(store.settings.cameraID) { done.resume(returning: $0) }
        }
        guard running else { return false }
        show(on: screen)
        return true
    }

    /// The running camera as another look: Camera only's window for the bubble, or back.
    func turn(_ look: Look, on screen: NSScreen) {
        guard look != self.look else { return }
        self.look = look
        panel?.orderOut(nil)
        show(on: screen)
    }

    private func show(on screen: NSScreen) {
        let panel = RecordingPanel(content())
        place(panel, on: screen)
        panel.orderFrontRegardless()
        self.panel = panel
    }

    private func place(_ panel: RecordingPanel, on screen: NSScreen) {
        let frame = screen.visibleFrame, size = panel.frame.size
        switch look {
        case .bubble:
            if let spot = store.settings.bubbleSpot, spot.count == 2 {
                panel.setFrameOrigin(Self.clamped(CGPoint(x: frame.minX + spot[0] * frame.width - size.width / 2,
                                                          y: frame.minY + spot[1] * frame.height - size.height / 2), size: size, in: frame))
            } else {
                panel.setFrameOrigin(CGPoint(x: frame.minX + 84, y: frame.minY + 24))
            }
        case .window:
            panel.setFrameOrigin(CGPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
        }
    }

    private func content() -> AnyView {
        let look = CameraLook(store.settings)
        return switch self.look {
        case .bubble:
            AnyView(CameraBubbleView(picture: .feed(feed, look), size: store.settings.bubbleSize, shape: store.settings.bubbleShape, resize: { [weak self] in self?.resize($0) },
                                     moved: { [weak self] in self?.settle() }, generation: generation))
        case .window: AnyView(CameraWindowView(picture: .feed(feed, look), generation: generation))
        }
    }

    /// The panel drawn again from the settings; the preview's view is made anew only when `generation` moved.
    func reload() {
        (panel?.contentView as? NSHostingView<AnyView>)?.rootView = content()
    }

    /// The camera drawn again in the look the settings have now.
    func restyle() {
        generation += 1
        reload()
    }

    /// The bubble's size picked on its hover buttons, kept with its place for the next recording: one save.
    private func resize(_ size: CaptureSettings.BubbleSize) {
        var settings = store.settings
        settings.bubbleSize = size
        store.settings = settings
        reload()
        panel?.refit()
        settle()
    }

    /// The bubble let go: it slides to an edge it is near, and its place is kept for the next recording. Nothing is saved
    /// when it is where it was.
    private func settle() {
        guard look == .bubble, let panel, let screen = panel.screen ?? NSScreen.main else { return }
        let f = screen.visibleFrame, size = panel.frame.size
        let origin = Self.snapped(panel.frame.origin, size: size, in: f)
        if origin != panel.frame.origin {
            let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            NSAnimationContext.runAnimationGroup { context in
                context.duration = still ? 0 : 0.18
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(CGRect(origin: origin, size: size), display: true)
            }
        }
        let spot: [Double] = [(origin.x + size.width / 2 - f.minX) / max(f.width, 1), (origin.y + size.height / 2 - f.minY) / max(f.height, 1)]
        if store.settings.bubbleSpot != spot { store.settings.bubbleSpot = spot }
    }

    /// The camera taken to `screen`, the display picked to record, at the bubble's kept place there.
    func move(to screen: NSScreen) {
        guard let panel, panel.screen != screen else { return }
        place(panel, on: screen)
    }

    /// The bubble moved wholly inside `area` (AppKit's global points) when it is not, so an Area recording has it.
    func keep(inside area: CGRect) {
        guard look == .bubble, let panel, !area.contains(panel.frame) else { return }
        let size = panel.frame.size
        guard area.width > size.width + 24, area.height > size.height + 24 else { return }
        panel.setFrameOrigin(CGPoint(x: area.minX + 16, y: area.minY + 16))
    }

    /// The camera off or on again while recording: the window goes and the camera stops, and back.
    func toggle() {
        isOn.toggle()
        if isOn {
            feed.start(store.settings.cameraID) { [weak self] running in
                guard let self, running, self.isOn else { return }
                generation += 1
                reload()
                panel?.orderFrontRegardless()
            }
        } else {
            panel?.orderOut(nil)
            feed.stop()
        }
    }

    var windowID: CGWindowID? { panel.map { CGWindowID($0.windowNumber) } }

    func close() {
        panel?.orderOut(nil)
        panel = nil
        feed.stop()
    }

    /// Where a bubble let go at `origin` comes to rest: `margin` in from an edge it is within `pull` of, or past, on each
    /// axis by itself, so a corner takes both; elsewhere it stays.
    nonisolated static func snapped(_ origin: CGPoint, size: CGSize, in frame: CGRect, margin: CGFloat = 24, pull: CGFloat = 60) -> CGPoint {
        func rest(_ at: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            if at - low < pull { return low + margin }
            return high - at < pull ? high - margin : at
        }
        return CGPoint(x: rest(origin.x, frame.minX, frame.maxX - size.width), y: rest(origin.y, frame.minY, frame.maxY - size.height))
    }

    nonisolated static func clamped(_ origin: CGPoint, size: CGSize, in frame: CGRect) -> CGPoint {
        CGPoint(x: min(max(origin.x, frame.minX), frame.maxX - size.width), y: min(max(origin.y, frame.minY), frame.maxY - size.height))
    }
}
