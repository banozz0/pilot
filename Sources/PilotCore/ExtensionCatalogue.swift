import CryptoKit
import Foundation
import OSLog
import Synchronization

private let catalogueLog = Logger(subsystem: "dev.banozz.pilot", category: "catalogue")

/// Pilot's catalogue (2026-10-10, ADR 0010; public-repo spec T20): `catalogue/index.json` in banozz0/pilot, made by its
/// `catalogue/scripts/build-index.py`, lists each extension with its version, words, commands, what it says it touches
/// and every file with its size and sha256, and each theme pack with its palette, its files and their digest. Pilot reads
/// it only while the person looks at it (the Extensions page's one list, Q601, the menu's Extension catalogue, or
/// Refresh), never at launch or in the background, and installs an entry's files only when each one hashes as listed
/// (ExtensionInstaller, ThemeInstaller). Widgets (Q512, 2026-12-07) are a third list, `widgets`, under schema 2: a Pilot
/// that reads schema 2 without them (1.4.5) skips the key, so its extensions and themes are what they were.
public enum ExtensionCatalogue {
    /// The repo, and the folder in it the catalogue is: every path a Source fetches is inside `root`.
    public static let repo = "banozz0/pilot", root = "catalogue", indexPath = "index.json"
    /// The branch it is read from: main, or in a test build (`PILOT_DEV=1 Scripts/build-app.sh`) the pushed branch it was
    /// built from, Info.plist's PilotCatalogueBranch, so that build lists its own branch's entries (Sven, 2026-11-21). A
    /// release build has no such key and reads main. The sandbox host sets it from PILOT_SANDBOX_INFO's.
    nonisolated(unsafe) public static var branch = branch(info: Bundle.main.infoDictionary)
    /// Where a person finds the catalogue on the web, as a question names it.
    public static var home: String { "github.com/\(repo)/tree/\(branch)/\(root)" }

    /// Info.plist's PilotCatalogueBranch when it is a plain branch name, else main.
    public static func branch(info: [String: Any]?) -> String {
        guard let name = info?["PilotCatalogueBranch"] as? String, !name.isEmpty, !name.contains(".."), !name.hasPrefix("/"),
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_./".contains($0)) }) else { return "main" }
        return name
    }
    /// The index format this Pilot reads: 2 lists themes beside the extensions.
    public static let schema = 2
    /// The most the index, one file and one extension may weigh, and the most files an extension may hold.
    public static let indexLimit = 1_000_000, fileLimit = 2_000_000, extensionLimit = 10_000_000, mostFiles = 200
    /// A theme pack's, as catalogue/scripts/check.py's THEME_LIMITS: one file, the pack, and its files.
    public static let themeFileLimit = 8 * 1024 * 1024, themeLimit = 40 * 1024 * 1024, themeMostFiles = 300
    /// How long an index read is kept in memory before the next look reads it again.
    public static let keptFor: TimeInterval = 600

    /// One extension the catalogue offers.
    public struct Entry: Equatable, Sendable, Identifiable {
        public let id: String, title: String, icon: String?, version: String, description: String
        /// One or two concrete uses, said under its words (story 158).
        public let examples: [String]
        /// The tools its programs need ("python3"), said on its card.
        public let requires: [String]
        /// Its commands a person sees; hidden ones are not listed.
        public let commands: [Command]
        public let permissions: Extension.Permissions
        public let files: [File]

        public init(id: String, title: String, icon: String? = nil, version: String, description: String, examples: [String] = [],
                    requires: [String] = [], commands: [Command] = [], permissions: Extension.Permissions = .init(), files: [File]) {
            self.id = id; self.title = title; self.icon = icon; self.version = version; self.description = description
            self.examples = examples
            self.requires = requires; self.commands = commands; self.permissions = permissions; self.files = files
        }

        /// What every file weighs together.
        public var size: Int { files.reduce(0) { $0 + $1.size } }
    }

    public struct Command: Equatable, Sendable {
        public let name: String, title: String, mode: Extension.Mode
        public init(name: String, title: String, mode: Extension.Mode) { self.name = name; self.title = title; self.mode = mode }
    }

    /// A file of an entry: its path inside `extensions/<id>/` in the repo, its sha256 in lowercase hex, its size and
    /// whether it is a program (installed 0755, else 0644).
    public struct File: Equatable, Sendable {
        public let path: String, sha256: String, size: Int, executable: Bool
        public init(path: String, sha256: String, size: Int, executable: Bool = false) {
            self.path = path; self.sha256 = sha256; self.size = size; self.executable = executable
        }
    }

    /// One theme pack the catalogue offers (schema 2): what its card shows before anything is fetched, every file in
    /// `themes/<id>/`, and `digest`, the sha256 of its file list, which an installed copy is compared with, since a pack's
    /// manifest has no version.
    public struct Theme: Equatable, Sendable, Identifiable {
        public let id: String, title: String, dark: Bool, styles: [String], palette: [String: String], preview: String?
        public let digest: String, files: [File]
        /// Who made it, a GitHub handle from its PROVENANCE.md's `Pack by: @handle` line (build-index.py); nil for Pilot's
        /// own (T22: the gallery's From others).
        public var author: String? = nil
        /// Every file in one, a release asset GitHub counts (speed spec T36): a Get asks for it beside the files.
        public var archive: Archive? = nil

        /// A pack's archive on the `theme-packs` release, as publish-packs.py uploaded it: `<id>-<digest 12>.tar`.
        public struct Archive: Equatable, Sendable {
            public let name: String, size: Int, sha256: String
            public init(name: String, size: Int, sha256: String) { self.name = name; self.size = size; self.sha256 = sha256 }
        }

        public var size: Int { files.reduce(0) { $0 + $1.size } }

        /// The one file its card shows: its preview, else its first wide wallpaper, else its first picture.
        public var picture: File? {
            let pictures = files.filter { $0.path != "manifest.json" && $0.path != "PROVENANCE.md" }
            return preview.flatMap { p in pictures.first { $0.path == p } }
                ?? pictures.first { $0.path.hasPrefix("wallpapers/") && !Self.tall($0.path) } ?? pictures.first
        }

        /// Whether a picture's name says it is tall, as the catalogue names them (build-index.py's archive order too).
        static func tall(_ path: String) -> Bool { path.contains("-tall") }

        /// The wallpapers a plan picks first, fetched before the rest (speed spec T34): in the order the plan takes them
        /// (`WallpaperCycle.ordered`, by name or shuffled by `seed` on each picture's path in `folder`, where the copy
        /// lands), for each screen shape asked the first of that shape, a tall one's name saying so as none is here yet to
        /// read, else the first; the first when no shape is asked (shapes not fitted: every screen takes it).
        public func firstPictures(for shapes: Set<WallpaperCycle.Shape>, order: WallpaperCycle.Order = .name, seed: UInt64 = 0, in folder: URL) -> Set<String> {
            let named = WallpaperCycle.sortedByName(files.map(\.path).filter { $0.hasPrefix("wallpapers/") && WallpaperCycle.isImage(URL(filePath: $0)) }
                .map { folder.appending(path: $0) })
            let wallpapers = WallpaperCycle.ordered(named, order: order, seed: seed).map { String($0.path.dropFirst(folder.path.count + 1)) }
            let picked = shapes.compactMap { shape in wallpapers.first { Self.tall($0) == (shape == .portrait) } ?? wallpapers.first }
            return Set(picked.isEmpty ? Array(wallpapers.prefix(1)) : picked)
        }
    }

    /// One widget the catalogue offers (Q512): what its card shows before anything is fetched, read from its widget.json
    /// by build-index.py, and every file in `widgets/<id>/`. Installed, it arrives locked (ADR 0016): the files the index
    /// pins are checked again as a widget, and nothing runs until the person trusts it.
    public struct WidgetEntry: Equatable, Sendable, Identifiable {
        public let id: String, title: String, icon: String?, version: String, description: String
        /// "blocks" or "html".
        public let draw: String
        /// Whether its data is a command it runs (every `every` seconds), and the readings it shows.
        public let runs: Bool, every: Int?, readings: [String]
        public let hosts: [String], settings: [String], files: [File]

        public init(id: String, title: String, icon: String? = nil, version: String, description: String, draw: String = "blocks",
                    runs: Bool = false, every: Int? = nil, readings: [String] = [], hosts: [String] = [], settings: [String] = [], files: [File]) {
            self.id = id; self.title = title; self.icon = icon; self.version = version; self.description = description; self.draw = draw
            self.runs = runs; self.every = every; self.readings = readings; self.hosts = hosts; self.settings = settings; self.files = files
        }

        public var size: Int { files.reduce(0) { $0 + $1.size } }

        /// What its card says it does: "Runs a program every 10 min", "Shows cpu, memory", "Shows a page, reaching a.com".
        public var does: String {
            var parts: [String] = []
            if runs { parts.append("Runs its program" + (every.map { " every \(Self.interval($0))" } ?? "")) }
            if !readings.isEmpty { parts.append("Shows \(spokenList(readings))") }
            if draw == "html" { parts.append("Draws its own page") }
            if !hosts.isEmpty { parts.append("Reaches \(spokenList(hosts))") }
            return parts.isEmpty ? "Runs nothing" : parts.joined(separator: "; ")
        }

        /// "30 s", "10 min", "2 h".
        static func interval(_ seconds: Int) -> String {
            seconds < 60 ? "\(seconds) s" : seconds < 3600 ? "\(seconds / 60) min" : "\(seconds / 3600) h"
        }
    }

    /// What the catalogue holds: its extensions, themes and widgets by title, and the entries Pilot left out, each with why
    /// (in the log only).
    public struct Index: Equatable, Sendable {
        public let entries: [Entry], themes: [Theme], widgets: [WidgetEntry], skipped: [Skipped]
        public init(entries: [Entry], themes: [Theme] = [], widgets: [WidgetEntry] = [], skipped: [Skipped] = []) {
            self.entries = entries; self.themes = themes; self.widgets = widgets; self.skipped = skipped
        }

        public func entry(_ id: String) -> Entry? { entries.first { $0.id == id } }
        public func theme(_ id: String) -> Theme? { themes.first { $0.id == id } }
        public func widget(_ id: String) -> WidgetEntry? { widgets.first { $0.id == id } }
    }

    public struct Skipped: Equatable, Sendable {
        public let id: String, reason: String
        public init(id: String, reason: String) { self.id = id; self.reason = reason }
    }

    /// Why the catalogue or an install could not go on, in words the page and the HUD show.
    public enum Problem: Error, Equatable, Sendable {
        case unreachable(String), tooBig(path: String, limit: Int), unreadable(String), newerSchema(Int)
        case mismatch(path: String), notAnExtension(String), wrongID(found: String, expected: String), folderTaken(id: String, why: String)
        case notInstalled(String), notListed(String), failed(String)
        case notATheme(String), themeTaken(id: String, why: String), themeNotListed(String)
        case widgetNotListed(String)

        public var reason: String {
            switch self {
            case .unreachable(let why): "Pilot's catalogue could not be reached: \(why)."
            case .tooBig(let path, let limit): "\(path) is larger than \(ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file)), so Pilot didn't download it."
            case .unreadable(let why): "Pilot can't read the catalogue: \(why)."
            case .newerSchema(let n): "The catalogue needs a newer Pilot (format \(n)). Update Pilot first."
            case .mismatch(let path): "\(path) is not the file the catalogue lists, so nothing was installed."
            case .notAnExtension(let why): "The download is not an extension (\(why)), so nothing was installed."
            case .wrongID(let found, let expected): "The download is the extension \"\(found)\", not \"\(expected)\", so nothing was installed."
            case .folderTaken(let id, let why): "Extensions already has a folder named \(id) that \(why). Move it away first."
            case .notInstalled(let id): "You have no extension named \(id)."
            case .notListed(let id): "The catalogue has no extension named \(id)."
            case .failed(let why): why
            case .notATheme(let why): "The download is not a theme that Pilot can use (\(why)), so nothing was installed."
            case .themeTaken(let id, let why): "Pilot already has a theme pack \(id) \(why), so nothing was installed."
            case .themeNotListed(let id): "The catalogue has no theme named \(id)."
            case .widgetNotListed(let id): "The catalogue has no widget named \(id)."
            }
        }

        /// What `error` says to the person: a Problem's reason, else its own description.
        public static func reason(_ error: any Error) -> String { (error as? Problem)?.reason ?? error.localizedDescription }
    }

    // MARK: Reading the index

    private struct Raw: Decodable {
        let schema: Int
        let extensions: [Lenient<Line>]
        /// Schema 2's; a schema 1 index has none.
        let themes: [Lenient<ThemeLine>]?
        /// Schema 2's since Q512; an index from before has none, and a Pilot from before skips the key.
        let widgets: [Lenient<WidgetLine>]?
    }

    /// An entry that may not decode: a newer or broken one is skipped, never the whole catalogue.
    private struct Lenient<Read: Decodable>: Decodable {
        let line: Read?, id: String, why: String?

        private struct Named: Decodable { let id: String? }

        init(from decoder: any Decoder) throws {
            id = (try? Named(from: decoder))?.id ?? "?"
            do { line = try Read(from: decoder); why = nil } catch { line = nil; why = describe(error) }
        }
    }

    private static func describe(_ error: any Error) -> String {
        switch error as? DecodingError {
        case .keyNotFound(let key, _)?: "\(key.stringValue) is missing"
        case .typeMismatch(_, let c)?, .valueNotFound(_, let c)?: "\(field(c.codingPath)) has the wrong type"
        default: "does not read"
        }
    }

    /// A field's name inside its entry ("files.size"), the index's own key and the array places left out.
    private static func field(_ path: [any CodingKey]) -> String {
        let names = path.filter { $0.intValue == nil }.map(\.stringValue)
        return (["extensions", "themes", "widgets"].contains(names.first) && names.count > 1 ? names.dropFirst() : names[...]).joined(separator: ".")
    }

    /// What an entry says, checked by `entry(_:)`.
    private struct Line: Decodable {
        struct Command: Decodable { let name: String, title: String, mode: String }
        struct File: Decodable { let path: String, sha256: String, size: Int, executable: Bool? }
        let id: String, title: String, icon: String?, version: String, description: String?, requires: [String]?
        let commands: [Command]?, permissions: Extension.Permissions?, files: [File]
        /// Any JSON, so a wrong type shows no examples rather than skipping the entry.
        let examples: JSONValue?
    }

    /// What a theme entry says, checked by `theme(_:)`.
    private struct ThemeLine: Decodable {
        let id: String, title: String, dark: Bool, styles: [String]?, palette: [String: String]?, preview: String?, digest: String
        let files: [Line.File]
        let author: String?
        let archive: ArchiveLine?
        struct ArchiveLine: Decodable { let name: String, size: Int, sha256: String }
    }

    /// What a widget entry says, checked by `widget(_:)`.
    private struct WidgetLine: Decodable {
        struct Data: Decodable { let command: Bool?, every: Int?, reading: [String]? }
        let id: String, title: String, icon: String?, version: String, description: String?, draw: String?, data: Data?
        let hosts: [String]?, settings: [String]?, files: [Line.File]
    }

    /// The index `data` holds: entries whose id, version or files break a rule are skipped with why, and of two with one
    /// id the first is kept. Throws when it is too large, not JSON or in a newer format.
    public static func index(_ data: Data) throws -> Index {
        guard data.count <= indexLimit else { throw Problem.tooBig(path: indexPath, limit: indexLimit) }
        let raw: Raw
        do { raw = try JSONDecoder().decode(Raw.self, from: data) } catch { throw Problem.unreadable(describe(error)) }
        guard raw.schema <= schema else { throw Problem.newerSchema(raw.schema) }
        var skipped: [Skipped] = []
        /// Each kind's entries that hold every rule, the first of two with one id kept.
        func kept<Read, Made: Identifiable>(_ items: [Lenient<Read>], _ make: (Read) throws -> Made) -> [Made] where Made.ID == String {
            var made: [Made] = [], ids = Set<String>()
            for item in items {
                do {
                    guard let line = item.line else { throw Problem.failed(item.why ?? "does not read") }
                    let entry = try make(line)
                    guard ids.insert(entry.id).inserted else { throw Problem.failed("listed twice") }
                    made.append(entry)
                } catch {
                    skipped.append(Skipped(id: item.id, reason: (error as? Problem)?.reason ?? "\(error)"))
                }
            }
            return made
        }
        let entries = kept(raw.extensions, entry), themes = kept(raw.themes ?? [], theme), widgets = kept(raw.widgets ?? [], widget)
        return Index(entries: entries.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending },
                     themes: themes.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending },
                     widgets: widgets.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }, skipped: skipped)
    }

    /// `line` as an entry once every rule holds: an extension name for its id, a dotted version, at most 200 files
    /// with an extension.json among them, each a safe path with a sha256 and a size under the limits.
    private static func entry(_ line: Line) throws -> Entry {
        func no(_ why: String) -> Problem { .failed(why) }
        guard Extension.isName(line.id) else { throw no("id must be lowercase letters, digits and hyphens") }
        guard Version(line.version) != nil else { throw no("version \"\(line.version)\" is not like 1.2.0") }
        let files = try checked(line.files, most: mostFiles, manifest: Extension.manifestName,
                                file: (fileLimit, "\(fileLimit / 1_000_000) MB a file"), total: (extensionLimit, "\(extensionLimit / 1_000_000) MB an extension"))
        let commands = (line.commands ?? []).compactMap { c in Extension.Mode(rawValue: c.mode).map { Command(name: c.name, title: c.title, mode: $0) } }
        return Entry(id: line.id, title: line.title, icon: line.icon.flatMap { ScriptCommand.isEmoji($0) ? $0 : nil }, version: line.version,
                     description: line.description ?? "", examples: Extension.examples(line.examples), requires: line.requires ?? [], commands: commands,
                     permissions: line.permissions ?? .init(), files: files)
    }

    /// `line` as a theme once every rule holds: a pack id, a title, 1 to 300 files with a manifest.json among them, each a
    /// safe path with a sha256 and a size under the theme limits, and a digest that is its files' own.
    private static func theme(_ line: ThemeLine) throws -> Theme {
        func no(_ why: String) -> Problem { .failed(why) }
        guard ThemePack.validID(line.id) else { throw no("id must be lowercase letters, digits and hyphens") }
        guard !line.title.isEmpty else { throw no("it has no title") }
        // A theme's files are data: none is installed as a program.
        let files = try checked(line.files, most: themeMostFiles, manifest: "manifest.json", file: (themeFileLimit, "\(themeFileLimit >> 20) MB a theme's file"),
                                total: (themeLimit, "\(themeLimit >> 20) MB a theme")).map { File(path: $0.path, sha256: $0.sha256, size: $0.size) }
        guard line.digest == digest(files) else { throw no("its digest is not its files'") }
        guard line.author.map(isHandle) ?? true else { throw no("author must be a GitHub handle") }
        // An archive that is not this version's costs the pack its archive, never the pack: its files come one by one.
        let archive = line.archive.flatMap { a in
            a.name == "\(line.id)-\(line.digest.prefix(12)).tar" && a.size > 0 && a.size <= themeLimit + 1024 * (files.count + 1)
                && a.sha256.wholeMatch(of: /[0-9a-f]{64}/) != nil ? Theme.Archive(name: a.name, size: a.size, sha256: a.sha256) : nil
        }
        return Theme(id: line.id, title: line.title, dark: line.dark, styles: line.styles ?? [], palette: line.palette ?? [:],
                     preview: line.preview, digest: line.digest, files: files, author: line.author, archive: archive)
    }

    /// `line` as a widget once every rule holds: a widget id, never one of Pilot's own (`pilot-`, `desk-`), a dotted
    /// version, 1 to 200 files with a widget.json among them, each a safe path with a sha256 and a size under the
    /// gallery's limits (Widget.fileLimit, widgetLimit, mostFiles).
    private static func widget(_ line: WidgetLine) throws -> WidgetEntry {
        func no(_ why: String) -> Problem { .failed(why) }
        guard Widget.isID(line.id), !Widget.isPilotsOwn(line.id) else {
            throw no("id must be lowercase letters and digits joined by single hyphens, not one of Pilot's own")
        }
        guard !line.title.isEmpty else { throw no("it has no title") }
        guard Version(line.version) != nil else { throw no("version \"\(line.version)\" is not like 1.2.0") }
        let files = try checked(line.files, most: Widget.mostFiles, manifest: Widget.manifestName,
                                file: (Widget.fileLimit, "\(Widget.fileLimit / 1_000_000) MB a file"), total: (Widget.widgetLimit, "\(Widget.widgetLimit / 1_000_000) MB a widget"))
        return WidgetEntry(id: line.id, title: line.title, icon: line.icon.flatMap { ScriptCommand.isEmoji($0) ? $0 : nil }, version: line.version,
                           description: line.description ?? "", draw: line.draw == "html" ? "html" : "blocks", runs: line.data?.command == true,
                           every: line.data?.every, readings: line.data?.reading ?? [], hosts: line.hosts ?? [], settings: line.settings ?? [], files: files)
    }

    /// An entry's file list once each file is a safe path, listed once, with a sha256 and a size under `file`'s limit,
    /// 1 to `most` of them with `manifest` among them and `total`'s limit in all; each limit with the words its refusal says.
    private static func checked(_ lines: [Line.File], most: Int, manifest: String, file: (Int, String), total: (Int, String)) throws -> [File] {
        func no(_ why: String) -> Problem { .failed(why) }
        guard !lines.isEmpty, lines.count <= most else { throw no("it must have 1 to \(most) files") }
        var paths = Set<String>(), sum = 0
        let files = try lines.map { f in
            guard isSafe(f.path) else { throw no("file path \"\(f.path)\" leaves its folder") }
            guard paths.insert(f.path).inserted else { throw no("\(f.path) is listed twice") }
            guard f.sha256.wholeMatch(of: /[0-9a-f]{64}/) != nil else { throw no("\(f.path) has no sha256") }
            guard (0...file.0).contains(f.size) else { throw no("\(f.path) is larger than the \(file.1) may be") }
            sum += f.size
            return File(path: f.path, sha256: f.sha256, size: f.size, executable: f.executable ?? false)
        }
        guard paths.contains(manifest) else { throw no("it has no \(manifest)") }
        guard sum <= total.0 else { throw no("it is larger than the \(total.1) may be") }
        return files
    }

    /// A pack's digest as build-index.py writes it: the sha256 of "<path> <sha256>\n" for each file, by path.
    public static func digest(_ files: [File]) -> String {
        sha256(Data(files.sorted { $0.path < $1.path }.map { "\($0.path) \($0.sha256)\n" }.joined().utf8))
    }

    /// A path inside an extension's folder: relative, subfolders allowed, never `.` or `..` or an empty part.
    public static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// A GitHub handle: 1 to 39 letters, digits and single hyphens, never at either end.
    public static func isHandle(_ text: String) -> Bool {
        text.wholeMatch(of: /[A-Za-z0-9](?:[A-Za-z0-9]|-(?=[A-Za-z0-9])){0,38}/) != nil
    }

    /// The sha256 of `data` in lowercase hex, as the index lists it.
    public static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    // MARK: Versions and what an entry's button says

    /// A dotted version, "1.2.0", compared part by part, a missing part counting 0.
    public struct Version: Comparable, Sendable {
        public let parts: [Int]

        public init?(_ text: String) {
            let parts = text.split(separator: ".", omittingEmptySubsequences: false)
            guard (1...4).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }) else { return nil }
            self.parts = parts.compactMap { Int($0) }
            guard self.parts.count == parts.count else { return nil }
        }

        public static func < (a: Version, b: Version) -> Bool {
            for i in 0..<max(a.parts.count, b.parts.count) {
                let x = i < a.parts.count ? a.parts[i] : 0, y = i < b.parts.count ? b.parts[i] : 0
                if x != y { return x < y }
            }
            return false
        }

        public static func == (a: Version, b: Version) -> Bool { !(a < b) && !(b < a) }
    }

    /// An extension in the Extensions folder, as the catalogue sees it: its id, its manifest's version and its folder.
    public struct Installed: Equatable, Sendable {
        public let id: String, version: String?, folder: URL
        public init(id: String, version: String?, folder: URL) { self.id = id; self.version = version; self.folder = folder }
    }

    /// The extensions `found` holds, by id.
    public static func installed(_ found: Extension.Found) -> [String: Installed] {
        Dictionary(found.extensions.map { ($0.id, Installed(id: $0.id, version: $0.version, folder: $0.folder)) }) { first, _ in first }
    }

    /// Where an entry stands: not in the Extensions folder, there at this version or newer, or older there (a missing or
    /// unreadable version counts as older).
    public enum Standing: Equatable, Sendable {
        case install, installed, update

        /// Its button's word: "Install", "Installed", "Update".
        public var label: String {
            switch self {
            case .install: "Install"
            case .installed: "Installed"
            case .update: "Update"
            }
        }
    }

    /// The entries browsing the catalogue offers: those not installed (the Extensions page's Get, `pilot ext catalogue`;
    /// Sven, 2026-11-22). The Hyper+Space catalogue still lists every entry.
    public static func offered(_ entries: [Entry], installed: [String: Installed]) -> [Entry] {
        entries.filter { installed[$0.id] == nil }
    }

    public static func standing(of entry: Entry, installed: [String: Installed]) -> Standing {
        guard let have = installed[entry.id] else { return .install }
        return standing(offered: entry.version, have: have.version)
    }

    /// An installed copy's standing by version: at `offered` or newer, or older (no version counts older).
    public static func standing(offered: String, have: String?) -> Standing {
        guard let offered = Version(offered), let mine = have.flatMap(Version.init), mine >= offered else { return .update }
        return .installed
    }

    /// Where a theme stands, by the digest of the installed pack with its id: none there, the catalogue's files as they
    /// are, or other files (an older catalogue copy, or one the person edited).
    public static func standing(of theme: Theme, installed: [String: String]) -> Standing {
        guard let have = installed[theme.id] else { return .install }
        return have == theme.digest ? .installed : .update
    }

    /// Its button's words: "Install", "Update to 1.1", "Installed"; a theme's says "Update" (`standing.label`).
    public static func button(_ entry: Entry, _ standing: Standing) -> String { button(version: entry.version, standing) }
    public static func button(version: String, _ standing: Standing) -> String {
        standing == .update ? "Update to \(version)" : standing.label
    }

    /// A menu row's muted line: "Focus blocks and breaks… · Update to 1.1".
    public static func subtitle(_ entry: Entry, _ standing: Standing) -> String {
        [entry.description, button(entry, standing)].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// "Needs python3 and git"; nil when it needs nothing.
    public static func needs(_ entry: Entry) -> String? {
        entry.requires.isEmpty ? nil : "Needs \(spokenList(entry.requires))"
    }

    /// The HUD after an install or update.
    public static func installedLine(_ entry: Entry, updated: Bool) -> String {
        "\(entry.title) \(updated ? "updated to \(entry.version)" : "installed"). Its commands are in Hyper+Space."
    }

    /// The HUD after Update all: how many updated, and which did not (each one's detail says why).
    public static func updatedAllLine(updated: Int, failed: [String]) -> String {
        if failed.isEmpty { return "Updated \(updated) extension\(updated == 1 ? "" : "s")." }
        return "Updated \(updated) of \(updated + failed.count). \(spokenList(failed)) could not be updated. Open \(failed.count == 1 ? "it" : "each") to see why."
    }

    /// The HUD after a remove.
    public static func removedLine(_ title: String) -> String { "\(title) moved to the Bin. Pilot keeps its settings." }

    /// Uninstall's confirm (story 158): its question and what it says happens.
    public static func uninstallQuestion(_ title: String) -> String { "Uninstall \(title)?" }
    public static let uninstallNote = "Its folder goes to the Bin. Pilot keeps its settings and data, so you can install it again later and go on where you left off."

    /// The entries whose title, id, description, an example or a command's title holds `query`, else, when none, those a
    /// typo of it finds (FuzzyRanker.Filter); all for a blank one.
    public static func search(_ entries: [Entry], _ query: String) -> [Entry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return entries }
        return FuzzyRanker.Filter(q).filter(entries) { e in [e.title, e.id, e.description] + e.examples + e.commands.map(\.title) }
    }

    /// What a menu row's search matches besides its title.
    public static func keywords(_ entry: Entry) -> String {
        ([entry.id, entry.description] + entry.commands.map(\.title)).joined(separator: " ")
    }

    // MARK: The index kept a while

    /// The last index read and when, so a look within ten minutes asks nothing of GitHub.
    public struct Kept: Sendable {
        public private(set) var index: Index?
        private var at: Date?

        public init() {}

        /// The index when it was read less than `keptFor` before `now`.
        public func fresh(at now: Date = .now) -> Index? {
            guard let index, let at, now.timeIntervalSince(at) < keptFor else { return nil }
            return index
        }

        public mutating func keep(_ index: Index, at now: Date = .now) { self.index = index; at = now }
    }
}

// MARK: - Where the files come from

extension ExtensionCatalogue {
    /// How a file of the catalogue (a path inside `root`) reaches Pilot: GitHub in Pilot, a folder in a debug build's
    /// `catalogue.source` and in tests, or a table in tests, which never touch the network.
    public struct Source: Sendable {
        /// The bytes at `path` in the repo, at most `limit` of them; throws a Problem.
        public let fetch: @Sendable (_ path: String, _ limit: Int) async throws -> Data

        public init(fetch: @escaping @Sendable (_ path: String, _ limit: Int) async throws -> Data) {
            // Each index read, whatever reads it (speed spec T1's R6).
            self.fetch = { path, limit in
                if path == indexPath { SpeedCounts.add("index reads") }
                return try await fetch(path, limit)
            }
        }

        /// raw.githubusercontent.com, and when it answers 401, 403 or 404 (the repo is private), `gh api` as a child process,
        /// which reads the person's own GitHub sign-in. Each index read asks raw first; once it refused, the files after it
        /// go straight to gh, so an install pays no refused request per file. `get` answers the bytes and the HTTP status;
        /// `gh` runs the gh at the path `cli` finds with its arguments.
        public static func github(get: @escaping @Sendable (URL) async throws -> (Data, Int) = Source.get,
                                  gh: @escaping @Sendable (String, [String]) async throws -> Data = Source.gh,
                                  cli: @escaping @Sendable () -> String? = Source.ghPath) -> Source {
            let rawRefused = Flag()
            return Source { path, limit in
                let encoded = path.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
                    .joined(separator: "/")
                // A theme pack's archive is a release asset, which GitHub counts as a download (T36). No gh after it: a Get
                // asks for the pack's files beside it, through gh when the repo is private.
                /// `url`'s bytes and status, at most `limit` bytes taken from a 200.
                func read(_ url: String) async throws -> (Data?, Int) {
                    guard let url = URL(string: url) else { throw Problem.unreachable("bad path \(path)") }
                    let (data, code): (Data, Int)
                    do { (data, code) = try await get(url) } catch is CancellationError { throw CancellationError() }
                    catch { throw Problem.unreachable("GitHub did not answer (\(error.localizedDescription))") }
                    guard code == 200 else { return (nil, code) }
                    guard data.count <= limit else { throw Problem.tooBig(path: path, limit: limit) }
                    return (data, code)
                }
                if path.hasPrefix(releases) {
                    let (data, code) = try await read("https://github.com/\(repo)/releases/download/\(encoded.dropFirst(releases.count))")
                    guard let data else { throw Problem.unreachable("GitHub answered \(code)") }
                    return data
                }
                if path == indexPath || !rawRefused.on.withLock({ $0 }) {
                    let (data, status) = try await read("https://raw.githubusercontent.com/\(repo)/\(branch)/\(root)/\(encoded)")
                    if let data {
                        if path == indexPath { rawRefused.on.withLock { $0 = false } }
                        return data
                    }
                    guard [401, 403, 404].contains(status) else { throw Problem.unreachable("GitHub answered \(status)") }
                    if path == indexPath { rawRefused.on.withLock { $0 = true } }
                }
                guard let tool = cli() else { throw Problem.unreachable("the catalogue is private; install gh and sign in to GitHub with gh auth login") }
                let data: Data
                do {
                    data = try await gh(tool, ["api", "-H", "Accept: application/vnd.github.raw", "repos/\(repo)/contents/\(root)/\(encoded)?ref=\(branch)"])
                } catch let failure as ChildProcess.Failure { throw Problem.unreachable(ghReason(failure.message)) }
                catch is ChildProcess.TimedOut { throw Problem.unreachable("gh took too long") }
                catch is CancellationError { throw CancellationError() }
                catch { throw Problem.unreachable("gh did not run (\(error.localizedDescription))") }
                guard data.count <= limit else { throw Problem.tooBig(path: path, limit: limit) }
                return data
            }
        }

        /// Where a release asset is read: `releases/<release>/<name>`, GitHub's release download, or that path in a folder.
        static let releases = "releases/"
        public static func release(_ name: String) -> String { "\(releases)theme-packs/\(name)" }

        /// Whether raw.githubusercontent.com refused the last index read.
        final class Flag: Sendable { let on = Mutex(false) }

        /// What gh's failure means for the person: sign in, or its own first line.
        static func ghReason(_ message: String) -> String {
            let lower = message.lowercased()
            if lower.contains("auth login") || lower.contains("not logged") || lower.contains("authentication") {
                return "the catalogue is private; sign in to GitHub with gh auth login"
            }
            if lower.contains("404") || lower.contains("not found") { return "gh can't see \(repo) with the account it is signed in to" }
            let first = message.split(whereSeparator: \.isNewline).first.map(String.init) ?? "it failed"
            return "gh said: \(first.prefix(120))"
        }

        /// One session for every read, so an install's files share a connection: no cookies or cache kept, a request given
        /// up after 20 s.
        static let session: URLSession = {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 20
            return URLSession(configuration: config)
        }()

        @Sendable public static func get(_ url: URL) async throws -> (Data, Int) {
            let (data, response) = try await session.data(from: url)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }

        /// gh's stdout, its environment Pilot's with Homebrew's folder on PATH, stopped after 30 s.
        @Sendable public static func gh(_ cli: String, _ arguments: [String]) async throws -> Data {
            try await ChildProcess.data(cli, arguments, environment: ChildProcess.toolEnvironment(cli), timeout: .seconds(30))
        }

        /// gh where Homebrew or its own installer puts it (Pilot runs with launchd's short PATH); nil when there is none.
        @Sendable public static func ghPath() -> String? { InstallCheck.copies(of: "gh").first }

        /// Pilot's own: GitHub.
        public static let live = github()

        /// How many of a download's files are asked at once, from any source (four gh children for a private catalogue)
        /// (speed spec T8). From raw GitHub each file is a round trip to its origin when its edge has not served it for
        /// five minutes, as for most Gets: one after another, a small pack took 0.9 to 1.0 s, four at once 0.24 to 0.32 s.
        /// A large pack from a warm edge is no slower: its bytes bound it either way.
        static let together = 4

        /// Fetches each of `files` from `folder` in the catalogue into `into`, `together` at once, each held to its listed
        /// size and sha256 (at most `limit` bytes asked) as it lands, written with `mode`'s permissions; `progress` hears
        /// each one (done, of all). Throws mismatch at the first file that differs, the rest stopped: the installers' one
        /// integrity gate. `whole`, all of them in one answer, is asked beside them and checks its own; then it throws only
        /// once both ways have failed. `seeded`: a copy on this Mac of a file, by its path (the card picture the window fetched, or a
        /// file a rest on Get fetched), which lands in its place only when it is the listed size and sha256; else it is
        /// removed and that file fetched (speed spec T10, T13).
        func download(_ files: [File], from folder: String, limit: Int, into: URL, mode: (File) -> Int,
                      seeded: [String: URL] = [:], whole: (@Sendable () async throws -> [String: Data])? = nil, progress: (Int, Int) -> Void) async throws {
            let fm = FileManager.default
            // Each file's start and end from the first's start, for one line once all are in (speed spec T1).
            let began = ContinuousClock.now
            var times: [String] = []
            func ms(_ at: ContinuousClock.Instant) -> Int { Int(((at - began) / .milliseconds(1)).rounded()) }
            func land(_ file: File, _ data: Data) throws {
                let url = into.appending(path: file.path)
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url)
                try fm.setAttributes([.posixPermissions: mode(file)], ofItemAtPath: url.path)
            }
            var fetched: [Int] = []
            for (i, file) in files.enumerated() {
                guard let copy = seeded[file.path] else { fetched.append(i); continue }
                guard let data = Self.seed(copy, most: min(file.size, limit)), data.count == file.size, sha256(data) == file.sha256 else {
                    try? fm.removeItem(at: copy)
                    fetched.append(i)
                    continue
                }
                try land(file, data)
                times.append("\(i + 1) seeded \(data.count / 1024) KB")
                progress(times.count, files.count)
            }
            // The files still wanted also come in one request, when the catalogue offers them as one (a theme pack's archive,
            // T36), side by side with their own: the archive's server took 0.4 to 3.0 s for packs whose files were mostly here
            // within 0.7 s, but not always (W50). The first way to have them all ends the other, each file held to the same
            // listing whichever brought it. A way that fails leaves it to the other; the install fails when both have.
            enum Part: Sendable { case file(Int, Result<Data, any Error>, ContinuousClock.Instant), archive(Result<[String: Data], any Error>) }
            var missing = Set(fetched), archiveComes = false, failed: (any Error)?
            try await withThrowingTaskGroup(of: Part.self) { group in
                var next = fetched.makeIterator()
                func ask() {
                    guard failed == nil, let i = next.next() else { return }
                    let path = "\(folder)/\(files[i].path)", most = min(files[i].size, limit)
                    group.addTask {
                        try Task.checkCancellation()
                        let start = ContinuousClock.now
                        do { return .file(i, .success(try await fetch(path, most)), start) } catch is CancellationError { throw CancellationError() }
                        catch { return .file(i, .failure(error), start) }
                    }
                }
                if let whole, !fetched.isEmpty {
                    archiveComes = true
                    group.addTask {
                        do { return .archive(.success(try await whole())) } catch is CancellationError { throw CancellationError() }
                        catch { return .archive(.failure(error)) }
                    }
                }
                for _ in 0..<Self.together { ask() }
                // Thrown here, the group stops what still comes before it ends.
                while !missing.isEmpty, let part = try await group.next() {
                    switch part {
                    case .archive(.success(let got)):
                        for i in missing.sorted() {
                            guard let data = got[files[i].path] else { throw Problem.mismatch(path: files[i].path) }
                            try land(files[i], data)
                            times.append("\(i + 1) from the archive \(ms(.now)) ms \(data.count / 1024) KB")
                            progress(times.count, files.count)
                        }
                        missing = []
                    case .archive(.failure(let error)):
                        try Task.checkCancellation()
                        archiveComes = false
                        catalogueLog.notice("catalogue: \(folder, privacy: .public)'s archive not taken: \(Problem.reason(error), privacy: .public)")
                        if let failed { throw failed }
                    case .file(let i, let result, let start):
                        do {
                            let data = try result.get(), file = files[i]
                            SpeedCounts.add("files fetched")
                            guard data.count == file.size, sha256(data) == file.sha256 else { throw Problem.mismatch(path: file.path) }
                            try land(file, data)
                            missing.remove(i)
                            times.append("\(i + 1) \(ms(start))-\(ms(.now)) ms \(data.count / 1024) KB")
                            progress(times.count, files.count)
                            ask()
                        } catch {
                            try Task.checkCancellation()
                            guard archiveComes else { throw error }
                            failed = failed ?? error
                        }
                    }
                }
                group.cancelAll()
            }
            catalogueLog.notice("catalogue: \(fetched.count) files fetched in \(ms(.now)) ms: \(times.joined(separator: ", "), privacy: .public)")
        }

        /// `url`'s bytes when it is a regular file of at most `most` bytes, else nil: opened without following a link or
        /// waiting, so a pipe put in its place is refused, never read (a seed is in a folder anything of yours can write).
        static func seed(_ url: URL, most: Int) -> Data? {
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= most else { return nil }
            return try? handle.read(upToCount: most + 1)
        }

        /// `theme`'s card picture (`Theme.picture`) fetched into `folder`, held to its size and sha256 like every install's
        /// file; its URL, or nil when the pack has no picture.
        public func picture(of theme: Theme, into folder: URL) async throws -> URL? {
            guard let file = theme.picture else { return nil }
            // The one file, never the archive: a card is no download (T36).
            try await download([file], from: "themes/\(theme.id)", limit: themeFileLimit, into: folder, mode: { _ in 0o644 }, progress: { _, _ in })
            return folder.appending(path: file.path)
        }

        /// `files`, some of `theme`'s, fetched into `folder`, each held to its size and sha256 as an install's are, a copy in
        /// `seeded` standing in for one when it hashes as listed (T10, T13): a Get's, or a rest's on its button. Those still
        /// wanted come one by one and, when the index names one, as the pack's archive (GitHub counts it, T36), its size and
        /// sha256 checked before it is read and each file in it after (PackArchive): whichever has them all first (W50).
        public func files(_ files: [File], of theme: Theme, into folder: URL, seeded: [String: URL] = [:],
                          progress: (Int, Int) -> Void = { _, _ in }) async throws {
            var whole: (@Sendable () async throws -> [String: Data])?
            if let archive = theme.archive {
                whole = {
                    let data = try await fetch(Self.release(archive.name), archive.size)
                    SpeedCounts.add("files fetched")
                    guard data.count == archive.size, sha256(data) == archive.sha256 else { throw Problem.mismatch(path: archive.name) }
                    return try PackArchive.members(data, listing: theme.files)
                }
            }
            try await download(files, from: "themes/\(theme.id)", limit: themeFileLimit, into: folder, mode: { _ in 0o644 },
                               seeded: seeded, whole: whole, progress: progress)
        }

        /// `widget`'s files fetched into `folder/<id>/`, each held to its listed size and sha256, a program 0755 and the rest
        /// 0644: the folder Pilot then stages and imports, locked, as `widget import` does (Q512). Throws mismatch at the
        /// first file that differs.
        public func files(of widget: WidgetEntry, into folder: URL, progress: (Int, Int) -> Void = { _, _ in }) async throws -> URL {
            let into = folder.appending(path: widget.id, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
            try await download(widget.files, from: "widgets/\(widget.id)", limit: Widget.fileLimit, into: into,
                               mode: { $0.executable ? 0o755 : 0o644 }, progress: progress)
            return into
        }

        /// The catalogue folder `root` on this Mac (a clone's `catalogue/`): each path read inside it, at most `limit` bytes.
        public static func folder(_ root: URL) -> Source {
            Source { path, limit in
                guard isSafe(path) else { throw Problem.unreachable("bad path \(path)") }
                let handle: FileHandle
                do { handle = try FileHandle(forReadingFrom: root.appending(path: path)) }
                catch { throw Problem.unreachable("\(root.path) has no \(path)") }
                defer { try? handle.close() }
                let data = try handle.read(upToCount: limit + 1) ?? Data()
                guard data.count <= limit else { throw Problem.tooBig(path: path, limit: limit) }
                return data
            }
        }
    }
}

/// A theme pack's release archive (speed spec T36): an uncompressed POSIX tar as build-index.py's pack_archive writes it,
/// read only once its size and sha256 are the index's. Every member must be a regular file the pack lists (so its path is
/// one the index allows), once, with that file's size and sha256, and every listed file must be in it; anything else (a
/// link, a folder, a name not listed, a member twice or one missing, a header that does not add up) and none of it is
/// taken.
enum PackArchive {
    static func members(_ data: Data, listing: [ExtensionCatalogue.File]) throws -> [String: Data] {
        let wanted = Dictionary(listing.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        func no(_ why: String) -> ExtensionCatalogue.Problem { .failed("its archive \(why)") }
        func octal(_ field: Data) -> Int? {
            let digits = field.prefix { $0 != 0 && $0 != 32 }
            return digits.isEmpty ? nil : Int(String(decoding: digits, as: UTF8.self), radix: 8)
        }
        var found: [String: Data] = [:], at = data.startIndex
        while true {
            guard data.endIndex - at >= 512 else { throw no("ends inside a header") }
            let header = data[at..<at + 512]
            if header.allSatisfy({ $0 == 0 }) { break }
            guard header[at + 257..<at + 265].elementsEqual("ustar\u{0}00".utf8) else { throw no("is not a POSIX tar") }
            let sum = header.indices.reduce(0) { $0 + ((at + 148..<at + 156).contains($1) ? 32 : Int(header[$1])) }
            guard octal(header[at + 148..<at + 156]) == sum else { throw no("has a header that does not add up") }
            guard header[at + 156] == UInt8(ascii: "0") || header[at + 156] == 0 else { throw no("holds a member that is not a file") }
            guard header[at + 345..<at + 500].allSatisfy({ $0 == 0 }) else { throw no("holds a name it does not list") }
            guard let path = String(bytes: header[at..<at + 100].prefix { $0 != 0 }, encoding: .utf8), let file = wanted[path] else {
                throw no("holds a file the pack does not list")
            }
            guard found[path] == nil else { throw no("holds \(path) twice") }
            guard octal(header[at + 124..<at + 136]) == file.size, data.endIndex - (at + 512) >= file.size else { throw no("holds \(path) at another size") }
            let body = data[at + 512..<at + 512 + file.size]
            guard ExtensionCatalogue.sha256(body) == file.sha256 else { throw no("holds \(path) with other bytes") }
            found[path] = body
            at += 512 + (file.size + 511) / 512 * 512
        }
        guard found.count == wanted.count else { throw no("lacks a file the pack lists") }
        return found
    }
}
