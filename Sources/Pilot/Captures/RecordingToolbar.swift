import AppKit
import Observation
import PilotCore
import SwiftUI

/// The recording toolbar (spec `loom-recording.html`, after Loom's): Hyper+Shift+A shows it at the pointer, to drag by
/// its grip or any gap (Sven, 2026-12-12), with what to record (Display, Window, Area, Camera only), the camera, the
/// microphone, a few settings and Record. The camera is off at each open (Sven, 2026-12-12): picking one shows its bubble, Camera only its
/// window, at once. Return records, Esc closes; the same key stops a recording that runs. Its other choices are the
/// capture settings, so they are there the next time.
@Observable @MainActor
final class RecordingToolbar {
    private(set) static var shared: RecordingToolbar?

    let store: CaptureSettingsStore
    private(set) var cameras: [RecordingDevice]
    private(set) var mics: [RecordingDevice]
    @ObservationIgnored private let screen: NSScreen?
    @ObservationIgnored private var panel: RecordingPanel?
    private var stage: CameraStage?
    /// The display, window or area Record records, picked on the live screen under the toolbar.
    let picker: RecordingPicker
    /// Which camera preview is wanted: a newer pick makes an older one that is still starting give up.
    @ObservationIgnored private var previews = 0

    init(store: CaptureSettingsStore = .shared, screen: NSScreen?, cameras: [RecordingDevice] = [], mics: [RecordingDevice] = [],
         displays: [RecordingPicker.Display] = []) {
        self.store = store
        self.screen = screen
        let mode = store.settings.recordMode == .camera ? CaptureSettings.RecordMode.display : store.settings.recordMode
        self.mode = mode
        picker = RecordingPicker(displays: displays, home: screen?.displayID, mode: mode)
        self.cameras = cameras
        self.mics = mics
    }

    /// Hyper+Shift+A: stops a recording that runs or counts down, closes the toolbar when it shows, else shows it.
    static func toggle() {
        if Recorder.shared.isActive { return Recorder.shared.stop() }
        if let shared { return shared.close() }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let toolbar = RecordingToolbar(screen: screen, displays: NSScreen.screens.compactMap(RecordingPicker.Display.init))
        shared = toolbar
        toolbar.show(at: mouse)
    }

    private func show(at mouse: CGPoint) {
        guard let screen else { return }
        let panel = RecordingPanel(RecordingToolbarView(toolbar: self).styled(.hud).pilotTheme(), takesKeys: true)
        panel.setFrameOrigin(Self.origin(panel.frame.size, at: mouse, in: screen.visibleFrame))
        picker.covered = { [weak self, weak panel] at in panel?.frame.contains(at) == true || self?.stage?.panel?.frame.contains(at) == true }
        picker.picked = { [weak self] in self?.follow($0) }
        picker.show()
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
        // The devices are listed off the main thread; listing opens none of them.
        Task { @MainActor in
            let (cameras, mics) = await Task.detached { (RecordingDevice.cameras(), RecordingDevice.microphones()) }.value
            guard Self.shared === self else { return }
            self.cameras = cameras
            self.mics = mics
            preview()
        }
    }

    /// Where the toolbar of `size` opens for the pointer at `mouse`, in AppKit's global points as `frame` is.
    static func origin(_ size: CGSize, at mouse: CGPoint, in frame: CGRect) -> CGPoint {
        func flip(_ rect: CGRect) -> CGRect { WindowGeometry.flip(rect, primaryHeight: frame.maxY) }
        return flip(CaptureBox.barFrame(size, at: flip(CGRect(origin: mouse, size: .zero)).origin, within: flip(frame))).origin
    }

    /// The toolbar laid out at another size, as its devices land or another is picked: its panel takes it round the same
    /// centre, whole on its display. Told the size, as the panel's fitting size reads empty while it lays out.
    func resized(to size: CGSize) {
        guard let panel, let screen = panel.screen ?? screen else { return }
        let old = panel.frame, width = size.width.rounded(.up), height = size.height.rounded(.up)
        guard old.size != CGSize(width: width, height: height) else { return }
        panel.setFrame(CaptureBox.kept(CGRect(x: old.midX - width / 2, y: old.midY - height / 2, width: width, height: height),
                                       within: screen.visibleFrame), display: true)
    }

    // MARK: The choices

    /// What to record. A screen mode is remembered for the next open; Camera only is not, as it turns the camera on.
    var mode: CaptureSettings.RecordMode {
        didSet {
            if mode != .camera, store.settings.recordMode != mode { store.settings.recordMode = mode }
            picker.turn(mode)
            preview()
        }
    }

    /// Whether a camera was picked since the toolbar opened; it opens with the camera off.
    private var cameraOn = false

    /// The camera that shows, nil for none.
    var camera: RecordingDevice? { cameraOn || mode == .camera ? offered : nil }

    /// The camera to show: the last one picked when it is here, else the first found; nil, there is none.
    var offered: RecordingDevice? { cameras.first { $0.id == store.settings.cameraID } ?? cameras.first }

    /// The offered camera on, when none shows: pressed in the look menu, or a look was picked there.
    func turnCameraOn() {
        guard camera == nil, offered != nil else { return }
        cameraOn = true
        preview()
    }

    /// A camera picked, or No camera, which also leaves Camera only.
    func pick(camera: RecordingDevice?) {
        cameraOn = camera != nil
        if let camera, camera.id != store.settings.cameraID {
            store.settings.cameraID = camera.id
            stage?.close() // the running camera is another one
            stage = nil
        }
        if camera == nil, mode == .camera { mode = store.settings.recordMode } else { preview() }
    }

    /// How the camera is drawn: its background and its filter.
    var look: CameraLook { CameraLook(store.settings) }

    /// The camera's background; Your picture with none picked yet asks for one.
    var background: CaptureSettings.CameraBackground {
        get { store.settings.cameraBackground }
        set {
            if newValue == .picture, store.settings.cameraPicture == nil { choosePicture(); return }
            pick { $0.cameraBackground = newValue }
        }
    }

    var filter: CaptureSettings.CameraFilter {
        get { store.settings.cameraFilter }
        set { pick { $0.cameraFilter = newValue } }
    }

    var shape: CaptureSettings.BubbleShape {
        get { store.settings.bubbleShape }
        set {
            pick { $0.bubbleShape = newValue }
            stage?.reload()
        }
    }

    /// A look picked in the menu: kept, and the camera turned on to show it.
    private func pick(look change: (inout CaptureSettings) -> Void) {
        change(&store.settings)
        turnCameraOn()
    }

    /// The camera that shows, in the look picked now.
    func restyle() { stage?.restyle() }

    /// A picture of the user's own behind them. The picker goes while the open panel is up, which it would cover.
    func choosePicture() {
        picker.close()
        CameraLook.choose(for: store) { [self] chosen in
            guard Self.shared === self else { return }
            picker.show()
            panel?.makeKeyAndOrderFront(nil)
            if chosen { turnCameraOn() }
        }
    }

    /// The picked microphone, nil for No microphone: the saved one when it is here, else the system's input.
    var mic: RecordingDevice? {
        guard store.settings.audio.mic else { return nil }
        return mics.first { $0.id == store.settings.micID } ?? mics.first
    }

    func pick(mic: RecordingDevice?) {
        var settings = store.settings
        settings.audio = .init(mic: mic != nil, system: settings.audio.system)
        settings.micID = mic?.id
        store.settings = settings
    }

    var macSound: Bool {
        get { store.settings.audio.system }
        set { store.settings.audio = .init(mic: store.settings.audio.mic, system: newValue) }
    }

    var countdown: Int {
        get { store.settings.countdown }
        set { store.settings.countdown = newValue }
    }

    var showsClicks: Bool {
        get { store.settings.showClicks }
        set { store.settings.showClicks = newValue }
    }

    /// Window and Area wait for a pick; Camera only records the camera's window, so it waits until that shows.
    var canRecord: Bool { mode == .camera ? stage?.windowID != nil : picker.pick != nil }

    /// How the camera shows now: a bubble over the screen, or Camera only's window; nil, it does not.
    var cameraLook: CameraStage.Look? { camera == nil ? nil : mode == .camera ? .window : .bubble }

    // MARK: Acting

    /// The camera as the choices have it: started in its look, or the running one turned to it.
    private func preview() {
        previews += 1
        let id = previews
        guard panel != nil, let look = cameraLook, let screen else { stage?.close(); stage = nil; return }
        if let stage { return stage.turn(look, on: screen) }
        Task { @MainActor in
            let opened = await CameraStage.open(look, on: screen, store: store)
            guard id == previews, Self.shared === self, panel != nil else { opened?.close(); return }
            stage = opened
            if let pick = picker.pick { follow(pick) }
        }
    }

    /// The camera goes to the display picked to record, and its bubble inside a picked window or area, so it is in the recording.
    private func follow(_ pick: RecordingSource) {
        guard let stage, let screen = NSScreen.with(displayID: pick.display) else { return }
        stage.move(to: screen)
        if let part = pick.part { stage.keep(inside: Recorder.appKit(part, screen: screen)) }
    }

    /// Return or Record: the toolbar and the picker go and the pick is recorded, or Camera only's window.
    func record() {
        guard canRecord else { return }
        // Screen Recording is read here, at the press; a tip says where to allow it.
        guard PilotCapture.shared.permitted() else { return close() }
        let camera = stage
        let source: RecordingSource? = if mode == .camera {
            camera?.windowID.flatMap { id in (camera?.panel?.screen ?? screen)?.displayID.map { .window(id, owner: 0, on: $0) } }
        } else { picker.pick }
        stage = nil
        dismiss()
        guard let source else { camera?.close(); return }
        Recorder.shared.start(source, settings: store.settings, folder: store.folder(.recording), camera: camera)
    }

    /// Esc or the close button: the toolbar and its camera go, nothing recorded.
    func close() {
        stage?.close()
        stage = nil
        dismiss()
    }

    private func dismiss() {
        previews += 1
        picker.close()
        panel?.orderOut(nil)
        panel = nil
        if Self.shared === self { Self.shared = nil }
    }
}

/// The toolbar's look: one row, Instrument's well and raised choices, the accent Record button.
struct RecordingToolbarView: View {
    @Environment(\.style) private var style
    @Bindable var toolbar: RecordingToolbar

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style.radii.pop, style: .continuous)
        HStack(spacing: 8) {
            Capsule().fill(style.color(\.text3)).frame(width: 4, height: 18).padding(.leading, 2).help("Drag to move")
            Button(action: toolbar.close) {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(style.color(\.text2))
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain).keyboardShortcut(.cancelAction).help("Close (Esc)")
            modes
            devices
            look
            settings
            record
        }
        .onChange(of: toolbar.look) { toolbar.restyle() }
        .padding(8)
        .background(style.color(\.canvas), in: shape)
        .overlay { shape.strokeBorder(style.color(\.line2)) }
        .modifier(RecordingDrag())
        .fixedSize()
        .onGeometryChange(for: CGSize.self, of: \.size) { toolbar.resized(to: $0) }
    }

    private var modes: some View {
        HStack(spacing: 2) {
            ForEach(CaptureSettings.RecordMode.allCases, id: \.self) { mode in
                let on = toolbar.mode == mode
                Button { toolbar.mode = mode } label: {
                    HStack(spacing: 6) {
                        Image(systemName: Self.symbol(mode)).font(style.font(\.icon)).foregroundStyle(style.color(on ? \.accent : \.text3))
                        Text(mode.title).styleText(on ? \.strong : \.body).foregroundStyle(style.color(on ? \.text : \.text2))
                    }
                    .padding(.horizontal, 9).frame(height: style.points(30))
                    .instrumentRaised(on, fill: \.panel, radius: style.radii.control - 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .instrumentWell()
    }

    static func symbol(_ mode: CaptureSettings.RecordMode) -> String {
        switch mode {
        case .display: "display"
        case .window: "macwindow"
        case .area: "rectangle.dashed"
        case .camera: "person.crop.square"
        }
    }

    private var devices: some View {
        HStack(spacing: 6) {
            deviceMenu(toolbar.cameras, picked: toolbar.camera, symbol: "video",
                       none: "No camera", noneFound: "No camera found") { toolbar.pick(camera: $0) }
            deviceMenu(toolbar.mics, picked: toolbar.mic, symbol: "mic",
                       none: "No microphone", noneFound: "No microphone") { toolbar.pick(mic: $0) }
        }
    }

    /// A camera or microphone picker: each device, then None; its chip names the pick.
    private func deviceMenu(_ devices: [RecordingDevice], picked: RecordingDevice?, symbol: String, none: String, noneFound: String,
                            pick: @escaping (RecordingDevice?) -> Void) -> some View {
        Menu {
            ForEach(devices) { device in Button(device.name) { pick(device) } }
            if !devices.isEmpty { Divider() }
            Button(none) { pick(nil) }
        } label: {
            chip(picked == nil ? symbol + ".slash" : symbol, picked?.name ?? (devices.isEmpty ? noneFound : none), on: picked != nil)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }

    private func chip(_ symbol: String, _ title: String, on: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(style.font(\.icon)).foregroundStyle(style.color(on ? \.accent : \.text3))
            Text(title).styleText(\.body).foregroundStyle(style.color(on ? \.text : \.text2)).lineLimit(1).frame(maxWidth: 150, alignment: .leading)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(style.color(\.text3))
        }
        .padding(.horizontal, 9).frame(height: style.points(30))
        .instrumentWell()
    }

    /// How the camera looks: what is behind the person, a filter, and the bubble's shape. With the camera off the menu
    /// says so and turns it on, by its first row or by any look picked (Sven, 2026-12-12: it was greyed out, a dead button).
    private var look: some View {
        Menu {
            if toolbar.camera == nil {
                if let offered = toolbar.offered {
                    Section("The camera is off") { Button("Turn on \(offered.name)", action: toolbar.turnCameraOn) }
                } else {
                    Section("Pilot finds no camera. Plug one in, then open the toolbar again") {}
                }
            }
            Picker("Background", selection: $toolbar.background) {
                ForEach(CaptureSettings.CameraBackground.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            Button("Choose a picture…", action: toolbar.choosePicture)
            Picker("Filter", selection: $toolbar.filter) {
                ForEach(CaptureSettings.CameraFilter.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            if toolbar.mode != .camera {
                Picker("Bubble shape", selection: $toolbar.shape) {
                    ForEach(CaptureSettings.BubbleShape.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
            }
        } label: {
            Image(systemName: "person.crop.rectangle").font(style.font(\.icon))
                .foregroundStyle(style.color(toolbar.camera != nil && !toolbar.look.isPlain ? \.accent : \.text2))
                .frame(width: 30, height: style.points(30)).instrumentWell()
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Camera background, filter and shape")
    }

    private var settings: some View {
        Menu {
            Toggle("Mac sound", isOn: $toolbar.macSound)
            Picker("Count down", selection: $toolbar.countdown) {
                ForEach(CaptureBox.timers, id: \.self) { Text($0 == 0 ? "Off" : "\($0) seconds").tag($0) }
            }
            .pickerStyle(.menu)
            Toggle("Show clicks", isOn: $toolbar.showsClicks)
        } label: {
            Image(systemName: "gearshape").font(style.font(\.icon)).foregroundStyle(style.color(\.text2))
                .frame(width: 30, height: style.points(30)).instrumentWell()
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Recording settings")
    }

    private var record: some View {
        let shape = RoundedRectangle(cornerRadius: style.radii.control, style: .continuous)
        return Button(action: toolbar.record) {
            HStack(spacing: 8) {
                Circle().fill(Color.red).frame(width: 9, height: 9).overlay { Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1) }
                Text("Record").styleText(\.strong)
                InstrumentLegend(text: "↵")
            }
            .foregroundStyle(style.color(\.onAccent))
            .padding(.horizontal, 14).frame(height: style.points(34))
            .background(style.color(\.accent), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain).keyboardShortcut(.defaultAction).disabled(!toolbar.canRecord).opacity(toolbar.canRecord ? 1 : 0.5)
    }
}
