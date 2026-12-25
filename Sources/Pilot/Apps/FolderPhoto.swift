import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import Observation
import PilotCore
import UniformTypeIdentifiers
import Vision

/// From a photo (folder-ideas T3, Sven 2026-12-19): the subject of a photo (a pet, a person) lifted off its background on
/// this Mac by Vision's foreground mask, as Clipboard's Copy subject does, and set on a folder: in front of the photo
/// itself, breaking out over the folder's top; or behind the frosted front of Pilot's brand colour or one of Pilot's
/// designs, peeking out. The result is saved as one of Your designs (an ICNS), so dressing, the menu, stars and Reset take
/// it as they take any. A photo blurs at 32 px and under (design round 2026-12-19), so the ICNS's small sizes are a
/// simpler drawing, as Pilot's designs carry one: the background's own small drawing with the subject's outline in white.
/// Nothing leaves the Mac.
enum FolderPhoto {
    /// What sits behind the subject.
    enum Behind: Hashable, Identifiable, Sendable {
        /// The photo kept in the folder's front, the subject breaking out of it.
        case photo
        /// Pilot's brand colour.
        case brand
        /// One of Pilot's designs, by id.
        case design(String)

        var id: String {
            switch self {
            case .photo: "photo"
            case .brand: "brand"
            case .design(let id): id
            }
        }

        var title: String {
            switch self {
            case .photo: "Photo"
            case .brand: "Violet"
            case .design(let id): FolderDesign.named(id)?.title ?? id
            }
        }

        /// The design whose art it is drawn on: the plain folder for the photo and the brand colour.
        var art: String {
            if case .design(let id) = self { return id }
            return FolderDesign.plain
        }
    }

    /// The photo, the brand colour, then Pilot's twelve (the design page's Lagoon, Mint, Sunset and Graphite first).
    static let backgrounds: [Behind] = [.photo, .brand] + ["lagoon", "mint", "sunset", "graphite", "candy", "paper", "blueprint",
                                                            "terminal", "code", "kraft", "music", "archive"].map(Behind.design)

    /// Pilot's violet, the brand colour.
    static let brand = NSColor(srgbRed: 0x7B / 255.0, green: 0x5C / 255.0, blue: 0xFF / 255.0, alpha: 1)

    /// A photo with its subject lifted, both upright and at most `largest` pixels on a side.
    struct Lifted: @unchecked Sendable {
        let photo: CGImage
        /// The subject alone, the rest clear, in the photo's frame.
        let subject: CGImage
        /// Where the subject is in the photo, in pixels from the bottom left (CoreGraphics' way up).
        let box: CGRect
        /// The photo's file name without its extension: the saved design's name starts with it.
        let name: String
        /// The subject cut to its box, and its frosted ghost through a folder's front: the same for every background, so
        /// made once here rather than per tile.
        let cut: CGImage?, ghost: CGImage?
    }

    static let largest = 2048

    /// Lifts the subject of the photo at `url` on this Mac; nil when the photo does not read or Vision finds no subject.
    /// Vision's memory stays in the process that runs it: the settings process, whose window it serves.
    static func lift(_ url: URL) async -> Lifted? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: largest] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let photo = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let handler = ImageRequestHandler(photo)
        guard let observation = try? await handler.perform(GenerateForegroundInstanceMaskRequest()), !observation.allInstances.isEmpty,
              let masked = try? observation.generateMaskedImage(for: observation.allInstances, imageFrom: handler, croppedToInstancesExtent: false)
        else { return nil }
        let image = CIImage(cvPixelBuffer: masked)
        guard let subject = FolderTint.context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)),
              let box = opaqueBox(subject) else { return nil }
        let cut = subject.cropping(to: flipped(box, in: subject))
        return Lifted(photo: photo, subject: subject, box: box, name: url.deletingPathExtension().lastPathComponent,
                      cut: cut, ghost: cut.flatMap { blurred($0, radius: ghostRadius($0, in: standing(box))) })
    }

    /// Where a subject with `box` stands in the folder for a brand or design background, in the 1024-unit icon.
    static func standing(_ box: CGRect) -> CGRect { fit(box.size, in: CGSize(width: 560, height: 700), bottom: 164) }

    /// The ghost's blur in the cut-out's pixels: 24 units of the icon.
    static func ghostRadius(_ cut: CGImage, in place: CGRect) -> CGFloat { 24 * CGFloat(cut.width) / place.width }

    // MARK: Drawing

    /// The folder's front in the 1024-unit icon, from the bottom left (Scripts/folder-designs.py's FRONT, y 368 to 880 from
    /// the top), its corner radius, and the top of the folder's back.
    static let front = CGRect(x: 72, y: 144, width: 880, height: 512), radius: CGFloat = 44

    /// `lifted` on `behind`, drawn on `art` (the background design's art: its 1024 cut-out, or its 256 preview for a tile),
    /// `side` pixels square.
    static func compose(_ lifted: Lifted, on behind: Behind, art: CGImage, side: Int) -> CGImage? {
        bitmap(side) { context in
            let whole = CGRect(x: 0, y: 0, width: 1024, height: 1024)
            context.scaleBy(x: CGFloat(side) / 1024, y: CGFloat(side) / 1024)
            context.interpolationQuality = .high
            context.draw(art, in: whole)
            let frontPath = CGPath(roundedRect: front, cornerWidth: radius, cornerHeight: radius, transform: nil)
            switch behind {
            case .photo:
                // The photo fills the front, the subject's top near the folder's top; the subject again over the folder's
                // back above the front, so it breaks out of the picture.
                let place = photoPlace(lifted)
                context.saveGState()
                context.addPath(frontPath)
                context.clip()
                context.draw(lifted.photo, in: place)
                context.restoreGState()
                context.saveGState()
                context.clip(to: CGRect(x: front.minX, y: front.minY, width: front.width, height: 1024 - front.minY))
                context.draw(lifted.subject, in: place)
                context.restoreGState()
            case .brand, .design:
                // The subject stands in the folder, behind its front: drawn, then the front drawn again over it, with a
                // frosted ghost of it through the glass.
                guard let cut = lifted.cut else { return }
                let place = standing(lifted.box)
                context.draw(cut, in: place)
                context.saveGState()
                context.addPath(frontPath)
                context.clip()
                context.draw(art, in: whole)
                context.setAlpha(0.45)
                if let ghost = lifted.ghost {
                    // The blur spreads past the cut-out by three radii on each side, so its edge fades instead of stopping.
                    let pad = 3 * ghostRadius(cut, in: place) * place.width / CGFloat(cut.width)
                    context.draw(ghost, in: place.insetBy(dx: -pad, dy: -pad))
                }
                context.restoreGState()
            }
        }
    }

    /// The simpler drawing for 32 px and under, 64 px square: `small` (the background's own small drawing) with the
    /// subject's outline filled white on its front, as Pilot's designs carry a mark.
    static func smallDrawing(_ lifted: Lifted, small: CGImage) -> CGImage? {
        guard let cut = lifted.subject.cropping(to: flipped(lifted.box, in: lifted.subject)), let mark = filled(cut) else { return nil }
        return bitmap(64) { context in
            context.interpolationQuality = .high
            context.draw(small, in: CGRect(x: 0, y: 0, width: 64, height: 64))
            // The front in the 64-unit drawing is x 4.5 to 59.5, y 9 to 41 from the bottom; the mark sits inside it.
            let place = fit(lifted.box.size, in: CGSize(width: 40, height: 27), bottom: 12, centre: 32)
            context.setShadow(offset: CGSize(width: 0, height: -0.5), blur: 1.2, color: NSColor.black.withAlphaComponent(0.35).cgColor)
            context.draw(mark, in: place)
        }
    }

    /// The design as saved, one ICNS: the picture at 512 and 256 points (1024 to 128 px), the small drawing at 32 and 16
    /// (64 to 16 px). ImageIO writes a 1024 or 64 px image only when its DPI marks it as a Retina size.
    static func icns(big: CGImage, small: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.icns.identifier as CFString, 9, nil) else { return nil }
        for (image, side, retina) in [(big, 1024, true), (big, 512, false), (big, 512, true), (big, 256, false), (big, 256, true),
                                      (big, 128, false), (small, 64, true), (small, 32, false), (small, 16, false)] {
            guard let sized = side == image.width ? image : bitmap(side, side, { context in
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            }) else { return nil }
            let dpi = retina ? 144 : 72
            CGImageDestinationAddImage(destination, sized, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        }
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// Where the photo goes so the subject's top lands near the folder's top (y 874) and the photo still covers the front.
    static func photoPlace(_ lifted: Lifted) -> CGRect {
        let w = CGFloat(lifted.photo.width), h = CGFloat(lifted.photo.height), box = lifted.box
        let scale = max(690 / max(box.height, 1), front.width / w, front.height / h)
        // The subject's middle at the icon's middle and its top at 874, each held so the photo covers the front.
        let x = min(front.minX, max(front.maxX - w * scale, 512 - box.midX * scale))
        let y = min(front.minY, max(front.maxY - h * scale, 874 - box.maxY * scale))
        return CGRect(x: x, y: y, width: w * scale, height: h * scale)
    }

    /// A box of `size`'s shape as large as fits `bounds`, its bottom at `bottom`, centred on `centre`.
    static func fit(_ size: CGSize, in bounds: CGSize, bottom: CGFloat, centre: CGFloat = 512) -> CGRect {
        let scale = min(bounds.width / max(size.width, 1), bounds.height / max(size.height, 1))
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: centre - w / 2, y: bottom, width: w, height: h)
    }

    /// The box of `image`'s pixels that are not clear, from the bottom left, read from a copy at most 256 px on a side.
    static func opaqueBox(_ image: CGImage) -> CGRect? {
        let scale = min(1, 256 / CGFloat(max(image.width, image.height)))
        let w = max(1, Int(CGFloat(image.width) * scale)), h = max(1, Int(CGFloat(image.height) * scale))
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue), let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let alpha = data.bindMemory(to: UInt8.self, capacity: w * h)
        var minX = w, minY = h, maxX = -1, maxY = -1
        for row in 0..<h {
            for column in 0..<w where alpha[row * w + column] > 127 {
                // The bitmap's first row is its top.
                let y = h - 1 - row
                (minX, maxX, minY, maxY) = (min(minX, column), max(maxX, column), min(minY, y), max(maxY, y))
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        return CGRect(x: CGFloat(minX) / scale, y: CGFloat(minY) / scale, width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    /// `box` from the bottom left as `cropping(to:)` takes it, from the top left.
    static func flipped(_ box: CGRect, in image: CGImage) -> CGRect {
        CGRect(x: box.minX, y: CGFloat(image.height) - box.maxY, width: box.width, height: box.height).integral
    }

    /// `image` with every pixel that is not clear filled white.
    static func filled(_ image: CGImage) -> CGImage? {
        bitmap(image.width, image.height) { context in
            let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            context.draw(image, in: all)
            context.setBlendMode(.sourceIn)
            context.setFillColor(NSColor.white.cgColor)
            context.fill(all)
        }
    }

    /// `image` blurred by `radius` pixels, on a canvas three radii larger on each side, clear around it.
    static func blurred(_ image: CGImage, radius: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image), blur = CIFilter.gaussianBlur()
        blur.inputImage = input
        blur.radius = Float(radius)
        let extent = input.extent.insetBy(dx: -3 * radius, dy: -3 * radius)
        guard let output = blur.outputImage?.cropped(to: extent) else { return nil }
        return FolderTint.context.createCGImage(output, from: extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    static func bitmap(_ width: Int, _ height: Int? = nil, _ draw: (CGContext) -> Void) -> CGImage? {
        let height = height ?? width
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        draw(context)
        return context.makeImage()
    }

    // MARK: Art

    /// The background's art for `behind`: its 1024 cut-out (nil until downloaded, FolderArt) or its 256 preview, and its
    /// small drawing; the brand colour is the plain folder in Pilot's violet.
    static func art(_ behind: Behind, preview: Bool) -> (art: CGImage, small: CGImage)? {
        let id = behind.art
        let image = preview ? FolderDesigns.preview(id) : FolderDesigns.art(id)
        guard var art = image?.representations.max(by: { $0.pixelsWide < $1.pixelsWide })?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              var small = BundledJSON.url("\(id)-small", "png", in: "folder-designs").flatMap(NSImage.init(contentsOf:))?
                  .cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        if behind == .brand {
            // A Violet that cannot be drawn is missing, never the plain folder under its name.
            guard let a = FolderTint.tinted(art, to: brand), let s = FolderTint.tinted(small, to: brand) else { return nil }
            (art, small) = (a, s)
        }
        return (art, small)
    }

    /// The saved design's name, as Your designs titles it: "Rex on Lagoon", or "Rex, photo".
    static func name(_ lifted: Lifted, _ behind: Behind) -> String {
        behind == .photo ? "\(lifted.name), photo" : "\(lifted.name) on \(behind.title)"
    }

    /// The design for `lifted` on `behind` as an ICNS file in a fresh temporary folder, named as Your designs titles it;
    /// the background's full art is fetched first when it downloads (in the settings process, Pilot fetches it).
    static func save(_ lifted: Lifted, on behind: Behind) async throws(FolderArt.Failure) -> URL {
        let id = behind.art
        if PilotFolder.readOnly {
            do { _ = try await MainApp.press("page-press", ["folders-art", id]) } catch { throw FolderArt.Failure(error.localizedDescription) }
        } else {
            try await FolderArt.ensure(id)
        }
        let made = await Task.detached(priority: .userInitiated) { () -> Data? in
            guard let made = art(behind, preview: false), let big = compose(lifted, on: behind, art: made.art, side: 1024),
                  let drawing = smallDrawing(lifted, small: made.small) else { return nil }
            return icns(big: big, small: drawing)
        }.value
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let file = folder.appending(path: "\(name(lifted, behind)).icns")
        guard let made, (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
              (try? made.write(to: file)) != nil else { throw FolderArt.Failure("The picture could not be made") }
        return file
    }
}

/// Extras › Folder designs' From a photo block: the photo picked, its subject lifted, a tile for each background and the pick.
@Observable @MainActor
final class FolderPhotoModel {
    private(set) var lifted: FolderPhoto.Lifted?
    /// The photo dimmed with its subject over it, to show what was lifted.
    private(set) var shown: NSImage?
    /// Each background's tile, composed from its 256 px preview.
    private(set) var tiles: [FolderPhoto.Behind: NSImage] = [:]
    var behind = FolderPhoto.Behind.design("lagoon")
    private(set) var working = false
    /// Why there is no subject, or what Save did.
    private(set) var said: String?

    func load(_ url: URL) async {
        guard !working else { return }
        working = true
        defer { working = false }
        said = nil
        let made = await Task.detached(priority: .userInitiated) { () -> (FolderPhoto.Lifted, NSImage?, [FolderPhoto.Behind: NSImage])? in
            guard let lifted = await FolderPhoto.lift(url) else { return nil }
            var tiles: [FolderPhoto.Behind: NSImage] = [:]
            for behind in FolderPhoto.backgrounds {
                guard let made = FolderPhoto.art(behind, preview: true), let tile = FolderPhoto.compose(lifted, on: behind, art: made.art, side: 256) else { continue }
                tiles[behind] = NSImage(cgImage: tile, size: NSSize(width: 128, height: 128))
            }
            // Drawn at most 512 px wide: the block shows it at 150 points.
            let scale = min(1, 512 / CGFloat(lifted.photo.width))
            let width = Int(CGFloat(lifted.photo.width) * scale), height = Int(CGFloat(lifted.photo.height) * scale)
            let shown = FolderPhoto.bitmap(width, height) { context in
                let all = CGRect(x: 0, y: 0, width: width, height: height)
                context.interpolationQuality = .high
                context.setAlpha(0.35)
                context.draw(lifted.photo, in: all)
                context.setAlpha(1)
                context.draw(lifted.subject, in: all)
            }
            return (lifted, shown.map { NSImage(cgImage: $0, size: .zero) }, tiles)
        }.value
        guard let made else {
            (lifted, shown, tiles) = (nil, nil, [:])
            said = "Pilot found no pet or person to lift in that photo. Try one where the subject stands out from the background."
            return
        }
        (lifted, shown, tiles) = made
    }

    /// The design made at full size, ready for Your designs; nil with `said` set when it could not be.
    func save() async -> URL? {
        guard let lifted, !working else { return nil }
        working = true
        defer { working = false }
        do throws(FolderArt.Failure) { return try await FolderPhoto.save(lifted, on: behind) } catch {
            said = error.message
            return nil
        }
    }
}
