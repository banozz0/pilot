import Foundation
import PilotCore

/// Pilot's saved settings as the setup reads and writes them: the real ones, or a test's.
public protocol SetupSettings: AnyObject {
    func keys() -> [String]
    func value(_ key: String) -> Any?
    /// Nil removes it.
    func set(_ value: Any?, _ key: String)
    /// Everything written is on disk, or it throws.
    func flush() throws
}

/// The settings of one app by its domain (`dev.banozz.pilot`, or a sandbox's path without its `.plist`), through macOS's
/// preferences and never the file, which cfprefsd holds.
public final class PreferencesSettings: SetupSettings {
    private let domain: CFString
    public init(domain: String) { self.domain = domain as CFString }

    public func keys() -> [String] {
        (CFPreferencesCopyKeyList(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] ?? []).sorted()
    }
    public func value(_ key: String) -> Any? { CFPreferencesCopyValue(key as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) }
    public func set(_ value: Any?, _ key: String) {
        CFPreferencesSetValue(key as CFString, value as CFPropertyList?, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }
    public func flush() throws {
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else { throw SetupError("macOS did not save the settings") }
    }
}

/// Where one Mac's setup lives, and every read and write of it. A write goes through `SetupChange` alone (SetupApply).
public final class SetupStore {
    public let settings: any SetupSettings
    public let roots: [SetupRoot: URL]
    public let marks: SetupMarks
    /// The home folder's path, written as `~` in a file for another Mac.
    public let home: String
    public let macName: String
    /// A folder that left: to the Trash, or a test's own.
    let trash: (URL) throws -> Void
    let now: () -> Date

    public init(settings: any SetupSettings, support: URL, notes: URL, canvases: URL, marks: SetupMarks, home: String, macName: String,
                now: @escaping () -> Date = Date.init,
                trash: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        self.settings = settings
        // A root may be a link (notes kept in iCloud): what is below it may not.
        func real(_ url: URL) -> URL { URL(filePath: url.resolvingSymlinksInPath().path(percentEncoded: false), directoryHint: .isDirectory) }
        roots = [.support: real(support), .notes: real(notes), .canvases: real(canvases)]
        self.marks = marks
        self.home = home.hasSuffix("/") ? String(home.dropLast()) : home
        self.macName = macName
        self.now = now
        self.trash = trash
    }

    /// Where kept copies, the change under way and what arrived off are: Pilot's `Setups`.
    public var setups: URL { roots[.support]!.appending(path: "Setups", directoryHint: .isDirectory) }

    /// What arrived and runs commands waits in here, where nothing looks for it, until it is turned on.
    static let offFolder = "Setups/Off/"

    /// Whether `id` is an action of the script or extension `unit`.
    static func unit(_ unit: String, runs id: String) -> Bool {
        if unit.hasPrefix("Scripts/") { return ScriptCommand.file(inAction: id) == String(unit.dropFirst("Scripts/".count)) }
        return unit.hasPrefix("Extensions/") && id.hasPrefix(Extension.prefix + unit.dropFirst("Extensions/".count) + ".")
    }

    func url(_ root: SetupRoot, _ path: String) -> URL { roots[root]!.appending(path: path, directoryHint: .notDirectory) }

    // MARK: Reading

    /// Everything of this Mac's setup, and what could not be read: a kept copy is made only from a whole read.
    public struct Snapshot {
        public var values: [SetupPlace: SetupValue] = [:]
        /// Settings and files with no mark, by name: never saved, never touched.
        public var unknown: [String] = []
        /// Links in a folder of the setup: never followed.
        public var links: [String] = []

        subscript(_ place: SetupPlace) -> SetupValue? { values[place] }
    }

    public func snapshot() throws -> Snapshot {
        var snapshot = Snapshot()
        for key in settings.keys() {
            switch marks.mark(setting: key) {
            case .goes, .after, .keptOnly: if let value = settings.value(key) { snapshot.values[.setting(key)] = try .setting(value) }
            case .stays: break
            case nil: snapshot.unknown.append("setting \(key)")
            }
        }
        for root in SetupRoot.allCases { try walk(root, into: &snapshot) }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: roots[.support]!.path(percentEncoded: false)))?.sorted() ?? [] where !known(name) {
            snapshot.unknown.append("file \(name)")
        }
        return snapshot
    }

    /// Whether a name at the top of Pilot's folder has a mark, itself or for something in it.
    private func known(_ name: String) -> Bool {
        name == ".DS_Store" || name.hasPrefix(".dat.nosync") || marks.mark(file: "support/" + name) != nil || marks.globs(in: .support).contains { SetupMarks.names($0[0], name) }
    }

    private func walk(_ root: SetupRoot, into snapshot: inout Snapshot) throws {
        let globs = marks.globs(in: root)
        func visit(_ parts: [String]) throws {
            let path = parts.joined(separator: "/"), url = url(root, path)
            var facts = stat()
            guard lstat(url.path(percentEncoded: false), &facts) == 0 else { return }
            switch facts.st_mode & S_IFMT {
            case S_IFLNK:
                if globs.contains(where: { Self.leads($0, parts) }) { snapshot.links.append("\(root.rawValue)/\(path)") }
            case S_IFDIR:
                guard globs.contains(where: { Self.leads($0, parts) }) else { return }
                for name in try FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false)).sorted() { try visit(parts + [name]) }
            case S_IFREG:
                switch marks.mark(file: "\(root.rawValue)/\(path)") {
                case .goes, .keptOnly: break
                default: return
                }
                do {
                    if marks.holdsFields("\(root.rawValue)/\(path)") {
                        for (name, value) in try fields(root, path) { snapshot.values[.field(root, path, name)] = value }
                    } else {
                        snapshot.values[.file(root, path)] = try .file(url)
                    }
                } catch { throw SetupError("\(path) could not be read: \(error.localizedDescription)") }
            default: break
            }
        }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: roots[root]!.path(percentEncoded: false)))?.sorted() ?? [] { try visit([name]) }
    }

    /// Whether a folder (or link) at `parts` can hold something the pattern names.
    private static func leads(_ glob: [String], _ parts: [String]) -> Bool {
        if glob.last == "**", parts.count >= glob.count { return SetupMarks.matches(glob.joined(separator: "/"), parts) }
        return parts.count <= glob.count && zip(glob, parts).allSatisfy { $0 == "**" || SetupMarks.names($0, $1) }
    }

    /// A settings file's fields but those its manifest calls a password or does not know.
    private func fields(_ root: SetupRoot, _ path: String) throws -> [(String, SetupValue)] {
        let held = try SetupJSON.read(Data(contentsOf: url(root, path))).fields
        guard let declared = manifest(for: path) else { return [] }
        return try held.filter { declared.plain.contains($0.key) }.map { ($0.key, .bytes(try SetupJSON.line($0.value))) }
    }

    struct Manifest { var plain: Set<String> = [], passwords: Set<String> = [], title = "" }

    /// The fields an extension or a widget declares, by the settings file's path; nil when it is not on this Mac.
    func manifest(for path: String) -> Manifest? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 3 else { return nil }
        let file = parts[0] == "ExtensionData" ? "Extensions/\(parts[1])/extension.json" : "Widgets/\(parts[1])/widget.json"
        return (try? Data(contentsOf: url(.support, file))).flatMap(Self.manifest(in:))
    }

    static func manifest(in data: Data) -> Manifest? {
        guard let json = try? SetupJSON.read(data) else { return nil }
        var manifest = Manifest()
        manifest.title = json.fields["title"]?.string ?? ""
        func visit(_ value: SetupJSON.Value) {
            if let name = value.fields["name"]?.string, let type = value.fields["type"]?.string {
                if type.lowercased() == "password" { manifest.passwords.insert(name) } else { manifest.plain.insert(name) }
            }
            value.fields.values.forEach(visit)
            value.items.forEach(visit)
        }
        visit(json)
        // One name both ways is a password.
        manifest.plain.subtract(manifest.passwords)
        return manifest
    }

    /// What a place holds right now; nil when nothing is there.
    func current(_ place: SetupPlace) throws -> SetupValue? {
        switch place {
        case .setting(let key): return try settings.value(key).map(SetupValue.setting)
        case .file(let root, let path):
            guard try reachable(root, path) == .file else { return nil }
            return try .file(url(root, path))
        case .field(let root, let path, let name):
            guard try reachable(root, path) == .file, let value = try SetupJSON.read(Data(contentsOf: url(root, path))).fields[name] else { return nil }
            return .bytes(try SetupJSON.line(value))
        }
    }

    /// Whether a folder in a root is a plain one, or is not there yet.
    func isFolder(_ root: SetupRoot, _ path: String) -> Bool {
        var at = roots[root]!.path(percentEncoded: false)
        for part in path.split(separator: "/") {
            at += (at.hasSuffix("/") ? "" : "/") + part
            var facts = stat()
            guard lstat(at, &facts) == 0 else { return errno == ENOENT }
            guard facts.st_mode & S_IFMT == S_IFDIR else { return false }
        }
        return true
    }

    enum Found { case nothing, file }

    /// What is at a path, each folder on the way looked at: a link, or a folder where a file goes, stops the change.
    @discardableResult
    func reachable(_ root: SetupRoot, _ path: String) throws -> Found {
        let parts = path.split(separator: "/").map(String.init)
        var at = roots[root]!.path(percentEncoded: false)
        if at.hasSuffix("/") { at.removeLast() }
        for (i, part) in parts.enumerated() {
            at += "/" + part
            var facts = stat()
            guard lstat(at, &facts) == 0 else {
                if errno == ENOENT { return .nothing }
                throw SetupError("\(path) cannot be reached")
            }
            let last = i == parts.count - 1, kind = facts.st_mode & S_IFMT
            guard kind == (last ? S_IFREG : S_IFDIR) else { throw SetupError("\(path) is not a plain file on this Mac") }
        }
        return .file
    }
}
