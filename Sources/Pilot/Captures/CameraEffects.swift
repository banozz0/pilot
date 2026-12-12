import AppKit
@preconcurrency import AVFoundation
import CoreImage
import PilotCore
import Vision

// The camera's background and filter (spec `loom-recording.html`, round 2; Sven: "like backgrounds for the camera like zoom has").
// Vision finds the person in each frame and Core Image puts them over a blur, a picture Pilot draws or one of the
// user's own. All of it runs on the camera's own queue, at most 30 frames a second, and only while the camera runs with
// a background or a filter picked: without one the plain preview layer shows the camera and none of this is made.

/// How the camera is drawn, read from the capture settings.
struct CameraLook: Equatable, Sendable {
    var background = CaptureSettings.CameraBackground.none
    /// The picture for `.picture`; one that cannot be read blurs the room instead, never shows it.
    var picture: String?
    var filter = CaptureSettings.CameraFilter.none

    /// Nothing to change: the preview layer shows the camera as it comes.
    var isPlain: Bool { background == .none && filter == .none }
}

extension CameraLook {
    init(_ settings: CaptureSettings) {
        self.init(background: settings.cameraBackground, picture: settings.cameraBackground == .picture ? settings.cameraPicture : nil,
                  filter: settings.cameraFilter)
    }

    /// An open panel for a picture of the user's own, which becomes the background; `done` runs once it closes, with
    /// whether one was chosen. It begins rather than runs modal, so the main run loop and the tap keep going.
    @MainActor
    static func choose(for store: CaptureSettingsStore, done: @escaping @MainActor (Bool) -> Void = { _ in }) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "The picture behind you in a recording"
        // Over the toolbar and the camera's own windows.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        NSApp.activate()
        panel.begin { response in
            MainActor.assumeIsolated {
                let url = response == .OK ? panel.url : nil
                if let url {
                    var settings = store.settings
                    settings.cameraPicture = url.path(percentEncoded: false)
                    settings.cameraBackground = .picture
                    store.settings = settings
                }
                done(url != nil)
            }
        }
    }
}

/// Draws one look onto camera frames, mirrored as a person sees themself. Made and used on one queue.
final class CameraCompositor {
    /// The person in a frame as a grey mask, white where they are; nil when none could be made.
    typealias Segmenter = (CVPixelBuffer) -> CVPixelBuffer?

    /// The drawn frame's height at most: Camera only's window is 540 points, and the bubble less.
    static let height: CGFloat = 720

    private let look: CameraLook
    private let segment: Segmenter
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var pool: (size: CGSize, pool: CVPixelBufferPool)?
    /// The picture behind the person, fitted to the frame's size once.
    private var ground: (size: CGSize, image: CIImage)?

    init(_ look: CameraLook, segment: @escaping Segmenter = CameraCompositor.vision()) {
        self.look = look
        self.segment = segment
    }

    /// Vision's person segmentation, balanced: 14 to 18 ms a 720p frame on Sven's M4, where accurate took 82.
    static func vision() -> Segmenter {
        // Made at the first frame that needs a mask, so a filter alone never loads Vision. One pair for the run: the
        // request smooths its mask over the frames that came before.
        var made: (request: VNGeneratePersonSegmentationRequest, handler: VNSequenceRequestHandler)?
        return { frame in
            let (request, handler) = made ?? (VNGeneratePersonSegmentationRequest(), VNSequenceRequestHandler())
            if made == nil {
                request.qualityLevel = .balanced
                request.outputPixelFormat = kCVPixelFormatType_OneComponent8
                made = (request, handler)
            }
            try? handler.perform([request], on: frame)
            return request.results?.first?.pixelBuffer
        }
    }

    /// `frame` in the look, or nil when the person was not found out in time: the last frame stays rather than the room.
    func compose(_ frame: CVPixelBuffer) -> CVPixelBuffer? {
        let source = CIImage(cvPixelBuffer: frame)
        let k = min(1, Self.height / max(source.extent.height, 1))
        let size = CGSize(width: (source.extent.width * k).rounded(), height: (source.extent.height * k).rounded())
        let all = CGRect(origin: .zero, size: size)
        // Scaled, then turned left to right.
        let mirror = CGAffineTransform(a: -k, b: 0, c: 0, d: k, tx: size.width, ty: 0)
        var image = source.transformed(by: mirror).cropped(to: all)
        if look.background != .none {
            guard let mask = segment(frame) else { return nil }
            let found = CIImage(cvPixelBuffer: mask)
            let fit = CGAffineTransform(a: -size.width / found.extent.width, b: 0, c: 0, d: size.height / found.extent.height, tx: size.width, ty: 0)
            image = image.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: behind(image, all),
                                                                        kCIInputMaskImageKey: found.transformed(by: fit)])
        }
        image = filtered(image)
        guard let out = buffer(size) else { return nil }
        context.render(image, to: out, bounds: all, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return out
    }

    /// The whole picture in the look's filter; a filter alone never asks Vision.
    private func filtered(_ image: CIImage) -> CIImage {
        switch look.filter {
        case .none: image
        case .mono: image.applyingFilter("CIPhotoEffectMono")
        case .warm: image.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 1.08, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 1.01, z: 0, w: 0),
                                                                      "inputBVector": CIVector(x: 0, y: 0, z: 0.84, w: 0)])
        }
    }

    /// What goes behind the person: the room blurred, or the picture.
    private func behind(_ image: CIImage, _ all: CGRect) -> CIImage {
        if let ground, ground.size == all.size { return ground.image }
        if let picture = Self.picture(look, size: all.size) {
            let cover = MarkupRenderer.cover(CGSize(width: picture.width, height: picture.height), all)
            let k = cover.width / CGFloat(picture.width)
            let image = CIImage(cgImage: picture).transformed(by: CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: cover.minX, ty: cover.minY)).cropped(to: all)
            ground = (all.size, image)
            return image
        }
        return image.clampedToExtent().applyingGaussianBlur(sigma: all.height / 28).cropped(to: all)
    }

    private func buffer(_ size: CGSize) -> CVPixelBuffer? {
        if pool?.size != size {
            var made: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: Int(size.width),
                                               kCVPixelBufferHeightKey: Int(size.height), kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
            pool = made.map { (size, $0) }
        }
        guard let pool = pool?.pool else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        return out
    }

    // MARK: The pictures

    /// The look's picture, at `size` for a drawn one; nil for Blur and for a file that cannot be read.
    static func picture(_ look: CameraLook, size: CGSize) -> CGImage? {
        switch look.background {
        case .none, .blur: nil
        case .picture: look.picture.flatMap { MarkupRenderer.readPicture(URL(filePath: $0), side: Int(max(size.width, size.height))) }
        case .studio, .sunset, .ocean, .night: drawn(look.background, size: size)
        }
    }

    /// Pilot's own pictures, drawn in code: nothing to ship, and no one's licence.
    private static func drawn(_ background: CaptureSettings.CameraBackground, size: CGSize) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let w = size.width, h = size.height, all = CGRect(origin: .zero, size: size)
        func colour(_ rgb: UInt32, _ alpha: CGFloat = 1) -> CGColor {
            CGColor(srgbRed: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: alpha)
        }
        func sky(_ colours: [UInt32]) {
            let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colours.map { colour($0) } as CFArray, locations: nil)
            if let gradient { ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: h), end: .zero, options: []) }
        }
        func glow(_ rgb: UInt32, _ alpha: CGFloat, at centre: CGPoint, radius: CGFloat) {
            let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [colour(rgb, alpha), colour(rgb, 0)] as CFArray, locations: nil)
            if let gradient { ctx.drawRadialGradient(gradient, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: radius, options: []) }
        }
        /// A hill or a wave: filled from its line down, its line a slow curve.
        func ridge(_ rgb: UInt32, _ alpha: CGFloat = 1, at y: CGFloat, swell: CGFloat, waves: CGFloat, phase: CGFloat) {
            ctx.setFillColor(colour(rgb, alpha))
            ctx.move(to: .zero)
            for i in 0...120 {
                let t = CGFloat(i) / 120
                ctx.addLine(to: CGPoint(x: t * w, y: h * (y + swell * sin(t * waves * .pi * 2 + phase) + swell * 0.4 * sin(t * waves * .pi * 4.6 + phase * 2))))
            }
            ctx.addLine(to: CGPoint(x: w, y: 0))
            ctx.closePath()
            ctx.fillPath()
        }
        switch background {
        case .studio:
            sky([0x3A3F4A, 0x23262E])
            glow(0x8E98AC, 0.55, at: CGPoint(x: w * 0.5, y: h * 0.62), radius: w * 0.5)
            glow(0xF2B27A, 0.28, at: CGPoint(x: w * 0.08, y: h * 0.85), radius: w * 0.4)
        case .sunset:
            sky([0x4B3B78, 0xC7567A, 0xF79A62, 0xFCD28A])
            glow(0xFFF1C9, 0.95, at: CGPoint(x: w * 0.74, y: h * 0.42), radius: h * 0.34)
            ridge(0x8A4A74, at: 0.34, swell: 0.035, waves: 1.3, phase: 0.6)
            ridge(0x5A3563, at: 0.23, swell: 0.045, waves: 1.0, phase: 2.2)
            ridge(0x34224A, at: 0.1, swell: 0.04, waves: 1.6, phase: 4.1)
        case .ocean:
            sky([0x8FD0EE, 0xD9F1F5, 0xBFE5EC])
            glow(0xFFFFFF, 0.8, at: CGPoint(x: w * 0.28, y: h * 0.78), radius: h * 0.4)
            ridge(0x3F9DBF, at: 0.46, swell: 0.006, waves: 2.0, phase: 0)
            ridge(0x2C84AC, at: 0.36, swell: 0.014, waves: 2.6, phase: 1.1)
            ridge(0x1C6A94, at: 0.24, swell: 0.02, waves: 1.8, phase: 2.9)
            ridge(0x124F78, at: 0.11, swell: 0.026, waves: 1.4, phase: 4.4)
        case .night:
            sky([0x0C1026, 0x1B2150, 0x3A2F63])
            // Soft city lights, out of focus.
            for i in 0..<26 {
                let x = (CGFloat(i) * 0.618).truncatingRemainder(dividingBy: 1), y = (CGFloat(i) * 0.755).truncatingRemainder(dividingBy: 1) * 0.42
                let tint: UInt32 = [0xFFC069, 0x7FB2FF, 0xFF7C9C, 0xFFE6B0][i % 4]
                ctx.setFillColor(colour(tint, 0.14 + CGFloat(i % 3) * 0.07))
                let r = h * (0.025 + CGFloat(i % 5) * 0.011)
                ctx.fillEllipse(in: CGRect(x: x * w - r, y: y * h - r, width: r * 2, height: r * 2))
            }
            ridge(0x070918, 0.75, at: 0.06, swell: 0.02, waves: 1.2, phase: 1)
        case .none, .blur, .picture: ctx.clear(all)
        }
        return ctx.makeImage()
    }
}

/// The camera's frames through a compositor, shown on a layer: the feed's data output while a look is picked. Everything
/// but `init` runs on the camera's queue.
final class CameraFrames: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let output = AVCaptureVideoDataOutput()
    private let compositor: CameraCompositor
    /// Where the drawn frames go; the view that shows them now.
    var screen: AVSampleBufferVideoRenderer?
    private var last = -Double.infinity

    init(_ look: CameraLook, on queue: DispatchQueue) {
        compositor = CameraCompositor(look)
        super.init()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        let time = sample.presentationTimeStamp
        // 30 a second at most, whatever the camera sends.
        guard let frame = sample.imageBuffer, time.seconds - last > 0.030 else { return }
        last = time.seconds
        autoreleasepool { show(frame, at: time) }
    }

    /// One camera frame drawn in the look and put on the screen.
    func show(_ frame: CVPixelBuffer, at time: CMTime) {
        guard let screen, let drawn = compositor.compose(frame), let next = Self.sample(drawn, at: time) else { return }
        if screen.status == .failed { screen.flush() }
        screen.enqueue(next)
    }

    /// `picture` as a sample a layer shows at once.
    private static func sample(_ picture: CVPixelBuffer, at time: CMTime) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: picture, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: picture, formatDescription: format, sampleTiming: &timing,
                                                 sampleBufferOut: &sample)
        if let sample, let all = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            all.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        return sample
    }
}
