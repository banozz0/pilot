import CoreGraphics
import CoreImage
import Testing
@testable import Pilot

/// The zoom box's picture was soft (Sven, 2026-12-22, build 4022): its box sat off the display's pixels, so the stream
/// resampled the frame before the layer stretched it. The box filmed sits on whole pixels, its frame exactly its size.
@Suite("Zoom box films whole pixels")
struct ZoomBoxSharpTests {
    @Test("A drawn or scrolled box is filmed on whole display pixels, its frame the same size", arguments: [1.0, 2.0])
    func wholePixels(scale: CGFloat) {
        let display = CGRect(x: 0, y: 0, width: 3440, height: 1440)
        let drawn = ZoomBox.zoomed(ZoomBox.drawn(from: CGPoint(x: 1203.3, y: 401.7), to: CGPoint(x: 1611.9, y: 517.2), in: display), in: display)
        let scrolled = ZoomBox.scrolled(drawn, by: 0.97, around: CGPoint(x: 1300.4, y: 455.1), in: display)
        for box in [drawn, scrolled] {
            let filmed = ZoomBox.filmable(box, in: display, scale: scale)
            for edge in [filmed.minX, filmed.minY, filmed.maxX, filmed.maxY] { #expect(edge * scale == (edge * scale).rounded()) }
            let (width, height) = ZoomBox.pixels(filmed, scale)
            #expect(CGFloat(width) == filmed.width * scale && CGFloat(height) == filmed.height * scale)
            // It holds the whole box: the layer it fills reaches past the display's edges, never short of them.
            #expect(filmed.contains(box) && filmed.width - box.width < 2 / scale && filmed.height - box.height < 2 / scale)
            #expect(display.contains(filmed))
        }
    }
}

/// The frozen still is drawn up once to the display's pixels with a sharper filter than the live zoom's stretch.
@Suite("Zoom box sharpens the still")
struct ZoomBoxStillTests {
    /// A frame with one hard edge, dark to light, `width` pixels wide.
    static func edge(width: Int, height: Int, space: CGColorSpace) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.setFillColor(CGColor(gray: 0.1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(gray: 0.9, alpha: 1)); ctx.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return ctx.makeImage()!
    }

    /// The pixels of one row from `image` as their green value.
    static func row(_ image: CGImage) -> [Int] {
        let ctx = CGContext(data: nil, width: image.width, height: 1, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: -CGFloat(image.height) / 2, width: CGFloat(image.width), height: CGFloat(image.height)))
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<image.width).map { Int(p[$0 * 4 + 1]) }
    }

    @Test("The still is the display's pixels in the frame's colour space, its edge steeper than a linear stretch")
    func sharper() {
        let space = CGColorSpace(name: CGColorSpace.displayP3)!, frame = Self.edge(width: 40, height: 10, space: space)
        let still = ZoomBox.still(frame, placed: CGRect(x: 0, y: 0, width: 280, height: 70), view: CGSize(width: 280, height: 70), scale: 1)
        #expect(still.width == 280 && still.height == 70)
        #expect(still.colorSpace?.name == space.name)
        // The steepest step across the edge: linear spreads 0.1 to 0.9 over 7 pixels at 7x; the still gets there faster.
        let linear = Self.row(frame.scaledLinearly(to: CGSize(width: 280, height: 70))), sharp = Self.row(still)
        let steepest = { (r: [Int]) in zip(r, r.dropFirst()).map { abs($1 - $0) }.max() ?? 0 }
        // Steeper than linear (34 to 29 here), never a blocky jump (a nearest stretch steps about 100 at once).
        #expect(steepest(sharp) > steepest(linear) + 3 && steepest(sharp) < steepest(linear) * 2, "still \(steepest(sharp)), linear \(steepest(linear))")
    }
}

/// Freezing after a scroll kept the picture where the live zoom showed it, never a few pixels over (review, 2026-12-22).
@Suite("Zoom box freezes in place")
struct ZoomBoxFreezeTests {
    @Test("A frame placed past the view's edges freezes at the same place, cut to the view")
    func inPlace() {
        // One bright column at the frame's pixel 4 of 40; the live layer reaches 10 points past the left edge, 300 wide.
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: 40, height: 10, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 10))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 4, y: 0, width: 1, height: 10))
        let placed = CGRect(x: -10, y: -2, width: 300, height: 75)
        let still = ZoomBox.still(ctx.makeImage()!, placed: placed, view: CGSize(width: 280, height: 70), scale: 1)
        #expect(still.width == 280 && still.height == 70)
        // Live, the column's middle shows at -10 + 4.5 / 40 x 300 = 23.75 points.
        let row = ZoomBoxStillTests.row(still), brightest = row.indices.max { row[$0] < row[$1] } ?? -1
        #expect(abs(Double(brightest) + 0.5 - 23.75) <= 1, "brightest at \(brightest)")
    }
}

extension CGImage {
    /// The live zoom's stretch: bilinear, as the layer's linear filter draws it.
    func scaledLinearly(to size: CGSize) -> CGImage {
        let k = CGAffineTransform(scaleX: size.width / CGFloat(width), y: size.height / CGFloat(height))
        let up = CIImage(cgImage: self).clampedToExtent().samplingLinear().transformed(by: k)
        let ctx = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        return ctx.createCGImage(up, from: CGRect(origin: .zero, size: size), format: .BGRA8, colorSpace: colorSpace!)!
    }
}
