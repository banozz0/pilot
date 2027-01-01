import Foundation

/// A saved setup: what it says about itself and every thing in it. On disk a `.pilotsetup`, a plain zip of `contents.json`
/// and `pieces/`, each piece named by its sha256 (spec setup-on-every-mac, section 4).
public struct SetupContents: Codable, Sendable {
    /// The newest form this Pilot reads and writes.
    public static let form = 1
    /// A setting or field up to this size is in contents.json itself.
    static let inline = 4_096

    public struct Item: Codable, Sendable {
        public var place: String
        /// Nil for what is in a kept copy only.
        public var kind: String?
        public var hash: String, size: Int
        var value: Data?
        var executable: Bool?
        var created: Date?, modified: Date?
        /// Its paths in the home folder are written from `~`.
        var homes: Bool?
    }

    public struct Listed: Codable, Equatable, Sendable {
        public var id: String, title: String?, version: String?
        public init(id: String, title: String? = nil, version: String? = nil) { self.id = id; self.title = title; self.version = version }
    }

    public struct WebApp: Codable, Equatable, Sendable {
        public var name: String, url: String
        public var externalBrowser: String?, account: String?
        public init(name: String, url: String, externalBrowser: String? = nil, account: String? = nil) {
            self.name = name; self.url = url; self.externalBrowser = externalBrowser; self.account = account
        }
    }

    public struct Kept: Codable, Equatable, Sendable {
        /// The places this copy speaks for, and the folders they were in.
        public var covers: [String], roots: [String: String]
        /// What it was made before: "Mac mini's setup".
        public var before: String
    }

    public var form = Self.form
    public var pilot: String
    public var mac: String
    public var saved: Date
    public var items: [Item] = []
    /// Of Pilot's list, by name: fetched again on the other Mac.
    public var extensions: [Listed] = [], widgets: [Listed] = []
    public var webApps: [WebApp] = []
    /// The apps its keys and rings open, by bundle id: one this Mac lacks is named before anything is taken.
    public var apps: [Listed] = []
    /// The theme in use, which the other Mac puts on with a press.
    public var theme: Listed?
    /// What was typed here and never goes: "GitHub: token".
    public var passwords: [String] = []
    /// Set in a copy kept on this Mac before a change.
    public var kept: Kept?

    public init(pilot: String, mac: String, saved: Date) { self.pilot = pilot; self.mac = mac; self.saved = saved }
}

/// A setup read from a file or about to be written: its contents, and each place's value.
public struct Setup: Sendable {
    public var contents: SetupContents
    public var values: [SetupPlace: SetupValue] = [:]
    public var kinds: [SetupPlace: SetupKind] = [:]
    var homes: Set<SetupPlace> = []
    /// Items a newer Pilot wrote: listed, never taken.
    public var newer: [String] = []

    public init(contents: SetupContents) { self.contents = contents }
}

public enum SetupFile {
    public static let fileExtension = "pilotsetup"
    static let contentsName = "contents.json", pieces = "pieces/"
    static let contentsLimit = 64 << 20

    // MARK: Writing

    /// Writes `setup` whole beside `url`, reads it back, and only then gives it its name.
    public static func write(_ setup: Setup, to url: URL) throws {
        let part = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).\(UUID().uuidString.prefix(8)).part")
        defer { try? FileManager.default.removeItem(at: part) }
        try put(setup, in: part)
        try same(setup, read(part))
        guard rename(part.path(percentEncoded: false), url.path(percentEncoded: false)) == 0 else { throw SetupError("the file could not be put in place") }
    }

    private static func put(_ setup: Setup, in url: URL) throws {
        var contents = setup.contents
        contents.items = []
        let zip = try ZipWriter(url)
        var written: Set<String> = []
        for (place, value) in setup.values.sorted(by: { $0.key < $1.key }) {
            var item = SetupContents.Item(place: place.description, kind: setup.kinds[place]?.rawValue, hash: value.hash, size: value.size)
            item.executable = value.executable ? true : nil
            item.created = value.created
            item.modified = value.modified
            item.homes = setup.homes.contains(place) ? true : nil
            if case .file = place {} else if value.size <= SetupContents.inline { item.value = try Data(value.data()) }
            if item.value == nil, written.insert(value.hash).inserted {
                // The bytes are hashed as they go in: a file that changed since it was read stops the save.
                guard try zip.add(pieces + value.hash, value.content) == value.hash else { throw SetupError("\(name(place)) changed while it was being saved") }
            }
            contents.items.append(item)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = try encoder.encode(contents)
        guard json.count <= contentsLimit else { throw SetupError("the setup holds too many things for one file") }
        _ = try zip.add(contentsName, .bytes(json))
        try zip.finish()
    }

    /// Everything that was to be written is in the file that was read back, and nothing else is.
    static func same(_ written: Setup, _ back: Setup) throws {
        guard written.values.count == back.values.count, back.newer.isEmpty else { throw SetupError("the saved file does not hold everything") }
        for (place, value) in written.values where back.values[place]?.hash != value.hash || back.values[place]?.executable != value.executable {
            throw SetupError("\(name(place)) did not read back from the saved file")
        }
    }

    static func name(_ place: SetupPlace) -> String { place.path?.path ?? "a setting" }

    // MARK: Reading

    /// The whole file, checked: each piece there, its hash right, each place plain and named once. Anything less takes nothing.
    public static func read(_ url: URL) throws -> Setup {
        let zip = try ZipReader(url)
        struct Form: Decodable { var form: Int }
        guard let json = try zip.checked(contentsName, limit: contentsLimit), let form = try? JSONDecoder().decode(Form.self, from: json).form else { throw ZipReader.notOurs }
        guard form <= SetupContents.form else { throw SetupError("This setup needs a newer Pilot. Update Pilot first.") }
        var contents: SetupContents
        do { contents = try JSONDecoder().decode(SetupContents.self, from: json) } catch { throw SetupError("The setup is damaged: its list does not read.") }
        let items = contents.items
        contents.items = []
        var setup = Setup(contents: contents), seen: Set<String> = [], checked: Set<String> = []
        for item in items {
            func damaged(_ why: String) -> SetupError { SetupError("The setup is damaged: \(item.place) \(why).") }
            guard item.hash.count == 64, item.hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw damaged("has no right name") }
            let data: Data
            if let held = item.value {
                guard held.count == item.size, SetupValue.sha(held) == item.hash else { throw damaged("is not as it was saved") }
                data = held
            } else {
                guard let held = try zip.data(pieces + item.hash), held.count == item.size else { throw damaged("is missing") }
                if checked.insert(item.hash).inserted, SetupValue.sha(held) != item.hash { throw damaged("is not as it was saved") }
                data = held
            }
            guard let place = SetupPlace(item.place) else {
                // A place that tries to leave its folder is an attack, never a newer Pilot's item.
                if item.place.contains("..") || item.place.contains("//") || item.place.contains(":/") { throw SetupError("The setup is not safe to open: it names a place outside Pilot.") }
                setup.newer.append(item.place)
                continue
            }
            guard seen.insert(place.folded).inserted else { throw damaged("is in it twice") }
            if let kind = item.kind {
                guard let known = SetupKind(rawValue: kind) else { setup.newer.append(item.place); continue }
                setup.kinds[place] = known
            }
            let executable = item.executable == true
            var value = SetupValue(content: .bytes(data), identity: item.hash + (executable ? "+x" : ""), hash: item.hash, executable: executable)
            if case .setting = place {
                guard let held = try? SetupValue.setting(value.setting()) else { throw damaged("does not read") }
                value.identity = held.identity
            }
            value.created = item.created
            value.modified = item.modified
            if item.homes == true { setup.homes.insert(place) }
            setup.values[place] = value
        }
        return setup
    }
}
