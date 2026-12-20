import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A canvas drawn (spec canvas T3, T6): its page in its style, then its marks, the capture editor's renderer for most and
/// Pilot's own hand-drawn lines for shapes when the style is sketchy. The window, the export and the launcher's small
/// picture all draw through here, so they never differ. Ideas only from Excalidraw's look, never its code: two loose
/// passes per line, a slight bow, and slanted hatching for a filled shape.
public enum CanvasRender {
    /// The space a page's pattern repeats on, in canvas points.
    public static let step: CGFloat = 24
    /// The room round the marks in an export and a preview.
    public static let margin: CGFloat = 32

    /// The page under `shown` (canvas points) in `ctx`, whose space is canvas points from the top left (y down), seen at
    /// `zoom`. A picture covers `shown` whole, as a desktop picture fills its screen.
    public static func page(_ style: CanvasStyle, shown: CGRect, zoom: CGFloat, picture: CGImage?, in ctx: CGContext) {
        ctx.setFillColor(MarkupRenderer.cg(style.ground))
        ctx.fill(shown)
        if let picture { cover(picture, shown, in: ctx); return }
        // Too fine to read once zoomed out: left out rather than drawn as a grey wash.
        guard style.pattern != .none, step * zoom >= 8 else { return }
        let ink = MarkupRenderer.cg(style.ink, style.dark ? 0.16 : 0.14)
        let x0 = (shown.minX / step).rounded(.down) * step, y0 = (shown.minY / step).rounded(.down) * step
        ctx.setStrokeColor(ink)
        ctx.setFillColor(ink)
        ctx.setLineWidth(1 / zoom)
        switch style.pattern {
        case .none: break
        case .dots:
            // One path filled once: at a low zoom a window holds thousands of dots.
            let r = 1.3 / max(zoom, 0.5), dots = CGMutablePath()
            var y = y0
            while y <= shown.maxY {
                var x = x0
                while x <= shown.maxX { dots.addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)); x += step }
                y += step
            }
            ctx.addPath(dots)
            ctx.fillPath()
        case .grid:
            var x = x0
            while x <= shown.maxX { ctx.move(to: CGPoint(x: x, y: shown.minY)); ctx.addLine(to: CGPoint(x: x, y: shown.maxY)); x += step }
            var y = y0
            while y <= shown.maxY { ctx.move(to: CGPoint(x: shown.minX, y: y)); ctx.addLine(to: CGPoint(x: shown.maxX, y: y)); y += step }
            ctx.strokePath()
        case .lines:
            var y = y0
            while y <= shown.maxY { ctx.move(to: CGPoint(x: shown.minX, y: y)); ctx.addLine(to: CGPoint(x: shown.maxX, y: y)); y += step }
            ctx.strokePath()
        }
    }

    /// `picture` filling `r`, cut to its shape, upright in a y-down space.
    static func cover(_ picture: CGImage, _ r: CGRect, in ctx: CGContext) {
        let w = CGFloat(picture.width), h = CGFloat(picture.height)
        guard w > 0, h > 0 else { return }
        let k = max(r.width / w, r.height / h)
        let drawn = CGRect(x: r.midX - w * k / 2, y: r.midY - h * k / 2, width: w * k, height: h * k)
        ctx.saveGState()
        ctx.clip(to: r)
        ctx.translateBy(x: 0, y: drawn.maxY + drawn.minY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(picture, in: drawn)
        ctx.restoreGState()
    }

    /// The marks on the page: shapes hand-drawn when the style is sketchy, text in the hand-drawn face there unless a
    /// face was picked for it.
    public static func marks(_ marks: [Mark], style: CanvasStyle, in ctx: CGContext) {
        let blank = blankImage
        for mark in marks {
            ctx.saveGState()
            let drawn = shown(mark, style: style)
            if style.sketchy, HandDrawn.draw(drawn, in: ctx) {
                ctx.restoreGState()
                continue
            }
            MarkupRenderer.draw([drawn], in: ctx, image: blank, scale: 1, size: CGSize(width: 1, height: 1))
            ctx.restoreGState()
        }
    }

    /// A mark as the canvas draws it, never as it is kept: one in either page's ink takes this page's (Decisions: the ink
    /// follows the page), so a style change, and its undo, never leave ink that vanishes; a sketchy page writes by hand.
    public static func shown(_ mark: Mark, style: CanvasStyle) -> Mark {
        var drawn = mark
        if [CanvasStyle.ink(dark: true), CanvasStyle.ink(dark: false)].contains(mark.colour) { drawn.colour = style.ink }
        if style.sketchy, case .text = mark.kind, mark.face.family == .system { drawn.face.family = .hand }
        return drawn
    }

    /// One page pixel: blur and the like have nothing under them on a canvas.
    public nonisolated(unsafe) static let blankImage: CGImage = {
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        return ctx.makeImage()!
    }()

    /// The canvas rect an export or a preview holds: the marks with a margin, or a 640 × 400 page round the origin.
    public static func area(_ file: CanvasFile) -> CGRect {
        file.bounds.map { $0.insetBy(dx: -margin, dy: -margin).integral } ?? CGRect(x: -320, y: -200, width: 640, height: 400)
    }

    /// The canvas as a picture at `scale` pixels a point, never more than `maxSide` pixels on its longer side; nil when it
    /// cannot be drawn. Off the main thread.
    /// The longest side of the launcher's picture of a canvas, in pixels (`.previews/<id>.png`).
    public static let previewSide: CGFloat = 480

    public static func picture(_ file: CanvasFile, picture: CGImage?, scale: CGFloat, maxSide: CGFloat = 8000) -> CGImage? {
        let area = area(file)
        let k = min(scale, maxSide / max(area.width, area.height))
        let w = Int((area.width * k).rounded()), h = Int((area.height * k).rounded())
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: k, y: -k)
        ctx.translateBy(x: -area.minX, y: -area.minY)
        page(file.style, shown: area, zoom: k, picture: picture, in: ctx)
        marks(file.marks, style: file.style, in: ctx)
        return ctx.makeImage()
    }

    /// A picture as PNG data.
    public static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// The style's picture, read from the canvases' `pictures/`; nil when it has none or it does not read.
    public static func groundPicture(_ style: CanvasStyle, in store: CanvasStore) -> CGImage? {
        guard style.look == .custom, let name = style.picture else { return nil }
        return CanvasPictures.image(name, in: store.pictures)
    }
}

/// Pilot's hand-drawn lines (spec canvas T6): each shape drawn twice, loosely, its ends a little off and its sides a
/// little bowed, the same way every time for the same mark (its id seeds the wobble), and a filled shape hatched.
enum HandDrawn {
    /// Draws `mark` hand-drawn; false for a kind drawn as it is (pen, highlighter, text, step and the capture kinds).
    static func draw(_ mark: Mark, in ctx: CGContext) -> Bool {
        var rng = Wobble(seed: UInt64(truncatingIfNeeded: mark.id) &* 0x9E37_79B9_7F4A_7C15 &+ 1)
        let colour = MarkupRenderer.cg(mark.colour), width = mark.lineWidth
        ctx.setStrokeColor(colour)
        ctx.setFillColor(colour)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        switch mark.kind {
        case .rect(let r, let filled):
            let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
            if filled { hatch(CGPath(rect: r, transform: nil), r, width: width, rng: &rng, in: ctx) }
            polygon(corners, rng: &rng, in: ctx)
        case .diamond(let r, let filled):
            let corners = Mark.diamond(r)
            if filled {
                let path = CGMutablePath()
                path.addLines(between: corners)
                path.closeSubpath()
                hatch(path, r, width: width, rng: &rng, in: ctx)
            }
            polygon(corners, rng: &rng, in: ctx)
        case .ellipse(let r, let filled):
            if filled { hatch(CGPath(ellipseIn: r, transform: nil), r, width: width, rng: &rng, in: ctx) }
            for _ in 0..<2 { ellipse(r, rng: &rng, in: ctx) }
        case .line(let a, let b):
            for _ in 0..<2 { line(a, b, rng: &rng, in: ctx) }
        case .arrow(let a, let b, _):
            let control = mark.control
            for _ in 0..<2 {
                if let control {
                    ctx.move(to: jitter(a, 1, &rng))
                    ctx.addQuadCurve(to: jitter(b, 1, &rng), control: jitter(control, 2, &rng))
                    ctx.strokePath()
                } else {
                    line(a, b, rng: &rng, in: ctx)
                }
            }
            // The head: two strokes back from the tip, open, as a hand draws it.
            let from = control ?? a, angle = atan2(b.y - from.y, b.x - from.x), head = max(10, width * 4.5)
            for side in [-1.0, 1.0] {
                let end = CGPoint(x: b.x - head * cos(angle + side * 0.45), y: b.y - head * sin(angle + side * 0.45))
                line(b, end, rng: &rng, in: ctx)
            }
        default:
            return false
        }
        return true
    }

    /// A closed shape through `corners`, each side drawn twice.
    private static func polygon(_ corners: [CGPoint], rng: inout Wobble, in ctx: CGContext) {
        for (i, a) in corners.enumerated() {
            let b = corners[(i + 1) % corners.count]
            for _ in 0..<2 { line(a, b, rng: &rng, in: ctx) }
        }
    }

    /// One loose stroke from `a` to `b`: its ends up to 1.5 pt off, its middle bowed by up to 2% of its length.
    private static func line(_ a: CGPoint, _ b: CGPoint, rng: inout Wobble, in ctx: CGContext) {
        let length = hypot(b.x - a.x, b.y - a.y)
        let off = min(1.5, length * 0.03), bow = min(length * 0.02, 4) * rng.next(-1, 1)
        let start = jitter(a, off, &rng), end = jitter(b, off, &rng)
        let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        let nx = length > 0 ? -(b.y - a.y) / length : 0, ny = length > 0 ? (b.x - a.x) / length : 0
        ctx.move(to: start)
        ctx.addQuadCurve(to: end, control: CGPoint(x: mid.x + nx * bow, y: mid.y + ny * bow))
        ctx.strokePath()
    }

    /// One loose round: its radius wavering a little, its end running past its start.
    private static func ellipse(_ r: CGRect, rng: inout Wobble, in ctx: CGContext) {
        let n = 18, start = rng.next(0, 2 * .pi), wobble = min(r.width, r.height) * 0.025 + 0.6
        let points = (0...n + 2).map { i -> CGPoint in
            let t = start + CGFloat(i) / CGFloat(n) * 2 * .pi
            let k = 1 + rng.next(-1, 1) * wobble / max(1, min(r.width, r.height) / 2)
            return CGPoint(x: r.midX + cos(t) * r.width / 2 * k, y: r.midY + sin(t) * r.height / 2 * k)
        }
        ctx.move(to: points[0])
        for i in 1..<points.count - 1 {
            let mid = CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2)
            ctx.addQuadCurve(to: mid, control: points[i])
        }
        ctx.strokePath()
    }

    /// Slanted strokes 6 pt apart at 45°, inside `path`.
    private static func hatch(_ path: CGPath, _ r: CGRect, width: CGFloat, rng: inout Wobble, in ctx: CGContext) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.setLineWidth(max(1, width * 0.6))
        let gap = max(6, width * 2.5)
        var d = -r.height
        while d < r.width {
            line(CGPoint(x: r.minX + d, y: r.maxY), CGPoint(x: r.minX + d + r.height, y: r.minY), rng: &rng, in: ctx)
            d += gap
        }
        ctx.restoreGState()
    }

    private static func jitter(_ p: CGPoint, _ by: CGFloat, _ rng: inout Wobble) -> CGPoint {
        CGPoint(x: p.x + rng.next(-by, by), y: p.y + rng.next(-by, by))
    }
}

/// SplitMix64: the same wobble for the same seed, so a mark never shivers as the canvas redraws.
struct Wobble {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next(_ low: CGFloat, _ high: CGFloat) -> CGFloat {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return low + (high - low) * CGFloat(z >> 11) / CGFloat(1 << 53)
    }
}

/// The canvases' pictures (spec canvas T5): a picture mark names a file in the canvases' `pictures/`, never the picture
/// itself, so the canvas file stays small. Each is read once per process.
public enum CanvasPictures {
    private final class Held { let image: CGImage; init(_ image: CGImage) { self.image = image } }
    private nonisolated(unsafe) static let cache = NSCache<NSString, Held>()
    /// Where pictures are kept: the canvases' own folder's `pictures/`, the same for every canvas of this process.
    public static let folder = CanvasStore().pictures
    /// The longest side a new picture takes on the canvas, in points.
    public static let side: CGFloat = 480

    /// A plain file name in `pictures/`: a hand-edited file never reaches outside it.
    public static func isName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && name != ".."
    }

    public static func image(_ name: String, in folder: URL = folder) -> CGImage? {
        guard isName(name) else { return nil }
        let key = folder.appending(path: name).path(percentEncoded: false) as NSString
        if let held = cache.object(forKey: key) { return held.image }
        guard let source = CGImageSourceCreateWithURL(folder.appending(path: name) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        cache.setObject(Held(image), forKey: key)
        return image
    }

    /// Keeps a picture's bytes in `pictures/` under a new name, as they came (a photo stays a JPEG); its name and the size
    /// it takes on the canvas, its longest side at most `side`. Throws when the bytes are no picture.
    public static func keep(_ data: Data, in folder: URL = folder) throws -> (name: String, size: CGSize) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CanvasStore.Problem("that is not a picture")
        }
        let ext = (CGImageSourceGetType(source) as String?).flatMap { UTType($0)?.preferredFilenameExtension } ?? "png"
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(UUID().uuidString.prefix(12)).\(ext)"
        try data.write(to: folder.appending(path: name), options: .withoutOverwriting)
        cache.setObject(Held(image), forKey: folder.appending(path: name).path(percentEncoded: false) as NSString)
        let w = CGFloat(image.width), h = CGFloat(image.height), scale = min(1, side / max(w, h, 1))
        return (name, CGSize(width: max(4, w * scale), height: max(4, h * scale)))
    }
}
