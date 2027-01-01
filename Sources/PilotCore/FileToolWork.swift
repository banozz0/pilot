import Foundation
import ImageIO
import PDFKit
import Quartz
import UniformTypeIdentifiers

/// The file tools that write (spec better-rings T5): Compress, Remove metadata, Merge PDFs and Compress PDF. Each writes
/// a new file beside the original under a free name, first to a hidden scratch name in the same folder and then moved,
/// a move that never replaces, so the original is never written and a failed run leaves nothing behind. Pure on URLs and
/// slow on a big file: callers run them off the main thread.
public enum FileToolWork {
    /// One run's result: what it read, what it wrote (nil when not kept: a result no smaller), and both sizes in bytes.
    public struct Written: Sendable, Equatable {
        public let original: URL
        public let output: URL?
        public let before: Int
        public let after: Int
    }

    public struct Failure: Error, Sendable, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    /// The writing tool `id` on `urls`: once on all of them for Merge PDFs, else once on each; nil for any other id.
    /// The ring and `pilot files run` both run tools through here.
    public static func run(_ id: String, _ urls: [URL]) -> [Result<Written, Error>]? {
        let work: (URL) throws -> Written
        switch id {
        case "file.merge": return [Result { try merge(urls) }]
        case "file.metadata": work = stripMetadata
        case "file.compress-pdf": work = compressPDF
        default:
            guard let size = FileTools.compressSize(id) else { return nil }
            work = { try compress($0, size) }
        }
        return urls.map { url in Result { try work(url) } }
    }

    // MARK: compress an image

    /// Whether Compress can make `url` smaller in its own format: JPEG and HEIC, re-encoded at a lower quality. A PNG is
    /// lossless and ImageIO has no quantiser, so it never shrinks it; its wedge is dimmed.
    public static func compressible(_ url: URL) -> Bool { lossyType(url) != nil }

    /// `url` re-encoded at `size`'s quality as `<name> compressed.<ext>`; not kept when no smaller than the original.
    public static func compress(_ url: URL, _ size: FileTools.Size) throws -> Written {
        guard let type = lossyType(url) else { throw Failure("\(url.lastPathComponent) is not a JPEG or HEIC picture") }
        let data = try encode(url, type: type, quality: size.quality)
        return try keep(data, for: url, suffix: "compressed", ext: url.pathExtension, onlySmaller: true)
    }

    /// What each size would weigh, for the wedges' labels: the picture decoded once and encoded at each quality, stopping
    /// when `cancelled` says so; empty when it cannot be read.
    public static func estimates(_ url: URL, cancelled: () -> Bool = { false }) -> [FileTools.Size: Int] {
        guard let type = lossyType(url), let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return [:] }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        var sizes: [FileTools.Size: Int] = [:]
        for size in FileTools.Size.allCases where !cancelled() {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { break }
            CGImageDestinationAddImage(destination, image, properties.merging([kCGImageDestinationLossyCompressionQuality: size.quality]) { _, new in new } as CFDictionary)
            if CGImageDestinationFinalize(destination) { sizes[size] = data.length }
        }
        return sizes
    }

    private static func lossyType(_ url: URL) -> UTType? {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return nil }
        return [UTType.jpeg, .heic, .heif].first { type.conforms(to: $0) }
    }

    /// The first picture at `quality`, its orientation and colour profile kept with the rest of its properties.
    private static func encode(_ url: URL, type: UTType, quality: Double) throws -> Data {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { throw Failure("Pilot cannot read \(url.lastPathComponent)") }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw Failure("macOS cannot write \(type.preferredFilenameExtension ?? "that format")")
        }
        CGImageDestinationAddImageFromSource(destination, source, 0, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure("\(url.lastPathComponent) could not be compressed") }
        return data as Data
    }

    // MARK: remove metadata

    /// A picture's GPS, EXIF, IPTC, XMP and maker notes left out, its orientation and colour profile kept, without
    /// re-encoding; a PDF's author, creator, producer, title, subject and keywords cleared. Written as `<name> clean.<ext>`.
    public static func stripMetadata(_ url: URL) throws -> Written {
        guard let type = UTType(filenameExtension: url.pathExtension) else { throw Failure("Pilot can't tell what kind of file \(url.lastPathComponent) is") }
        if type.conforms(to: .pdf) {
            guard let pdf = PDFDocument(url: url) else { throw Failure("Pilot cannot read \(url.lastPathComponent)") }
            guard !pdf.isLocked else { throw Failure("\(url.lastPathComponent) is locked with a password") }
            pdf.documentAttributes = [:]
            guard let data = pdf.dataRepresentation() else { throw Failure("\(url.lastPathComponent) could not be written") }
            return try keep(data, for: url, suffix: "clean", ext: url.pathExtension, onlySmaller: false)
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let sourceType = CGImageSourceGetType(source) else {
            throw Failure("Pilot cannot read \(url.lastPathComponent)")
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, sourceType, 1, nil) else { throw Failure("macOS cannot write that format") }
        // A metadata set holding only the orientation, not merged, replaces all of it (ImageIO refuses the orientation
        // option beside a metadata set); the colour profile is the image data's own and stays.
        let kept = CGImageMetadataCreateMutable()
        if let orientation = properties[kCGImagePropertyOrientation] {
            CGImageMetadataSetValueMatchingImageProperty(kept, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation, orientation as CFTypeRef)
        }
        let options: [CFString: Any] = [kCGImageDestinationMetadata: kept, kCGImageDestinationMergeMetadata: false,
                                        kCGImageMetadataShouldExcludeGPS: true]
        var cleaned = data
        if !CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, nil) {
            // A format ImageIO cannot copy without re-encoding (HEIC): the pixels again at full quality, no properties;
            // a picture of several frames would lose all but the first, so it is refused.
            guard CGImageSourceGetCount(source) == 1 else { throw Failure("\(url.lastPathComponent) has several pictures in it, and Pilot can only clean one") }
            cleaned = NSMutableData()
            guard let again = CGImageDestinationCreateWithData(cleaned, sourceType, 1, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure("\(url.lastPathComponent) could not be cleaned") }
            var plain: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 1.0]
            if let orientation = properties[kCGImagePropertyOrientation] { plain[kCGImagePropertyOrientation] = orientation }
            CGImageDestinationAddImage(again, image, plain as CFDictionary)
            guard CGImageDestinationFinalize(again) else { throw Failure("\(url.lastPathComponent) could not be cleaned") }
        }
        return try keep(cleaned as Data, for: url, suffix: "clean", ext: url.pathExtension, onlySmaller: false)
    }

    // MARK: PDFs

    /// The PDFs and pictures in `urls`, in that order, as one PDF beside the first PDF: `<its name> merged.pdf`.
    public static func merge(_ urls: [URL]) throws -> Written {
        guard let first = urls.first(where: { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .pdf) == true }) else {
            throw Failure("Merge PDFs needs a PDF")
        }
        let merged = PDFDocument()
        var before = 0
        for url in urls {
            before += size(url)
            if UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true {
                guard let pdf = PDFDocument(url: url) else { throw Failure("Pilot cannot read \(url.lastPathComponent)") }
                guard !pdf.isLocked else { throw Failure("\(url.lastPathComponent) is locked with a password") }
                for i in 0..<pdf.pageCount { if let page = pdf.page(at: i) { merged.insert(page, at: merged.pageCount) } }
            } else {
                guard let image = NSImage(contentsOf: url), let page = PDFPage(image: image) else { throw Failure("Pilot cannot read \(url.lastPathComponent)") }
                merged.insert(page, at: merged.pageCount)
            }
        }
        guard let data = merged.dataRepresentation() else { throw Failure("the merged PDF could not be written") }
        return try keep(data, for: first, suffix: "merged", ext: "pdf", onlySmaller: false, before: before)
    }

    /// The PDF written again through macOS's own Reduce File Size filter, as Preview's Export applies it: its pictures
    /// re-encoded and scaled down. PDFKit's JPEG and for-screen write options left a PDF the same size (T5, measured on a
    /// lossless picture page: 1160646 bytes against 207601 with the filter). `<name> compressed.pdf`, not kept when no
    /// smaller.
    public static func compressPDF(_ url: URL) throws -> Written {
        guard let pdf = PDFDocument(url: url) else { throw Failure("Pilot cannot read \(url.lastPathComponent)") }
        guard !pdf.isLocked else { throw Failure("\(url.lastPathComponent) is locked with a password") }
        return try place(for: url, suffix: "compressed", ext: "pdf", onlySmaller: true) { scratch in
            guard let filter = QuartzFilter(url: URL(fileURLWithPath: "/System/Library/Filters/Reduce File Size.qfilter")),
                  pdf.write(to: scratch, withOptions: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter]) else {
                throw Failure("\(url.lastPathComponent) could not be written")
            }
        }
    }

    // MARK: placing the result

    /// `data` beside `url` under a free name.
    static func keep(_ data: Data, for url: URL, suffix: String, ext: String, onlySmaller: Bool, before: Int? = nil) throws -> Written {
        try place(for: url, suffix: suffix, ext: ext, onlySmaller: onlySmaller, before: before) { scratch in try data.write(to: scratch) }
    }

    /// Writes through `write` to a hidden scratch file in `url`'s folder, then moves it to `<name> <suffix>.<ext>` (or
    /// `… 2`, `… 3`): a move never replaces, so a name taken meanwhile tries the next. The scratch file is always removed.
    /// `before` stands for the original's size when several were read (Merge).
    static func place(for url: URL, suffix: String, ext: String, onlySmaller: Bool, before: Int? = nil, _ write: (URL) throws -> Void) throws -> Written {
        let folder = url.deletingLastPathComponent(), stem = url.deletingPathExtension().lastPathComponent
        let scratch = folder.appending(path: ".\(stem).pilot-\(UUID().uuidString).\(ext)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        do { try write(scratch) } catch let failure as Failure { throw failure } catch {
            throw Failure(FileManager.default.isWritableFile(atPath: folder.path) ? error.localizedDescription
                          : "Pilot isn't allowed to save in \(folder.lastPathComponent)")
        }
        let before = before ?? size(url), after = size(scratch)
        if onlySmaller, after >= before { return Written(original: url, output: nil, before: before, after: after) }
        for _ in 0..<100 {
            let name = freeName(folder: folder, stem: "\(stem) \(suffix)", ext: ext)
            do {
                try FileManager.default.moveItem(at: scratch, to: name)
                return Written(original: url, output: name, before: before, after: after)
            } catch CocoaError.fileWriteFileExists { continue }
        }
        throw Failure("no free name beside \(url.lastPathComponent)")
    }

    /// `stem.ext`, or `stem 2.ext`, `stem 3.ext` when taken, as Finder names a copy.
    public static func freeName(folder: URL, stem: String, ext: String, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        var n = 1
        while true {
            let candidate = folder.appending(path: (n == 1 ? stem : "\(stem) \(n)") + (ext.isEmpty ? "" : "." + ext))
            if !exists(candidate) { return candidate }
            n += 1
        }
    }

    public static func size(_ url: URL) -> Int { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
}
