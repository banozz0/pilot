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

    /// `value` with each text changed by `change`, names of fields left alone.
    static func map(_ value: Value, _ change: (String) -> String) -> Value {
        switch value {
        case .string(let text): .string(change(text))
        case .array(let items): .array(items.map { map($0, change) })
        case .object(let fields): .object(fields.mapValues { map($0, change) })
        default: value
        }
    }
}

/// Paths in the home folder, written from `~` in a file for another Mac. Only a text that starts with the folder is a path:
/// a command that names it inside is left as it is.
enum SetupHome {
    static func shorten(_ text: String, _ home: String) -> String {
        if text == home { return "~" }
        for (head, short) in [(home + "/", "~/"), ("file://" + home + "/", "file://~/")] where text.hasPrefix(head) { return short + text.dropFirst(head.count) }
        return text
    }

    static func lengthen(_ text: String, _ home: String) -> String {
        if text == "~" { return home }
        for (short, head) in [("~/", home + "/"), ("file://~/", "file://" + home + "/")] where text.hasPrefix(short) { return head + text.dropFirst(short.count) }
        return text
    }

    /// A setting's value with every path in it changed: in lists, fields, and the JSON some settings are kept as.
    static func map(_ value: Any, _ change: (String) -> String) -> Any {
        switch value {
        case let text as String: change(text)
        case let list as [Any]: list.map { map($0, change) }
        case let fields as [String: Any]: fields.mapValues { map($0, change) }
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
