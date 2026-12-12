import AppKit
import Observation
import PilotCore
import SwiftUI

/// The recording toolbar (spec `loom-recording.html`, after Loom's): Hyper+Shift+A shows it at the bottom of the display
/// under the pointer, with what to record (Display, Window, Area, Camera only), the camera, the microphone, a few
/// settings and Record. The camera is off at each open (Sven, 2026-12-12): picking one shows its bubble, Camera only its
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
    /// Which camera preview is wanted: a newer pick makes an older one that is still starting give up.
    @ObservationIgnored private var previews = 0

    init(store: CaptureSettingsStore = .shared, screen: NSScreen?, cameras: [RecordingDevice] = [], mics: [RecordingDevice] = []) {
        self.store = store
        self.screen = screen
        mode = store.settings.recordMode == .camera ? .display : store.settings.recordMode
        self.cameras = cameras
        self.mics = mics
    }

    /// Hyper+Shift+A: stops a recording that runs or counts down, closes the toolbar when it shows, else shows it.
    static func toggle() {
        if Recorder.shared.isActive { return Recorder.shared.stop() }
        if let shared { return shared.close() }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let toolbar = RecordingToolbar(screen: screen)
        shared = toolbar
        toolbar.show()
    }

    private func show() {
        guard let screen else { return }
        let panel = RecordingPanel(RecordingToolbarView(toolbar: self).styled(.hud).pilotTheme(), takesKeys: true)
        let f = screen.visibleFrame, size = panel.frame.size
        panel.setFrameOrigin(CGPoint(x: (f.midX - size.width / 2).rounded(), y: f.minY + 28))
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
        // The devices are listed off the main thread; listing opens none of them.
        Task { @MainActor in
            let (cameras, mics) = await Task.detached { (RecordingDevice.cameras(), RecordingDevice.microphones()) }.value
            guard Self.shared === self else { return }
            self.cameras = cameras
            self.mics = mics
            panel.refit()
            preview()
        }
    }

    // MARK: The choices

    /// What to record. A screen mode is remembered for the next open; Camera only is not, as it turns the camera on.
    var mode: CaptureSettings.RecordMode {
        didSet {
            if mode != .camera, store.settings.recordMode != mode { store.settings.recordMode = mode }
            preview()
        }
    }

    /// Whether a camera was picked since the toolbar opened; it opens with the camera off.
    private var cameraOn = false

    /// The camera that shows, nil for none: the last one picked when it is here, else the first found.
    var camera: RecordingDevice? {
        guard cameraOn || mode == .camera else { return nil }
        return cameras.first { $0.id == store.settings.cameraID } ?? cameras.first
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

    /// Camera only records the camera's window, so it waits until that shows.
    var canRecord: Bool { mode != .camera || stage?.windowID != nil }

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
        }
    }

    /// Return or Record: the toolbar goes and the recording starts as its mode says. Window and Area pick on the capture
    /// overlay first; their bubble comes back once picked (the overlay is a still of the screen).
    func record() {
        guard canRecord, let screen, let display = screen.displayID else { return }
        let settings = store.settings, folder = store.folder(.recording)
        let bubble = stage
        stage = nil
        dismiss()
        switch mode {
        case .display:
            Recorder.shared.start(.display(display), settings: settings, folder: folder, camera: bubble)
        case .window, .area:
            bubble?.close()
            PilotCapture.shared.run(.record, box: CaptureBox(how: mode == .window ? .window : .area, what: .record,
                                                             timer: settings.countdown))
        case .camera:
            guard let bubble, let id = bubble.windowID else { return }
            Recorder.shared.start(.window(id, on: display), settings: settings, folder: folder, camera: bubble)
        }
    }

    /// Esc or the close button: the toolbar and its camera go, nothing recorded.
    func close() {
        stage?.close()
        stage = nil
        dismiss()
    }

    private func dismiss() {
        previews += 1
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
            Button(action: toolbar.close) {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(style.color(\.text2))
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain).keyboardShortcut(.cancelAction).help("Close (Esc)")
            modes
            devices
            settings
            record
        }
        .padding(8)
        .background(style.color(\.canvas), in: shape)
        .overlay { shape.strokeBorder(style.color(\.line2)) }
        .fixedSize()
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
