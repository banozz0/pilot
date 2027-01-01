import AppKit
import PilotCore

/// The dock's rice look (Sven 2026-11-13, Q220 A over B and C, Q221, Q222; `~/pages/pilot-dock-rice.html`): icons
/// recoloured from the theme, and a spectrum along the screen's foot out from the pill to both edges.

/// Recolours an icon from the theme: greyscale; a light tile turned dark so every tile reads one way, as the reference's;
/// the tile's grey stretched to the end; then the tile to `tile` and the glyph to `glyph`, the icon's own alpha kept.
/// In linear light, and at the size the dock draws: `cgImage(forProposedRect:)` hands back the icon's own 256 px whatever
/// it is asked, half a megabyte each (W18). No Core Image, so the dock never loads it for this.
/// One image per icon, colour pair and size, cached; a theme change makes new pairs, so the icons follow it.
@MainActor
enum DockTinter {
    /// One theme's icons at one size, and room for a theme change's while the old ones age out.
    private static let made: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 96
        return cache
    }()

    /// The theme's pair: the tile from the accent sunk into the ground, the glyph from the accent lifted toward the ink.
    /// A dark theme reads dark tiles and light glyphs, a light theme the other way round.
    static func ends(_ theme: PilotTheme) -> (tile: UInt32, glyph: UInt32) {
        (mix(theme.accent, theme.ground, 0.72), mix(theme.accent, theme.text, 0.3))
    }

    /// The size a dock's icons are tinted at: magnified in full, before a crowded dock shrinks its row, so every dock's icons
    /// are one image each however many apps it fits.
    static func points(_ size: DockSize, _ magnify: DockMagnification) -> CGFloat { CGFloat(size.icon) * CGFloat(magnify.scale) }

    nonisolated static func rgb(_ hex: UInt32) -> [Double] { [Double(hex >> 16 & 0xFF), Double(hex >> 8 & 0xFF), Double(hex & 0xFF)] }

    nonisolated static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        let x = rgb(a), y = rgb(b)
        let c = zip(x, y).map { UInt32(($0 * (1 - t) + $1 * t).rounded()) }
        return c[0] << 16 | c[1] << 8 | c[2]
    }

    /// `image` at `points` (drawn at 2x) in the pair `ends`; the image itself when it cannot be drawn.
    static func tinted(_ image: NSImage, key: String, ends: (tile: UInt32, glyph: UInt32), points: CGFloat) -> NSImage {
        let id = "\(key)|\(ends.tile)|\(ends.glyph)|\(Int(points))" as NSString
        if let hit = made.object(forKey: id) { return hit }
        let out = render(image, ends: ends, points: points) ?? image
        made.setObject(out, forKey: id)
        return out
    }

    private static let linear: [Float] = (0..<256).map { let v = Float($0) / 255; return v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4) }
    private static func encoded(_ v: Float) -> Float { v <= 0.0031308 ? v * 12.92 : 1.055 * powf(v, 1 / 2.4) - 0.055 }

    /// `icon` in an sRGB bitmap `width` by `height`. macOS 26's icons say they hold more than white (a headroom of 1.2),
    /// which a plain draw squeezes into it, darker than they show; 1 draws them as they are.
    private static func bitmap(_ icon: CGImage, _ width: Int, _ height: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(CGImageCreateCopyWithContentHeadroom(1, icon) ?? icon, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }

    /// The pixel at `i`'s luminance in linear light, times its alpha, and the alpha.
    private static func light(_ pixels: UnsafeMutableBufferPointer<UInt8>, _ i: Int) -> (luminance: Float, alpha: Float) {
        let alpha = Float(pixels[i + 3]) / 255
        guard alpha > 0 else { return (0, 0) }
        func channel(_ k: Int) -> Float { linear[min(255, Int((Float(pixels[i + k]) / alpha).rounded()))] }
        return ((0.2126 * channel(0) + 0.7152 * channel(1) + 0.0722 * channel(2)) * alpha, alpha)
    }

    private static func pixels(_ context: CGContext) -> UnsafeMutableBufferPointer<UInt8>? {
        let count = context.bytesPerRow * context.height
        return context.data.map { UnsafeMutableBufferPointer(start: $0.bindMemory(to: UInt8.self, capacity: count), count: count) }
    }

    /// The tile's luminance, 0 to 1: two patches inside its left and right edges, where most macOS tiles show their
    /// ground. Read at the icon's own size, so an icon near the middle falls the same way at every dock size; only the
    /// patches' rows are drawn.
    static func luminance(_ icon: CGImage) -> Double {
        func inside(_ from: Double, _ length: Double, of side: Int) -> Range<Int> {
            let low = Int((Double(side) * from).rounded(.up))
            return low..<max(low, Int(Double(side) * (from + length)))
        }
        let width = icon.width, rows = inside(0.42, 0.16, of: icon.height)
        guard !rows.isEmpty, let band = icon.cropping(to: CGRect(x: 0, y: rows.lowerBound, width: width, height: rows.count)),
              let context = bitmap(band, width, rows.count), let pixels = self.pixels(context) else { return 0 }
        var sum = 0.0, seen = 0.0
        for left in [0.13, 0.82] {
            let columns = inside(left, 0.05, of: width)
            var luminance: Float = 0, alpha: Float = 0
            for row in 0..<rows.count {
                for column in columns {
                    let pixel = light(pixels, (row * width + column) * 4)
                    luminance += pixel.luminance
                    alpha += pixel.alpha
                }
            }
            guard alpha > 0.05 * Float(columns.count * rows.count) else { continue }
            sum += Double(luminance / alpha)
            seen += 1
        }
        return seen > 0 ? sum / seen : 0
    }

    static func render(_ image: NSImage, ends: (tile: UInt32, glyph: UInt32), points: CGFloat) -> NSImage? {
        let side = Int((points * 2).rounded(.up))
        var rect = CGRect(x: 0, y: 0, width: side, height: side)
        guard side > 0, let icon = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let context = bitmap(icon, min(side, icon.width), min(side, icon.height)), let pixels = self.pixels(context) else { return nil }
        let luminance = self.luminance(icon), inverted = luminance > 0.5
        let tile = Float(min(0.8, inverted ? 1 - luminance : luminance)), stretch = 1 / (1 - tile)
        let from = rgb(ends.tile).map { linear[Int($0)] }, to = rgb(ends.glyph).map { linear[Int($0)] }
        // The colours from the tile's to the glyph's in 1,024 steps, so no pixel works out its own power.
        let between = (0..<1024).flatMap { step in (0..<3).map { min(1, encoded(from[$0] + (to[$0] - from[$0]) * Float(step) / 1023)) * 255 } }
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let pixel = light(pixels, i)
            guard pixel.alpha > 0 else { continue }
            let contrasted = (pixel.luminance - 0.5) * 1.1 + 0.5
            let share = max(0, min(1, ((inverted ? 1 - contrasted : contrasted) - tile) * stretch))
            let step = Int(share * 1023 + 0.5) * 3
            for k in 0..<3 { pixels[i + k] = UInt8((between[step + k] * pixel.alpha).rounded()) }
        }
        return context.makeImage().map { NSImage(cgImage: $0, size: NSSize(width: points, height: points)) }
    }
}

/// The visualizer's bars as one path (look A): out from the pill's two ends to the screen's edges, 3 pt wide with 2 pt
/// gaps, flat tops, the bass nearest the pill and the highs at the edges, the left channel on the left. Silent (no
/// levels) a 2 pt line along the edge. y 0 is the screen's foot. CAShapeLayer fills it in the window (DockBarsWindow); a
/// render fills the same path.
enum DockBarsPath {
    static let bar: CGFloat = 3, gap: CGFloat = 2
    /// Room left between the pill's end and the first bar.
    static let clear: CGFloat = 8
    /// The silent line's height, and the least a playing bar shows.
    static let flat: CGFloat = 2

    /// Bars on each side for a screen `width` wide around a pill `pill` wide.
    static func perSide(width: CGFloat, pill: CGFloat) -> Int { max(0, Int((width / 2 - pill / 2 - clear - 4) / (bar + gap))) }

    /// `left` and `right` are each channel's levels, 0 to 1, bass first (DockSpectrum); nil is silence.
    static func path(width: CGFloat, pill: CGFloat, tallest: CGFloat, left: [Float]?, right: [Float]?) -> CGPath {
        let path = CGMutablePath()
        let n = perSide(width: width, pill: pill), cx = width / 2, inner = pill / 2 + clear, pitch = bar + gap
        guard n > 0 else { return path }
        for k in 0..<n {
            let t = Double(k) / Double(max(1, n - 1))
            let l = left.map { max(flat, CGFloat(DockSpectrum.sample($0, at: t)) * tallest) } ?? flat
            let r = right.map { max(flat, CGFloat(DockSpectrum.sample($0, at: t)) * tallest) } ?? flat
            path.addRect(CGRect(x: (cx - inner - CGFloat(k) * pitch - bar).rounded(), y: 0, width: bar, height: l.rounded()))
            path.addRect(CGRect(x: (cx + inner + CGFloat(k) * pitch).rounded(), y: 0, width: bar, height: r.rounded()))
        }
        return path
    }
}
