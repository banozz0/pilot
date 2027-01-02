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
    /// How sure it is of the person at each place of a frame, a grey mask, white where they are; nil when none could be made.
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

    /// Vision's person, held steady over the frames.
    static func vision() -> Segmenter {
        // Made at the first frame that needs a mask, so a filter alone never loads Vision. One for the run: it keeps the
        // frame that came before.
        var finder: PersonFinder?
        return { frame in
            let made = finder ?? PersonFinder()
            finder = made
            return made.find(frame)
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
            let found = PersonFinder.numbers(mask)
            let fit = CGAffineTransform(a: -size.width / found.extent.width, b: 0, c: 0, d: size.height / found.extent.height, tx: size.width, ty: 0)
            // Softened at its own size first: its ragged places in a dark room even out, and no speck is left.
            let person = Self.solid(found.clampedToExtent().applyingGaussianBlur(sigma: found.extent.height / 128).cropped(to: found.extent).transformed(by: fit))
            image = image.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: behind(image, person, all),
                                                                        kCIInputMaskImageKey: person])
        }
        image = Self.filtered(image, look.filter)
        guard let out = buffer(size) else { return nil }
        context.render(image, to: out, bounds: all, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        // Says what it was drawn in, so the layer shows it as bright as it is.
        CVBufferSetAttachment(out, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(out, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        return out
    }

    /// How sure the mask is, as who is in the picture: in from 62 % sure, out under 32, a soft edge between.
    /// Doubt drawn as it comes is a see-through body, and a lamp of the room's faint over the picture.
    private static func solid(_ mask: CIImage) -> CIImage {
        let from = 0.32, to = 0.62, ease = CIVector(x: 0, y: 0, z: 3, w: -2)
        return mask.grey(red: 1 / (to - from), bias: -from / (to - from))
            .applyingFilter("CIColorClamp")
            .applyingFilter("CIColorPolynomial", parameters: ["inputRedCoefficients": ease, "inputGreenCoefficients": ease, "inputBlueCoefficients": ease])
    }

    /// The whole picture in the look's filter; a filter alone never asks Vision.
    static func filtered(_ image: CIImage, _ filter: CaptureSettings.CameraFilter) -> CIImage {
        switch filter {
        case .none: image
        case .mono: image.applyingFilter("CIPhotoEffectMono")
        case .warm: image.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 1.08, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 1.01, z: 0, w: 0),
                                                                      "inputBVector": CIVector(x: 0, y: 0, z: 0.84, w: 0)])
        }
    }

    /// What goes behind the person: the room blurred, or the picture.
    private func behind(_ image: CIImage, _ person: CIImage, _ all: CGRect) -> CIImage {
        if let ground, ground.size == all.size { return ground.image }
        if let picture = Self.picture(look, size: all.size) {
            let cover = MarkupRenderer.cover(CGSize(width: picture.width, height: picture.height), all)
            let k = cover.width / CGFloat(picture.width)
            let image = CIImage(cgImage: picture).transformed(by: CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: cover.minX, ty: cover.minY)).cropped(to: all)
            ground = (all.size, image)
            return image
        }
        // The room alone, the person cut out before the blur and the hole filled from around it: blurred with them in it,
        // they glow around themself.
        let room = CIImage.empty().applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: person])
        let blurred = room.clampedToExtent().applyingGaussianBlur(sigma: all.height / 28).cropped(to: all)
        return blurred.unpremultiplyingAlpha().settingAlphaOne(in: all)
    }

    /// Pictures of one size, used again and again.
    static func pool(_ size: CGSize) -> CVPixelBufferPool? {
        var made: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: Int(size.width),
                                           kCVPixelBufferHeightKey: Int(size.height), kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        return made
    }

    private func buffer(_ size: CGSize) -> CVPixelBuffer? {
        if pool?.size != size {
            pool = Self.pool(size).map { (size, $0) }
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

/// Finds the person in each frame, held steady from one to the next. Made and used on one queue.
final class PersonFinder {
    /// A mask is numbers, not a colour: read as its grey's gamma, half sure would draw at a fifth (dev build 3735).
    static func numbers(_ buffer: CVPixelBuffer) -> CIImage { CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()]) }
    /// The size the frames are compared at, Vision's own mask's.
    private static let size = CGSize(width: 512, height: 384)
    /// How much of the last mask stays where nothing moved.
    private static let hold = 0.8
    /// The change in brightness that counts as nothing, a dark room's noise, and as a move.
    private static let still = 0.006, moved = 0.02

    // Instances, not the plain segmentation: in a dim room that one lost a dark shirt (51 % of the person kept in the
    // test frames, against 96 here), at any quality.
    private let request = VNGeneratePersonInstanceMaskRequest()
    private let handler = VNSequenceRequestHandler()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let pool = CameraCompositor.pool(size)
    private var last: (small: CVPixelBuffer, mask: CVPixelBuffer)?

    /// The mask of the people at the camera in `frame`, black with no one there; nil when Vision failed.
    func find(_ frame: CVPixelBuffer) -> CVPixelBuffer? {
        let all = CGRect(origin: .zero, size: Self.size)
        guard let small = buffer(), let mask = buffer() else { return nil }
        // One small copy for both: Vision finds the person in it, and the next frame is compared with it.
        context.render(Self.fitted(CIImage(cvPixelBuffer: frame)), to: small, bounds: all, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        var new = CIImage(color: .black).cropped(to: all)
        do {
            try handler.perform([request], on: small)
            if let found = request.results?.first, case let people = Self.near(found), !people.isEmpty {
                // One channel as it comes: spread to all three, the blend reads them.
                new = Self.fitted(Self.numbers(try found.generateMask(forInstances: people))).grey(red: 1)
            }
        } catch { return nil }
        if let last {
            // Where the picture stood still the new mask comes in slowly; where it moved, and close by, at once.
            func light(_ buffer: CVPixelBuffer) -> CIImage {
                Self.numbers(buffer).clampedToExtent().applyingGaussianBlur(sigma: 1.5).grey(red: 0.2126, green: 0.7152, blue: 0.0722)
            }
            let change = light(small).applyingFilter("CIColorAbsoluteDifference", parameters: ["inputImage2": light(last.small)])
                .applyingFilter("CIBoxBlur", parameters: [kCIInputRadiusKey: 4])
                .applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: 6]).cropped(to: all)
            let k = Self.hold / (Self.moved - Self.still), low = 1 - Self.hold
            let pace = change.grey(red: k, bias: low - Self.still * k)
                .applyingFilter("CIColorClamp", parameters: ["inputMinComponents": CIVector(x: low, y: low, z: low, w: 1)])
            new = new.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: Self.numbers(last.mask),
                                                                    kCIInputMaskImageKey: pace])
        }
        context.render(new, to: mask, bounds: all, colorSpace: nil)
        last = (small, mask)
        return mask
    }

    /// The people at the camera: not one far behind them, nor a scrap of the room taken for one, under a quarter of the
    /// largest's size.
    private static func near(_ found: VNInstanceMaskObservation) -> IndexSet {
        guard found.allInstances.count > 1 else { return found.allInstances }
        let labels = found.instanceMask
        CVPixelBufferLockBaseAddress(labels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(labels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(labels) else { return found.allInstances }
        var sizes = [Int](repeating: 0, count: 256)
        let row = CVPixelBufferGetBytesPerRow(labels)
        for y in stride(from: 0, to: CVPixelBufferGetHeight(labels), by: 4) {
            for x in stride(from: 0, to: CVPixelBufferGetWidth(labels), by: 4) { sizes[Int(base.load(fromByteOffset: y * row + x, as: UInt8.self))] += 1 }
        }
        let largest = found.allInstances.map { sizes[$0] }.max() ?? 0
        return found.allInstances.filteredIndexSet { sizes[$0] * 4 >= largest }
    }

    private static func fitted(_ image: CIImage) -> CIImage {
        image.transformed(by: CGAffineTransform(scaleX: size.width / image.extent.width, y: size.height / image.extent.height))
    }

    private func buffer() -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) }
        return made
    }
}

private extension CIImage {
    /// Its channels weighed into one grey.
    func grey(red: CGFloat, green: CGFloat = 0, blue: CGFloat = 0, bias: CGFloat = 0) -> CIImage {
        let one = CIVector(x: red, y: green, z: blue, w: 0)
        return applyingFilter("CIColorMatrix", parameters: ["inputRVector": one, "inputGVector": one, "inputBVector": one,
                                                            "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0)])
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
