import Foundation
import PilotCore

/// The lists Pilot keeps as JSON, read and written as they are: a field this Pilot does not know travels with the rest.
enum SetupJSON {
    typealias Value = JSONValue

    static func read(_ data: Data) throws -> Value { try JSONDecoder().decode(Value.self, from: data) }

    /// As Pilot's stores write their files.
    static func file(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    /// One field's value, the same bytes for the same value.
    static func line(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    /// `value` with each text changed by `change`, the names of its fields too: some are ids with a path in them.
    static func map(_ value: Value, _ change: (String) -> String) -> Value {
        switch value {
        case .string(let text): .string(change(text))
        case .array(let items): .array(items.map { map($0, change) })
        case .object(let fields): .object(Dictionary(fields.map { (change($0.key), map($0.value, change)) }) { a, _ in a })
        default: value
        }
    }
}

/// Paths in the home folder, which another Mac has elsewhere. A text is one when it starts with the folder, alone or after a
/// prefix ("file:", "sticker:", "file://"): a command that names it inside is left as it is. In a file the folder is a mark
/// made at random for that file, so nothing a person typed can be taken for it and the way back is exact.
struct SetupHome {
    let home: String, mark: String

    static func random() -> String { "{home-" + (0..<16).map { _ in String("0123456789abcdef".randomElement()!) }.joined() + "}" }
    /// A new one, and another as long as it is `taken`.
    static func mark(_ make: () -> String = random, taken: (String) -> Bool) -> String {
        var mark = make()
        while taken(mark) { mark = make() }
        return mark
    }
    static func isMark(_ text: String) -> Bool { text.wholeMatch(of: /\{home-[0-9a-f]{16}\}/) != nil }

    func shorten(_ text: String) -> String {
        guard let at = text.range(of: home), at.upperBound == text.endIndex || text[at.upperBound] == "/" else { return text }
        let head = text[..<at.lowerBound]
        guard head.isEmpty || head.wholeMatch(of: /(?:[A-Za-z][A-Za-z0-9+.\-]*:)+(?:\/\/)?/) != nil else { return text }
        return "\(head)\(mark)\(text[at.upperBound...])"
    }

    func lengthen(_ text: String) -> String { text.replacingOccurrences(of: mark, with: home) }

    /// A setting's value with every path in it changed: in lists, fields, and the JSON some settings are kept as.
    static func map(_ value: Any, _ change: (String) -> String) -> Any {
        switch value {
        case let text as String: change(text)
        case let list as [Any]: list.map { map($0, change) }
        case let fields as [String: Any]: Dictionary(fields.map { (change($0.key), map($0.value, change)) }) { a, _ in a }
        case let data as Data: json(data, change) ?? data
        default: value
        }
    }

    /// The bytes unless a text in them changed, so a value without a path stays the same to the byte.
    static func json(_ data: Data, _ change: (String) -> String) -> Data? {
        guard let held = try? SetupJSON.read(data) else { return nil }
        let next = SetupJSON.map(held, change)
        return next == held ? nil : try? SetupJSON.line(next)
    }
}
