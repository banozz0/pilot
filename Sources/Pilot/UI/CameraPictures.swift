import AppKit
import CoreImage
import PilotCore

/// The camera's picture as the settings have it, for the Captures page: Pilot's own backgrounds and filters behind a drawn
/// person, never the camera itself. Made off the main thread as one is asked for.
@MainActor @Observable
final class CameraPictures {
    private var made: [String: NSImage] = [:]
    @ObservationIgnored private var asked: Set<String> = []

    func image(_ look: CameraLook, _ size: CGSize) -> NSImage? {
        let key = "\(look) \(size)"
        if let image = made[key] { return image }
        guard asked.insert(key).inserted else { return nil }
        Task {
            guard let image = await Task.detached(operation: { Self.make(look, CGSize(width: size.width * 2, height: size.height * 2)) }).value else { return }
            // Many backgrounds tried.
            if made.count > 40 { (made, asked) = ([:], [key]) }
            made[key] = NSImage(cgImage: image, size: size)
        }
        return nil
    }

    private nonisolated static func make(_ look: CameraLook, _ size: CGSize) -> CGImage? {
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let all = CGRect(origin: .zero, size: size)
        // Made for a blur or a filter alone.
        lazy var ci = CIContext(options: [.cacheIntermediates: false])
        if let picture = CameraCompositor.picture(look, size: size) {
            context.draw(picture, in: MarkupRenderer.cover(CGSize(width: picture.width, height: picture.height), all))
        } else {
            room(context, size)
            // None shows the room as it is; a picture that can't be read blurs it, as the camera does.
            if look.background != .none, let plain = context.makeImage(),
               let soft = ci.createCGImage(CIImage(cgImage: plain).clampedToExtent().applyingGaussianBlur(sigma: size.height * 0.045), from: all) { context.draw(soft, in: all) }
        }
        person(context, size)
        guard let image = context.makeImage(), look.filter != .none else { return context.makeImage() }
        return ci.createCGImage(CameraCompositor.filtered(CIImage(cgImage: image), look.filter), from: all) ?? image
    }

    private nonisolated static func room(_ context: CGContext, _ size: CGSize) {
        let (w, h) = (size.width, size.height)
        /// In shares of the picture, from its top left.
        func fill(_ rgb: UInt32, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
            context.setFillColor(Paint(rgb).cg)
            context.fill(CGRect(x: x * w, y: (1 - y - height) * h, width: width * w, height: height * h))
        }
        fill(0x5B5F73, 0, 0, 1, 1)
        fill(0xAFC3DC, 0.06, 0.1, 0.26, 0.42)
        fill(0x454859, 0.185, 0.1, 0.01, 0.42)
        fill(0x454859, 0.06, 0.3, 0.26, 0.02)
        fill(0x3A3D4C, 0.68, 0.3, 0.28, 0.03)
        for (i, rgb) in [UInt32(0x8894B5), 0xC7A07A, 0x6F7489, 0xA8788C, 0x7C93A6].enumerated() {
            let step = CGFloat(i % 3) * 0.02
            fill(rgb, 0.7 + CGFloat(i) * 0.045, 0.13 + step, 0.034, 0.17 - step)
        }
        fill(0x454859, 0, 0.82, 1, 0.18)
    }

    private nonisolated static func person(_ context: CGContext, _ size: CGSize) {
        let u = size.height / 100, x = size.width / 2
        let body = CGMutablePath()
        body.addRoundedRect(in: CGRect(x: x - 36 * u, y: -40 * u, width: 72 * u, height: 73 * u), cornerWidth: 33 * u, cornerHeight: 33 * u)
        for shape in [body, CGPath(ellipseIn: CGRect(x: x - 18 * u, y: 35 * u, width: 36 * u, height: 36 * u), transform: nil)] {
            context.addPath(shape)
            context.setFillColor(Paint(0x3A3D4E).cg)
            context.setStrokeColor(Paint(0xF8F8F2, 0.5).cg)
            context.setLineWidth(1.2 * u)
            context.drawPath(using: .fillStroke)
        }
    }
}
