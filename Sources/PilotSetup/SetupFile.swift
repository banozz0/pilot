import Foundation
import PilotCore

/// A saved setup: what it says about itself and every thing in it. On disk a `.pilotsetup`, a plain zip of `contents.json`
/// and `pieces/`, each piece named by its sha256 (spec setup-on-every-mac, section 4).
public struct SetupContents: Codable, Sendable {
    /// The newest form this Pilot reads and writes.
    public static let form = 1
    /// A setting or field up to this size is in contents.json itself.
    static let inline = 4_096
    /// The newest form of one item. When a list changes shape its items alone go up, and an older Pilot leaves them out by name.
    static let itemForm = 1

    public struct Item: Codable, Sendable {
        public var place: String
        /// Nil for what is in a kept copy only.
        public var kind: String?
        var form: Int?
        public var hash: String, size: Int
        var value: Data?
        var executable: Bool?
        var created: Date?, modified: Date?
        /// Texts in it that start with the home folder have the file's mark in its place.
        var homes: Bool?
        /// A text in it names the home folder somewhere inside, and goes as it is: a script, a note.
        var inside: Bool?
    }

    public struct Listed: Codable, Equatable, Sendable {
        public var id: String, title: String?, version: String?
        /// Its files as they were here, hashed as Pilot's list online hashes a theme's: another one there says that it was edited, or is
        /// of another version.
        public var digest: String?
        public init(id: String, title: String? = nil, version: String? = nil) { self.id = id; self.title = title; self.version = version }
    }

    public struct WebApp: Codable, Equatable, Sendable {
        public var name: String, url: String
        public var externalBrowser: String?, account: String?, sameSiteHosts: [String]?
        /// WebAppSettings as Pilot saves them.
        public var settings: JSONValue?
        public init(name: String, url: String, externalBrowser: String? = nil, account: String? = nil, sameSiteHosts: [String]? = nil, settings: JSONValue? = nil) {
            self.name = name; self.url = url; self.externalBrowser = externalBrowser; self.account = account; self.sameSiteHosts = sameSiteHosts; self.settings = settings
        }
    }

    public struct Kept: Codable, Equatable, Sendable {
        /// The places this copy speaks for.
        public var covers: [String]
        /// What it was made before: "Mac mini's setup".
        public var before: String
        /// What was there and is not in this copy, by place: a way back leaves it alone.
        var unread: [String] = []
        /// The last opening before it (SetupCame.number).
        public var came = 0
    }

    /// How much was there and did not go. A file that was sent cannot be called back, so it holds no name and no path: those
    /// are in SetupLeftOut, on this Mac alone.
    public struct Left: Codable, Equatable, Hashable, Sendable {
        /// A SetupLeft, or a newer Pilot's own.
        public var why: String
        /// The line of Pilot's own list it falls under ("support/Scripts/**"), or the field of this file it is missing from
        /// ("webApps"); nil for what is on no list.
        public var item: String?
        public var count: Int
    }

    /// What a left-out thing can be missing from when it is no item.
    static let fields: Set<String> = ["webApps", "theme"]

    public var form = Self.form
    /// The version of the list (Packaging/setup-items.json) it was made with: what is on that list and neither in `items` nor
    /// in `left` was not set on that Mac. What came on the list later was not known there.
    public var list: Int
    /// Set when the rest is locked with a password; by what, for a Pilot that knows it.
    public var locked: String?
    /// What stands for the home folder in items with `homes`.
    public var home: String?
    public var pilot: String
    public var macOS: String?
    public var mac: String
    /// The same for each file from one Mac, whatever it is called: made at random by Pilot.
    public var macID: String?
    public var saved: Date
    public var items: [Item] = []
    /// Of Pilot's list, by name: fetched again on the other Mac.
    public var themes: [Listed] = [], extensions: [Listed] = [], widgets: [Listed] = []
    public var webApps: [WebApp] = []
    /// The apps its keys and rings open, by bundle id: one this Mac lacks is named before anything is taken.
    public var apps: [Listed] = []
    /// The theme in use, which the other Mac puts on with a press.
    public var theme: Listed?
    /// What was typed here and never goes: "GitHub: token".
    public var passwords: [String] = []
    public var left: [Left] = []
    /// What of a newer Pilot's file was not read, kept with what was while the change waits.
    var newer: [String]?
    /// Set in a copy kept on this Mac before a change.
    public var kept: Kept?

    public init(pilot: String, mac: String, saved: Date, list: Int) { self.pilot = pilot; self.mac = mac; self.saved = saved; self.list = list }

    /// Pilot shows these and counts with them, and anybody may have written them: each text is one short line, each number small.
    fileprivate mutating func clean() {
        func line(_ text: inout String?) { text = text.map { SetupPlace.line($0) } }
        func list(_ all: inout [Listed]) { all = all.prefix(1_000).map(one) }
        func one(_ listed: Listed) -> Listed {
            var listed = listed
            listed.id = SetupPlace.line(listed.id)
            line(&listed.title); line(&listed.version); line(&listed.digest)
            return listed
        }
        (pilot, mac, self.list) = (SetupPlace.line(pilot), SetupPlace.line(mac), min(max(self.list, 0), 1_000_000))
        line(&macOS); line(&macID)
        newer = newer.map { $0.prefix(1_000).map { SetupPlace.line($0) } }
        // Not before Pilot was, nor in a year no calendar has.
        saved = min(max(saved, Date(timeIntervalSinceReferenceDate: 0)), Date(timeIntervalSinceReferenceDate: 6e9))
        list(&themes); list(&extensions); list(&widgets); list(&apps)
        theme = theme.map(one)
        passwords = passwords.prefix(1_000).map { SetupPlace.line($0) }
        left = left.prefix(1_000).map { .init(why: SetupPlace.line($0.why), item: $0.item.map { SetupPlace.line($0) }, count: min(max($0.count, 0), 1_000_000)) }
        webApps = webApps.prefix(1_000).filter { $0.url.utf8.count <= 2_000 && SetupPlace.line($0.url, 2_000) == $0.url }.map { app in
            var app = app
            app.name = SetupPlace.line(app.name)
            line(&app.account)
            return app
        }
    }
}

/// A setup read from a file or about to be written: its contents, and each place's value.
public struct Setup: Sendable {
    public var contents: SetupContents
    public var values: [SetupPlace: SetupValue] = [:]
    public var kinds: [SetupPlace: SetupKind] = [:]
    var homes: Set<SetupPlace> = [], inside: Set<SetupPlace> = []
    /// Items a newer Pilot wrote: listed, never taken.
    public var newer: [String] = []
    /// What did not go, by name: for the popup on this Mac, never written.
    public var left: [SetupLeftOut] = []

    public init(contents: SetupContents) { self.contents = contents }

    /// What a place holds on a Mac whose home folder is `home`.
    func value(_ place: SetupPlace, _ value: SetupValue, home: String) -> SetupValue {
        guard homes.contains(place), let mark = contents.home, let data = try? value.data() else { return value }
        let home = SetupHome(home: home, mark: mark)
        if case .setting = place {
            guard let held = try? value.setting() else { return value }
            return (try? SetupValue.setting(SetupHome.map(held, home.lengthen))) ?? value
        }
        return SetupHome.json(data, home.lengthen).map { value.with($0) } ?? value
    }
}

public enum SetupFile {
    public static let fileExtension = "pilotsetup"
    static let contentsName = "contents.json", pieces = "pieces/"
    static let contentsLimit = 64 << 20

    // MARK: Writing

    /// Writes `setup` whole beside `url`, reads it back, and only then gives it its name. A `new` file never takes the place
    /// of one that is there, not even one made a moment ago.
    public static func write(_ setup: Setup, to url: URL, new: Bool = false) throws {
        let part = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).\(UUID().uuidString.prefix(8)).part")
        defer { try? FileManager.default.removeItem(at: part) }
        try put(setup, in: part)
        try same(setup, read(part))
        let from = part.path(percentEncoded: false), to = url.path(percentEncoded: false)
        if new, renamex_np(from, to, UInt32(RENAME_EXCL)) != 0 {
            // A disk that cannot do it in one go (a network's) is looked at first.
            guard errno == ENOTSUP || errno == EINVAL, !FileManager.default.fileExists(atPath: to), rename(from, to) == 0 else { throw SetupError("there is a file of that name already, or it could not be put in place") }
        } else if !new, rename(from, to) != 0 { throw SetupError("the file could not be put in place") }
    }

    private static func put(_ setup: Setup, in url: URL) throws {
        var contents = setup.contents
        contents.items = []
        contents.newer = setup.newer.isEmpty ? nil : setup.newer
        let zip = try ZipWriter(url)
        var written: Set<String> = []
        for (place, value) in setup.values.sorted(by: { $0.key < $1.key }) {
            var item = SetupContents.Item(place: place.description, kind: setup.kinds[place]?.rawValue, hash: value.hash, size: value.size)
            item.form = SetupContents.itemForm
            item.executable = value.executable ? true : nil
            item.created = value.created
            item.modified = value.modified
            item.homes = setup.homes.contains(place) ? true : nil
            item.inside = setup.inside.contains(place) ? true : nil
            if case .file = place {} else if value.size <= SetupContents.inline { item.value = try Data(value.data()) }
            if item.value == nil, written.insert(value.hash).inserted {
                // The bytes are hashed as they go in: a file that changed since it was read stops the save.
                guard try zip.add(pieces + value.hash, value.content) == value.hash else { throw SetupError("\(name(place)) changed while it was being saved") }
            }
            contents.items.append(item)
        }
        let json = try SetupJSON.line(contents)
        guard json.count <= contentsLimit else { throw SetupError("the setup holds too many things for one file") }
        _ = try zip.add(contentsName, .bytes(json))
        try zip.finish()
    }

    /// Everything that was to be written is in the file that was read back, and nothing else is.
    static func same(_ written: Setup, _ back: Setup) throws {
        guard written.values.count == back.values.count, back.newer == written.newer else { throw SetupError("the saved file does not hold everything") }
        for (place, value) in written.values where back.values[place]?.hash != value.hash || back.values[place]?.executable != value.executable {
            throw SetupError("\(name(place)) did not read back from the saved file")
        }
    }

    static func name(_ place: SetupPlace) -> String { place.path?.path ?? "a setting" }

    // MARK: Reading

    /// The whole file, checked: each piece there, its hash right, each place plain and named once. Anything less takes nothing.
    public static func read(_ url: URL) throws -> Setup {
        let zip = try ZipReader(url)
        struct Head: Decodable { var form: Int, locked: String? }
        guard let json = try zip.checked(contentsName, limit: contentsLimit), let head = try? JSONDecoder().decode(Head.self, from: json) else { throw ZipReader.notOurs }
        guard head.form <= SetupContents.form, head.locked == nil else { throw SetupError("This setup needs a newer Pilot. Update Pilot first.") }
        var contents: SetupContents
        do { contents = try JSONDecoder().decode(SetupContents.self, from: json) } catch { throw SetupError("The setup is damaged. Pilot can't read its list.") }
        if let home = contents.home, !SetupHome.isMark(home) { throw SetupError("The setup is damaged. Pilot can't read its home folder.") }
        let items = contents.items
        contents.items = []
        contents.clean()
        var setup = Setup(contents: contents), seen: Set<String> = [], checked: Set<String> = []
        setup.newer = contents.newer ?? []
        for item in items {
            func damaged(_ why: String) -> SetupError { SetupError("The setup is damaged. \(SetupPlace.line(item.place)) \(why).") }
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
                if item.place.contains("..") || item.place.contains("//") || item.place.contains(":/") { throw SetupError("The setup is not safe to open, because it names a place outside Pilot.") }
                setup.newer.append(SetupPlace.line(item.place))
                continue
            }
            guard (item.form ?? 1) <= SetupContents.itemForm else { setup.newer.append(SetupPlace.line(item.place)); continue }
            guard seen.insert(place.folded).inserted else { throw damaged("is in it twice") }
            if let kind = item.kind {
                guard let known = SetupKind(rawValue: kind) else { setup.newer.append(SetupPlace.line(item.place)); continue }
                setup.kinds[place] = known
            }
            let executable = item.executable == true
            var value = SetupValue(content: .bytes(data), identity: item.hash + (executable ? "+x" : ""), hash: item.hash, executable: executable)
            if case .setting = place {
                guard let held = try? SetupValue.setting(value.setting()) else { throw damaged("does not read") }
                value.identity = held.identity
            }
            let sane = { (date: Date?) in date.flatMap { (0...6e9).contains($0.timeIntervalSince1970) ? $0 : nil } }
            (value.created, value.modified) = (sane(item.created), sane(item.modified))
            if item.homes == true { setup.homes.insert(place) }
            if item.inside == true { setup.inside.insert(place) }
            setup.values[place] = value
        }
        setup.newer = Array(setup.newer.prefix(1_000))
        let paths = setup.values.keys.compactMap(\.path), files = Set(paths.map { SetupPlace.file($0.root, $0.path).folded })
        let folders = Set(paths.map { SetupPlace.file($0.root, ($0.path as NSString).deletingLastPathComponent) })
        if let folder = folders.first(where: { files.contains($0.folded) || $0.above.contains(where: files.contains) }) { throw SetupError("The setup is damaged. \(SetupPlace.line(SetupFile.name(folder))) is in it as a folder and as a file.") }
        return setup
    }
}
