#if DEBUG
import AppKit
import AVFoundation
import CoreImage
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// The Loom-style recording's parts (spec `loom-recording.html`) offscreen: the toolbar, the camera bubble on a made-up
/// picture (never the camera), the count down, the control bar and the thumbnail a stopped recording shows, each alone
/// and on a made-up desktop. No window is shown, no camera, microphone or stream opens. Opt-in like the other renders:
/// `CFFIXED_USER_HOME=<fresh dir> PILOT_RENDER_DIR=<fresh dir> swift test --filter LoomRecordingRenders`
extension SharedLook {
@MainActor
@Suite("Loom recording renders")
struct LoomRecordingRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment

    /// A stand-in for a camera's picture: a warm room and a head and shoulders.
    static func face(_ side: Int = 520) -> NSImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let room = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                              colors: [CGColor(red: 0.85, green: 0.62, blue: 0.42, alpha: 1), CGColor(red: 0.36, green: 0.27, blue: 0.24, alpha: 1)] as CFArray,
                              locations: [0, 1])!
        ctx.drawLinearGradient(room, start: CGPoint(x: 0, y: side), end: .zero, options: [])
        let s = CGFloat(side)
        ctx.setFillColor(CGColor(red: 0.2, green: 0.3, blue: 0.45, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: s * 0.14, y: -s * 0.32, width: s * 0.72, height: s * 0.6))
        ctx.setFillColor(CGColor(red: 0.93, green: 0.76, blue: 0.62, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: s * 0.33, y: s * 0.3, width: s * 0.34, height: s * 0.42))
        ctx.setFillColor(CGColor(red: 0.22, green: 0.15, blue: 0.1, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: s * 0.32, y: s * 0.58, width: s * 0.36, height: s * 0.17))
        return NSImage(cgImage: ctx.makeImage()!, size: CGSize(width: side, height: side))
    }

    /// A 1280 × 720 camera frame: the made-up room, the same person in it, or the person's mask alone, white on black.
    static func frame(mask: Bool = false) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        let w = 1280, h = 720
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let buffer = try #require(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let ctx = try #require(CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
                                         bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        func rgb(_ r: Double, _ g: Double, _ b: Double) -> CGColor { mask ? CGColor(gray: 1, alpha: 1) : CGColor(red: r, green: g, blue: b, alpha: 1) }
        ctx.setFillColor(mask ? CGColor(gray: 0, alpha: 1) : CGColor(red: 0.78, green: 0.72, blue: 0.64, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        if !mask { // A messy shelf, its books in hard colours, left of the person.
            for i in 0..<36 {
                ctx.setFillColor(CGColor(red: Double(i * 37 % 100) / 100, green: Double(i * 61 % 100) / 100, blue: Double(i * 83 % 100) / 100, alpha: 1))
                ctx.fill(CGRect(x: 40 + (i % 12) * 36, y: 120 + (i / 12) * 190, width: 28, height: 120 + i * 13 % 50))
            }
        }
        ctx.setFillColor(rgb(0.2, 0.3, 0.45))
        ctx.fillEllipse(in: CGRect(x: 390, y: -260, width: 500, height: 520))
        ctx.setFillColor(rgb(0.93, 0.76, 0.62))
        ctx.fillEllipse(in: CGRect(x: 520, y: 220, width: 240, height: 310))
        ctx.setFillColor(rgb(0.22, 0.15, 0.1))
        ctx.fillEllipse(in: CGRect(x: 512, y: 430, width: 256, height: 130))
        return buffer
    }

    /// The made-up frame as the compositor draws it in `look`, the mask made up too: no camera and no Vision.
    static func composed(_ look: CameraLook) throws -> NSImage {
        let mask = try frame(mask: true)
        let drawn = try #require(CameraCompositor(look) { _ in mask }.compose(try frame()))
        let image = CIImage(cvPixelBuffer: drawn)
        return NSImage(cgImage: try #require(CIContext().createCGImage(image, from: image.extent)), size: image.extent.size)
    }

    @Test("Toolbar, bubble, count down, control bar and the stopped recording's thumbnail render",
          .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil))
    func render() throws {
        let home = try #require(Self.env["CFFIXED_USER_HOME"])
        try #require(NSHomeDirectory() == home, "the home directory did not move; refusing to touch Sven's files")
        let dir = URL(fileURLWithPath: try #require(Self.env["PILOT_RENDER_DIR"])).appendingPathComponent("loom-recording")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        testApp()
        let store = CaptureSettingsStore(defaults: try #require(UserDefaults(suiteName: testSuite())))
        store.settings.cameraID = "cam"
        store.settings.audio = .mic
        store.settings.micID = "mic"
        let toolbar = RecordingToolbar(store: store, screen: nil, cameras: [RecordingDevice(id: "cam", name: "iPhone Camera")],
                                       mics: [RecordingDevice(id: "mic", name: "USB Microphone")])
        toolbar.pick(camera: toolbar.cameras[0])
        let recorder = Recorder()
        recorder.showsPanels = false
        let face = Self.face()
        func save(_ view: some View, _ name: String) throws {
            try writeRender(view.styled(.hud).pilotTheme(), to: dir.appendingPathComponent("\(name).png"))
        }

        try save(RecordingToolbarView(toolbar: toolbar).padding(12), "toolbar")
        for size in CaptureSettings.BubbleSize.allCases {
            try save(CameraBubbleView(picture: .still(face), size: size, hovering: size == .medium).padding(12), "bubble-\(size.rawValue)")
        }
        // Captures › Recording, its Camera block with a picture picked.
        store.settings.cameraBackground = .picture
        try writeRender(CapturesPage(store: store, recording: true).environment(Engine()).pilotTheme().frame(width: 1100, height: 900)
            .background(Theme.background), to: dir.appendingPathComponent("page.png"), wait: 3)
        store.settings.cameraBackground = .none
        // The camera with each background, as the compositor draws it.
        let looks = CaptureSettings.CameraBackground.allCases.filter { $0 != .picture }
        let drawn = try looks.map { ($0.title, $0 == .none ? NSImage(cgImage: CIContext().createCGImage(CIImage(cvPixelBuffer: try Self.frame()), from: CGRect(x: 0, y: 0, width: 1280, height: 720))!, size: CGSize(width: 1280, height: 720))
                                      : try Self.composed(CameraLook(background: $0))) }
        try save(VStack(spacing: 14) {
            ForEach([0, 3], id: \.self) { row in
                HStack(spacing: 14) {
                    ForEach(drawn[row..<row + 3], id: \.0) { title, image in
                        VStack(spacing: 6) {
                            HStack(spacing: 10) {
                                Image(nsImage: image).resizable().frame(width: 256, height: 144)
                                CameraBubbleView(picture: .still(image), size: .medium)
                            }
                            Text(title).foregroundStyle(.white)
                        }
                    }
                }
            }
        }.padding(16).background(Color(white: 0.2)), "backgrounds")
        // The rounded square, and each filter.
        let sunset = try Self.composed(CameraLook(background: .sunset))
        let mono = try Self.composed(CameraLook(filter: .mono)), warm = try Self.composed(CameraLook(filter: .warm))
        try save(HStack(spacing: 20) {
            CameraBubbleView(picture: .still(sunset), size: .medium, shape: .square)
            CameraBubbleView(picture: .still(mono), size: .medium)
            CameraBubbleView(picture: .still(warm), size: .medium, shape: .square)
        }.padding(16).background(Color(white: 0.2)), "shapes-filters")
        recorder.pose(.counting(3), elapsed: 0)
        try save(RecordingCountdown(recorder: recorder).padding(12).background(Color(white: 0.3)), "countdown")
        recorder.pose(.recording, elapsed: 72.4, bubble: true)
        try save(RecordingControlBar(recorder: recorder).padding(12), "controls-recording")
        try save(RecordingControlBar(recorder: recorder, armed: .delete).padding(12), "controls-delete-armed")
        recorder.pose(.paused, elapsed: 95, bubble: true)
        try save(RecordingControlBar(recorder: recorder).padding(12), "controls-paused")

        // On a made-up desktop, as they sit on the display: the toolbar at the foot with the bubble, then the recording.
        let desk = CaptureOverlayRenders.still(), size = CaptureOverlayRenders.size
        func scene(_ name: String, @ViewBuilder _ parts: () -> some View) throws {
            try save(ZStack(alignment: .bottomLeading) {
                Image(decorative: desk, scale: 2).resizable().frame(width: size.width, height: size.height)
                parts()
            }.frame(width: size.width, height: size.height), name)
        }
        // The picker on the live screen, the toolbar and the bubble over it: the display, a window under the pointer, an
        // area with its handles, and Area before anything is dragged.
        let screen = RecordingPicker.Display(id: 1, frame: CGRect(origin: .zero, size: size), name: "LG HDR WQHD")
        func picking(_ name: String, _ mode: CaptureSettings.RecordMode, _ act: (RecordingPicker) -> Void) throws {
            let picking = RecordingToolbar(store: store, screen: nil, cameras: toolbar.cameras, mics: toolbar.mics, displays: [screen])
            picking.pick(camera: toolbar.cameras[0])
            picking.mode = mode
            act(picking.picker)
            try scene(name) {
                RecordingPickerView(picker: picking.picker, display: screen)
                CameraBubbleView(picture: .still(face), size: .medium).padding(.leading, 84).padding(.bottom, 24)
                RecordingToolbarView(toolbar: picking).frame(maxWidth: .infinity).padding(.bottom, 28)
            }
        }
        try picking("scene-pick-display", .display) { _ in }
        try picking("scene-pick-window", .window) {
            $0.land(CaptureOverlayRenders.windows)
            $0.move(to: CGPoint(x: 400, y: 250), on: 1)
        }
        try picking("scene-pick-area-first", .area) { _ in }
        try picking("scene-pick-area", .area) {
            $0.press(at: CGPoint(x: size.width * 0.28, y: size.height * 0.14), on: 1)
            $0.release(at: CGPoint(x: size.width * 0.86, y: size.height * 0.7), on: 1)
        }
        recorder.pose(.recording, elapsed: 12, bubble: true)
        try scene("scene-recording") {
            HStack(alignment: .bottom, spacing: 30) {
                RecordingControlBar(recorder: recorder)
                CameraBubbleView(picture: .still(face), size: .medium)
            }
            .padding(.leading, 16).padding(.bottom, 24)
        }
        recorder.pose(.counting(2), elapsed: 0)
        try scene("scene-countdown") {
            RecordingCountdown(recorder: recorder).frame(maxWidth: .infinity, maxHeight: .infinity)
        }

        // Stop: the thumbnail a recording shows (Edit, Copy, Save As), Loom's card with Preview and Copy Link.
        let thumb = ThumbnailModel(image: desk, scale: 2, file: URL(filePath: "/tmp/Recording 2026-12-12 at 09.00.00.mp4"))
        thumb.hovered = true
        try save(ThumbnailView(model: thumb).frame(width: 300, height: 210).padding(12).background(Color(white: 0.3)), "thumbnail")
        recorder.pose(.idle, elapsed: 0)
    }

    /// The path a live frame takes, short of the camera: drawn in a look, then taken by the layer the bubble uses. What
    /// it shows is for eyes: a layer on no screen says nothing of it.
    @Test("The display layer takes a drawn camera frame", .enabled(if: env["PILOT_RENDER_DIR"] != nil))
    func displayed() async throws {
        let mask = try Self.frame(mask: true)
        let layer = AVSampleBufferDisplayLayer()
        layer.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        let frames = CameraFrames(CameraLook(background: .sunset), on: .main) { _ in mask }
        frames.screen = layer.sampleBufferRenderer
        frames.show(try Self.frame(), at: CMClockGetTime(CMClockGetHostTimeClock()))
        try await Task.sleep(for: .milliseconds(300))
        #expect(layer.sampleBufferRenderer.status == .rendering, "\(String(describing: layer.sampleBufferRenderer.error))")
    }
}
}
#endif
