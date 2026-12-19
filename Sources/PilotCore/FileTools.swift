import Foundation
import UniformTypeIdentifiers

/// What a file ring is for (spec better-rings): one ring per kind of file held, and Any file for a mix or anything else.
/// Read from the files' names and whether each is a folder, never their contents.
public enum FileRingKind: String, CaseIterable, Sendable {
    case images, pdfs, video, audio, text, folders, any

    public var title: String {
        switch self {
        case .images: "Images"
        case .pdfs: "PDFs"
        case .video: "Video"
        case .audio: "Audio"
        case .text: "Text"
        case .folders: "Folders"
        case .any: "Any file"
        }
    }

    public var symbol: String {
        switch self {
        case .images: "photo"
        case .pdfs: "doc.richtext"
        case .video: "film"
        case .audio: "waveform"
        case .text: "doc.plaintext"
        case .folders: "folder"
        case .any: "doc"
        }
    }

    /// One file's kind: a folder by `isFolder`, the rest by the type its extension names.
    public static func of(_ url: URL, isFolder: Bool) -> FileRingKind {
        if isFolder { return .folders }
        guard let type = UTType(filenameExtension: url.pathExtension) else { return .any }
        if type.conforms(to: .pdf) { return .pdfs }
        if type.conforms(to: .image) { return .images }
        if type.conforms(to: .movie) { return .video }
        if type.conforms(to: .audio) { return .audio }
        return type.conforms(to: .plainText) ? .text : .any
    }

    /// The ring a pick opens: its one kind, or Any file for a mix.
    public static func ring(for kinds: [FileRingKind]) -> FileRingKind {
        guard let first = kinds.first, kinds.allSatisfy({ $0 == first }) else { return .any }
        return first
    }
}

/// What a file ring's wedge runs (spec better-rings): `file.<tool>`, with an argument after a colon where one is needed
/// (`file.convert:jpg`, `file.compress:medium`). Each says which files it takes; a wedge whose tool does not take what is
/// held is dimmed and runs nothing, never moved, so a flick learned once stays right.
public struct FileTool: Equatable, Sendable {
    public let id: String
    public let title: String
    public let symbol: String
    /// The kinds it takes, every file one of them; nil for any.
    let kinds: Set<FileRingKind>?
    /// How many files at least, and at most (nil: no limit).
    let least: Int, most: Int?
    /// A kind at least one of the files must be (Merge PDFs takes pictures as pages, with a PDF among them).
    public let needs: FileRingKind?
    /// It writes a new file beside the original (`pilot files run` runs only these).
    public let writes: Bool

    init(_ id: String, _ title: String, _ symbol: String, kinds: Set<FileRingKind>? = nil, least: Int = 1, most: Int? = nil,
         needs: FileRingKind? = nil, writes: Bool = false) {
        self.id = FileTools.prefix + id; self.title = title; self.symbol = symbol
        self.kinds = kinds; self.least = least; self.most = most; self.needs = needs; self.writes = writes
    }

    /// Whether it runs on files of `kinds`, one entry a file.
    public func takes(_ kinds: [FileRingKind]) -> Bool {
        guard kinds.count >= least, most.map({ kinds.count <= $0 }) ?? true else { return false }
        if let own = self.kinds, !kinds.allSatisfy(own.contains) { return false }
        return needs.map(kinds.contains) ?? true
    }
}

/// Every file tool, and the file rings Pilot ships (spec better-rings, Decisions › Defaults).
public enum FileTools {
    public static let prefix = "file."
    /// All actions: today's File actions list at the pointer for the same files; south on every default file ring.
    public static let all = "file.all"

    /// Compress's three sizes (Q3): JPEG and HEIC re-encoded at these qualities.
    public enum Size: String, CaseIterable, Sendable {
        case small, medium, large
        public var title: String { rawValue.capitalized }
        public var quality: Double {
            switch self {
            case .small: 0.45
            case .medium: 0.65
            case .large: 0.82
            }
        }
    }

    private static let notFolders: Set<FileRingKind> = Set(FileRingKind.allCases).subtracting([.folders])

    public static let catalogue: [FileTool] = [
        FileTool("all", "All actions", "list.bullet"),
        FileTool("open", "Open", "doc"),
        FileTool("openWith", "Open With…", "arrow.up.forward.app", kinds: notFolders),
        FileTool("quickLook", "Quick Look", "eye", most: 1),
        FileTool("preview", "Show preview", "doc.text.magnifyingglass", kinds: notFolders, most: 1),
        FileTool("askAI", "Ask AI", "sparkles", kinds: notFolders, most: 1),
        FileTool("readAloud", "Read aloud", "text.bubble", kinds: [.text], most: 1),
        FileTool("markUp", "Mark up", "pencil.tip.crop.circle", kinds: [.images], most: 1),
        FileTool("resize", "Resize", "arrow.down.right.and.arrow.up.left", kinds: [.images]),
        FileTool("readQR", "Read QR code", "qrcode.viewfinder", kinds: [.images], most: 1),
        FileTool("folderDesign", "Folder design", "folder.badge.gearshape", kinds: [.folders]),
        FileTool("changeIcon", "Change icon", "photo", most: 1),
        FileTool("copyPath", "Copy path", "doc.on.doc"),
        FileTool("copyFile", "Copy to clipboard", "doc.on.clipboard"),
        FileTool("reveal", "Show in Finder", "folder"),
        FileTool("trash", "Move to Trash", "trash", most: 1),
        FileTool("send", "Send to an app", "paperplane"),
        FileTool("buffer", "Add to the file buffer", "tray.and.arrow.down"),
        FileTool("airdrop", "AirDrop", "airplayaudio"),
        FileTool("metadata", "Remove metadata", "location.slash", kinds: [.images, .pdfs], writes: true),
        FileTool("merge", "Merge PDFs", "doc.on.doc.fill", kinds: [.pdfs, .images], least: 2, needs: .pdfs, writes: true),
        FileTool("compress-pdf", "Compress", "arrow.down.right.and.arrow.up.left.circle", kinds: [.pdfs], writes: true),
    ] + Size.allCases.map { FileTool("compress:\($0.rawValue)", $0.title, "arrow.down.right.and.arrow.up.left.circle", kinds: [.images], writes: true) }
      + ConvertFormat.allCases.map { FileTool("convert:\($0.rawValue)", "To \($0.title)", "arrow.triangle.2.circlepath", kinds: convertKinds($0)) }

    /// The kinds whose files Convert can turn into `format`; Any file too, as a document has no ring of its own.
    private static func convertKinds(_ format: ConvertFormat) -> Set<FileRingKind> {
        let from: [(FileRingKind, Convert.Kind)] = [(.images, .image), (.pdfs, .pdf), (.video, .video), (.audio, .audio), (.text, .document)]
        return Set(from.filter { Convert.formats($0.1).contains(format) }.map(\.0) + [.any])
    }

    /// Whether `id` runs on `urls`, whose kinds are `kinds`: the tool's own rule, and for Convert each file's format by
    /// its name, as Convert reads it.
    public static func takes(_ id: String, _ urls: [URL], kinds: [FileRingKind]) -> Bool {
        guard let tool = tool(id), tool.takes(kinds) else { return false }
        if compressSize(id) != nil { return urls.allSatisfy(FileToolWork.compressible) }
        guard let format = convertFormat(id) else { return true }
        // Convert's own rule, as its list offers it: a format every file can become, less one they are all in already.
        return Converter(tools: [:]).options(for: urls).contains { $0.format == format }
    }

    /// The file tools on `rings`' wedges, groups' too, that do not take `urls`: dimmed, and run nothing (RingSession.dims).
    public static func dims(_ rings: [Ring], _ urls: [URL], kinds: [FileRingKind]) -> Set<String> {
        func ids(_ slices: [RingSlice?]) -> [String] { slices.flatMap { s in s.map { $0.action.map { [$0] } ?? ids($0.slices ?? []) } ?? [] } }
        return Set(rings.flatMap { ids($0.slices) }.filter { !takes($0, urls, kinds: kinds) })
    }

    private static let byID = Dictionary(catalogue.map { ($0.id, $0) }) { first, _ in first }

    public static func tool(_ id: String) -> FileTool? { byID[id] }

    public static func isFileTool(_ id: String) -> Bool { id.hasPrefix(prefix) }

    /// The format a `file.convert:<format>` id converts to.
    public static func convertFormat(_ id: String) -> ConvertFormat? { argument(id, of: "convert").flatMap(ConvertFormat.init(rawValue:)) }

    public static func compressSize(_ id: String) -> Size? { argument(id, of: "compress").flatMap(Size.init(rawValue:)) }

    /// The part after `file.<tool>:`, nil for another tool.
    private static func argument(_ id: String, of tool: String) -> String? {
        let head = prefix + tool + ":"
        return id.hasPrefix(head) ? String(id.dropFirst(head.count)) : nil
    }

    /// The tools a wedge of `kind`'s ring may hold: each one that takes one file of that kind or several.
    public static func offered(for kind: FileRingKind) -> [FileTool] {
        guard kind != .any else { return catalogue }
        return catalogue.filter { $0.takes([kind]) || $0.takes([kind, kind]) }
    }

    // MARK: the default rings

    private static func w(_ tool: String, label: String? = nil) -> RingSlice { RingSlice(prefix + tool, label: label) }
    private static func convert(_ formats: [ConvertFormat]) -> RingSlice {
        .group("Convert", formats.map { RingSlice(prefix + "convert:\($0.rawValue)") })
    }

    /// North first, clockwise; south (place 4) is All actions on each. Move to Trash is on none: a flick never trashes (Q6).
    public static func standard(_ kind: FileRingKind) -> Ring {
        let slices: [RingSlice?] = switch kind {
        case .images: [w("quickLook"), .group("Compress", Size.allCases.map { w("compress:\($0.rawValue)") }),
                       convert([.png, .jpg, .heic, .webp, .pdf]), w("metadata"), w("all"), w("airdrop"), w("markUp"), w("resize")]
        case .pdfs: [w("quickLook"), w("compress-pdf"), w("merge"), convert([.png, .jpg, .txt, .rtf, .docx, .html]), w("all"), w("airdrop"),
                     w("askAI"), w("metadata")]
        case .video: [w("quickLook"), w("convert:mp4"), w("convert:gif"), w("convert:m4a"), w("all"), w("airdrop"), w("copyFile"), w("reveal")]
        case .audio: [w("quickLook"), w("convert:m4a"), w("convert:mp3"), w("copyFile"), w("all"), w("airdrop"), w("reveal"), w("copyPath")]
        case .text: [w("quickLook"), w("readAloud"), w("askAI"), w("preview"), w("all"), w("airdrop"), w("copyFile"), w("copyPath")]
        case .folders: [w("open"), w("folderDesign"), w("changeIcon"), w("buffer"), w("all"), w("airdrop"), w("copyPath"), w("reveal")]
        case .any: [w("quickLook"), w("openWith"), w("send"), w("buffer"), w("all"), w("airdrop"), w("copyFile"), w("reveal")]
        }
        return Ring(id: kind == .any ? "any-file" : kind.rawValue, name: kind.title, files: kind, slices: slices)
    }

    /// `kind`'s ring with Pilot's wedges, on `id` (the ring's own, which an upgrade may have changed).
    public static func standard(_ kind: FileRingKind, id: String) -> Ring {
        var ring = standard(kind)
        ring.id = id
        return ring
    }

    public static let rings = FileRingKind.allCases.map(standard)
}
