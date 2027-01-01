import Foundation
import PilotCore

/// The parts of a setup, each with a tick box of its own (spec setup-on-every-mac, Sven's pick Q896).
public enum SetupKind: String, CaseIterable, Codable, Sendable {
    case settings, keys, snippets, notes, theme, widgets, extensions, bar
}

/// What goes along to another Mac and what stays, read from Packaging/setup-items.json: every setting Pilot saves and every
/// file it keeps has a mark there (SetupMarksTests fails for one without). Something with no mark is never saved, never
/// taken and never touched by a way back.
public struct SetupMarks: Codable, Sendable {
    /// What Pilot reads a setting as. A value of another kind is one it does not read, and then it uses its own standard.
    public enum Shape: String, CaseIterable, Codable, Sendable { case `switch`, whole, number, texts, numbers, json, text }

    /// A setting whose write may delete what Pilot holds (clipboard rows, captures): taken only when it keeps more.
    public struct KeepsMore: Codable, Sendable {
        /// What an unset setting reads as.
        var standard: Double
        /// 0 is no limit at all.
        var zeroIsAll: Bool?
        /// Less is more: a switch that deletes while it is on.
        var lower: Bool?

        /// Whether `next` keeps at least as much as `now`; nil is unset.
        fileprivate func keeps(_ next: Double?, over now: Double?) -> Bool {
            func kept(_ value: Double?) -> Double {
                let value = value ?? standard
                if zeroIsAll == true, value <= 0 { return .infinity }
                return lower == true ? -value : value
            }
            return kept(next) >= kept(now)
        }
    }

    public struct Pilots: Codable, Sendable { public var themes: Set<String>, extensions: Set<String>, widgets: Set<String> }

    public enum Mark: Equatable, Sendable {
        case goes(SetupKind)
        /// Written by Pilot itself after its start, through its own switch: the Mac is changed with it.
        case after(SetupKind)
        /// In a kept copy only: what arrived off and was not turned on yet.
        case keptOnly
        case stays(String)
    }

    public var version: Int
    var settings: [String: [String]]
    /// By shape: the settings Pilot reads as it.
    var shapes: [String: [String]]
    /// The settings that pick an app, a page or an AI's own command.
    var picks: [String]
    /// Lists of things a person made and saved, each with an id.
    var savedById: Set<String>
    /// What Pilot reads in place of a list nobody touched, for each list of both Macs.
    var unset: [String: [String]]
    var after: [String: SetupKind]
    var union: Set<String>
    var keepsMore: [String: KeepsMore]
    /// The least and the most each number may be, as Settings allows it: one past it is refused, never brought inside.
    var ranges: [String: [Double]]
    /// The same for the numbers inside a setting or a list kept as JSON, by their path in it ("*" is any item).
    var inside: [String: [String: [Double]]]
    var asks: [String]
    var stays: [String: [String]]
    var files: [String: [String]]
    var fields: [String]
    /// An extension's settings that let it read a sign-in: typed or ticked on each Mac.
    var signIns: [String]
    /// The endings a folder's files may have when they come from another Mac.
    var types: [String: [String]]
    var keptOnly: [String]
    var fileStays: [String: [String]]
    public var pilots: Pilots

    public static func read(_ url: URL) throws -> SetupMarks { try JSONDecoder().decode(SetupMarks.self, from: Data(contentsOf: url)) }

    /// Pilot's own list of what arrived off (SetupArrivals): in a kept copy, never in a file for another Mac.
    public static let offKey = ArrivedOff.key

    // MARK: Asking

    /// A setting by its stored name; nil when it has no mark.
    public func mark(setting key: String) -> Mark? {
        if key == Self.offKey { return .keptOnly }
        if let kind = after[key] { return .after(kind) }
        for (kind, keys) in settings where keys.contains(where: { Self.names($0, key) }) { return SetupKind(rawValue: kind).map(Mark.goes) }
        for (why, keys) in stays.sorted(by: { $0.key < $1.key }) where keys.contains(where: { Self.names($0, key) }) { return .stays(why) }
        return nil
    }

    /// A file by its place ("support/binds.json", "notes/Inbox.md"); nil when it has no mark.
    public func mark(file path: String) -> Mark? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        // A hidden file is nobody's item but the one named outright: a .DS_Store or a .git folder never goes.
        let hidden = parts.contains { $0.hasPrefix(".") }
        for (kind, globs) in files {
            guard let kind = SetupKind(rawValue: kind) else { continue }
            for glob in globs where (!hidden || glob == path) && Self.matches(glob, parts) {
                return pilots(parts) ? .stays("Pilot's own, fetched again") : .goes(kind)
            }
        }
        if !hidden, keptOnly.contains(where: { Self.matches($0, parts) }) { return .keptOnly }
        guard parts.first == "support" else { return .stays("Not one of Pilot's files") }
        let inside = Array(parts.dropFirst())
        for (why, globs) in fileStays.sorted(by: { $0.key < $1.key }) {
            for glob in globs {
                let wanted = glob.split(separator: "/").map(String.init)
                guard wanted.count <= inside.count, zip(wanted, inside).allSatisfy({ Self.fits($0, $1) }) else { continue }
                return .stays(why)
            }
        }
        return nil
    }

    /// Pilot's own themes come back by themselves: only their names go, and no copy of them is kept.
    private func pilots(_ parts: [String]) -> Bool { parts.count > 3 && parts[1] == "ThemeSystem" && parts[2] == "packs" && pilots.themes.contains(parts[3]) }

    /// A file whose top-level fields are its items (an extension's settings), never the file as a whole.
    func holdsFields(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        return fields.contains { Self.matches($0, parts) }
    }

    func shapes(of key: String) -> [Shape] { Shape.allCases.filter { shapes[$0.rawValue]?.contains { Self.names($0, key) } == true } }

    /// Whether Pilot reads `value` for `key`, by the casts its own readers make.
    func reads(_ value: Any, as key: String) -> Bool {
        let number = value as? NSNumber, isBool = number.map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
        return shapes(of: key).contains { shape in
            switch shape {
            case .switch: number != nil && value as? Bool != nil
            case .whole: number != nil && !isBool && value as? Int != nil
            case .number: number != nil && !isBool
            case .texts: value is [String]
            case .numbers: value is [Double]
            case .json: (value as? Data).flatMap { try? SetupJSON.read($0) } != nil
            case .text: value is String
            }
        }
    }

    /// Whether every number of a setting from another Mac is one Settings would take. Pilot counts on with them, and a number
    /// nobody could pick would end it.
    func fits(_ value: Any, as key: String) -> Bool {
        if let data = value as? Data { return (try? SetupJSON.read(data)).map { fits($0, at: .setting(key)) } ?? true }
        let isNumber = shapes(of: key).contains { [.whole, .number, .numbers].contains($0) }
        guard let range = ranges[key] else { return !isNumber }
        return (value as? [Double] ?? [(value as? NSNumber)?.doubleValue ?? .nan]).allSatisfy { range[0] <= $0 && $0 <= range[1] }
    }

    /// The same for what is kept as JSON, by where it goes.
    func fits(_ json: SetupJSON.Value, at place: SetupPlace) -> Bool {
        switch place {
        case .setting(let key): fits(json, inside: key, most: 1_000_000)
        case .file(.canvases, _): fits(json, inside: "", most: 1e10)
        case .file(_, let path): fits(json, inside: path, most: 1_000_000)
        case .field: fits(json, inside: "", most: 1_000_000)
        }
    }

    /// `most` is for a number no range names.
    private func fits(_ json: SetupJSON.Value, inside name: String, most: Double) -> Bool {
        let ranges = (inside[name] ?? [:]).map { ($0.key.split(separator: ".").map(String.init), $0.value) }
        func look(_ value: SetupJSON.Value, _ path: [String]) -> Bool {
            if let number = value.number {
                let range = ranges.first { Self.matches($0.0, path) }?.1 ?? [-most, most]
                return range[0] <= number && number <= range[1]
            }
            if ranges.isEmpty { return value.fields.values.allSatisfy { look($0, path) } && value.items.allSatisfy { look($0, path) } }
            return value.fields.allSatisfy { look($0.value, path + [$0.key]) } && value.items.enumerated().allSatisfy { look($0.element, path + [String($0.offset)]) }
        }
        return look(json, [])
    }

    /// Whether a limit's `next` keeps at least as much as `now`. A value Pilot does not read says nothing, so it never does.
    func keepsEnough(_ next: SetupValue?, over now: SetupValue?, _ key: String) -> Bool {
        guard let rule = keepsMore[key] else { return true }
        var held: [Double?] = []
        for value in [next, now] {
            guard let value else { held.append(nil); continue }
            guard let read = try? value.setting(), reads(read, as: key), let number = read as? NSNumber else { return false }
            held.append(number.doubleValue)
        }
        return rule.keeps(held[0], over: held[1])
    }

    /// Whether `value` picks what `key` is for by its name: an app's bundle id, a web page, one of the AI commands Pilot knows.
    /// A path would start whatever lies there.
    func picksByName(_ value: String, _ key: String) -> Bool {
        guard picks.contains(where: { Self.names($0, key) }) else { return true }
        switch (key == "apps.pick.agent" ? AppRole.agent : .browser).target(value) {
        case .command(let command): return AppRole.agent.alternatives.contains(command)
        case .web: return true
        case .app(let id): return id.wholeMatch(of: /[A-Za-z0-9\-]+(\.[A-Za-z0-9_\-]+)+/) != nil
        }
    }

    /// Whether a file of that ending belongs in its folder when it comes from another Mac: a folder of pictures takes pictures.
    func belongs(_ path: String) -> Bool {
        types.first { path.hasPrefix($0.key) }.map { $0.value.contains((path as NSString).pathExtension.lowercased()) } ?? true
    }

    /// An extension's setting that lets it read a sign-in, by its settings file's path and its name.
    func isSignIn(_ path: String, _ name: String) -> Bool {
        let parts = path.split(separator: "/")
        return parts.count == 3 && parts[0] == "ExtensionData" && signIns.contains("\(parts[1])/\(name)")
    }

    func isUnion(_ key: String) -> Bool { union.contains(key) }
    /// Never written from a file: an AI's address would get the key typed on this Mac.
    func asks(_ key: String) -> Bool { asks.contains { Self.names($0, key) } }

    /// The places a kept copy covers, saved in it: one from an older Pilot says nothing about what was marked later.
    var covers: [String] {
        (settings.values.flatMap(\.self) + after.keys + [Self.offKey]).map { "setting:" + $0 }.sorted() + (files.values.flatMap(\.self) + keptOnly).sorted()
    }

    /// The lines of the list a place falls under, in the list's own words: they name nothing of this Mac's.
    func lines(for place: String) -> [String] {
        if place.hasPrefix("setting:") { return covers.filter { $0.hasPrefix("setting:") && Self.names($0, place) } }
        guard place.hasPrefix("file:") else { return [] }
        let parts = place.dropFirst("file:".count).split(separator: "/").map(String.init)
        return covers.filter { !$0.hasPrefix("setting:") && Self.leads($0.split(separator: "/").map(String.init), parts) }
    }

    static func covered(_ place: SetupPlace, by covers: [String]) -> Bool {
        switch place {
        case .setting(let key): covers.contains { $0.hasPrefix("setting:") && names(String($0.dropFirst("setting:".count)), key) }
        case .file(let root, let path), .field(let root, let path, _):
            covers.contains { !$0.hasPrefix("setting:") && matches($0, [root.rawValue] + path.split(separator: "/").map(String.init)) }
        }
    }

    /// Every file pattern that goes or is kept, for the walk over a root.
    func globs(in root: SetupRoot) -> [[String]] {
        (files.values.flatMap(\.self) + keptOnly).map { $0.split(separator: "/").map(String.init) }.filter { $0.first == root.rawValue }.map { Array($0.dropFirst()) }
    }

    // MARK: Patterns

    /// `name` or a pattern in which each `*` is any text.
    static func names(_ pattern: String, _ name: String) -> Bool {
        let pieces = pattern.split(separator: "*", omittingEmptySubsequences: false)
        guard pieces.count > 1, let head = pieces.first, let tail = pieces.last else { return pattern == name }
        guard name.count >= head.count + tail.count, name.hasPrefix(head), name.hasSuffix(tail) else { return false }
        var rest = name.dropFirst(head.count).dropLast(tail.count)
        for piece in pieces.dropFirst().dropLast() where !piece.isEmpty {
            guard let found = rest.range(of: piece) else { return false }
            rest = rest[found.upperBound...]
        }
        return true
    }

    /// Whether a folder (or link) at `parts` can hold something the pattern names.
    static func leads(_ glob: [String], _ parts: [String]) -> Bool {
        if glob.last == "**", parts.count >= glob.count { return matches(glob, parts) }
        return parts.count <= glob.count && zip(glob, parts).allSatisfy { $0 == "**" || fits($0, $1) }
    }

    /// An ending counts in any spelling, as Pilot reads it: "LIST.MD" is a note.
    private static func fits(_ pattern: String, _ part: String) -> Bool { names(pattern, part) || pattern.hasPrefix("*.") && names(pattern, part.lowercased()) }

    /// A path against `a/*/b` or `a/**`: `*` is one part or a piece of one, a closing `**` any file below.
    static func matches(_ glob: String, _ parts: [String]) -> Bool { matches(glob.split(separator: "/").map(String.init), parts) }

    private static func matches(_ wanted: [String], _ parts: [String]) -> Bool {
        if wanted.last == "**" {
            return parts.count >= wanted.count && zip(wanted.dropLast(), parts).allSatisfy { fits($0, $1) }
        }
        return wanted.count == parts.count && zip(wanted, parts).allSatisfy { fits($0, $1) }
    }
}
