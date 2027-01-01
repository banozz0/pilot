import Foundation
import PilotCore

/// What Pilot alone knows and a saved setup says: its version, the theme in use, its web apps.
public struct SetupFacts: Codable, Sendable {
    public var pilot: String
    public var theme: SetupContents.Listed?
    public var webApps: [SetupContents.WebApp]
    public var macOS: String?, macID: String?
    /// What Pilot itself could not read of them.
    public var left: [SetupLeftOut]?
    /// The keys typed into Pilot itself, by name: "OpenAI API key". Never the keys.
    public var keys: [String]?
    public init(pilot: String, theme: SetupContents.Listed? = nil, webApps: [SetupContents.WebApp] = []) {
        self.pilot = pilot; self.theme = theme; self.webApps = webApps
    }
}

extension SetupStore {
    /// This Mac's whole setup as it goes to another Mac: what is marked to go, home paths marked, Pilot's own themes,
    /// extensions and widgets by name, placements without their screen. Passwords were never read.
    public func outgoing(_ facts: SetupFacts, title: (String) -> String? = { _ in nil }) throws -> Setup {
        let snapshot = try snapshot(SetupRoot.allCases), home = SetupHome(home: home, mark: try freeMark(in: snapshot))
        var setup = Setup(contents: SetupContents(pilot: facts.pilot, mac: macName, saved: now(), list: marks.version))
        setup.contents.home = home.mark
        (setup.contents.macOS, setup.contents.macID) = (facts.macOS, facts.macID)
        setup.contents.theme = facts.theme
        setup.left = snapshot.left + (facts.left ?? [])
        for var app in facts.webApps {
            guard let url = Self.withoutSignIn(app.url) else { setup.left.append(.init(name: app.name, why: SetupLeft.unread.rawValue, place: "webApps")); continue }
            app.url = url
            setup.contents.webApps.append(app)
        }
        var extensions: Set<String> = [], widgets: Set<String> = []
        for (place, held) in snapshot.values {
            guard let (value, kind) = try goes(place, held, home, extensions: &extensions, widgets: &widgets, left: &setup.left) else { continue }
            setup.values[place] = value.value
            setup.kinds[place] = kind
            if value.homes { setup.homes.insert(place) }
            if try names(value.value) { setup.inside.insert(place) }
        }
        setup.left.sort { ($0.why, $0.name) < ($1.why, $1.name) }
        setup.contents.left = counted(setup.left)
        setup.contents.themes = try Self.names(in: url(.support, "ThemeSystem/packs"))?.filter(marks.pilots.themes.contains).map { listed($0, "ThemeSystem/packs", "manifest.json") } ?? []
        func listed(_ id: String, _ folder: String, _ file: String) -> SetupContents.Listed {
            let manifest = (try? Data(contentsOf: url(.support, "\(folder)/\(id)/\(file)"))).flatMap { try? SetupJSON.read($0) }
            var listed = SetupContents.Listed(id: id, title: manifest?.fields["title"]?.string, version: manifest?.fields["version"]?.string)
            listed.digest = ThemeInstaller.digest(of: url(.support, "\(folder)/\(id)"))
            return listed
        }
        setup.contents.extensions = extensions.sorted().map { listed($0, "Extensions", "extension.json") }
        setup.contents.widgets = widgets.sorted().map { listed($0, "Widgets", "widget.json") }
        setup.contents.passwords = (facts.keys ?? []) + passwords(in: snapshot)
        setup.contents.apps = Self.apps(in: setup).map { .init(id: $0, title: title($0)) }
        return setup
    }

    /// What the file says of it: for each reason and line of the list how many, never which.
    private func counted(_ left: [SetupLeftOut]) -> [SetupContents.Left] {
        var counts: [SetupContents.Left: Int] = [:]
        for one in left {
            let lines = one.place.map { SetupContents.fields.contains($0) ? [$0] : marks.lines(for: $0) } ?? []
            for line in lines.isEmpty ? [nil] : lines.map(Optional.some) { counts[.init(why: one.why, item: line, count: 0), default: 0] += 1 }
        }
        return counts.map { .init(why: $0.key.why, item: $0.key.item, count: $0.value) }.sorted { ($0.why, $0.item ?? "") < ($1.why, $1.item ?? "") }
    }

    /// A mark for the home folder that stands in none of the texts it may be written into.
    private func freeMark(in snapshot: Snapshot) throws -> String {
        var texts: [Data] = []
        for (place, value) in snapshot.values {
            if case .file(let root, let path) = place, root != .support || SetupMerge.lists[path] == nil { continue }
            texts.append(try value.data())
        }
        return SetupHome.mark { mark in texts.contains { Self.holds($0, mark) } }
    }

    /// Whether a text is in it, as JSON may spell it too, and a property list with a letter outside ASCII.
    private static func holds(_ data: Data, _ text: String) -> Bool {
        [Data(text.utf8), Data(text.replacingOccurrences(of: "/", with: "\\/").utf8), text.data(using: .utf16BigEndian)!].contains { data.range(of: $0) != nil }
    }

    /// Whether the home folder is still in it: in a text that does not start with it, or a file that goes as it is. A file over
    /// 8 MB is a picture or a film. A longer name that starts the same counts too: it is another home folder.
    private func names(_ value: SetupValue) throws -> Bool {
        guard value.size > 0, value.size < 8 << 20 else { return false }
        return Self.holds(try value.data(), home)
    }

    /// A setting's value as it may leave this Mac: an AI server's address without its login, the tiling without this Mac's
    /// screens. Nil when it does not read.
    private func leaving(_ key: String, _ held: SetupValue) throws -> Any? {
        let value = try held.setting()
        if marks.asks(key) { return (value as? String).flatMap(Self.withoutLogin) }
        if key == SetupMerge.tiling { return (value as? Data).flatMap { try? SetupMerge.withoutRooms($0) } }
        return value
    }

    private func goes(_ place: SetupPlace, _ held: SetupValue, _ home: SetupHome, extensions: inout Set<String>, widgets: inout Set<String>, left: inout [SetupLeftOut]) throws
        -> (value: (value: SetupValue, homes: Bool), kind: SetupKind)? {
        func text(_ data: Data, _ kind: SetupKind) -> (value: (value: SetupValue, homes: Bool), kind: SetupKind) {
            SetupHome.json(data, home.shorten).map { ((.bytes($0), true), kind) } ?? ((held, false), kind)
        }
        switch place {
        case .setting(let key):
            switch marks.mark(setting: key) {
            case .goes(let kind):
                guard let value = try leaving(key, held) else {
                    left.append(.init(name: key, why: SetupLeft.unread.rawValue, place: place.description))
                    return nil
                }
                let plain = try SetupValue.setting(value), next = try SetupValue.setting(SetupHome.map(value, home.shorten))
                return ((next.identity == held.identity ? held : next, next.identity != plain.identity), kind)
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
            let short = SetupHome.json(placed, home.shorten)
            return ((.bytes(short ?? placed), short != nil), kind)
        }
    }

    /// A server's address alone: a login or a key can stand in the rest of it.
    static func withoutLogin(_ address: String) -> String? {
        guard var parts = URLComponents(string: address), parts.host != nil else { return nil }
        (parts.user, parts.password, parts.query, parts.fragment) = (nil, nil, nil, nil)
        return parts.string
    }

    /// A page's address without the name and password in it; what else is in it may be the page's own way to itself.
    /// Nil when it does not read: then nobody knows what is in it.
    static func withoutSignIn(_ address: String) -> String? {
        guard var parts = URLComponents(string: address) else { return nil }
        guard parts.user != nil || parts.password != nil else { return address }
        (parts.user, parts.password) = (nil, nil)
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
            // A preset's further keys are rows here too, and name no app (BindStore.keysID).
            for row in json.fields["apps"]?.items ?? [] { if let app = row.fields["app"]?.string, !BindStore.isPresetKeys(app) { found.insert(app) } }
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
