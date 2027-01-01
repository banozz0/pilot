import Foundation
import Testing
import PilotCore
@testable import PilotSetup

/// A file somebody made to do harm: what it says about itself, and names that come in and could not leave.
@Suite struct SetupHostileTests {
    static let all = Set(SetupKind.allCases)
    let anna = MadeUpMac("anna"), bert = MadeUpMac("bert", filled: false)

    private func file(_ json: Any, _ pieces: [(String, Data)] = []) throws -> URL {
        let url = anna.root.appending(path: "\(UUID().uuidString).pilotsetup"), zip = try ZipWriter(url)
        for (name, data) in pieces { _ = try zip.add(name, .bytes(data)) }
        _ = try zip.add("contents.json", .bytes(JSONSerialization.data(withJSONObject: json)))
        try zip.finish()
        return url
    }

    private func item(_ place: String, _ text: String = "x", runs: Bool = false) -> [String: Any] {
        ["place": place, "kind": "notes", "hash": SetupValue.sha(Data(text.utf8)), "size": text.utf8.count, "value": Data(text.utf8).base64EncodedString(), "executable": runs]
    }
    private func file(items: [[String: Any]], more: [String: Any] = [:]) throws -> URL {
        let empty = Dictionary(uniqueKeysWithValues: ["themes", "left", "extensions", "widgets", "webApps", "apps", "passwords"].map { ($0, [Any]() as Any) })
        return try file(empty.merging(["form": 1, "pilot": "1", "mac": "A", "saved": 0, "list": 1, "items": items]) { $1 }.merging(more) { $1 })
    }

    /// Every path to a number or a text in what was read from JSON.
    private func leaves(_ value: Any, _ path: [Any] = []) -> [[Any]] {
        if let fields = value as? [String: Any] { return fields.keys.sorted().flatMap { leaves(fields[$0]!, path + [$0]) } }
        if let list = value as? [Any] { return list.enumerated().flatMap { leaves($0.element, path + [$0.offset]) } }
        return [path]
    }
    private func setting(_ value: Any, _ path: ArraySlice<Any>, _ new: Any) -> Any {
        guard let first = path.first else { return new }
        if var fields = value as? [String: Any], let key = first as? String { fields[key] = setting(fields[key]!, path.dropFirst(), new); return fields }
        if var list = value as? [Any], let at = first as? Int { list[at] = setting(list[at], path.dropFirst(), new); return list }
        return value
    }

    /// Each field of contents.json in turn, as large or as long as JSON lets it be: the file is refused, or what the preview
    /// shows and Pilot counts with is small, and the change still ends.
    @Test func whateverAFileSaysOfItselfStaysSmall() throws {
        var contents = SetupContents(pilot: "1.2", mac: "A", saved: Date(timeIntervalSinceReferenceDate: 0), list: 1)
        let one = SetupContents.Listed(id: "void", title: "Void", version: "1")
        (contents.macOS, contents.macID, contents.theme, contents.passwords) = ("27", "abc", one, ["GitHub: token"])
        (contents.themes, contents.extensions, contents.widgets, contents.apps) = ([one], [.init(id: "github", title: "GitHub", version: "1")], [.init(id: "clock", title: "Clock", version: "1")], [.init(id: "com.example.app", title: "App")])
        contents.webApps = [.init(name: "Mail", url: "https://mail.example.com", externalBrowser: "com.apple.Safari", account: "Work", sameSiteHosts: ["example.org"],
                                  settings: .object(["sleep.after": .number(30), "userAgent": .string("Safari"), "extensions": .array([.string("dark")]), "js": .string("a")]))]
        contents.left = [.init(why: "missing", item: "webApps", count: 2), .init(why: "link", item: nil, count: 1)]
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(contents)) as? [String: Any])
        var note = item("file:notes/One.md", "a note")
        (note["created"], note["modified"], note["form"]) = (0, 0, 1)
        json["items"] = [note]
        let paths = leaves(json), long = String(repeating: "W\n\u{202E}e\u{301}", count: 20_000)
        #expect(paths.count > 40)
        var large: Set<String> = [], read = 0
        for path in paths {
            for extreme: Any in [Int.max, Int.min, Double(Int.max).nextDown, 1e300, -1e300, long] {
                let name = "\(path) = \(String(describing: extreme).prefix(12))"
                let from = try file(setting(json, path[...], extreme)), mac = bert.twin()
                guard let (setup, plan) = try? mac.apply.preview(from, kinds: Self.all) else { continue }
                read += 1
                let contents = setup.contents
                let shown = try [JSONEncoder().encode([contents.mac, contents.pilot]), JSONEncoder().encode([contents.saved.timeIntervalSinceReferenceDate]), JSONEncoder().encode(contents.left), JSONEncoder().encode(plan.after), JSONEncoder().encode(plan.left)].map { try JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed) }
                for value in shown {
                    for leaf in leaves(value) {
                        let held = leaf.reduce(value) { at, step in (at as? [String: Any])?[step as? String ?? ""] ?? (at as? [Any])?[step as? Int ?? 0] ?? at }
                        if let number = held as? NSNumber, abs(number.doubleValue) > 1e10 { large.insert("\(name): \(leaf) is \(number)") }
                        if let text = held as? String, text.count > 1_000 || text.contains("\n") || text.unicodeScalars.contains("\u{202E}") { large.insert("\(name): \(leaf) has \(text.count) letters") }
                    }
                }
                try mac.apply.ready(from, kinds: Self.all, pilot: "1.2")
                let end = mac.apply.run()?.end
                if end != .done { large.insert("\(name): \(String(describing: end))") }
            }
        }
        #expect(read > 60 && large.sorted().prefix(12) == [], "\(read) read, \(large.count) wrong")
    }

    /// A path that fits where it goes and not where it waits for the Trash came in and could never leave.
    @Test(arguments: ["GIFs", "Your folder designs", "ThemeSystem/packs/long", "Scripts"]) func aNameThatCouldNotLeaveNeverComes(_ folder: String) throws {
        let before = bert.state(), room = 1_022 - bert.support.path(percentEncoded: false).utf8.count
        var path = folder
        while room - path.utf8.count > 250 { path += "/" + String(repeating: "a", count: 200) }
        path += "/" + String(repeating: "b", count: room - path.utf8.count - 5) + ".png"
        #expect(path.utf8.count == room)
        let from = try file(items: [item("file:support/aliases.json", "[]"), item("file:support/GIFs/short.gif"), item("file:support/\(path)", runs: folder == "Scripts")])
        #expect(try bert.apply.preview(from, kinds: Self.all).plan.left.contains { $0.contains("too long") })
        let change = try bert.apply.ready(from, kinds: Self.all, pilot: "1.2")
        #expect(bert.apply.run()?.end == .done && bert.text("support/GIFs/short.gif") == "x" && !bert.apply.isWaiting)
        bert.clock += 60
        try bert.apply.ready(back: change.kept, kinds: Self.all, pilot: "1.2")
        #expect(bert.apply.run()?.end == .done && !bert.apply.isWaiting && MadeUpMac.differs(before, bert.state()) == [])
    }

    /// His own file with such a name came by hand: going back names it and leaves it, and the rest goes back.
    @Test func aLongNameOfHisOwnStays() throws {
        bert.write("support/GIFs/mine.gif", "old")
        let kept = try bert.store.keep(before: "a test", pilot: "1.2")
        let folder = "support/Your folder designs/" + Array(repeating: String(repeating: "a", count: 200), count: (1_000 - bert.root.path(percentEncoded: false).utf8.count - 40) / 201 - 1).joined(separator: "/")
        let long = folder + "/" + String(repeating: "b", count: max(1, min(240, 1_015 - bert.root.path(percentEncoded: false).utf8.count - folder.utf8.count - 5))) + ".png"
        bert.write(long, "his")
        bert.write("support/GIFs/mine.gif", "new")
        bert.clock += 60
        try bert.apply.ready(back: kept.name, kinds: Self.all, pilot: "1.2")
        let end = try #require(bert.apply.run())
        #expect(end.end == .done && end.left.contains { $0.contains("too long") } && bert.text(long) == "his" && bert.text("support/GIFs/mine.gif") == "old", "\(end)")
    }

    /// One name as a file and as a folder: refused in a file, and left out where two names only meet on this Mac.
    @Test func aFileIsNeverAFolderToo() throws {
        #expect(throws: SetupError.self) { try SetupFile.read(file(items: [item("file:notes/a.md"), item("file:notes/A.md/b.md")])) }
        let before = bert.state()
        let from = try file(items: [item("file:support/Scripts/lib"), item("file:support/Scripts/lib.off/x.sh", runs: true), item("file:support/Scripts/fine.sh", runs: true)])
        let change = try bert.apply.ready(from, kinds: Self.all, pilot: "1.2"), end = try #require(bert.apply.run())
        #expect(end.end == .done && end.after.off.contains("Scripts/fine.sh") && end.after.off.count == 2 && end.left.count == 1, "\(end)")
        bert.clock += 60
        try bert.apply.ready(back: change.kept, kinds: Self.all, pilot: "1.2")
        #expect(bert.apply.run()?.end == .done && MadeUpMac.differs(before, bert.state()) == [])
    }

    @Test func aKeptCopyIsNoSetupToOpen() throws {
        let kept = try bert.store.keep(before: "a test", pilot: "1.2")
        #expect(throws: SetupError.self) { try bert.apply.preview(bert.store.setups.appending(path: kept.name), kinds: Self.all) }
    }

    /// Names a hundred thousand letters long, with line breaks and marks that turn the text around: what the pages show of
    /// them is one short line each (review 5).
    @Test func aLongNameIsShownShort() throws {
        let long = String(repeating: "W\n\u{202E}e", count: 30_000)
        var later = item("field:support/ExtensionData/x/preferences.json#\(long)", "1"), odd = item("field:support/ExtensionData/y/preferences.json#\(long)", "1")
        later["form"] = 2
        odd["kind"] = "of another Pilot"
        let links = try JSONSerialization.data(withJSONObject: [["id": "66666666-4444-4444-8444-444444444444", "keyword": "k", "name": long, "url": "ssh://example.com/"]])
        let favourites = #"["scripts.run:\#(String(repeating: "s", count: 50_000)).sh"]"#
        let from = try file(items: [later, odd, item("field:support/ExtensionData/z/preferences.json#\(long)", "1"), item("file:support/quicklinks.json", String(decoding: links, as: UTF8.self)), item("file:support/favourites.json", favourites)])
        let plan = try bert.apply.preview(from, kinds: Self.all).plan
        try bert.apply.ready(from, kinds: Self.all, pilot: "1.2")
        let end = try #require(bert.apply.run()), off = try bert.store.waitingOff()
        let shown = plan.left + end.left + off.map { $0.title ?? $0.name }
        #expect(end.end == .done && plan.left.count >= 2 && end.left.count == plan.left.count && off.count == 2, "\(plan.left.count) \(end.left.count) \(off.count) \(end.why ?? "")")
        #expect(shown.allSatisfy { $0.count <= 400 && !$0.contains("\n") && !$0.unicodeScalars.contains("\u{202E}") }, "\(shown.map(\.count))")
    }

    /// A GIF whose name is taken and has no room for a number is named, not dropped without a word.
    @Test func aGIFWithNoRoomForANumberIsNamed() throws {
        let name = String(repeating: "g", count: 251) + ".gif"
        bert.write("support/GIFs/\(name)", "bert's")
        let from = try file(items: [item("file:support/GIFs/\(name)", "anna's")]), plan = try bert.apply.preview(from, kinds: Self.all).plan
        #expect(plan.changes.isEmpty && plan.left.contains { $0.contains("gggg") }, "\(plan.left)")
    }
}
