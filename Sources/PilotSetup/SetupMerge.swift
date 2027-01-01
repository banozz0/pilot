import Foundation
import PilotCore

/// How one list of this Mac takes in another Mac's: the file's item wins where both have it, what only this Mac has stays.
enum SetupMerge {
    typealias Value = JSONValue

    struct Counts: Equatable { var added = 0, replaced = 0 }

    struct List: Sendable {
        /// The list with the other Mac's taken in, and what that did.
        var merge: @Sendable (_ here: Value?, _ file: Value) throws -> (Value, Counts)
        /// Pilot reads the result, or nothing is taken.
        var reads: @Sendable (Data) throws -> Void
    }

    /// Every list in Pilot's folder, by its path. A file there that is no list travels as a file.
    static let lists: [String: List] = [
        "binds.json": List(merge: { try binds($0, $1) }) { _ = try BindStore(json: $0, presets: Dictionary(uniqueKeysWithValues: BindStore.Base.allCases.map { ($0, [:]) })) },
        "rings.json": List(merge: { here, file in try object(here, file, list: "rings", by: "id") }) { _ = try Rings(json: $0) },
        "snippets.json": list(by: "id", reads: [Snippet].self),
        "quicklinks.json": list(by: "id", reads: [Quicklink].self),
        "aliases.json": List(merge: { try aliases($0, $1) }) { _ = try decoder.decode([Alias].self, from: $0) },
        "ai-commands.json": list(by: "id", reads: [AICommandRow].self),
        "Speech/vocabulary.json": List(merge: { try words($0, $1) }) { _ = try decoder.decode(DictationWords.self, from: $0) },
        "favourites.json": List(merge: { union($0, $1) }) { _ = try decoder.decode([String].self, from: $0) },
        "favourites-order.json": List(merge: { union($0, $1) }) { _ = try decoder.decode([String].self, from: $0) },
        "workspace-presets.json": List(merge: { here, file in try fields(here, file, inside: ["presets", "workspaces"]) }) {
            _ = try decoder.decode(WorkspacePresetStore.Contents.self, from: $0)
        },
        "reminders.json": List(merge: { here, file in try object(here, file, list: "upcoming", by: "id") }) { _ = try decoder.decode(ReminderList.self, from: $0) },
        "note-reminders.json": List(merge: { here, file in try fields(here, file, inside: []) }) { _ = try decoder.decode([String: Value].self, from: $0) },
        "widgets.json": list(by: "id", reads: [Widget.Placement].self),
        "Your folder designs/designs.json": list(by: "id", reads: [DesignRow].self),
    ]

    private struct AICommandRow: Decodable { var id: String, title: String, prompt: String, provider: String?, output: String }
    private struct DesignRow: Decodable { var id: String, title: String, file: String }

    /// The stores' own dates.
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private static func list<T: Decodable & Sendable>(by key: String, reads: [T].Type) -> List {
        List(merge: { try rows($0, $1, by: key) }) { _ = try decoder.decode(reads, from: $0) }
    }

    /// The tiling's setting (PilotBlock), and the room its bars keep on each screen of one Mac.
    static let tiling = "pilotBlock"
    private static let rooms = ["topBar", "dock", "notesColumn"]

    static func withoutRooms(_ block: Data) throws -> Data {
        guard case .object(var fields) = try SetupJSON.read(block) else { throw SetupError("the tiling's settings do not read") }
        for room in rooms { fields[room] = nil }
        return try SetupJSON.line(Value.object(fields))
    }

    /// The file's tiling over this Mac's: its rule for an app both have, both Macs' apps and titles that float, its gaps and
    /// widths, and this Mac's own rooms.
    static func tiling(_ here: Data?, _ file: Data) throws -> Data {
        guard case .object(var merged) = try SetupJSON.read(withoutRooms(file)) else { throw SetupError("the tiling's settings do not read") }
        let mine = try here.map { try SetupJSON.read($0) }?.fields ?? [:]
        func byApp(_ coming: Value?, _ old: Value?) -> Value {
            let coming = coming?.items ?? [], apps = Set(coming.compactMap { $0.fields["appId"]?.string })
            return .array(coming + (old?.items ?? []).filter { !apps.contains($0.fields["appId"]?.string ?? "") })
        }
        merged["rules"] = byApp(merged["rules"], mine["rules"])
        for list in ["floatAppIds", "floatApps", "floatTitles"] { merged[list] = union(mine[list], merged[list] ?? .array([])).0 }
        if case .object(var scrolling)? = merged["scrolling"] {
            scrolling["apps"] = byApp(scrolling["apps"], mine["scrolling"]?.fields["apps"])
            merged["scrolling"] = .object(scrolling)
        }
        for (name, value) in mine where merged[name] == nil { merged[name] = value }
        return try SetupJSON.line(Value.object(merged))
    }

    private struct RootPlaces: Decodable { var order: [String], hidden: [String] }

    /// What each setting kept as JSON must read as, or Pilot would show none of it: this Mac's own looks are in the same list.
    static let settings: [String: @Sendable (Data) throws -> Void] = [
        "capture.backdropPresets": { _ = try JSONDecoder().decode([BackdropPreset].self, from: $0) },
        "capture.videoPresets": { _ = try JSONDecoder().decode([VideoPreset].self, from: $0) },
        captures: { _ = try JSONDecoder().decode(CaptureSettings.self, from: $0) },
        WorkspaceLayout.key: { _ = try JSONDecoder().decode([String: WorkspaceLayout].self, from: $0) },
        "bar.items": { _ = try JSONDecoder().decode(BarSettings.self, from: $0) },
        "pill.layout": { _ = try JSONDecoder().decode(Pill.Layout.self, from: $0) },
        "menu.rootPlaces": { _ = try JSONDecoder().decode(RootPlaces.self, from: $0) },
        "notifications.bellPlaces": { _ = try JSONDecoder().decode([String: NotificationBellPlaces.Place].self, from: $0) },
        dock: { _ = try JSONDecoder().decode(DockSettings.self, from: $0) },
        tiling: { _ = try decoder.decode(PilotBlock.self, from: $0) },
    ]

    /// The looks both Macs saved, told apart by id.
    static func saved(_ here: Data?, _ file: Data) throws -> Data {
        try SetupJSON.line(rows(here.flatMap { try? SetupJSON.read($0) }.flatMap { $0.isList ? $0 : nil }, SetupJSON.read(file), by: "id").0)
    }

    static let captures = "capture.settings"

    /// The file's capture settings, with this Mac's own folders where the file's are outside the home folder: a drive's, or a
    /// place nobody here picked. How many those were.
    static func captures(_ here: Data?, _ file: Data, home: String) throws -> (Data, kept: Int) {
        guard case .object(var merged) = try SetupJSON.read(file) else { throw SetupError("is not what Pilot saves") }
        let mine = here.flatMap { try? SetupJSON.read($0) }?.fields ?? [:]
        var kept = 0
        for name in ["capturesFolder", "recordingsFolder"] {
            guard let folder = merged[name]?.string, !folder.hasPrefix(home + "/") || folder.split(separator: "/").contains("..") else { continue }
            merged[name] = mine[name]
            kept += 1
        }
        return (try SetupJSON.line(Value.object(merged)), kept)
    }

    static let dock = "dock.settings"
    /// Where apps are, by name: "/System/" alone would take in the whole disk, which is at /System/Volumes/Data as well.
    private static let apps = ["/Applications/", "/System/Applications/", "/System/Library/CoreServices/", "/System/Cryptexes/App/System/Applications/"]

    /// The file's Dock with the docks only this Mac has, without the icons that start a program from anywhere but where apps
    /// are, and how many those were: an icon whose app is not here opens by its place.
    static func dock(_ here: Data?, _ file: Data, home: String) throws -> (Data, dropped: Int) {
        guard case .object(var merged) = try SetupJSON.read(file) else { throw SetupError("is not what Pilot saves") }
        var dropped = 0
        func plain(_ pins: Value?) -> Value? {
            pins.map { .array($0.items.filter { pin in
                guard let url = pin.fields["url"]?.string.flatMap(URL.init(string:)) else { return true }
                let path = url.path(percentEncoded: false), isApp = (apps + [home + "/Applications/"]).contains(where: path.hasPrefix)
                if url.isFileURL, (url.host() ?? "").isEmpty, isApp, !path.split(separator: "/").contains("..") { return true }
                dropped += 1
                return false
            }) }
        }
        merged["kept"] = plain(merged["kept"])
        let sets = merged["sets"]?.items.map { set -> Value in
            var fields = set.fields
            fields["pins"] = plain(fields["pins"])
            return .object(fields)
        }
        let mine = here.flatMap { try? SetupJSON.read($0) }?.fields["sets"]
        if sets != nil || mine != nil { merged["sets"] = try rows(mine, .array(sets ?? []), by: "id").0 }
        return (try SetupJSON.line(Value.object(merged)), dropped)
    }

    static let widgets = "widgets.json"

    /// The file's placements where this Mac has put them: one that is here keeps its screen, its spot, its size and its workspace.
    static func placed(_ file: Value, over here: Value?) -> Value {
        let mine = Dictionary((here?.items ?? []).compactMap { row in row.fields["id"]?.string.map { ($0.lowercased(), row.fields) } }) { a, _ in a }
        return .array(file.items.map { row in
            guard let old = row.fields["id"]?.string.flatMap({ mine[$0.lowercased()] }) else { return row }
            var fields = row.fields
            for name in ["screen", "screenIdentity", "x", "y", "width", "height", "sized", "workspace", "home"] { fields[name] = old[name] }
            return .object(fields)
        })
    }

    static func withoutScreens(_ data: Data) throws -> Data {
        let rows = try SetupJSON.read(data).items.map { row -> Value in
            var fields = row.fields
            fields["screen"] = nil
            fields["screenIdentity"] = nil
            return .object(fields)
        }
        return try SetupJSON.file(.array(rows))
    }

    // MARK: Lists

    /// Rows told apart by `key`: this Mac's order, the file's new ones after.
    private static func rows(_ here: Value?, _ file: Value, by key: String) throws -> (Value, Counts) {
        guard case .array(let coming) = file else { throw SetupError("is not a list") }
        guard here == nil || here?.isList == true else { throw SetupError("does not read on this Mac") }
        var rows = here?.items ?? [], counts = Counts(), seen: Set<String> = []
        // What was judged must be what is written: of two with one id nobody knows which is meant.
        if key == "id", coming.contains(where: { !seen.insert($0.fields[key]?.string?.lowercased() ?? "").inserted }) { throw SetupError("names one thing twice") }
        for row in coming {
            guard let id = row.fields[key]?.string else { throw SetupError("has an item without a name") }
            if let i = rows.firstIndex(where: { $0.fields[key]?.string?.lowercased() == id.lowercased() }) {
                if rows[i] != row { rows[i] = row; counts.replaced += 1 }
            } else { rows.append(row); counts.added += 1 }
        }
        return (.array(rows), counts)
    }

    /// One short name per row and none shared: this Mac's row gives up a name the file's has.
    private static func aliases(_ here: Value?, _ file: Value) throws -> (Value, Counts) {
        var (merged, counts) = try rows(here, file, by: "key")
        let coming = Dictionary(file.items.compactMap { row in row.fields["alias"]?.string.map { ($0.lowercased(), row.fields["key"]?.string) } }) { a, _ in a }
        let kept = merged.items.filter { row in
            guard let alias = row.fields["alias"]?.string, let owner = coming[alias.lowercased()] else { return true }
            return owner == row.fields["key"]?.string
        }
        counts.replaced += merged.items.count - kept.count
        merged = .array(kept)
        return (merged, counts)
    }

    static func union(_ here: Value?, _ file: Value) -> (Value, Counts) {
        let mine = here?.items ?? [], new = file.items.filter { !mine.contains($0) }
        return (.array(mine + new), Counts(added: new.count))
    }

    /// An object whose own fields come from the file and whose `list` is merged by row.
    private static func object(_ here: Value?, _ file: Value, list: String, by key: String) throws -> (Value, Counts) {
        guard case .object(var merged) = file else { throw SetupError("is not what Pilot saves") }
        guard let here else { return (file, Counts(added: file.fields[list]?.items.count ?? 0)) }
        guard case .object(let mine) = here else { throw SetupError("does not read on this Mac") }
        try sameVersion(mine, merged)
        let (rows, counts) = try rows(mine[list] ?? .array([]), file.fields[list] ?? .array([]), by: key)
        merged[list] = rows
        for (name, value) in mine where merged[name] == nil { merged[name] = value }
        return (.object(merged), counts)
    }

    /// Fields merged one level down in each object named in `inside`, or at the top when none is.
    private static func fields(_ here: Value?, _ file: Value, inside: [String]) throws -> (Value, Counts) {
        guard case .object(let coming) = file else { throw SetupError("is not what Pilot saves") }
        guard here == nil || here?.isObject == true else { throw SetupError("does not read on this Mac") }
        var merged = here?.fields ?? [:], counts = Counts()
        func take(_ new: [String: Value], into old: inout [String: Value], counting: Bool) {
            for (name, value) in new where old[name] != value {
                if counting { if old[name] == nil { counts.added += 1 } else { counts.replaced += 1 } }
                old[name] = value
            }
        }
        if inside.isEmpty { take(coming, into: &merged, counting: true); return (.object(merged), counts) }
        for (name, value) in coming {
            guard inside.contains(name) else { merged[name] = value; continue }
            var old = merged[name]?.fields ?? [:]
            take(value.fields, into: &old, counting: name == inside[0])
            merged[name] = .object(old)
        }
        return (.object(merged), counts)
    }

    private static func words(_ here: Value?, _ file: Value) throws -> (Value, Counts) {
        guard case .object(let coming) = file else { throw SetupError("is not what Pilot saves") }
        let (words, added) = union(here?.fields["words"], coming["words"] ?? .array([]))
        let (replacements, counts) = try rows(here?.fields["replacements"] ?? .array([]), coming["replacements"] ?? .array([]), by: "heard")
        return (.object(["words": words, "replacements": replacements]), Counts(added: added.added + counts.added, replaced: counts.replaced))
    }

    // MARK: Keys

    private static func sameVersion(_ here: [String: Value], _ file: [String: Value]) throws {
        guard here["version"] == file["version"] else { throw SetupError("was saved by another version of Pilot: update both Macs") }
    }

    /// The file's keys over this Mac's, preset by preset: a key both use goes to the file's action, and what only this Mac
    /// has stays. Pilot builds the whole table (`binds`) again from the presets when it reads the file.
    private static func binds(_ here: Value?, _ file: Value) throws -> (Value, Counts) {
        guard case .object(var merged) = file, case .array(let presets)? = merged["presets"] else { throw SetupError("was saved by an older Pilot") }
        guard let here else { return (file, Counts(added: custom(file).count)) }
        guard case .object(let mine) = here, case .array(let mineOnes)? = mine["presets"] else { throw SetupError("was saved by an older Pilot on this Mac") }
        try sameVersion(mine, merged)
        var counts = Counts()
        /// The file's rows, then this Mac's that share neither their name nor their key with one.
        func over(_ coming: [Value], _ mine: [Value], name: (Value) -> String?, key: (Value) -> Value?, counting: Bool) -> [Value] {
            let names = Set(coming.compactMap(name)), keys = Set(coming.compactMap { key($0).flatMap(spelling) })
            let kept = mine.filter { row in
                let taken = key(row).flatMap(spelling).map(keys.contains) ?? false
                return !(name(row).map(names.contains) ?? false) && !taken
            }
            if counting {
                for row in coming where !mine.contains(row) {
                    let replaces = mine.contains { (name($0) != nil && name($0) == name(row)) || (key($0).flatMap(spelling) != nil && key($0).flatMap(spelling) == key(row).flatMap(spelling)) }
                    if replaces { counts.replaced += 1 } else { counts.added += 1 }
                }
            }
            return coming + kept
        }
        let action = { (row: Value) in row.fields["action"]?.string }, trigger = { (row: Value) -> Value? in row.fields["trigger"] == .null ? nil : row.fields["trigger"] }
        var next = presets.map { preset -> Value in
            guard let old = mineOnes.first(where: { $0.fields["id"] == preset.fields["id"] }) else {
                if preset.fields["id"] == merged["preset"] { counts.added += preset.fields["binds"]?.items.count ?? 0 }
                return preset
            }
            var fields = preset.fields
            fields["binds"] = .array(over(preset.fields["binds"]?.items ?? [], old.fields["binds"]?.items ?? [], name: action, key: trigger,
                                          counting: preset.fields["id"] == merged["preset"]))
            return .object(fields)
        }
        next += mineOnes.filter { old in !presets.contains { $0.fields["id"] == old.fields["id"] } }
        merged["presets"] = .array(next)
        // An app's own key is told apart by its app and key together.
        func inApp(_ row: Value) -> Value? { .array([row.fields["app"] ?? .null, row.fields["trigger"] ?? .null]) }
        merged["apps"] = .array(over(merged["apps"]?.items ?? [], mine["apps"]?.items ?? [], name: { _ in nil }, key: inApp, counting: true))
        for list in ["mouse", "holds"] where merged[list] != nil || mine[list] != nil {
            merged[list] = .array(over(merged[list]?.items ?? [], mine[list]?.items ?? [], name: { _ in nil }, key: trigger, counting: true))
        }
        return (.object(merged), counts)
    }

    private static func spelling(_ value: Value) -> String? { (try? SetupJSON.line(value)).map { String(decoding: $0, as: UTF8.self) } }

    /// The active preset's own rows.
    static func custom(_ binds: Value) -> [Value] {
        binds.fields["presets"]?.items.first { $0.fields["id"] == binds.fields["preset"] }?.fields["binds"]?.items ?? []
    }

    /// The actions a keys file names, in every preset, app, mouse button and hold, and those of them it has switched off.
    static func actions(_ binds: Value) -> (all: Set<String>, off: Set<String>) {
        let rows = (binds.fields["presets"]?.items ?? []).flatMap { $0.fields["binds"]?.items ?? [] } + ["apps", "mouse", "holds"].flatMap { binds.fields[$0]?.items ?? [] }
        func names(_ rows: [Value]) -> Set<String> { Set(rows.compactMap { $0.fields["action"]?.string }) }
        return (names(rows), names(rows.filter { $0.fields["disabled"] == .bool(true) }))
    }

    /// The keys file with the switched-off keys on that `ids` held off.
    static func turnedOn(_ binds: Value, _ ids: Set<String>) -> Value {
        func on(_ rows: Value?) -> Value? {
            rows.map { .array($0.items.map { row in
                guard case .object(var fields) = row, let action = fields["action"]?.string, ArrivedOff.holds(action, in: ids) else { return row }
                fields["disabled"] = nil
                return .object(fields)
            }) }
        }
        guard case .object(var merged) = binds else { return binds }
        for list in ["binds", "apps"] { merged[list] = on(merged[list]) }
        merged["presets"] = merged["presets"].map { .array($0.items.map { preset in
            var fields = preset.fields
            fields["binds"] = on(fields["binds"])
            return .object(fields)
        }) }
        return .object(merged)
    }

    /// `file` with each of its keys switched off whose action arrives `off`.
    static func commandsOff(_ file: Value, _ off: (String) -> Bool) -> Value {
        func switched(_ row: Value) -> Value {
            guard let action = row.fields["action"]?.string, off(action) else { return row }
            var fields = row.fields
            fields["disabled"] = .bool(true)
            return .object(fields)
        }
        guard case .object(var merged) = file else { return file }
        merged["presets"] = merged["presets"].map { .array($0.items.map { preset in
            var fields = preset.fields
            fields["binds"] = fields["binds"].map { .array($0.items.map(switched)) }
            return .object(fields)
        }) }
        merged["apps"] = merged["apps"].map { .array($0.items.map(switched)) }
        merged["binds"] = merged["binds"].map { .array($0.items.map { $0.fields["custom"] == .bool(true) ? switched($0) : $0 }) }
        return .object(merged)
    }
}

extension JSONValue {
    var isList: Bool { if case .array = self { true } else { false } }
    var isObject: Bool { if case .object = self { true } else { false } }
}
