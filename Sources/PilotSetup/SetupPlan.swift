import Foundation
import PilotCore

/// What a press would do, worked out without writing anything: the preview shows it, the change does exactly it.
public struct SetupPlan {
    public struct Change {
        public var place: SetupPlace
        /// Nil: nothing was there.
        public var before: SetupValue?
        /// Nil: it leaves, a file to the Trash.
        public var after: SetupValue?
    }

    public struct Counts: Codable, Equatable, Sendable {
        public var added = 0, replaced = 0, removed = 0
        /// A note both Macs have with other words: this Mac's stays and the other's gets a name of its own.
        public var twice = 0
        public var total: Int { added + replaced + removed + twice }
    }

    public var changes: [Change] = []
    public var counts: [SetupKind: Counts] = [:]
    public var after = SetupAfter()
    /// Left as it is here, each with why.
    public var left: [String] = []
}

/// What waits once the change is made: for Pilot at its start, and for the person.
public struct SetupAfter: Codable, Equatable, Sendable {
    /// Pilot's own switches by stored name, which change the Mac with them: the Dock and the top bar.
    public var switches: [String: Bool] = [:]
    public var extensions: [SetupContents.Listed] = [], widgets: [SetupContents.Listed] = [], webApps: [SetupContents.WebApp] = []
    public var theme: SetupContents.Listed?
    /// What runs commands and arrived off, by name.
    public var off: [String] = []
    public var passwords: [String] = []
    /// Apps its keys open that are not on this Mac.
    public var apps: [String] = []
    public init() {}
}

/// Builds the plan that takes another Mac's setup in.
struct SetupImport {
    let store: SetupStore
    let here: SetupStore.Snapshot
    let file: Setup
    let kinds: Set<SetupKind>
    let hasApp: (String) -> Bool

    private var plan = SetupPlan()
    /// What is here by the spelling the disk tells files apart by, with what the plan already adds.
    private var places: [String: SetupPlace]
    private var next: [SetupPlace: SetupValue] = [:]
    /// What goes: the rest of a theme, or of something that waits, whose other version comes.
    private var gone: Set<SetupPlace> = []
    private var gate: Set<String> = []
    /// This Mac's commands that are on, and the quicklinks that are on or only open a web page: none of them arrives off.
    private var on: Set<String> = [], links: Set<UUID> = []
    /// The file's settings of a kind Pilot does not read.
    private var unreadSettings = 0
    /// What is off here, and the commands each setting and list here names.
    private let offHere: Set<String>, namesHere: [SetupPlace: Set<String>]

    init(store: SetupStore, here: SetupStore.Snapshot, file: Setup, kinds: Set<SetupKind>, hasApp: @escaping (String) -> Bool) {
        self.store = store; self.here = here; self.file = file; self.kinds = kinds; self.hasApp = hasApp
        places = here.spelled
        offHere = Self.offList(here[.setting(SetupMarks.offKey)])
        namesHere = Dictionary(uniqueKeysWithValues: here.values.map { ($0.key, Self.names($0.key, $0.value)) }.filter { !$0.1.isEmpty })
    }

    /// Themes and folder designs the person made come even with Theme off: nothing wears them until they are picked.
    private static func always(_ place: SetupPlace) -> Bool {
        if case .file(.support, let path) = place { path.hasPrefix("ThemeSystem/packs/") || path.hasPrefix("Your folder designs/") } else { false }
    }

    static func make(store: SetupStore, here: SetupStore.Snapshot, file: Setup, kinds: Set<SetupKind>, hasApp: @escaping (String) -> Bool) throws -> SetupPlan {
        var work = SetupImport(store: store, here: here, file: file, kinds: kinds, hasApp: hasApp)
        try work.run()
        return work.plan
    }

    private mutating func run() throws {
        var taken: [(place: SetupPlace, value: SetupValue, kind: SetupKind)] = [], strange = 0
        for (place, value) in file.values.sorted(by: { $0.key < $1.key }) {
            // The file's own word for a kind is never trusted: this Pilot's marks say what may be written, and where.
            guard let kind = kind(of: place) else { plan.left.append("\(SetupFile.name(place)): needs a newer Pilot"); continue }
            guard kinds.contains(kind) || Self.always(place) else { continue }
            var value = homes(place, value)
            if let (root, path) = place.path {
                if here.missing.contains(root) { continue }
                guard store.marks.belongs("\(root.rawValue)/\(path)") else { strange += 1; continue }
                // What may run waits in Setups/Off; nothing else that comes may.
                if root != .support || !path.hasPrefix("Scripts/") && SetupStore.code(path) == nil { value = value.plain }
            }
            taken.append((place, value, kind))
        }
        if strange > 0 { plan.left.append("\(strange) \(strange == 1 ? "file: not a kind that belongs where it was" : "files: not a kind that belongs where they were")") }
        plan.left += here.missing.sorted { $0.rawValue < $1.rawValue }.map { "Your \($0.rawValue) folder is not there, so nothing was put in it" }
        plan.left += file.newer.map { "\($0): needs a newer Pilot" }
        on = commandsHere()
        if let item = taken.first(where: { $0.place == Self.quicklinksFile }) { take(SetupMerge.lists["quicklinks.json"]!, "quicklinks.json", item.value, item.kind) }
        links = linksOn()
        for item in taken { if case .setting(let key) = item.place { try setting(key, item.value, item.kind) } }
        try fields(taken)
        for item in taken {
            guard case .file(let root, let path) = item.place else { continue }
            guard root == .support else { continue }
            if item.place == Self.quicklinksFile { continue }
            else if let list = SetupMerge.lists[path] { take(list, path, item.value, item.kind) }
            else if path.hasPrefix("Scripts/") || SetupStore.code(path) != nil { continue }
            else if path.hasPrefix("ThemeSystem/packs/") { continue }
            else if path.hasPrefix("GIFs/") { addBeside(item.place, item.value, item.kind) }
            else if at(item.place) == nil { set(item.place, item.value, item.kind) }
        }
        try code(taken)
        packs(taken)
        try notes(taken)
        hold(taken)
        finish()
    }

    private func kind(of place: SetupPlace) -> SetupKind? {
        let mark = switch place {
        case .setting(let key): store.marks.mark(setting: key)
        case .file(let root, let path), .field(let root, let path, _): store.marks.mark(file: "\(root.rawValue)/\(path)")
        }
        switch (mark, place) {
        case (.goes(let kind), .field(let root, let path, _)): return store.marks.holdsFields("\(root.rawValue)/\(path)") ? kind : nil
        case (.goes(let kind), .file(let root, let path)): return store.marks.holdsFields("\(root.rawValue)/\(path)") ? nil : kind
        case (.goes(let kind), .setting), (.after(let kind), .setting): return kind
        default: return nil
        }
    }

    private func homes(_ place: SetupPlace, _ value: SetupValue) -> SetupValue {
        guard file.homes.contains(place), let mark = file.contents.home, let data = try? value.data() else { return value }
        let home = SetupHome(home: store.home, mark: mark)
        if case .setting = place {
            guard let held = try? value.setting() else { return value }
            return (try? SetupValue.setting(SetupHome.map(held, home.lengthen))) ?? value
        }
        return SetupHome.json(data, home.lengthen).map { .bytes($0) } ?? value
    }

    // MARK: Writing into the plan

    /// What a place will hold: what the plan gives it, else what is here now, whatever its case.
    private func at(_ place: SetupPlace) -> SetupValue? {
        let spelled = places[place.folded] ?? place
        return next[spelled] ?? here[spelled]
    }

    private mutating func set(_ place: SetupPlace, _ value: SetupValue, _ kind: SetupKind?, counted: Bool = true) {
        let spelled = places[place.folded] ?? place, old = here[spelled]
        guard old?.identity != value.identity else { return }
        guard !here.isUnread(spelled) else { plan.left.append("\(SetupFile.name(spelled)): this Mac's own could not be read, so it stays"); return }
        if let (root, path) = spelled.path {
            do { try store.reachable(root, path) } catch { plan.left.append("\(path): \(error.localizedDescription)"); return }
        }
        next[spelled] = value
        places[spelled.folded] = spelled
        guard counted, let kind else { return }
        if old == nil { plan.counts[kind, default: .init()].added += 1 } else { plan.counts[kind, default: .init()].replaced += 1 }
    }

    private mutating func finish() {
        if unreadSettings > 0 { plan.left.append("\(unreadSettings) \(unreadSettings == 1 ? "setting" : "settings"): Pilot does not read \(unreadSettings == 1 ? "it" : "them")") }
        if !gate.isEmpty {
            if let value = try? SetupValue.setting(offHere.union(gate).sorted()) { set(.setting(SetupMarks.offKey), value, nil) }
        }
        if kinds.contains(.extensions) { webApps() }
        plan.changes = (next.map { .init(place: $0.key, before: here[$0.key], after: $0.value) } + gone.subtracting(next.keys).map { .init(place: $0, before: here[$0], after: nil) }).sorted { $0.place < $1.place }
        // As `waitingOff` lists them afterwards: a script's or an extension's own actions go with it.
        let units = Set(plan.after.off), links = Self.quicklinks(at(Self.quicklinksFile))
        plan.after.off = units.sorted() + gate.sorted().filter { id in !units.contains { SetupStore.unit($0, runs: id) } }
            .map { id in Quicklink.parse(id).flatMap { links[$0.id]?.name } ?? id }
        let contents = file.contents
        if kinds.contains(.extensions) { plan.after.extensions = contents.extensions.filter { valid($0.id) && !holds("Extensions/\($0.id)/extension.json") && store.marks.pilots.extensions.contains($0.id) } }
        if kinds.contains(.widgets) { plan.after.widgets = contents.widgets.filter { valid($0.id) && !holds("Widgets/\($0.id)/widget.json") && store.marks.pilots.widgets.contains($0.id) } }
        if kinds.contains(.theme) { plan.after.theme = contents.theme }
        plan.after.passwords = contents.passwords
        if kinds.contains(.keys) { plan.after.apps = contents.apps.filter { !hasApp($0.id) }.map { $0.title ?? $0.id } }
        plan.counts = plan.counts.filter { $0.value.total > 0 }
    }

    /// A web app comes whole but for what runs in its page or takes other sites for its own: that waits until it is turned on.
    private mutating func webApps() {
        for app in file.contents.webApps where ["http", "https"].contains(URL(string: app.url)?.scheme?.lowercased() ?? "") {
            let plain = app.withoutCode
            plan.after.webApps.append(plain)
            guard plain != app, let data = try? SetupJSON.line(app) else { continue }
            let unit = SetupContents.WebApp.folder + SetupValue.sha(Data("\(app.url) \(app.account ?? "")".utf8)).prefix(16)
            set(.file(.support, "\(SetupStore.offFolder)\(unit)/app.json"), .bytes(data), nil)
            plan.after.off.append(unit)
        }
    }

    /// Two versions of one folder are never mixed: what is in it here and does not come goes. False when not all of it is known.
    private mutating func clear(_ folder: String, for files: [SetupPlace]) -> Bool {
        let coming = Set(files.map(\.folded))
        guard here.isWhole(folder) else { plan.left.append("\(folder.dropLast()): this Mac's own could not be read, so it stays"); return false }
        gone.formUnion(held(in: folder).filter { !coming.contains($0.key) }.values)
        return true
    }

    /// What is in a folder of Pilot's here.
    private func held(in folder: String) -> [String: SetupPlace] {
        let inside = SetupPlace.file(.support, folder).folded
        return places.filter { $0.key.hasPrefix(inside) && here[$0.value] != nil }
    }

    private func valid(_ id: String) -> Bool { Extension.isName(id) }
    private func holds(_ path: String) -> Bool { here[.file(.support, path)] != nil }

    // MARK: Settings

    /// A limit's setting as a person knows it.
    static func limit(_ key: String) -> String {
        ["clipboard.keepCount": "How many copies Pilot keeps", "clipboard.keepDays": "How long Pilot keeps copies", "clipboard.expireSecrets": "Whether copied passwords go by themselves",
         "clipboard.secretMinutes": "How long copied passwords stay", "capture.historyCap": "How much space captures may take"][key] ?? key
    }

    static func tooLow(_ key: String) -> String { "\(limit(key)): a lower limit would delete what Pilot holds, so it stays" }

    private mutating func setting(_ key: String, _ value: SetupValue, _ kind: SetupKind) throws {
        let place = SetupPlace.setting(key), old = here[place]
        if case .after? = store.marks.mark(setting: key) {
            let on = SetupStore.isOn(value)
            if on != SetupStore.isOn(old) { plan.after.switches[key] = on; plan.counts[kind, default: .init()].replaced += 1 }
            return
        }
        guard old?.identity != value.identity else { return }
        if store.marks.asks(key) { plan.left.append("An AI server's address: type it here again"); return }
        guard let coming = try? value.setting(), store.marks.reads(coming, as: key), store.marks.fits(coming, as: key) else { unreadSettings += 1; return }
        if let pick = coming as? String, !store.marks.picksByName(pick, key) { plan.left.append("An app picked by its place: pick it here again"); return }
        guard store.marks.keepsEnough(value, over: old, key) else { plan.left.append("\(Self.limit(key)): this Mac keeps more"); return }
        if store.marks.isUnion(key), let coming = coming as? [String] {
            let held = (try? old?.setting()) as? [String], mine = held ?? store.marks.unset[key] ?? [], new = coming.filter { !mine.contains($0) }
            if !new.isEmpty || held == nil && mine.isEmpty { set(place, try .setting(mine + new), kind) }
            return
        }
        guard let data = coming as? Data else { set(place, value, kind); return }
        do {
            var next = data
            let mine = (try? old?.setting()) as? Data
            if store.marks.savedById.contains(key) { next = try SetupMerge.saved(mine, data) }
            if key == SetupMerge.tiling { next = try SetupMerge.tiling(mine, data) }
            if key == SetupMerge.dock {
                let dock = try SetupMerge.dock(mine, data, home: store.home)
                next = dock.0
                if dock.dropped > 0 { plan.left.append("\(dock.dropped) Dock \(dock.dropped == 1 ? "icon: it starts" : "icons: they start") a program from an odd place") }
            }
            if key == SetupMerge.captures {
                let captures = try SetupMerge.captures(mine, data, home: store.home)
                next = captures.0
                if captures.kept > 0 { plan.left.append("Where captures are saved: that folder is not in the home folder, so this Mac's stays") }
            }
            guard let reads = SetupMerge.settings[key] else { throw SetupError("nobody reads it") }
            try reads(next)
            set(place, try .setting(next), kind)
        } catch { unreadSettings += 1 }
    }

    /// An extension's or a widget's settings. One that is not on this Mac yet keeps them in Setups/Off until it is.
    private mutating func fields(_ taken: [(place: SetupPlace, value: SetupValue, kind: SetupKind)]) throws {
        var waiting: [String: (fields: [String: JSONValue], kind: SetupKind)] = [:]
        for item in taken {
            guard case .field(let root, let path, let name) = item.place, root == .support, let value = try? SetupJSON.read(item.value.data()) else { continue }
            let id = path.split(separator: "/")[1]
            guard valid(String(id)), !store.marks.isSignIn(path, name) else { continue }
            // Past this a number loses its last digits on the way, and what reads it may count on with it.
            guard store.marks.fits(value, at: item.place) else { plan.left.append("\(id): a setting with a number Pilot does not take"); continue }
            guard let manifest = store.manifest(for: path) else { waiting[path, default: ([:], item.kind)].fields[name] = value; continue }
            guard manifest.plain.contains(name) else { continue }
            set(item.place, item.value, item.kind)
        }
        for (path, held) in waiting { set(.file(.support, SetupStore.offFolder + path), .bytes(try SetupJSON.file(.object(held.fields))), held.kind) }
    }

    // MARK: Lists

    private mutating func take(_ list: SetupMerge.List, _ path: String, _ value: SetupValue, _ kind: SetupKind) {
        let place = SetupPlace.file(.support, path)
        do {
            var coming = try SetupJSON.read(value.data())
            guard store.marks.fits(coming, at: place) else { throw SetupError("has a number in it that Pilot does not take") }
            let mine = try at(place).map { held -> JSONValue in
                do { return try SetupJSON.read(held.data()) } catch { throw SetupError("does not read on this Mac") }
            }
            if path == "binds.json" {
                coming = SetupMerge.commandsOff(coming, arrivesOff)
            }
            if path == SetupMerge.widgets { coming = SetupMerge.placed(try SetupJSON.read(SetupMerge.withoutScreens(SetupJSON.file(coming))), over: mine) }
            let (merged, counts) = try list.merge(mine, coming)
            guard merged != mine else { return }
            let data = try SetupJSON.file(merged)
            do { try list.reads(data) } catch { throw SetupError("does not read in this Pilot") }
            set(place, .bytes(data), kind, counted: false)
            guard next[place] != nil else { return }
            plan.counts[kind, default: .init()].added += counts.added
            plan.counts[kind, default: .init()].replaced += max(counts.replaced, counts.added == 0 ? 1 : 0)
        } catch { plan.left.append("\(path): \(error.localizedDescription)") }
    }

    // MARK: Code

    /// Scripts, and extensions and widgets that are not from Pilot's list: into Setups/Off, a folder nothing runs from,
    /// until they are turned on. One that is here with the same files needs nothing.
    private mutating func code(_ taken: [(place: SetupPlace, value: SetupValue, kind: SetupKind)]) throws {
        var units: [String: [(path: String, value: SetupValue, kind: SetupKind)]] = [:]
        for item in taken {
            guard case .file(.support, let path) = item.place else { continue }
            if path.hasPrefix("Scripts/") {
                units["Scripts/" + path.split(separator: "/")[1], default: []].append((path, item.value, item.kind))
            } else if let (folder, id) = SetupStore.code(path), valid(id) {
                units["\(folder)/\(id)", default: []].append((path, item.value, item.kind))
            }
        }
        for (unit, files) in units.sorted(by: { $0.key < $1.key }) {
            guard !files.allSatisfy({ here[.file(.support, $0.path)]?.identity == $0.value.identity }) else { continue }
            let places = files.map { SetupPlace.file(.support, SetupStore.waiting($0.path, runs: $0.value.executable)) }
            guard places.allSatisfy({ SetupPlace.isPlain($0.path?.path ?? "") }) else { plan.left.append("\(unit): the name of a file in it is too long"); continue }
            if !unit.hasPrefix("Scripts/"), !clear(SetupStore.offFolder + unit + "/", for: places) { continue }
            // A script that waits is one file: with its mark gone or come, the other name of it goes.
            if unit.hasPrefix("Scripts/") { gone.formUnion(files.compactMap { self.places[SetupPlace.file(.support, SetupStore.waiting($0.path, runs: !$0.value.executable)).folded] }) }
            for (place, file) in zip(places, files) { set(place, file.value.plain, nil) }
            plan.counts[files[0].kind, default: .init()].added += 1
            plan.after.off.append(unit)
        }
    }

    /// Own themes, a folder at a time. One in use on this Mac stays as it is: other apps' colours go by its files.
    private mutating func packs(_ taken: [(place: SetupPlace, value: SetupValue, kind: SetupKind)]) {
        var packs: [String: [(place: SetupPlace, value: SetupValue)]] = [:]
        for item in taken {
            guard case .file(.support, let path) = item.place, path.hasPrefix("ThemeSystem/packs/") else { continue }
            packs[String(path.split(separator: "/")[2]), default: []].append((item.place, item.value))
        }
        for (id, files) in packs.sorted(by: { $0.key < $1.key }) {
            let mine = held(in: "ThemeSystem/packs/\(id)/")
            if files.count == mine.count, files.allSatisfy({ here[$0.place]?.identity == $0.value.identity }) { continue }
            guard !store.wears(id) else { plan.left.append("The theme \(id) is in use on this Mac, so it stays as it is"); continue }
            guard clear("ThemeSystem/packs/\(id)/", for: files.map(\.place)) else { continue }
            for file in files { set(file.place, file.value, nil) }
            if mine.isEmpty { plan.counts[.theme, default: .init()].added += 1 } else { plan.counts[.theme, default: .init()].replaced += 1 }
        }
    }

    // MARK: Notes, canvases and pictures

    /// Notes are never mixed: one with the same name and other words comes beside this Mac's, as "name 2.md", a picture's
    /// links with it.
    private mutating func notes(_ taken: [(place: SetupPlace, value: SetupValue, kind: SetupKind)]) throws {
        var renamed: [SetupRoot: [String: String]] = [.notes: [:], .canvases: [:]], names: [String: String] = [:]
        let files = taken.compactMap { item -> (root: SetupRoot, path: String, value: SetupValue)? in
            guard case .file(let root, let path) = item.place, root != .support else { return nil }
            return (root, path, item.value)
        }
        for file in files where file.path.contains("/") {
            guard let name = addBeside(.file(file.root, file.path), file.value, .notes) else { continue }
            let old = (file.path as NSString).lastPathComponent
            if name != old { renamed[file.root]?[old] = name }
        }
        // Read only when a canvas comes.
        let canvases = !files.contains { $0.root == .canvases && !$0.path.contains("/") } ? [:] : here.values.reduce(into: [String: SetupPlace]()) { all, item in
            guard case .file(.canvases, let path) = item.key, !path.contains("/"), let id = Self.canvasID(item.value) else { return }
            all[id] = item.key
        }
        for file in files where !file.path.contains("/") {
            let place = SetupPlace.file(file.root, file.path)
            if file.path == "pins.json" { continue }
            var value = file.value
            // Pilot counts on with what is in a canvas: its marks' numbers and where they are.
            let canvas = file.root == .canvases ? (try? value.data()).flatMap { try? SetupJSON.read($0) } : nil
            if let canvas, !store.marks.fits(canvas, at: place) {
                plan.left.append("\(file.path == ".style.json" ? "The look of canvases" : file.path): has a number in it that Pilot does not take")
                continue
            }
            if file.path == ".style.json" { set(place, value, .notes); continue }
            let moved = renamed[file.root] ?? [:]
            if !moved.isEmpty { value = try relinked(value, moved, canvas: file.root == .canvases) }
            if file.root == .notes, file.path == NoteStore.scratch {
                let blank = { (value: SetupValue?) in value.flatMap { try? $0.data() }.map { Notes.isBlankScratch(String(decoding: $0, as: UTF8.self)) } ?? true }
                if blank(value) { continue }
                if blank(here[place]) { set(place, value, .notes); continue }
            }
            // One that was renamed here is here under its new name; with other words in it, both stay, each with its own id.
            if let id = canvas?.fields["id"]?.string, let there = canvases[id], there.folded != place.folded {
                if here[there]?.plain.identity == value.identity { continue }
                value = Self.copied(value)
            }
            if let name = addBeside(place, value, .notes), name != file.path { names[file.path] = name }
        }
        guard let pins = files.first(where: { $0.root == .notes && $0.path == "pins.json" }) else { return }
        let place = SetupPlace.file(.notes, "pins.json")
        guard let coming = try? SetupJSON.read(pins.value.data()), let mine = try? at(place).map({ try SetupJSON.read($0.data()) }) ?? .array([]), mine.isList else { return }
        let all = Set(mine.items.compactMap(\.string) + coming.items.compactMap(\.string).map { names[$0] ?? $0 }).sorted()
        set(place, .bytes(try SetupJSON.file(.array(all.map { .string($0) }))), .notes, counted: false)
    }

    /// Adds a file under its own name, or beside another file of that name as "name 2"; the name it has in the end. One that
    /// is there already, under either name, is left.
    @discardableResult
    private mutating func addBeside(_ place: SetupPlace, _ value: SetupValue, _ kind: SetupKind) -> String? {
        guard let (root, path) = place.path else { return nil }
        let folder = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        // A folder on the way that is a link, or is not one: nothing goes there, under any name.
        if !folder.isEmpty, !store.isFolder(root, folder) { plan.left.append("\(path): its folder is not a plain one on this Mac"); return nil }
        for n in 1...9_999 {
            let candidate = n == 1 ? name : "\(stem) \(n)" + (ext.isEmpty ? "" : ".\(ext)")
            let spot = SetupPlace.file(root, folder.isEmpty ? candidate : "\(folder)/\(candidate)")
            let value = n > 1 && ext == CanvasFile.fileExtension ? Self.copied(value) : value
            if let old = at(spot) {
                if old.plain.identity == value.identity { return (places[spot.folded]?.path?.path as NSString?)?.lastPathComponent ?? candidate }
                continue
            }
            // A folder or a link may hold the name without being an item.
            if let (root, path) = spot.path, (try? store.reachable(root, path)) != .nothing { continue }
            set(spot, value, kind, counted: false)
            if n == 1 { plan.counts[kind, default: .init()].added += 1 } else { plan.counts[kind, default: .init()].twice += 1 }
            return candidate
        }
        return nil
    }

    private static func canvasID(_ value: SetupValue) -> String? { (try? value.data()).flatMap { try? SetupJSON.read($0) }?.fields["id"]?.string }

    /// A canvas beside the one it was needs an id of its own, the same each time the file is opened.
    private static func copied(_ value: SetupValue) -> SetupValue {
        guard let data = try? value.data(), case .object(var fields)? = try? SetupJSON.read(data), let id = fields["id"]?.string else { return value }
        let hash = SetupValue.sha(Data((id + value.hash).utf8))
        var hex = Array(hash.uppercased().prefix(32))
        for i in [20, 16, 12, 8] { hex.insert("-", at: i) }
        fields["id"] = .string(String(hex))
        guard let next = try? SetupJSON.file(.object(fields)) else { return value }
        var copy = SetupValue.bytes(next)
        copy.created = value.created; copy.modified = value.modified
        return copy
    }

    private func relinked(_ value: SetupValue, _ renamed: [String: String], canvas: Bool) throws -> SetupValue {
        let data = try value.data()
        var next: Data
        if canvas {
            next = SetupHome.json(data) { renamed[$0] ?? $0 } ?? data
        } else {
            guard var text = String(data: data, encoding: .utf8) else { return value }
            for (old, new) in renamed.sorted(by: { $0.key < $1.key }) {
                let encoded = { (name: String) in name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name }
                for form in Set([old, encoded(old)]) {
                    text = text.replacingOccurrences(of: "](\(NoteAttachments.folder)/\(form))", with: "](\(NoteAttachments.folder)/\(encoded(new)))")
                }
            }
            next = Data(text.utf8)
        }
        guard next != data else { return value }
        var linked = SetupValue.bytes(next)
        linked.created = value.created; linked.modified = value.modified
        return linked
    }

    // MARK: Commands

    /// Whether a text is an action that runs something: a bind's rule, with a quicklink judged by where it leads.
    private static func runs(_ text: String) -> Bool {
        let action = text.hasPrefix("action:") ? String(text.dropFirst("action:".count)) : text
        return Quicklink.parse(action) == nil && BindStore.arrivesOff(action)
    }

    private static func commands(_ value: SetupValue, setting: Bool) -> Set<String> {
        var found: Set<String> = []
        let look = { (text: String) -> String in
            if runs(text) { found.insert(text.hasPrefix("action:") ? String(text.dropFirst("action:".count)) : text) }
            return text
        }
        if setting { if let held = try? value.setting() { _ = SetupHome.map(held, look) } }
        else if let data = try? value.data(), let json = try? SetupJSON.read(data) { _ = SetupJSON.map(json, look) }
        return found
    }

    private static func webOnly(_ url: String) -> Bool { ["http", "https", "mailto"].contains(URL(string: url)?.scheme?.lowercased() ?? "") }

    /// The one rule for what arrives off, for a key and for whatever else names it.
    private func arrivesOff(_ action: String) -> Bool {
        if let link = Quicklink.parse(action) { return !links.contains(link.id) }
        guard BindStore.arrivesOff(action), !on.contains(action) else { return false }
        // A command of an extension that is here runs from the launcher already; with words typed on the other Mac it waits.
        if let command = Extension.command(inAction: action), command.actionID == action, store.manifest(for: "ExtensionData/\(command.extension)/preferences.json") != nil {
            return ArrivedOff.holds(action, in: offHere)
        }
        return true
    }

    static func offList(_ value: SetupValue?) -> Set<String> { Set((try? value?.setting()) as? [String] ?? []) }

    private static func quicklinks(_ value: SetupValue?) -> [UUID: (url: String, name: String?)] {
        let rows = (try? value?.data()).flatMap { try? SetupJSON.read($0) }?.items ?? []
        return Dictionary(rows.compactMap { row in
            guard let id = row.fields["id"]?.string.flatMap({ UUID(uuidString: $0) }), let url = row.fields["url"]?.string else { return nil }
            return (id, (url, row.fields["name"]?.string))
        }) { a, _ in a }
    }

    private static let quicklinksFile = SetupPlace.file(.support, "quicklinks.json")

    /// The quicklinks that open at once, of those this Mac will have: its own that are on, and the file's that lead to a web page.
    private func linksOn() -> Set<UUID> {
        let mine = Self.quicklinks(here[Self.quicklinksFile]), off = offHere
        return Set(Self.quicklinks(at(Self.quicklinksFile)).filter { id, link in
            mine[id]?.url == link.url ? !ArrivedOff.holds(Quicklink.prefix + id.uuidString, in: off) : Self.webOnly(link.url)
        }.keys)
    }

    /// The commands this Mac has already: they stay as they are.
    private func commandsHere() -> Set<String> {
        var on: Set<String> = []
        let binds = SetupPlace.file(.support, "binds.json")
        for (place, names) in namesHere where ![.setting(SetupMarks.offKey), binds, Self.quicklinksFile].contains(place) { on.formUnion(names) }
        if let binds = try? here[binds]?.data(), let json = try? SetupJSON.read(binds) {
            let keys = SetupMerge.actions(json)
            on.formUnion(keys.all.filter(BindStore.arrivesOff))
            on.subtract(keys.off)
        }
        // A script that is here runs from the launcher, whether or not anything names it.
        for (place, value) in here.values where value.executable {
            if case .file(.support, let path) = place, path.hasPrefix("Scripts/") { on.insert(ScriptCommand.prefix + path.dropFirst("Scripts/".count)) }
        }
        return on.subtracting(offHere)
    }

    /// Whatever the file brings that runs something is off by its id too, so a ring, the Dock or a menu row that names it
    /// does nothing until it is turned on. A quicklink to anything but a web page is the same. Judged by what this Mac will
    /// hold, never by what the file said: what was merged in between is what runs.
    private mutating func hold(_ taken: [(place: SetupPlace, value: SetupValue, kind: SetupKind)]) {
        let brought = taken.reduce(into: Set<String>()) { $0.formUnion(Self.names($1.place, $1.value)) }
        let mine = namesHere.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        for item in taken {
            guard let value = at(item.place) else { continue }
            gate.formUnion(Self.names(item.place, value).filter { (brought.contains($0) || !mine.contains($0)) && arrivesOff($0) })
        }
    }

    /// The commands a setting or a list names, by id.
    fileprivate static func names(_ place: SetupPlace, _ value: SetupValue) -> Set<String> {
        switch place {
        case .setting: return commands(value, setting: true)
        case .file(.support, "binds.json"):
            guard let data = try? value.data(), let json = try? SetupJSON.read(data) else { return [] }
            return Set(SetupMerge.actions(json).all.map { Quicklink.parse($0) == nil ? $0 : ArrivedOff.plain($0) })
        case quicklinksFile: return Set(quicklinks(value).keys.map { Quicklink.prefix + $0.uuidString })
        case .file(.support, let path) where SetupMerge.lists[path] != nil: return commands(value, setting: false)
        default: return []
        }
    }
}

/// Builds the plan that turns on what arrived off: its files out of Setups/Off to where they run, its keys on.
enum SetupTurnOn {
    /// Nil `names` is everything.
    static func make(store: SetupStore, here: SetupStore.Snapshot, names: Set<String>?) throws -> SetupPlan {
        var next: [SetupPlace: SetupValue?] = [:], plan = SetupPlan()
        let spelled = here.spelled
        let off = (try here[.setting(SetupMarks.offKey)]?.setting()) as? [String] ?? []
        var units: [String: [Waiting]] = [:], waiting: [String: SetupValue] = [:]
        for (place, value) in here.values {
            guard case .file(.support, let path) = place, path.hasPrefix(SetupStore.offFolder) else { continue }
            let inside = String(path.dropFirst(SetupStore.offFolder.count)), folder = inside.prefix { $0 != "/" }
            if folder.hasSuffix("Data") { waiting[inside] = value; continue }
            let isApp = inside.hasPrefix(SetupContents.WebApp.folder)
            guard let (path, runs) = isApp ? (inside, false) : SetupStore.woken(inside) else { continue }
            let parts = path.split(separator: "/")
            if parts.count > 1 { units["\(parts[0])/\(parts[1])", default: []].append(Waiting(from: place, path: path, value: runs ? value.marked(runs: true) : value)) }
        }
        let wanted = units.filter { unit in names?.contains(unit.key) ?? true }
        // One that cannot be turned on stays off, and the rest is turned on.
        var stuck: Set<String> = []
        for (unit, files) in wanted.sorted(by: { $0.key < $1.key }) {
            do {
                let (places, webApps) = try turnedOn(unit, files, waiting, store, here, spelled)
                next.merge(places) { $1 }
                plan.after.webApps += webApps
            } catch {
                stuck.insert(unit)
                plan.left.append("\(unit): \(error.localizedDescription), so it stays off")
            }
        }
        let on = Set(off.filter { id in
            if stuck.contains(where: { SetupStore.unit($0, runs: id) }) { return false }
            guard let names else { return true }
            return names.contains(id) || wanted.keys.contains { SetupStore.unit($0, runs: id) }
        })
        if !on.isEmpty {
            let left = off.filter { !on.contains($0) }
            next[.setting(SetupMarks.offKey)] = left.isEmpty ? .some(nil) : try SetupValue.setting(left)
            let binds = SetupPlace.file(.support, "binds.json")
            if let held = here[binds] {
                let old = try SetupJSON.read(held.data()), new = SetupMerge.turnedOn(old, on)
                if new != old { next[binds] = .bytes(try SetupJSON.file(new)) }
            }
        }
        plan.changes = next.filter { here[$0.key]?.identity != $0.value?.identity }.map { .init(place: $0.key, before: here[$0.key], after: $0.value) }.sorted { $0.place < $1.place }
        return plan
    }

    private struct Waiting { var from: SetupPlace, path: String, value: SetupValue }

    /// What turning `unit` on writes and clears. It throws when this Mac's own is not plain or was not read: two versions of
    /// one extension are never mixed, and nothing is written through a link.
    private static func turnedOn(_ unit: String, _ files: [Waiting], _ waiting: [String: SetupValue], _ store: SetupStore, _ here: SetupStore.Snapshot,
                                 _ spelled: [String: SetupPlace]) throws -> ([SetupPlace: SetupValue?], [SetupContents.WebApp]) {
        var next: [SetupPlace: SetupValue?] = [:]
        for file in files { next[file.from] = .some(nil) }
        // Pilot makes web apps itself, once it runs again.
        if unit.hasPrefix(SetupContents.WebApp.folder) { return (next, try files.map { try JSONDecoder().decode(SetupContents.WebApp.self, from: $0.value.data()) }) }
        let isScript = unit.hasPrefix("Scripts/")
        guard !here.isUnread(.file(.support, unit)), isScript || here.isWhole(unit + "/") else { throw SetupError("this Mac's own could not be read") }
        // The whole of it in place of what is here.
        if !isScript {
            let folder = SetupPlace.file(.support, unit + "/").folded
            for (folded, place) in spelled where folded.hasPrefix(folder) { next[place] = .some(nil) }
        }
        for file in files {
            try store.reachable(.support, file.path)
            let place = SetupPlace.file(.support, file.path), there = spelled[place.folded] ?? place
            guard !here.isUnread(there) else { throw SetupError("this Mac's own could not be read") }
            next[there] = file.value
        }
        if isScript { return (next, []) }
        let id = String(unit.split(separator: "/")[1]), data = unit.hasPrefix("Extensions/") ? "ExtensionData/\(id)/preferences.json" : "WidgetData/\(id)/settings.json"
        if waiting[data] != nil { try store.reachable(.support, data) }
        // Settings left here by one that was removed are this Mac's own: what waits is added once it runs (settle).
        if let held = waiting[data], !here.isUnread(.file(.support, data)), let file = files.first(where: { $0.path == unit + (unit.hasPrefix("Extensions/") ? "/extension.json" : "/widget.json") }),
           let manifest = SetupStore.manifest(in: try file.value.data()) {
            for (name, value) in try SetupJSON.read(held.data()).fields where manifest.plain.contains(name) && here[.field(.support, data, name)] == nil {
                next[.field(.support, data, name)] = .bytes(try SetupJSON.line(value))
            }
            next[.file(.support, SetupStore.offFolder + data)] = .some(nil)
        }
        return (next, [])
    }
}

/// Builds the plan that puts a kept copy back: exactly what was there, and nothing else of what came since.
enum SetupRestore {
    static func make(store: SetupStore, here: SetupStore.Snapshot, kept: Setup, kinds: Set<SetupKind>) throws -> SetupPlan {
        guard let facts = kept.contents.kept else { throw SetupError("This is not a copy kept on this Mac.") }
        var plan = SetupPlan(), moved: Set<SetupRoot> = []
        for root in SetupRoot.allCases {
            let then = facts.roots[root.rawValue]
            // Out now, or when the copy was made: nothing is known of what is in it, so nothing is put there or removed.
            if here.missing.contains(root) || then == nil {
                plan.left.append("Your \(root.rawValue) folder is not there, or was not then, so what is in it stays")
            } else if then != store.roots[root]?.path(percentEncoded: false) {
                plan.left.append("The \(root.rawValue) folder is another one now, so what is in it stays")
            } else { continue }
            moved.insert(root)
        }
        let now = here.spelled, unread = Set(facts.unread)
        var strange: Set<String> = []
        let then = Dictionary(kept.values.map { ($0.key.folded, $0) }) { a, _ in a }
        var worn: [String: Bool] = [:]
        for folded in Set(now.keys).union(then.keys).sorted() {
            // The spelling on the disk now: a note renamed from "inbox" to "Inbox" is one file, never one to write and one to remove.
            guard let place = now[folded] ?? then[folded]?.key, place != .setting(SetupMarks.offKey) else { continue }
            let old = here[place], new = then[folded]?.value
            guard old?.identity != new?.identity else { continue }
            guard SetupMarks.covered(place, by: facts.covers) else { continue }
            // Only half of it is known: what it was then, or what it is now.
            if here.isUnread(place) || SetupStore.Snapshot.isUnread(place, in: unread) {
                if strange.insert(SetupFile.name(place)).inserted { plan.left.append("\(SetupFile.name(place)): not all of it could be read, so it stays as it is") }
                continue
            }
            if let root = place.path?.root, moved.contains(root) { continue }
            let kind: SetupKind?
            var isCounted = true
            switch place {
            case .setting(let key):
                switch store.marks.mark(setting: key) {
                case .goes(let found): kind = found
                case .after(let found):
                    guard kinds.contains(found), SetupStore.isOn(old) != SetupStore.isOn(new) else { continue }
                    plan.after.switches[key] = SetupStore.isOn(new)
                    plan.counts[found, default: .init()].replaced += 1
                    continue
                case .keptOnly: kind = nil
                default: continue
                }
                if !store.marks.keepsEnough(new, over: old, key) {
                    plan.left.append(SetupImport.tooLow(key))
                    continue
                }
            case .file(let root, let path), .field(let root, let path, _):
                switch store.marks.mark(file: "\(root.rawValue)/\(path)") {
                case .goes(let found): kind = found
                case .keptOnly: (kind, isCounted) = (waits(path, store.marks), false)
                default: continue
                }
                if path.hasPrefix("ThemeSystem/packs/") {
                    let id = String(path.split(separator: "/")[2])
                    let wears = worn[id] ?? store.wears(id)
                    if worn.updateValue(wears, forKey: id) == nil, wears { plan.left.append("The theme \(id) is in use, so it stays as it is") }
                    if wears { continue }
                }
                do { try store.reachable(root, path) } catch { plan.left.append("\(path): \(error.localizedDescription)"); continue }
            }
            if let kind, !kinds.contains(kind) { continue }
            plan.changes.append(.init(place: place, before: old, after: new))
            guard let kind, isCounted else { continue }
            if new == nil { plan.counts[kind, default: .init()].removed += 1 }
            else if old == nil { plan.counts[kind, default: .init()].added += 1 }
            else { plan.counts[kind, default: .init()].replaced += 1 }
        }
        if let change = off(here, kept, then, plan.changes, all: kinds == Set(SetupKind.allCases)) { plan.changes.append(change) }
        plan.changes.sort { $0.place < $1.place }
        return plan
    }

    /// The kind of what waits in Setups/Off: the one it has where it goes.
    private static func waits(_ path: String, _ marks: SetupMarks) -> SetupKind? {
        let name = String(path.dropFirst(SetupStore.offFolder.count)), inside = SetupStore.woken(name)?.path ?? name
        if inside.hasPrefix(SetupContents.WebApp.folder) { return .extensions }
        if case .goes(let kind)? = marks.mark(file: "support/\(inside)") { return kind }
        return nil
    }

    /// The commands that are off once the rest is back. The list is of every kind at once, so it is never just put back: a
    /// command that came since stays off while anything that stays names it, and one turned on since stays on unless what
    /// comes back names it.
    private static func off(_ here: SetupStore.Snapshot, _ kept: Setup, _ then: [String: (key: SetupPlace, value: SetupValue)], _ changes: [SetupPlan.Change], all: Bool) -> SetupPlan.Change? {
        let place = SetupPlace.setting(SetupMarks.offKey)
        let now = SetupImport.offList(here[place]), was = SetupImport.offList(kept.values[place]), moved = Set(changes.map(\.place))
        guard now != was else { return nil }
        let stays = here.values.reduce(into: Set<String>()) { all, item in
            if item.key != place, !moved.contains(item.key), then[item.key.folded]?.value.identity != item.value.identity { all.formUnion(SetupImport.names(item.key, item.value)) }
        }
        let comes = changes.reduce(into: Set<String>()) { all, change in if let value = change.after { all.formUnion(SetupImport.names(change.place, value)) } }
        let off = was.filter { all || now.contains($0) || comes.contains($0) }.union(now.intersection(stays))
        guard off != now else { return nil }
        return .init(place: place, before: here[place], after: off.isEmpty ? nil : off == was ? kept.values[place] : try? .setting(off.sorted()))
    }
}

extension SetupStore {
    /// Whether the theme `id` is on here, or other apps' colours or wallpapers still come from it: its files are not ours to
    /// change then. A record that does not read counts as in use.
    func wears(_ id: String) -> Bool {
        let state = roots[.support]!.appending(path: "ThemeSystem/state", directoryHint: .isDirectory)
        for name in ["ownership.json", "pending.json"] {
            let url = state.appending(path: name)
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { continue }
            guard let data = try? Data(contentsOf: url), let json = try? SetupJSON.read(data) else { return true }
            var found = false
            _ = SetupJSON.map(json) { text in
                if text == id || text.contains("ThemeSystem/packs/\(id)/") { found = true }
                return text
            }
            if found { return true }
        }
        return false
    }
}
