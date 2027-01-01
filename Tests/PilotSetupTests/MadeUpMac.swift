import Foundation
import PilotCore
@testable import PilotSetup

/// Settings in memory, as typed property-list values. What was not flushed is lost in a crash, as macOS may lose it.
final class MemorySettings: SetupSettings {
    var held: [String: Any] = [:] { didSet { if !isSetting { saved = held } } }
    /// What a crash leaves.
    private(set) var saved: [String: Any] = [:]
    private var isSetting = false
    var failsToSave = false
    func keys() -> [String] { held.keys.sorted() }
    func value(_ key: String) -> Any? { held[key] }
    func set(_ value: Any?, _ key: String) {
        isSetting = true
        held[key] = value
        isSetting = false
    }
    func flush() throws {
        if failsToSave { throw SetupError("macOS did not save the settings") }
        saved = held
    }
    func crash() { held = saved }
}

/// A Mac with a made-up setup in a throwaway folder: every kind and every store filled, and beside them what may never
/// move or go along.
final class MadeUpMac {
    static let repo = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../..").standardizedFileURL
    static let marks = try! SetupMarks.read(repo.appending(path: "Packaging/setup-items.json"))
    /// In every value that may never leave its Mac.
    static let canary = "NEVER-GOES"

    let name: String
    let root: URL
    let settings = MemorySettings()
    /// A test's settings through macOS, in place of those in memory.
    var through: (any SetupSettings)?
    var support: URL { root.appending(path: "support", directoryHint: .isDirectory) }
    /// Where the person moved the notes folder to.
    var moved: URL?
    var notes: URL { moved ?? root.appending(path: "notes", directoryHint: .isDirectory) }
    var canvases: URL { root.appending(path: "canvases", directoryHint: .isDirectory) }
    var trash: URL { root.appending(path: "trash", directoryHint: .isDirectory) }
    var home: String { "/Users/\(name)" }
    var clock = Date(timeIntervalSince1970: 1_798_800_000)

    /// The roots the person picked.
    var picked: Set<SetupRoot> = []
    /// A link that stands where Pilot looks for the notes folder.
    lazy var store = opened()
    /// The store as a start of Pilot finds it.
    func opened() -> SetupStore {
        SetupStore(settings: through ?? settings, support: support, notes: notes, canvases: canvases, marks: Self.marks, home: home, macName: "\(name)'s Mac",
                   picked: picked,
                   now: { [unowned self] in clock },
                   trash: { [trash] url in
                       try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
                       try FileManager.default.moveItem(at: url, to: trash.appending(path: url.lastPathComponent))
                   })
    }
    lazy var apply = SetupApply(store, hasApp: { $0 == "com.apple.Safari" })

    init(_ name: String, filled: Bool = true) {
        self.name = name
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "pilot-setup-\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in [support, notes, canvases] { try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        canaries()
        if filled { fill() }
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    func write(_ path: String, _ text: String, executable: Bool = false) {
        let url = root.appending(path: path)
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(text.utf8).write(to: url)
        if executable { try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false)) }
        try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: url.path(percentEncoded: false))
    }
    func text(_ path: String) -> String? { try? String(contentsOf: root.appending(path: path), encoding: .utf8) }

    // MARK: What may never move

    static let canaryFiles = [
        "support/clipboard.sqlite", "support/clipboard.sqlite-wal", "support/ExtensionData/github/data/login.json", "support/WidgetData/clock/trust.json",
        "support/link-token", "support/codex/login.json", "support/binds.json.before-restore-2026", "support/capture-history.json",
        "support/Recording pointers/one.json", "support/Speech/model.bin", "support/window-homes.json", "support/ThemeSystem/state/components.json",
        "support/presses.json", "support/Notes/old.md", "support/memory-log.txt", "support/Cursors/macOS backup.plist",
        "notes/.trash-notes/gone.md", "notes/.obsidian/app.json", "canvases/.previews/one.png",
    ]

    private func canaries() {
        for path in Self.canaryFiles { write(path, "\(Self.canary) \(name) \(path)") }
        write("support/ThemeSystem/state/ownership.json", #"{"id":"worn"}"#)
        settings.held["displays.nicknames"] = [Self.canary: name]
        settings.held["wallpaper.sources"] = ["\(Self.canary) \(name)"]
        for key in ["pilot.notifications.decision", "notes.folder", "look.theme", "something.nobody.marked", "NSWindow Frame Main"] { settings.held[key] = "\(Self.canary) \(name)" }
    }

    /// The canaries as they are now, by name.
    func canaryState() -> [String: String] {
        var state = Dictionary(uniqueKeysWithValues: Self.canaryFiles.map { ($0, text($0) ?? "gone") })
        for (key, value) in settings.held {
            switch Self.marks.mark(setting: key) {
            case nil, .stays: state["setting \(key)"] = "\(value)"
            default: break
            }
        }
        return state
    }

    // MARK: A whole setup

    /// A setting of the right shape for its name, with this Mac's name in it.
    func value(for key: String) -> Any {
        if Self.marks.keepsMore[key] != nil { return key == "clipboard.expireSecrets" ? false as Any : Int(Self.marks.ranges[key]![1]) / 2 }
        if Self.marks.isUnion(key) { return ["\(name)-only", "both"] }
        switch key {
        case "capture.settings": return Data(#"{"capturesFolder":"\#(home)/Pictures/Shots","format":"\#(name)"}"#.utf8)
        case "files.imageTextFolders": return ["\(home)/Scans"]
        case "ai.baseURL.one": return "http://\(name).example/v1"
        case "apps.pick.one", "editor.pick": return "com.example.\(name)"
        case "capture.backdropPresets": return try! JSONEncoder().encode([BackdropPreset(id: UUID(uuidString: looks)!, name: name, backdrop: Backdrop(fill: .image("\(home)/Pictures/back.jpg")))])
        case "capture.videoPresets": return try! JSONEncoder().encode([VideoPreset(id: UUID(uuidString: looks)!, name: name, backdrop: nil)])
        case "workspaces.layouts": return Data(#"{"\#(name == "anna" ? 1 : 2)":{"auto":true}}"#.utf8)
        case "pilotBlock":
            return Data(#"""
            {"rules":[{"appId":"both","workspace":"\#(name)"},{"appId":"\#(name)","workspace":"1"}],"floatAppIds":["both","\#(name)"],"floatApps":[],"floatTitles":["\#(name)"],
             "gaps":{"inner":\#(name == "anna" ? 7 : 3),"outer":4},"gapsOn":true,"glide":\#(name == "anna"),"topBar":[{"monitor":"\#(name) screen","height":33}],"dock":[{"monitor":"\#(name) screen","height":44}]}
            """#.utf8)
        case "bar.items":
            var bar = BarSettings.defaults
            bar.clockZone = name
            return try! JSONEncoder().encode(bar)
        case "menu.rootPlaces": return Data(#"{"order":["\#(name)"],"hidden":[]}"#.utf8)
        case "notifications.bellPlaces": return Data(#"{"\#(name)":{"x":1,"y":2,"side":40}}"#.utf8)
        case "menu.fallbacks": return ["apps.web:https://example.com/{query}", "scripts.run:\(name).sh"]
        default: break
        }
        switch Self.marks.shapes(of: key).first {
        case .switch: return name == "anna"
        case .whole: return Int(Self.marks.ranges[key]![0]) + (name == "anna" ? 4 : 2)
        case .number: let range = Self.marks.ranges[key]!; return range[0] + (range[1] - range[0]) * (name == "anna" ? 0.75 : 0.25)
        case .texts: return ["\(key) of \(name)"]
        case .numbers: return name == "anna" ? [1.5, 2, 3, 4] : [5.5, 6, 7, 8]
        case .json: return Data(#"{"by":"\#(name)"}"#.utf8)
        case .text, nil: return "\(key) of \(name)"
        }
    }

    /// The id of its saved looks.
    var looks: String { name == "anna" ? "AAAAAAAA-1111-4111-8111-111111111111" : "BBBBBBBB-2222-4222-8222-222222222222" }

    static var settingNames: [String] { marks.settings.values.flatMap(\.self).map { $0.replacingOccurrences(of: "*", with: "one") }.sorted() }

    private func fill() {
        for key in Self.settingNames { settings.held[key] = value(for: key) }
        settings.held["dock.switch"] = Data(#"{"isOn":\#(name == "anna"),"savedAutohide":true,"savedDelay":0.5}"#.utf8)
        settings.held["topBar.switch"] = Data(#"{"isOn":\#(name == "anna"),"savedAutohide":false}"#.utf8)

        let mine = name == "anna" ? "11111111-1111-4111-8111-111111111111" : "22222222-2222-4222-8222-222222222222"
        let both = "33333333-3333-4333-8333-333333333333"
        let empty = Array(repeating: "null", count: 7).joined(separator: ",")
        write("support/binds.json", binds())
        write("support/rings.json", #"{"version":\#(Rings.version),"rings":[{"id":"\#(name)-ring","name":"\#(name)","slices":[{"action":"scripts.run:\#(name).sh"},\#(empty)]}],"holdAfter":200,"flickRuns":true,"hideNames":false}"#)
        write("support/snippets.json", #"[{"id":"\#(mine)","keyword":";\#(name)","name":"\#(name)","text":"mine"},{"id":"\#(both)","keyword":";both","name":"Both","text":"of \#(name)"}]"#)
        write("support/quicklinks.json", #"[{"id":"\#(mine)","keyword":"\#(name)","name":"\#(name)","url":"https://example.com/\#(name)"},{"id":"\#(both)","keyword":"deep","name":"Deep link","url":"things:///add?by=\#(name)"}]"#)
        write("support/aliases.json", #"[{"key":"action:\#(name)","alias":"a","title":"A"},{"key":"file:\#(home)/Plan.pdf","alias":"p","title":"Plan"}]"#)
        write("support/ai-commands.json", #"[{"id":"\#(mine)","title":"\#(name)","prompt":"Say it","output":"replace"}]"#)
        write("support/Speech/vocabulary.json", #"{"words":["\#(name)"],"replacements":[{"heard":"pie lot","written":"\#(name)"}]}"#)
        write("support/favourites.json", #"["action:\#(name)","both","sticker:\#(home)/Stickers/cat.png"]"#)
        write("support/workspace-presets.json", #"{"presets":{"\#(name)":{"name":"\#(name)","apps":[],"openMissing":true,"openWidths":[]}},"workspaces":{"1":"\#(name)"}}"#)
        write("support/frecency.json", #"{"action:\#(name)":["2026-12-30T10:00:00Z"],"file:\#(home)/\#(Self.canary).pdf":["2026-12-30T10:00:00Z"]}"#)
        write("support/frecency.typed.json", #"{"action:\#(name)":[{"query":"\#(Self.canary)","at":"2026-12-30T10:00:00Z"}]}"#)
        write("support/reminders.json", #"{"upcoming":[{"id":"\#(mine)","text":"\#(name)","due":"2027-02-01T10:00:00Z"}]}"#)
        write("support/note-reminders.json", #"{"\#(name).md":"2027-02-01"}"#)
        write("support/Scripts/\(name).sh", "#!/bin/sh\necho \(name)\n", executable: true)
        write("support/GIFs/same.gif", "gif of \(name)")
        write("notes/\(name).md", "# \(name)\n")
        write("notes/Inbox.md", "# Inbox of \(name)\n![a](attachments/shot%201.png)\n")
        write("notes/Same.md", "# The same\n")
        write("notes/attachments/shot 1.png", "picture of \(name)")
        write("notes/pins.json", #"["Inbox.md","\#(name).md"]"#)
        write("canvases/Plan.pilotcanvas", #"{"version":1,"id":"44444444-4444-4444-8444-444444444444","by":"\#(name)","items":[{"picture":"cat.png"}]}"#)
        write("canvases/pictures/cat.png", "cat of \(name)")
        write("canvases/.style.json", #"{"by":"\#(name)"}"#)
        write("support/ThemeSystem/packs/\(name)-theme/manifest.json", #"{"id":"\#(name)-theme"}"#)
        write("support/ThemeSystem/packs/both-theme/manifest.json", #"{"id":"both-theme","by":"\#(name)"}"#)
        write("support/ThemeSystem/packs/worn/manifest.json", #"{"id":"worn","by":"\#(name)"}"#)
        write("support/ThemeSystem/packs/nord/manifest.json", #"{"id":"nord"}"#)
        write("support/Your folder designs/designs.json", #"[{"id":"yours:\#(name)","title":"\#(name)","file":"\#(name).png"}]"#)
        write("support/Your folder designs/\(name).png", "design of \(name)")
        write("support/widgets.json", #"[{"id":"\#(mine)","widget":"clock","screen":"\#(Self.canary) screen","screenIdentity":"\#(Self.canary)","x":1,"y":2,"width":3,"height":4,"values":{"city":"\#(name)"}}]"#)
        write("support/Widgets/\(name)-widget/widget.json", #"{"title":"Mine","settings":[{"name":"city","type":"text"}]}"#)
        write("support/Widgets/\(name)-widget/index.html", "<p>\(name)</p>")
        write("support/Widgets/shared-widget/widget.json", #"{"title":"Shared","settings":[{"name":"city","type":"text"}]}"#)
        write("support/WidgetData/shared-widget/settings.json", #"{"city":"\#(name)"}"#)
        write("support/Extensions/\(name)-ext/extension.json", #"{"title":"Own","preferences":[{"name":"team","type":"text"},{"name":"login","type":"password"}]}"#)
        write("support/Extensions/\(name)-ext/run.sh", "#!/bin/sh\n", executable: true)
        write("support/ExtensionData/\(name)-ext/preferences.json", #"{"team":"\#(name)","login":"\#(Self.canary)"}"#)
        write("support/Extensions/github/extension.json", #"{"title":"GitHub","version":"2","preferences":[{"name":"team","type":"text"},{"name":"login","type":"password"}]}"#)
        write("support/ExtensionData/github/preferences.json", #"{"team":"\#(name)","login":"\#(Self.canary) \#(name)","older":"\#(Self.canary)"}"#)
    }

    func key(_ name: String) -> String { #"{"hyper":true,"key":"\#(name)","modifiers":[]}"# }

    /// Both Macs have hyper+b, for different actions; each has keys of its own, one of them a script.
    private func binds() -> String {
        let anna = name == "anna"
        let own = [("apps.open:com.example.\(name)", anna ? "j" : "u"), ("apps.open:com.apple.Safari.\(name)", "b"), ("scripts.run:\(name).sh", anna ? "k" : "i")]
        let rows = own.map { #"{"action":"\#($0.0)","custom":true,"trigger":\#(key($0.1))}"# }.joined(separator: ",")
        let inApp = #"{"app":"com.apple.Safari","action":"apps.open:com.example.\#(name)","custom":true,"trigger":\#(key(anna ? "p" : "o"))}"#
        // A second key of Anna's (W16): a row of her preset's among those of apps.
        let second = anna ? #",{"app":"preset:myBinds","action":"scripts.run:anna.sh","custom":true,"trigger":\#(key("m"))}"# : ""
        let presets = #"{"id":"myBinds","name":"My binds","base":"myBinds","binds":[\#(rows)]},{"id":"own-\#(name)","name":"\#(name)","base":"scratch","binds":[]}"#
        return #"{"version":3,"preset":"myBinds","presets":[\#(presets)],"binds":[\#(rows)],"apps":[\#(inApp)\#(second)],"mouse":[],"holds":[]}"#
    }

    // MARK: Looking

    /// Every file but Setups, and every setting, to the byte: what "exactly as it was" means. A file of settings is its
    /// fields, whatever their order.
    func state(dates: Bool = true) -> [String: String] {
        var state: [String: String] = [:]
        for folder in ["support", "notes", "canvases"] {
            for case let name as String in FileManager.default.enumerator(atPath: root.appending(path: folder).path(percentEncoded: false))! {
                guard !(folder == "support" && name.hasPrefix("Setups")) else { continue }
                let url = root.appending(path: folder).appending(path: name)
                var facts = stat()
                guard lstat(url.path(percentEncoded: false), &facts) == 0, facts.st_mode & S_IFMT == S_IFREG else { continue }
                let path = "\(folder)/\(name)", data = try! Data(contentsOf: url)
                if Self.marks.holdsFields(path) { state[path] = SetupValue.sha(try! SetupJSON.line(SetupJSON.read(data))); continue }
                state[path] = "\(SetupValue.sha(data)) \(facts.st_mode & 0o111 != 0)" + (dates ? " \(facts.st_mtimespec.tv_sec)" : "")
            }
        }
        for (key, value) in settings.held { state["setting \(key)"] = try! SetupValue.setting(value).identity }
        return state
    }

    /// Every command that would run now when it is pressed somewhere, with `settings` or those a crash leaves: read from what
    /// is saved, by nothing of the planner's.
    func live(_ held: [String: Any]? = nil) -> Set<String> {
        let held = held ?? settings.held, off = Set(held[SetupMarks.offKey] as? [String] ?? [])
        var found: Set<String> = []
        func look(_ value: Any) {
            switch value {
            case let text as String:
                let id = text.hasPrefix("action:") ? String(text.dropFirst(7)) : text
                // A link is judged below, where it leads: one that is not here opens nothing.
                if Quicklink.parse(id) == nil, BindStore.arrivesOff(id), !ArrivedOff.holds(id, in: off) { found.insert(id) }
            case let list as [Any]: list.forEach(look)
            case let fields as [String: Any]: if fields["disabled"] as? Bool != true { fields.values.forEach(look) }
            case let data as Data: if let json = try? JSONSerialization.jsonObject(with: data) { look(json) }
            default: break
            }
        }
        for (key, value) in held where key != SetupMarks.offKey { look(value) }
        for name in ["binds", "rings", "workspace-presets", "favourites", "aliases"] {
            if let data = try? Data(contentsOf: support.appending(path: "\(name).json")) { look(data) }
        }
        let links = (try? Data(contentsOf: support.appending(path: "quicklinks.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: Any]] ?? []
        for link in links where (link["url"] as? String)?.hasPrefix("http") == false {
            let id = "links.open:\((link["id"] as? String ?? "").uppercased())"
            if !ArrivedOff.holds(id, in: off) { found.insert(id) }
        }
        return Set(found.map { $0.uppercased() })
    }

    /// What differs between two states, by name.
    static func differs(_ a: [String: String], _ b: [String: String]) -> [String] { Set(a.keys).union(b.keys).filter { a[$0] != b[$0] }.sorted() }

    /// What a way back did not bring back: notes and canvases that came stay.
    static func lost(_ before: [String: String], _ now: [String: String]) -> [String] {
        differs(before, now).filter { before[$0] != nil || !$0.hasPrefix("notes/") && !$0.hasPrefix("canvases/") }
    }

    /// A copy of this Mac to try something on.
    func twin() -> MadeUpMac {
        let twin = MadeUpMac(name, filled: false)
        for folder in ["support", "notes", "canvases"] {
            try! FileManager.default.removeItem(at: twin.root.appending(path: folder))
            try! FileManager.default.copyItem(at: root.appending(path: folder), to: twin.root.appending(path: folder))
        }
        twin.settings.held = settings.held
        return twin
    }

    func save(to url: URL) throws {
        let login = "anna:\(Self.canary)"
        let facts = SetupFacts(pilot: "1.2", theme: .init(id: "void", title: "Void"), webApps: [
            .init(name: "Mail", url: "https://\(login)@mail.example.com/in?box=1#top", externalBrowser: "com.apple.Safari", account: "Work", sameSiteHosts: ["example.org"],
                  settings: .object(["windowSize": .string("phone"), "js": .string("alert(1)"), "extensions": .array([.string("dark")])]))])
        try SetupFile.write(store.outgoing(facts), to: url)
    }
}

extension SetupApply {
    /// The press, and Pilot closing for it.
    @discardableResult func ready(_ file: URL, kinds: Set<SetupKind>, pilot: String) throws -> SetupWaiting { try arm(prepare(file, kinds: kinds, pilot: pilot)) }
    @discardableResult func ready(back name: String, kinds: Set<SetupKind>, pilot: String) throws -> SetupWaiting { try arm(prepare(back: name, kinds: kinds, pilot: pilot)) }
    @discardableResult func ready(on names: [String], pilot: String) throws -> SetupWaiting { try arm(prepare(on: names, pilot: pilot)) }
    /// A start of Pilot: the change, then the notes, once it runs.
    func start() throws -> SetupResult? {
        var result = run()
        if let came = try addNotes() { result?.left += came.left }
        return result
    }
    private func arm(_ waiting: SetupWaiting) throws -> SetupWaiting { try WaitingSetup(in: store.setups).letGo(); return waiting }
}
