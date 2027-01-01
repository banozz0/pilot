import CryptoKit
import Foundation

/// A folder a setup's files live in: Pilot's own, and the person's notes and canvases.
public enum SetupRoot: String, CaseIterable, Codable, Sendable { case support, notes, canvases }

/// One thing a setup holds, by where it is kept: a setting, a file, or one field of a file that holds settings.
public enum SetupPlace: Hashable, Sendable, Comparable, CustomStringConvertible {
    case setting(String)
    case file(SetupRoot, String)
    case field(SetupRoot, String, String)

    public var description: String {
        switch self {
        case .setting(let key): "setting:\(key)"
        case .file(let root, let path): "file:\(root.rawValue)/\(path)"
        case .field(let root, let path, let name): "field:\(root.rawValue)/\(path)#\(name)"
        }
    }

    /// Read from a file nobody checked yet: nil for anything that is not a plain path inside its root.
    public init?(_ text: String) {
        func path(_ text: Substring) -> (SetupRoot, String)? {
            guard let slash = text.firstIndex(of: "/"), let root = SetupRoot(rawValue: String(text[..<slash])) else { return nil }
            let path = String(text[text.index(after: slash)...])
            return Self.isPlain(path) ? (root, path) : nil
        }
        if text.hasPrefix("setting:") {
            let key = String(text.dropFirst("setting:".count))
            guard !key.isEmpty, key.utf8.count < 200, !key.utf8.contains(0) else { return nil }
            self = .setting(key)
        } else if text.hasPrefix("file:"), let (root, path) = path(text.dropFirst("file:".count)) {
            self = .file(root, path)
        } else if text.hasPrefix("field:") {
            let rest = text.dropFirst("field:".count)
            guard let hash = rest.firstIndex(of: "#"), let (root, path) = path(rest[..<hash]) else { return nil }
            let name = String(rest[rest.index(after: hash)...])
            guard !name.isEmpty else { return nil }
            self = .field(root, path, name)
        } else { return nil }
    }

    /// The folders it is in, by the spelling the disk tells names apart by.
    var above: [String] {
        guard let (root, path) = path else { return [] }
        return path.indices.filter { path[$0] == "/" }.map { SetupPlace.file(root, String(path[..<$0])).folded }
    }

    /// Relative, with no empty, `.` or `..` part and no odd character: it cannot leave its root.
    static func isPlain(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !path.isEmpty && path.utf8.count < 1_000 && parts.count < 40
            && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 }
            && !path.unicodeScalars.contains { isOdd($0) || $0 == ":" }
    }

    /// One that starts a new line, or turns the text after it around so that a name reads as another.
    private static func isOdd(_ letter: Unicode.Scalar) -> Bool {
        letter.value < 32 || (127..<160).contains(letter.value) || (0x2028...0x202E).contains(letter.value) || (0x2066...0x2069).contains(letter.value)
    }

    /// A text from a file as one short line to show.
    static func line(_ text: String, _ most: Int = 200) -> String { String(String(String.UnicodeScalarView(text.unicodeScalars.prefix(most * 4).filter { !isOdd($0) })).prefix(most)) }

    /// A line that names something and says why: the middle of a long one goes, so the reason stays.
    static func said(_ text: String) -> String { text.utf8.count < 400 ? line(text, 400) : "\(line(text, 240))…\(line(String(text.suffix(150)), 150))" }

    /// The path as the Mac's disk tells files apart: "Inbox.md" and "inbox.md" are one file.
    var folded: String { Self.fold(description) }
    static func fold(_ text: String) -> String { text.precomposedStringWithCanonicalMapping.lowercased() }

    var path: (root: SetupRoot, path: String)? {
        switch self {
        case .setting: nil
        case .file(let root, let path), .field(let root, let path, _): (root, path)
        }
    }

    public static func < (a: SetupPlace, b: SetupPlace) -> Bool { a.description < b.description }
}

/// What a place holds: a file's bytes, a setting's value as a property list, a field's as JSON.
public struct SetupValue: Sendable {
    public enum Content: Sendable { case bytes(Data), file(URL, size: Int) }

    public var content: Content
    /// Tells two values apart: a file's hash with its executable bit, a setting's by value and type.
    public var identity: String
    /// The content's sha256.
    public var hash: String
    public var executable = false
    public var created: Date?, modified: Date?

    public var size: Int {
        switch content {
        case .bytes(let data): data.count
        case .file(_, let size): size
        }
    }

    public func data() throws -> Data {
        switch content {
        case .bytes(let data): data
        case .file(let url, _): try Data(contentsOf: url)
        }
    }

    static func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// A file's hash, read in pieces; its size as read.
    static func sha(of url: URL) throws -> (hash: String, size: Int) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256(), size = 0
        while let piece = try handle.read(upToCount: 1 << 20), !piece.isEmpty {
            hash.update(data: piece)
            size += piece.count
        }
        return (hash.finalize().map { String(format: "%02x", $0) }.joined(), size)
    }

    // MARK: A file

    public static func file(_ url: URL) throws -> SetupValue {
        let (hash, size) = try sha(of: url)
        let facts = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        let executable = ((facts[.posixPermissions] as? Int) ?? 0) & 0o100 != 0
        var value = SetupValue(content: .file(url, size: size), identity: hash + (executable ? "+x" : ""), hash: hash, executable: executable)
        value.created = facts[.creationDate] as? Date
        value.modified = facts[.modificationDate] as? Date
        return value
    }

    /// Other bytes in the same file, with its dates.
    func with(_ data: Data) -> SetupValue {
        var value = SetupValue.bytes(data, executable: executable)
        (value.created, value.modified) = (created, modified)
        return value
    }

    /// A file's bytes without the mark that lets it run.
    var plain: SetupValue {
        marked(runs: false)
    }

    /// The same bytes with that mark or without it.
    func marked(runs: Bool) -> SetupValue {
        guard executable != runs else { return self }
        var value = self
        (value.executable, value.identity) = (runs, hash + (runs ? "+x" : ""))
        return value
    }

    public static func bytes(_ data: Data, executable: Bool = false) -> SetupValue {
        let hash = sha(data)
        return SetupValue(content: .bytes(data), identity: hash + (executable ? "+x" : ""), hash: hash, executable: executable)
    }

    // MARK: A setting

    public static func setting(_ value: Any) throws -> SetupValue {
        let data = try PropertyListSerialization.data(fromPropertyList: ["value": value], format: .binary, options: 0)
        return SetupValue(content: .bytes(data), identity: sha(Data(canonical(value).utf8)), hash: sha(data))
    }

    public func setting() throws -> Any {
        guard let held = try PropertyListSerialization.propertyList(from: data(), format: nil) as? [String: Any], let value = held["value"] else {
            throw SetupError("a setting does not read")
        }
        return value
    }

    /// One spelling per value: a dictionary's order never tells two apart, a switch is never a number.
    private static func canonical(_ value: Any) -> String {
        switch value {
        case let text as String: return "s\(text.utf8.count):\(text)"
        case let data as Data: return "d\(sha(data))"
        case let date as Date: return "t\(date.timeIntervalSinceReferenceDate)"
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
            return CFNumberIsFloatType(number) ? "f\(number.doubleValue)" : "i\(number)"
        case let list as [Any]: return "[" + list.map(canonical).joined(separator: ",") + "]"
        case let fields as [String: Any]: return "{" + fields.sorted { $0.key < $1.key }.map { canonical($0.key) + canonical($0.value) }.joined(separator: ",") + "}"
        default: return "?\(value)"
        }
    }
}

public struct SetupError: LocalizedError, Equatable {
    public let reason: String
    /// It may name something a file brought.
    public init(_ reason: String) { self.reason = SetupPlace.said(reason) }
    public var errorDescription: String? { reason }
}
