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
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else { throw SetupError("macOS did not save the settings.") }
        // macOS has written its file by now; this hands it on to the disk.
        let name = domain as String, path = name.hasPrefix("/") ? name : NSHomeDirectory() + "/Library/Preferences/" + name
        sync(path.hasSuffix(".plist") ? path : path + ".plist")
    }
}

/// Hands a file on to the disk, by `strong` where the disk knows it; false when it did not take it.
@discardableResult func sync(_ path: String, _ strong: Int32? = nil) -> Bool {
    let file = open(path, O_RDONLY | O_CLOEXEC)
    guard file >= 0 else { return false }
    defer { close(file) }
    if let strong, fcntl(file, strong) == 0 { return true }
    return fsync(file) == 0
}

/// Why something that was there did not go.
public enum SetupLeft: String, Sendable {
    /// A link: what it leads to is not Pilot's.
    case link
    /// Nobody said whether it goes: another Pilot's, or not Pilot's at all.
    case unmarked
    /// Settings of an extension or a widget that is not on this Mac.
    case noOwner
    /// Some settings in it that its extension does not name.
    case undeclared
    /// A picked folder that is not there.
    case missing
    /// A value Pilot cannot read.
    case unread
    /// A name with a colon or a control character in it: a folder's own icon is the file "Icon" and a return.
    case oddName
}

/// Something that was there and did not go, by its name: said on this Mac, never in a file.
public struct SetupLeftOut: Codable, Equatable, Hashable, Sendable {
    public var name: String, why: String
    /// Where it is, as items name their places; nil when it has none.
    public var place: String?
}

/// Where one Mac's setup lives, and every read and write of it. A change is written by SetupApply alone; notes
/// and canvases are only ever added (SetupNotes).
public final class SetupStore {
    public let settings: any SetupSettings
    public let roots: [SetupRoot: URL]
    public let marks: SetupMarks
    /// The home folder's path, written as `~` in a file for another Mac.
    public let home: String
    public let macName: String
    /// A folder that left: to the Trash, or a test's own.
    let trash: (URL) throws -> Void
    /// The roots a person picked. One that is not there is a drive that is out, never an empty folder.
    let picked: Set<SetupRoot>
    let now: () -> Date
    /// What fits in Pilot's folder, where it waits and where it goes when it leaves, with the ending it may have there.
    private let longest: Int

    public init(settings: any SetupSettings, support: URL, notes: URL, canvases: URL, marks: SetupMarks, home: String, macName: String,
                picked: Set<SetupRoot> = [], now: @escaping () -> Date = Date.init,
                trash: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        self.settings = settings
        // A root may be a link (notes kept in iCloud): what is below it may not.
        func real(_ url: URL) -> URL { URL(filePath: url.resolvingSymlinksInPath().path(percentEncoded: false), directoryHint: .isDirectory) }
        roots = [.support: real(support), .notes: real(notes), .canvases: real(canvases)]
        self.marks = marks
        self.home = home.hasSuffix("/") ? String(home.dropLast()) : home
        self.macName = macName
        self.picked = picked
        self.now = now
        self.trash = trash
        longest = Int(PATH_MAX) - 40 - roots[.support]!.appending(path: "Setups/Now/Removed/support/").path(percentEncoded: false).utf8.count
    }

    /// Where kept copies, the change under way and what arrived off are: Pilot's `Setups`.
    public var setups: URL { roots[.support]!.appending(path: "Setups", directoryHint: .isDirectory) }

    /// What arrived and runs commands waits in here, where nothing looks for it, until it is turned on.
    static let offFolder = "Setups/Off/"

    /// Each file of a script, an extension or a widget waits under a name macOS opens nothing by and without its run mark,
    /// whatever points at it: the second ending says it had one.
    private static let waits = ".off", waitsToRun = ".off-run"

    /// Where the file `path` waits: "Scripts/backup.sh" as "Setups/Off/Scripts/backup.sh.off-run".
    static func waiting(_ path: String, runs: Bool) -> String { offFolder + path + (runs ? waitsToRun : waits) }

    /// The name a file in the off folder gets back, and whether it may run then; nil for anything else in there.
    static func woken(_ name: String) -> (path: String, runs: Bool)? {
        for end in [waitsToRun, waits] where name.hasSuffix(end) && name.count > end.count { return (String(name.dropLast(end.count)), end == waitsToRun) }
        return nil
    }

    /// Whether `id` is an action of the script or extension `unit`.
    static func unit(_ unit: String, runs id: String) -> Bool {
        if unit.hasPrefix("Scripts/") { return ScriptCommand.file(inAction: id) == String(unit.dropFirst("Scripts/".count)) }
        return unit.hasPrefix("Extensions/") && id.hasPrefix(Extension.prefix + unit.dropFirst("Extensions/".count) + ".")
    }

    func path(of root: SetupRoot) -> String { roots[root]!.path(percentEncoded: false) }
    func url(_ root: SetupRoot, _ path: String) -> URL { roots[root]!.appending(path: path, directoryHint: .notDirectory) }

    // MARK: Reading

    /// What was read of this Mac's setup, and what could not be: a kept copy is made only from a whole read.
    public struct Snapshot {
        public var values: [SetupPlace: SetupValue] = [:]
        /// What is here and does not go though nobody would expect it: never touched either.
        public var left: [SetupLeftOut] = []
        /// What is here and was not read, by place: nothing is written there or removed, by no change.
        var unread: Set<String> = []

        subscript(_ place: SetupPlace) -> SetupValue? { values[place] }
        /// Each place as the disk spells it, by the spelling it tells files apart by.
        var spelled: [String: SetupPlace] { Dictionary(values.keys.map { ($0.folded, $0) }) { a, _ in a } }

        mutating func leave(_ name: String, _ why: SetupLeft, _ place: String? = nil) {
            left.append(.init(name: String(String.UnicodeScalarView(name.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 })), why: why.rawValue, place: place))
            if let place { unread.insert(SetupPlace.fold(place)) }
        }

        func isUnread(_ place: SetupPlace) -> Bool { Self.isUnread(place, in: unread) }

        /// Whether everything in a folder of Pilot's was read: one that was not is never replaced by another version.
        func isWhole(_ folder: String) -> Bool {
            let inside = SetupPlace.file(.support, folder).folded
            return !unread.contains { $0.hasPrefix(inside) }
        }

        /// Whether `place`, the file it is a field of or a folder it is in is one of `unread`.
        static func isUnread(_ place: SetupPlace, in unread: Set<String>) -> Bool {
            guard !unread.isEmpty else { return false }
            if unread.contains(place.folded) { return true }
            guard let (root, path) = place.path else { return false }
            var at = Substring(SetupPlace.file(root, path).folded)
            while !unread.contains(String(at)) {
                guard let slash = at.lastIndex(of: "/") else { return false }
                at = at[..<slash]
            }
            return true
        }
    }

    /// Pilot's own folder and settings, all a change may touch; saving reads the notes and canvases too.
    public func snapshot(_ roots: [SetupRoot] = [.support]) throws -> Snapshot {
        var snapshot = Snapshot()
        for key in settings.keys() {
            switch marks.mark(setting: key) {
            case .goes, .after, .keptOnly: if let value = settings.value(key) { snapshot.values[.setting(key)] = try .setting(value) }
            case .stays: break
            case nil: snapshot.leave(key, .unmarked, "setting:\(key)")
            }
        }
        for root in roots { try walk(root, into: &snapshot) }
        // One that would not read back from a file stays here by name, and the rest is saved.
        for place in snapshot.values.keys where SetupPlace(place.description) != place {
            snapshot.values[place] = nil
            if let (root, path) = place.path { snapshot.leave(path, .oddName, "file:\(root.rawValue)/\(path)") } else { snapshot.leave(place.description, .oddName, place.description) }
        }
        return snapshot
    }

    /// The names in a folder; nil when it does not exist. Anything else that is in the way is an error, never an empty folder.
    static func names(in url: URL) throws -> [String]? {
        do { return try FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false)).sorted() } catch {
            var facts = stat()
            if lstat(url.path(percentEncoded: false), &facts) != 0, errno == ENOENT { return nil }
            throw SetupError("\(url.lastPathComponent) could not be read: \(error.localizedDescription)")
        }
    }

    /// What macOS itself leaves in any folder.
    private static func isMacOSs(_ name: String) -> Bool { [".DS_Store", ".localized"].contains(name) || name.hasPrefix(".dat.nosync") }

    private func walk(_ root: SetupRoot, into snapshot: inout Snapshot) throws {
        let globs = marks.globs(in: root)
        func visit(_ parts: [String]) throws {
            let path = parts.joined(separator: "/"), url = url(root, path)
            var facts = stat()
            guard lstat(url.path(percentEncoded: false), &facts) == 0 else {
                if errno == ENOENT { return try standing(root) }
                throw SetupError("\(path) could not be read: \(String(cString: strerror(errno)))")
            }
            let name = parts[parts.count - 1], place = "\(root.rawValue)/\(path)", mark = marks.mark(file: place), leads = globs.contains { SetupMarks.leads($0, parts) }
            // In Pilot's own folder everything is somebody's: what has no mark is named, a hidden folder once and never entered.
            if root == .support, mark == nil, !leads || name.hasPrefix(".") {
                if !Self.isMacOSs(name) { snapshot.leave(path, .unmarked, "file:\(place)") }
                return
            }
            switch facts.st_mode & S_IFMT {
            case S_IFLNK:
                if leads { snapshot.leave(path, .link, "file:\(place)") }
            case S_IFDIR:
                guard leads else { return }
                for name in try Self.names(in: url) ?? [] { try visit(parts + [name]) }
            case S_IFREG:
                switch mark {
                case .goes, .keptOnly: break
                case nil where root == .support && !Self.isMacOSs(name): snapshot.leave(path, .unmarked, "file:\(place)"); return
                default: return
                }
                do {
                    if marks.holdsFields(place) {
                        let (found, other, isOdd) = try fields(root, path)
                        for (name, value) in found { snapshot.values[.field(root, path, name)] = value }
                        guard let other else { snapshot.leave(path, .noOwner, "file:\(place)"); return }
                        snapshot.unread.formUnion(other.map { SetupPlace.field(root, path, $0).folded })
                        if isOdd { snapshot.left.append(.init(name: path, why: SetupLeft.undeclared.rawValue, place: "file:\(place)")) }
                    } else {
                        snapshot.values[.file(root, path)] = try .file(url)
                    }
                } catch { throw SetupError("\(path) could not be read: \(error.localizedDescription)") }
            default: break
            }
        }
        guard let names = try Self.names(in: roots[root]!) else {
            if isOut(root) { snapshot.leave("Your \(root.rawValue) folder", .missing, "file:\(root.rawValue)") }
            return
        }
        for name in names { try visit([name]) }
    }

    /// A settings file's fields, and the names of the others: what its manifest calls a password or does not know, which is odd.
    /// Nil for these when nobody is here to say.
    private func fields(_ root: SetupRoot, _ path: String) throws -> (found: [(String, SetupValue)], other: Set<String>?, isOdd: Bool) {
        let held = try SetupJSON.read(Data(contentsOf: url(root, path))).fields
        guard let declared = manifest(for: path) else { return ([], held.isEmpty ? [] : nil, false) }
        let other = Set(held.keys).subtracting(declared.plain)
        return (try held.filter { declared.plain.contains($0.key) }.map { ($0.key, .bytes(try SetupJSON.line($0.value))) }, other, !other.isSubset(of: declared.passwords))
    }

    struct Manifest { var plain: Set<String> = [], passwords: Set<String> = [], title = "" }

    /// The fields an extension or a widget declares, by the settings file's path; nil when it is not on this Mac. One that lets
    /// it read a sign-in counts as a password: it never goes, comes or is changed.
    func manifest(for path: String) -> Manifest? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 3 else { return nil }
        let file = parts[0] == "ExtensionData" ? "Extensions/\(parts[1])/extension.json" : "Widgets/\(parts[1])/widget.json"
        guard var manifest = (try? Data(contentsOf: url(.support, file))).flatMap(Self.manifest(in:)) else { return nil }
        let signIns = manifest.plain.filter { marks.isSignIn(path, $0) }
        manifest.plain.subtract(signIns)
        manifest.passwords.formUnion(signIns)
        return manifest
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
            guard try reachable(root, path) == .file else { try standing(root); return nil }
            return try .file(url(root, path))
        case .field(let root, let path, let name):
            guard try reachable(root, path) == .file else { try standing(root); return nil }
            return try SetupJSON.read(Data(contentsOf: url(root, path))).fields[name].map { .bytes(try SetupJSON.line($0)) }
        }
    }

    /// A root whose drive is out, also when a link to it is all that is left here. Nothing is known of what is in it.
    func isOut(_ root: SetupRoot) -> Bool {
        var facts = stat()
        let path = roots[root]!.path(percentEncoded: false), at = path.hasSuffix("/") ? String(path.dropLast()) : path
        return stat(at, &facts) != 0 && (picked.contains(root) || lstat(at, &facts) == 0)
    }

    static let isGone = "is not there"
    /// Why nothing can come into a root; nil when it can. One that is not there yet is made.
    func shut(_ root: SetupRoot) -> String? {
        if isOut(root) { return Self.isGone }
        guard exists(roots[root]!) else { return nil }
        return (try? Self.names(in: roots[root]!)) == nil || access(path(of: root), W_OK | X_OK) != 0 ? "cannot be opened" : nil
    }

    /// `file` with its hash, `other` for what holds the name without being a file Pilot can read, `unknown` when nobody can
    /// tell: a name that did not answer is not a name that is taken.
    enum There { case nothing, file(String), other, unknown(Int32) }
    /// Why a name does not come, `taken` when it was looked for under another number already.
    static func why(_ error: Int32, taken: Bool) -> String {
        if error == ENAMETOOLONG { return taken ? "its name is taken on this Mac, with no room for a number" : "its name is too long" }
        return "it could not be looked up: \(String(cString: strerror(error)))"
    }
    /// What has a name. It looks at the name alone: before anything is written there, isFolder looks at the folders above.
    func look(_ root: SetupRoot, _ path: String) -> There {
        var facts = stat()
        guard lstat(url(root, path).path(percentEncoded: false), &facts) == 0 else {
            return errno == ENOENT ? .nothing : .unknown(errno)
        }
        guard facts.st_mode & S_IFMT == S_IFREG, let hash = try? SetupValue.sha(of: url(root, path)).hash else { return .other }
        return .file(hash)
    }

    /// Whether a name in Pilot's folder is short enough to be written, and to be moved aside when it leaves.
    func fits(_ path: String) -> Bool { SetupPlace.isPlain(path) && path.utf8.count < longest }

    /// Asked after a place was found empty and before anything is made in it: a folder that went takes its files with it.
    func standing(_ root: SetupRoot) throws {
        if access(path(of: root), F_OK) != 0 { throw SetupError("your \(root.rawValue) folder is not there.") }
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
