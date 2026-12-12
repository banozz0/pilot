#if DEBUG
import AppKit
import Foundation
import ImageIO
import PilotCore
import Testing
import UniformTypeIdentifiers
@testable import Pilot

/// The theme switch's wallpaper cover (WallpaperCover), drawn offscreen as macOS would place the picture: Fill Screen,
/// Fit to Screen and Stretch on a wide screen, and Fill on a tall one; no window, nothing set. The picture is the run's
/// own (`PILOT_COVER_IMAGE`), else a made-up 3840 by 2160 one. Opt-in:
/// `PILOT_RENDER_DIR=<tmp> [PILOT_COVER_IMAGE=<a.heic>] swift test --filter WallpaperCoverRenders`
@MainActor
@Suite("Wallpaper cover renders")
struct WallpaperCoverRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment

    @Test("The cover places the picture as macOS does", .enabled(if: env["PILOT_RENDER_DIR"] != nil))
    func render() throws {
        let dir = URL(fileURLWithPath: try #require(Self.env["PILOT_RENDER_DIR"])).appendingPathComponent("wallpaper-cover")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = try Self.env["PILOT_COVER_IMAGE"].map(URL.init(fileURLWithPath:)) ?? Self.madeUp(in: dir)
        let wide = CGSize(width: 3440, height: 1440), tall = CGSize(width: 1080, height: 1920)
        let cases: [(String, CGSize, WallpaperStrip.Placement)] = [
            ("fill-wide", wide, .init(scaling: 3, clips: true)),
            ("fit-wide", wide, .init(scaling: 3, clips: false, fill: [40, 60, 90])),
            ("stretch-wide", wide, .init(scaling: 1)),
            ("fill-tall", tall, .init(scaling: 3, clips: true)),
        ]
        for (name, screen, placement) in cases {
            #expect(WallpaperCover.matches(placement))
            let start = ContinuousClock.now
            let image = try #require(WallpaperCover.picture(url, screen: screen, scale: 1, placement: placement))
            let decoded = ContinuousClock.now - start
            let layer = WallpaperCover.layer(image, screen: screen, placement: placement, scale: 1)
            try Self.png(layer, size: screen, to: dir.appendingPathComponent("\(name).png"))
            print("COVER \(name): decoded \(image.width)x\(image.height) in \(decoded.components.attoseconds / 1_000_000_000_000_000 + decoded.components.seconds * 1000) ms")
        }
        #expect(!WallpaperCover.matches(.init(scaling: 2)) && !WallpaperCover.matches(.init(scaling: 0)))
    }

    /// A 3840 by 2160 picture: a diagonal gradient with a ring at its centre, so a crop or a stretch shows.
    static func madeUp(in dir: URL) throws -> URL {
        let (w, h) = (3840, 2160)
        let context = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let gradient = try #require(CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [
            CGColor(srgbRed: 0.85, green: 0.35, blue: 0.4, alpha: 1), CGColor(srgbRed: 0.2, green: 0.3, blue: 0.7, alpha: 1)] as CFArray, locations: nil))
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: w, y: h), options: [])
        context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.setLineWidth(40)
        context.strokeEllipse(in: CGRect(x: w / 2 - 800, y: h / 2 - 800, width: 1600, height: 1600))
        let url = dir.appendingPathComponent("made-up.png")
        try Self.write(try #require(context.makeImage()), to: url)
        return url
    }

    static func png(_ layer: CALayer, size: CGSize, to url: URL) throws {
        let context = try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        layer.render(in: context)
        try write(try #require(context.makeImage()), to: url)
    }

    static func write(_ image: CGImage, to url: URL) throws {
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}
#endif
