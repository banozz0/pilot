import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

/// A folder design's art in another colour (folder-ideas T3 and T6): every hue turned by the angle from the art's own
/// tone to the colour's, and its colourfulness scaled to match, so the glass, papers and mark keep their light and shade
/// as Scripts/folder-designs.py drew them. Drawn on this Mac from the art Pilot has; no art file per colour.
enum FolderTint {
    /// The art's own tone: the mean hue of its colourful pixels, weighted by how colourful each is, and their mean
    /// saturation, read from a 32 px copy.
    static func tone(of image: CGImage) -> (hue: Double, saturation: Double) {
        let side = 32
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return (0, 0) }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let pixels = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        var x = 0.0, y = 0.0, weight = 0.0, saturation = 0.0, count = 0.0
        for i in 0..<(side * side) {
            let a = Double(pixels[i * 4 + 3]) / 255
            guard a > 0.5 else { continue }
            let colour = NSColor(srgbRed: Double(pixels[i * 4]) / 255 / a, green: Double(pixels[i * 4 + 1]) / 255 / a,
                                 blue: Double(pixels[i * 4 + 2]) / 255 / a, alpha: 1)
            let s = colour.saturationComponent, w = s * colour.brightnessComponent
            x += cos(colour.hueComponent * 2 * .pi) * w
            y += sin(colour.hueComponent * 2 * .pi) * w
            weight += w
            saturation += s
            count += 1
        }
        guard count > 0, weight > 0 else { return (0, 0) }
        let hue = atan2(y, x) / (2 * .pi)
        return (hue < 0 ? hue + 1 : hue, saturation / count)
    }

    /// `image` turned toward `colour`; nil when it cannot be drawn.
    static func tinted(_ image: CGImage, to colour: NSColor) -> CGImage? {
        guard let to = colour.usingColorSpace(.sRGB) else { return nil }
        let from = tone(of: image), input = CIImage(cgImage: image)
        let hue = CIFilter.hueAdjust()
        hue.inputImage = input
        hue.angle = Float((to.hueComponent - from.hue) * 2 * .pi)
        let controls = CIFilter.colorControls()
        controls.inputImage = hue.outputImage
        controls.saturation = Float(min(2, max(0, to.saturationComponent / max(from.saturation, 0.05))))
        guard let output = controls.outputImage else { return nil }
        return context.createCGImage(output, from: input.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    /// Each of `image`'s sizes turned toward `colour`, kept at its size, so a design's small drawing stays its small drawing.
    static func tinted(_ image: NSImage, to colour: NSColor) -> NSImage? {
        let turnedImage = NSImage(size: image.size)
        for rep in image.representations {
            guard let cg = rep.cgImage(forProposedRect: nil, context: nil, hints: nil), let turned = tinted(cg, to: colour) else { continue }
            let bitmap = NSBitmapImageRep(cgImage: turned)
            bitmap.size = rep.size
            turnedImage.addRepresentation(bitmap)
        }
        return turnedImage.representations.isEmpty ? nil : turnedImage
    }

    private static let context = CIContext()
}
