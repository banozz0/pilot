import Foundation
import PilotCore

/// What Pilot alone knows and a saved setup says: its version, the theme in use, its web apps.
public struct SetupFacts: Codable, Sendable {
    public var pilot: String
    public var theme: SetupContents.Listed?
    public var webApps: [SetupContents.WebApp]
    public init(pilot: String, theme: SetupContents.Listed? = nil, webApps: [SetupContents.WebApp] = []) {
        self.pilot = pilot; self.theme = theme; self.webApps = webApps
    }
}

extension SetupStore {
    /// This Mac's whole setup as it goes to another Mac: what is marked to go, paths from `~`, Pilot's own extensions and
    /// widgets by name, placements without their screen. Passwords were never read.
    public func outgoing(_ facts: SetupFacts, title: (String) -> String? = { _ in nil }) throws -> Setup {
        let snapshot = try snapshot()
        var setup = Setup(contents: SetupContents(pilot: facts.pilot, mac: macName, saved: now()))
        setup.contents.theme = facts.theme
        setup.contents.webApps = facts.webApps
        var extensions: Set<String> = [], widgets: Set<String> = []
        for (place, held) in snapshot.values {
            guard let (value, kind) = try goes(place, held, extensions: &extensions, widgets: &widgets) else { continue }
            setup.values[place] = value.value
            setup.kinds[place] = kind
            if value.homes { setup.homes.insert(place) }
        }
        func listed(_ id: String, _ folder: String, _ file: String) -> SetupContents.Listed {
            let manifest = (try? Data(contentsOf: url(.support, "\(folder)/\(id)/\(file)"))).flatMap { try? SetupJSON.read($0) }
            return .init(id: id, title: manifest?.fields["title"]?.string, version: manifest?.fields["version"]?.string)
        }
        setup.contents.extensions = extensions.sorted().map { listed($0, "Extensions", "extension.json") }
        setup.contents.widgets = widgets.sorted().map { listed($0, "Widgets", "widget.json") }
        setup.contents.passwords = passwords(in: snapshot)
        setup.contents.apps = Self.apps(in: setup).map { .init(id: $0, title: title($0)) }
        return setup
    }

    private func goes(_ place: SetupPlace, _ held: SetupValue, extensions: inout Set<String>, widgets: inout Set<String>) throws
        -> (value: (value: SetupValue, homes: Bool), kind: SetupKind)? {
        func text(_ data: Data, _ kind: SetupKind) -> (value: (value: SetupValue, homes: Bool), kind: SetupKind) {
            SetupHome.json(data) { SetupHome.shorten($0, home) }.map { ((.bytes($0), true), kind) } ?? ((held, false), kind)
        }
        switch place {
        case .setting(let key):
            switch marks.mark(setting: key) {
            case .goes(let kind):
                if marks.asks(key) { return try (held.setting() as? String).flatMap(Self.withoutLogin).map { ((try .setting($0), false), kind) } }
                let value = try held.setting(), next = try SetupValue.setting(SetupHome.map(value) { SetupHome.shorten($0, home) })
                return ((next.identity == held.identity ? held : next, next.identity != held.identity), kind)
            case .after(let kind):
                // Only whether it is on: the rest is how this Mac's own Dock and menu bar were before.
                return ((try .setting(Self.isOn(held)), false), kind)
            default: return nil
            }
        case .field(let root, let path, _):
            guard case .goes(let kind)? = marks.mark(file: "\(root.rawValue)/\(path)") else { return nil }
            return text(try held.data(), kind)
        case .file(let root, let path):
            guard case .goes(let kind)? = marks.mark(file: "\(root.rawValue)/\(path)") else { return nil }
            if root == .support, let (folder, id) = Self.code(path) {
                if folder == "Extensions", marks.pilots.extensions.contains(id) { extensions.insert(id); return nil }
                if folder == "Widgets", marks.pilots.widgets.contains(id) { widgets.insert(id); return nil }
            }
            guard root == .support, SetupMerge.lists[path] != nil else { return ((held, false), kind) }
            guard path == "widgets.json" else { return text(try held.data(), kind) }
            let placed = try SetupMerge.withoutScreens(held.data())
            let short = SetupHome.json(placed) { SetupHome.shorten($0, home) }
            return ((.bytes(short ?? placed), short != nil), kind)
        }
    }

    /// A server's address alone: a login or a key can stand in the rest of it.
    static func withoutLogin(_ address: String) -> String? {
        guard var parts = URLComponents(string: address), parts.host != nil else { return nil }
        (parts.user, parts.password, parts.query, parts.fragment) = (nil, nil, nil, nil)
        return parts.string
    }

    /// `Extensions/<id>/…` or `Widgets/<id>/…`.
    static func code(_ path: String) -> (folder: String, id: String)? {
        let parts = path.split(separator: "/").map(String.init)
        return parts.count > 2 && ["Extensions", "Widgets"].contains(parts[0]) ? (parts[0], parts[1]) : nil
    }

    /// The Dock's and the top bar's switch: kept as JSON with what macOS had before.
    static func isOn(_ value: SetupValue?) -> Bool {
        guard let held = try? value?.setting() else { return false }
        if let on = held as? Bool { return on }
        guard let data = held as? Data, case .bool(let on)? = (try? SetupJSON.read(data))?.fields["isOn"] else { return false }
        return on
    }

    /// "GitHub: Token" for each password an extension or widget here asks for.
    private func passwords(in snapshot: Snapshot) -> [String] {
        var names: [String] = []
        for case .file(.support, let path) in snapshot.values.keys {
            guard let (folder, id) = Self.code(path), path == "\(folder)/\(id)/\(folder == "Extensions" ? "extension.json" : "widget.json")" else { continue }
            guard let data = try? snapshot.values[.file(.support, path)]?.data(), let manifest = Self.manifest(in: data) else { continue }
            names += manifest.passwords.map { "\(manifest.title.isEmpty ? id : manifest.title): \($0)" }
        }
        return names.sorted()
    }

    /// The bundle ids a setup's keys and rings open.
    static func apps(in setup: Setup) -> [String] {
        var found: Set<String> = []
        for path in ["binds.json", "rings.json"] {
            guard let data = try? setup.values[.file(.support, path)]?.data(), let json = try? SetupJSON.read(data) else { continue }
            for row in json.fields["apps"]?.items ?? [] { if let app = row.fields["app"]?.string { found.insert(app) } }
            _ = SetupJSON.map(json) { text in
                switch AppLink(id: text) {
                case .open(let bundle)?, .url(let bundle, _)?, .privateWindow(let bundle)?: found.insert(bundle)
                default: break
                }
                return text
            }
        }
        return found.sorted()
    }
}
