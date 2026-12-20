import CoreGraphics
import Foundation

/// A canvas (spec canvas, Sven 2026-12-19, after the zoom box's whiteboard: make it a canvas, as SuperCmd has one):
/// one JSON file per canvas in the canvases folder, its marks the capture editor's own (`Mark`), in canvas points with no
/// edge. The file is the truth: a title renamed in Finder is read back as the file's name, and its id stays the same
/// canvas. Ideas from SuperCmd's canvas only, never its code (spec canvas, Decisions).
public struct CanvasFile: Codable, Equatable, Sendable {
    public static let format = "pilot-canvas"
    /// The newest version this build writes and reads; a newer file opens read-only.
    public static let version = 1
    public static let fileExtension = "pilotcanvas"

    public var format: String
    public var version: Int
    public var id: String
    public var title: String
    public var created: Date
    public var edited: Date
    public var style: CanvasStyle
    /// Where the window looked last: its offset and zoom. Nil fits the marks.
    public var view: CanvasViewport?
    public var marks: [Mark]

    public init(id: String = UUID().uuidString, title: String, created: Date, style: CanvasStyle, marks: [Mark] = [], view: CanvasViewport? = nil) {
        format = Self.format
        version = Self.version
        self.id = id
        self.title = title
        self.created = created
        edited = created
        self.style = style
        self.view = view
        self.marks = marks
    }

    /// Whether this build may write it: a file from a newer Pilot opens read-only.
    public var writable: Bool { version <= Self.version }

    /// The marks' bounds in canvas points, nil for an empty canvas.
    public var bounds: CGRect? { Self.bounds(of: marks) }

    public static func bounds(of marks: [Mark]) -> CGRect? {
        let all = marks.map(\.bounds).filter { !$0.isNull && !$0.isInfinite }
        guard let first = all.first else { return nil }
        return all.dropFirst().reduce(first) { $0.union($1) }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func decoded(_ data: Data) throws -> CanvasFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // Its format and version first: a newer Pilot's file may hold kinds this build cannot read.
        let head = try decoder.decode(Head.self, from: data)
        guard head.format == format else { throw CanvasStore.Problem("not a Pilot canvas (format \(head.format))") }
        guard head.version <= version else { throw CanvasStore.Problem(CanvasStore.newer) }
        return try decoder.decode(CanvasFile.self, from: data)
    }

    private struct Head: Decodable { let format: String; let version: Int }
}

/// How a canvas is drawn (spec canvas T6, Sven 2026-12-19: "choose if i want it to be normal whiteboard or like excalidraw
/// or choose a custom always background"). Drawn at render time: switching style keeps every mark, bar its ink (`reinked`).
public struct CanvasStyle: Codable, Equatable, Hashable, Sendable {
    public enum Look: String, Codable, CaseIterable, Sendable {
        /// Clean lines on a white page, the system font: the zoom box's whiteboard.
        case whiteboard
        /// Pilot's own hand-drawn lines and writing on a dark page.
        case sketch
        /// A page of the user's own: a colour, a pattern or a picture, with hand-drawn lines.
        case custom

        public var name: String {
            switch self {
            case .whiteboard: "Whiteboard"
            case .sketch: "Sketch"
            case .custom: "Custom"
            }
        }
    }

    public enum Pattern: String, Codable, CaseIterable, Sendable {
        case none, dots, grid, lines

        public var name: String { rawValue == "none" ? "Plain" : rawValue.capitalized }
    }

    public var look: Look
    /// The page's colour, 0xRRGGBB.
    public var ground: UInt32
    public var pattern: Pattern
    /// A picture as the page: its file's name in the canvases folder's `pictures/`.
    public var picture: String?
    /// Hand-drawn lines and writing (Sketch, and Custom unless turned off).
    public var sketchy: Bool

    public init(look: Look, ground: UInt32, pattern: Pattern = .none, picture: String? = nil, sketchy: Bool) {
        self.look = look
        self.ground = ground
        self.pattern = pattern
        self.picture = picture
        self.sketchy = sketchy
    }

    public static let whiteboard = CanvasStyle(look: .whiteboard, ground: 0xFFFFFF, sketchy: false)
    public static let sketch = CanvasStyle(look: .sketch, ground: 0x121318, sketchy: true)
    /// Custom's first page, before the user picks a colour: a deep blue with dots.
    public static let custom = CanvasStyle(look: .custom, ground: 0x1D2A44, pattern: .dots, sketchy: true)
    /// A new canvas's style until one is kept: Sketch (coordinator pick for Q3, overnight 2026-12-19).
    public static let standard = sketch

    public static func preset(_ look: Look) -> CanvasStyle {
        switch look {
        case .whiteboard: .whiteboard
        case .sketch: .sketch
        case .custom: .custom
        }
    }

    /// Whether the page is dark: the first swatch's ink is light on it, dark on a light one.
    public var dark: Bool {
        let r = Double(ground >> 16 & 0xFF), g = Double(ground >> 8 & 0xFF), b = Double(ground & 0xFF)
        return (0.299 * r + 0.587 * g + 0.114 * b) / 255 < 0.5
    }

    /// The ink that reads on this page.
    /// The ink that reads on the page: the capture editor's last swatch, white or near black.
    public var ink: UInt32 { Self.ink(dark: dark) }
    public static func ink(dark: Bool) -> UInt32 { dark ? 0xFFFFFF : 0x15161A }

    /// A page turned light or dark: what was drawn in the old ink takes the new, or it would vanish on the page.
    public static func reinked(_ marks: [Mark], from old: CanvasStyle, to new: CanvasStyle) -> [Mark] {
        guard old.ink != new.ink else { return marks }
        return marks.map { mark in
            var mark = mark
            if mark.colour == old.ink { mark.colour = new.ink }
            return mark
        }
    }
}

/// The canvases folder (spec canvas T1): every `.pilotcanvas` file in it, with `pictures/` for pictures pasted on a canvas
/// and `.previews/` for the launcher's small pictures. Documents › Pilot Canvases (coordinator pick for Q2, overnight
/// 2026-12-19), and in a test run or under PILOT_STORE a folder in the run's own Pilot folder, so no agent run reads or
/// writes Sven's canvases. Nothing here ever deletes: Move to Trash is the caller's, through the Trash.
public struct CanvasStore: Sendable {
    public struct Problem: LocalizedError, Equatable {
        public let reason: String
        public init(_ reason: String) { self.reason = reason }
        public var errorDescription: String? { reason }
    }

    /// One canvas as the launcher lists it.
    public struct Entry: Equatable, Sendable {
        public let id: String
        public let title: String
        public let url: URL
        public let edited: Date
        public let marks: Int
        /// Why it does not read (a broken or foreign file, one from a newer Pilot): listed, never opened or written.
        public let problem: String?
    }

    static let newer = "made by a newer Pilot: update Pilot to open it"

    public let folder: URL

    public init(folder: URL = CanvasStore.standardFolder) { self.folder = folder }

    /// Documents › Pilot Canvases; a run's own folder in a test run or under PILOT_STORE.
    public static var standardFolder: URL {
        // Named outright only where no user's canvases can be: a test run, a dev build, a store run.
        if let path = ProcessInfo.processInfo.environment["PILOT_CANVAS_FOLDER"], !path.isEmpty, isTestRun || PilotStore.isDevBuild || PilotStore.folder != nil {
            return URL(filePath: path, directoryHint: .isDirectory)
        }
        if isIsolatedTestRun || PilotStore.folder != nil { return PilotFolder.support.appending(path: "Pilot Canvases", directoryHint: .isDirectory) }
        return URL.documentsDirectory.appending(path: "Pilot Canvases", directoryHint: .isDirectory)
    }

    public var pictures: URL { folder.appending(path: "pictures", directoryHint: .isDirectory) }
    public var previews: URL { folder.appending(path: ".previews", directoryHint: .isDirectory) }
    /// The style kept for new canvases ("Use for new canvases"), beside them, so the canvas window's process can keep one
    /// without writing Pilot's own settings.
    public var keptStyleFile: URL { folder.appending(path: ".style.json") }

    public func preview(_ id: String) -> URL { previews.appending(path: "\(Self.safe(id)).png") }

    // MARK: Reading

    /// Every canvas, newest edit first; pins are the caller's to put first.
    public func list() -> [Entry] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
                                                                   options: [.skipsHiddenFiles])) ?? []
        return files.filter { $0.pathExtension == CanvasFile.fileExtension }.map(entry).sorted { $0.edited > $1.edited }
    }

    private func entry(_ url: URL) -> Entry {
        let name = url.deletingPathExtension().lastPathComponent
        do {
            let file = try load(url)
            return Entry(id: file.id, title: name, url: url, edited: file.edited, marks: file.marks.count, problem: nil)
        } catch {
            let changed = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return Entry(id: "file:" + name, title: name, url: url, edited: changed, marks: 0, problem: (error as? Problem)?.reason ?? "does not read")
        }
    }

    public func load(_ url: URL) throws -> CanvasFile {
        var file = try CanvasFile.decoded(Data(contentsOf: url))
        // The file's name is its title: a rename in Finder is a rename.
        file.title = url.deletingPathExtension().lastPathComponent
        return file
    }

    /// A canvas by its id, its title (any case), or the start of its id. An id two files hold (a copy made in Finder, an
    /// iCloud conflict) names neither: each is found by its title.
    public func find(_ word: String) throws -> Entry {
        let all = list()
        let held = all.filter { $0.id == word }
        if held.count > 1 { throw Problem("\(held.count) canvases hold the id \(word) (\(held.map(\.title).joined(separator: ", "))): name one by its title") }
        if let hit = held.first ?? all.first(where: { $0.title.caseInsensitiveCompare(word) == .orderedSame }) { return hit }
        let started = all.filter { $0.id.hasPrefix(word) }
        if started.count == 1 { return started[0] }
        throw Problem(started.isEmpty ? "no canvas \(word); pilot canvas list lists them" : "\(started.count) canvases start with \(word); give more of the id")
    }

    /// The canvas at `url` as listed now: the one asked about, found again after a wait (an Allow) by its file.
    public func entry(at url: URL) -> Entry? {
        let path = url.standardizedFileURL.path
        return list().first { $0.url.standardizedFileURL.path == path }
    }


    // MARK: Writing

    /// A new canvas, named by the date ("19 Dec 26", then "19 Dec 26 2") unless titled, in `style`; written at once.
    @discardableResult
    public func create(title: String? = nil, style: CanvasStyle, now: Date = Date(), marks: [Mark] = []) throws -> (file: CanvasFile, url: URL) {
        try make()
        let taken = Set(list().map { $0.title.lowercased() })
        let name = try title.map { try Self.name($0) }.map { Self.free($0, taken: taken) } ?? Self.dateTitle(now, taken: taken)
        let file = CanvasFile(title: name, created: now, style: style, marks: marks)
        let url = folder.appending(path: "\(name).\(CanvasFile.fileExtension)")
        try write(file, to: url, replacing: false)
        return (file, url)
    }

    /// Writes `file` at `url` whole, atomically. A file from a newer Pilot is never written.
    public func save(_ file: CanvasFile, to url: URL) throws {
        guard file.writable else { throw Problem("\(file.title) was made by a newer Pilot and opens read-only") }
        try write(file, to: url, replacing: true)
    }

    private func write(_ file: CanvasFile, to url: URL, replacing: Bool) throws {
        try make()
        guard url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path else {
            throw Problem("a canvas is written only in \(folder.path(percentEncoded: false))")
        }
        if !replacing, FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) { throw Problem("\(url.lastPathComponent) already exists") }
        try file.encoded().write(to: url, options: .atomic)
    }

    /// Renames the canvas's file (its title is its name); the new name's URL.
    @discardableResult
    public func rename(_ entry: Entry, to title: String) throws -> URL {
        guard entry.problem == nil else { throw Problem("\(entry.title) \(entry.problem!)") }
        let name = try Self.name(title)
        if name == entry.title { return entry.url }
        let to = folder.appending(path: "\(name).\(CanvasFile.fileExtension)")
        // A case-only change is the same file on this disk.
        if name.lowercased() != entry.title.lowercased(), FileManager.default.fileExists(atPath: to.path(percentEncoded: false)) {
            throw Problem("a canvas named \(name) already exists")
        }
        var file = try load(entry.url)
        file.title = name
        file.edited = Date()
        try FileManager.default.moveItem(at: entry.url, to: to)
        try save(file, to: to)
        return to
    }

    /// A copy named "<title> Copy" (then "Copy 2"), with a new id; its preview copied too.
    @discardableResult
    public func duplicate(_ entry: Entry, now: Date = Date()) throws -> (file: CanvasFile, url: URL) {
        guard entry.problem == nil else { throw Problem("\(entry.title) \(entry.problem!)") }
        let original = try load(entry.url)
        let taken = Set(list().map { $0.title.lowercased() })
        let name = Self.free("\(entry.title) Copy", taken: taken)
        let copy = CanvasFile(title: name, created: now, style: original.style, marks: original.marks, view: original.view)
        let url = folder.appending(path: "\(name).\(CanvasFile.fileExtension)")
        try write(copy, to: url, replacing: false)
        try? FileManager.default.copyItem(at: preview(original.id), to: preview(copy.id))
        return (copy, url)
    }

    /// The style kept for new canvases, or Sketch.
    public func keptStyle() -> CanvasStyle {
        guard let data = try? Data(contentsOf: keptStyleFile), let style = try? JSONDecoder().decode(CanvasStyle.self, from: data) else { return .standard }
        return style
    }

    public func keep(_ style: CanvasStyle) throws {
        try make()
        try JSONEncoder().encode(style).write(to: keptStyleFile, options: .atomic)
    }

    public func make() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: Names

    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// "19 Dec 26", then "19 Dec 26 2", "19 Dec 26 3", past the titles taken (lowercased).
    public static func dateTitle(_ date: Date, taken: Set<String>, calendar: Calendar = .current) -> String {
        let d = calendar.dateComponents([.day, .month, .year], from: date)
        let base = String(format: "%02d %@ %02d", d.day ?? 1, months[(d.month ?? 1) - 1], (d.year ?? 2000) % 100)
        return free(base, taken: taken)
    }

    /// `base`, or `base 2`, `base 3`… past the titles taken.
    static func free(_ base: String, taken: Set<String>) -> String {
        guard taken.contains(base.lowercased()) else { return base }
        var n = 2
        while taken.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }

    /// A title as a file name: trimmed, no slash or colon, never hidden, never a path out of the folder.
    public static func name(_ title: String) throws -> String {
        var name = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .components(separatedBy: .newlines).joined(separator: " ")
        // Dots and spaces together until neither leads: ". .Plan" is "Plan", never a hidden file.
        while let c = name.first, c == "." || c.isWhitespace { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw Problem("a canvas needs a name") }
        // A file name holds 255 bytes; the extension takes 12 of them.
        while name.utf8.count > 200 { name.removeLast() }
        return name
    }

    /// An id as a file name: letters, digits and dashes only.
    static func safe(_ id: String) -> String { String(id.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" }.map(Character.init)) }
}
