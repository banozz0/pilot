import AppKit
import PilotCore
import Testing
@testable import Pilot

/// The recording toolbar and the count down (spec `loom-recording.html`, round 2: Sven's test of build 3696). Nothing
/// is shown, and no camera, microphone or stream opens.
@MainActor
@Suite("Recording toolbar")
struct RecordingToolbarTests {
    static func toolbar() throws -> RecordingToolbar {
        RecordingToolbar(store: CaptureSettingsStore(defaults: try #require(UserDefaults(suiteName: testSuite()))), screen: nil,
                         cameras: [RecordingDevice(id: "cam", name: "Camera")],
                         displays: [RecordingPicker.Display(id: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 600))])
    }

    @Test("Camera only shows the camera, in its own window; the toolbar opens with no camera")
    func cameraOnlyShowsIt() throws {
        let toolbar = try Self.toolbar()
        #expect(toolbar.cameraLook == nil, "off until a camera is picked")
        toolbar.mode = .camera
        #expect(toolbar.cameraLook == .window)
    }

    @Test("The camera's look button works with the camera off: a look picked there turns the camera on")
    func lookTurnsTheCameraOn() throws {
        let toolbar = try Self.toolbar()
        testApp()
        let window = RecordingPanel(RecordingToolbarView(toolbar: toolbar).styled(.hud).pilotTheme())
        defer { window.close() }
        PanelTestSupport.pump(0.3)
        func menus(_ view: NSView) -> [NSPopUpButton] { ((view as? NSPopUpButton).map { [$0] } ?? []) + view.subviews.flatMap(menus) }
        let buttons = menus(try #require(window.contentView))
        #expect(buttons.map(\.isEnabled) == [true, true, true, true], "camera, microphone, the camera's look, settings: never a dead button")
        toolbar.background = .blur
        #expect(toolbar.cameraLook == .bubble)
    }

    @Test("Area: a drag on the live screen picks the area, and only then Record records")
    func areaIsDragged() throws {
        let toolbar = try Self.toolbar()
        toolbar.mode = .area
        #expect(!toolbar.canRecord, "nothing dragged yet")
        toolbar.picker.press(at: CGPoint(x: 100, y: 80), on: 1)
        toolbar.picker.drag(to: CGPoint(x: 500, y: 380), on: 1)
        toolbar.picker.release(at: CGPoint(x: 500, y: 380), on: 1)
        #expect(toolbar.picker.pick == .area(CGRect(x: 100, y: 80, width: 400, height: 300), on: 1))
        #expect(toolbar.canRecord)
    }

    @Test("Escape cancels a recording's count down, and is taken from the app in front; after it Escape passes")
    func escapeCancels() async throws {
        let tap = HyperTap(layer: HyperLayer(layerKey: .capsLock))
        let recorder = Recorder()
        recorder.showsPanels = false
        recorder.tell = { _, _ in }
        recorder.onCounting = { cancel in tap.cancelCountdown = cancel.map { run in { MainActor.assumeIsolated { run() } } } }
        func escape(down: Bool) throws -> Bool {
            let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(KeyCode.escape), keyDown: down))
            event.flags = []
            return tap.handle(type: down ? .keyDown : .keyUp, event: event) == nil
        }
        recorder.start(.display(1), settings: CaptureSettings(countdown: 10), folder: FileManager.default.temporaryDirectory)
        await CaptureGrabTests.settle { recorder.phase == .counting(10) }
        #expect(try escape(down: true), "taken while it counts")
        #expect(recorder.phase == .idle)
        #expect(try escape(down: false), "its release goes with it")
        #expect(try !escape(down: true), "passes once nothing counts down")
    }
}
