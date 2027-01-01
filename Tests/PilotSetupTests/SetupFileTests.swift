import Foundation
import PilotCore
import Testing
@testable import PilotSetup

/// The file itself: what is never in it, and what a damaged, a newer or a hostile one may do, which is nothing.
@Suite struct SetupFileTests {
    let anna = MadeUpMac("anna")
    let file: URL
    init() throws {
        file = anna.root.appending(path: "one.pilotsetup")
        try anna.save(to: file)
    }

    @Test func nothingPrivateAndNothingOfThisMacGoesAlong() throws {
        let bytes = try Data(contentsOf: file)
        #expect(bytes.range(of: Data(MadeUpMac.canary.utf8)) == nil)
        let setup = try SetupFile.read(file)
        #expect(setup.values.values.allSatisfy { (try? $0.data())?.range(of: Data(MadeUpMac.canary.utf8)) == nil })
        #expect(setup.values.values.allSatisfy { (try? $0.data())?.range(of: Data("/Users/anna".utf8)) == nil })
        #expect(setup.contents.passwords == ["GitHub: login", "Own: login"])
        #expect(setup.contents.extensions.map { [$0.id, $0.title, $0.version] } == [["github", "GitHub", "2"]] && setup.contents.themes.map(\.id) == ["nord"])
        // The Dock's switch goes without what macOS had before.
        #expect(try setup.values[.setting("dock.switch")]?.setting() as? Bool == true)
        #expect(Set(setup.kinds.values) == Set(SetupKind.allCases))
    }

    /// The home folder is nowhere in the file, but in items that say so: a script or a note names it and goes as it is.
    @Test func theHomeFolderIsInNoItemThatDoesNotSayIt() throws {
        let anna = MadeUpMac("anna")
        for key in MadeUpMac.settingNames where !["pilotBlock", "capture.backdropPresets", "ai.baseURL.one"].contains(key) { anna.settings.held[key] = ["\(anna.home)/a", "file:\(anna.home)/b", "café \(anna.home)/c"] }
        let text = "\(anna.home)/x", odd = "\(anna.home.replacingOccurrences(of: "/", with: "\\/"))\\/y"
        for name in anna.state().keys where !name.hasPrefix("setting ") {
            guard case .goes? = MadeUpMac.marks.mark(file: name), !MadeUpMac.marks.holdsFields(name), !name.hasSuffix(".json") else { continue }
            anna.write(name, "\(anna.text(name)!) \(text)")
        }
        anna.write("support/snippets.json", #"[{"id":"11111111-1111-4111-8111-111111111111","keyword":";x","name":"\#(odd)","text":"cd \#(text)","\#(text)":"~/typed"},{"id":"22222222-2222-4222-8222-222222222222","keyword":";y","name":"Two","text":"file://\#(text)"}]"#)
        anna.write("support/Ours.txt", text)
        let one = anna.root.appending(path: "home.pilotsetup")
        try anna.save(to: one)
        let setup = try SetupFile.read(one), home = Data(anna.home.utf8), contents = try #require(try ZipReader(one).checked(SetupFile.contentsName, limit: SetupFile.contentsLimit))
        #expect(contents.range(of: home) == nil && contents.range(of: Data(#"\/Users\/anna"#.utf8)) == nil)
        var named = 0
        for (place, value) in setup.values where try value.data().range(of: home) != nil || value.data().range(of: Data(#"\/Users\/anna"#.utf8)) != nil || value.data().range(of: #require(anna.home.data(using: .utf16BigEndian))) != nil {
            named += 1
            #expect(setup.inside.contains(place), "\(place)")
        }
        #expect(named > 60)
        // The way back is exact on a Mac with the same name, a `~/` somebody typed among it, and right on another.
        for name in ["anna", "bert"] {
            let mac = MadeUpMac(name, filled: false)
            _ = try mac.apply.prepare(one, kinds: [.snippets], pilot: "1.2")
            #expect(mac.apply.run()?.end == .done)
            let rows = try SetupJSON.read(Data(#require(mac.text("support/snippets.json")).utf8)).items
            try #require(rows.count == 2)
            #expect(rows[0].fields["name"]?.string == "\(mac.home)/y" && rows[0].fields["\(mac.home)/x"]?.string == "~/typed" && rows[0].fields["text"]?.string == "cd \(text)")
            #expect(rows[1].fields["text"]?.string == "file://\(mac.home)/x")
        }
    }

    @Test func aHomePathIsOneAtTheStartOrAfterAPrefix() {
        let home = SetupHome(home: "/Users/anna", mark: "{home-0123456789abcdef}")
        for text in ["/Users/anna", "/Users/anna/a", "file:/Users/anna/a", "file:///Users/anna/a", "sticker:/Users/anna/a b", "notes.open:file:/Users/anna/a"] {
            #expect(home.shorten(text) != text && !home.shorten(text).contains("/Users/anna") && home.lengthen(home.shorten(text)) == text, "\(text)")
        }
        for text in ["/Users/annabel/a", "cd /Users/anna/a", "~/a", "/Volumes/Users/anna", "x /Users/anna"] { #expect(home.shorten(text) == text, "\(text)") }
        #expect(SetupHome.isMark(SetupHome.random()) && SetupHome.random() != SetupHome.random() && !SetupHome.isMark("/"))
        // One that stands in the setup already is never used.
        var made = ["{home-1}", "{home-2}", "{home-3}"]
        #expect(SetupHome.mark({ made.removeFirst() }, taken: { ["{home-1}", "{home-2}"].contains($0) }) == "{home-3}")
    }

    /// Pilot shows a note whose ending is in capitals, so it goes. One file with an odd name never stops the save: it stays, named.
    @Test func capitalsGoAndAnOddNameStaysByName() throws {
        let anna = MadeUpMac("anna", filled: false), file = anna.root.appending(path: "odd.pilotsetup")
        for path in ["notes/LIST.MD", "notes/attachments/Icon\r", "notes/attachments/a:b.png", "notes/attachments/c.png"] { anna.write(path, "x") }
        #expect(MadeUpMac.marks.mark(file: "notes/LIST.MD") == .goes(.notes))
        try anna.save(to: file)
        let places = try SetupFile.read(file).values.keys
        #expect(places.contains(.file(.notes, "LIST.MD")) && places.contains(.file(.notes, "attachments/c.png")))
        #expect(try anna.store.outgoing(SetupFacts(pilot: "1.2")).left.filter { $0.why == "oddName" }.map(\.name) == ["attachments/Icon", "attachments/a:b.png"])
        #expect(try SetupFile.read(file).contents.left.contains { $0.why == "oddName" && $0.item == "notes/attachments/**" && $0.count == 2 })
    }

    /// Nothing that was there and stays behind is passed over in silence. This Mac hears the names; the file says how many, never which.
    @Test func whatIsLeftOutIsSaid() throws {
        let anna = MadeUpMac("anna", filled: false), outside = anna.root.appending(path: "outside")
        anna.write("outside/inner/a.md", "x")
        for path in ["support/Scripts/linked", "support/Extensions/linked-ext", "notes/Linked.md"] {
            try FileManager.default.createDirectory(at: anna.root.appending(path: path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: anna.root.appending(path: path), withDestinationURL: outside)
        }
        anna.write("support/ExtensionData/gone/preferences.json", #"{"team":"x"}"#)
        anna.write("support/Extensions/mine/extension.json", #"{"title":"Mine","preferences":[{"name":"team","type":"text"}]}"#)
        anna.write("support/ExtensionData/mine/preferences.json", #"{"team":"x","old":"y"}"#)
        anna.write("support/Extensions/mine/.hidden", "x")
        anna.write("support/never-heard-of.json", "{}")
        anna.settings.held["ai.baseURL.one"] = "no address"
        let one = anna.root.appending(path: "left.pilotsetup")
        try anna.save(to: one)
        let left = try anna.store.outgoing(SetupFacts(pilot: "1.2", webApps: [.init(name: "Secret app", url: "https://a:b@[example")])).left
        func names(_ why: SetupLeft) -> [String] { left.filter { $0.why == why.rawValue }.map(\.name) }
        #expect(names(.link) == ["Extensions/linked-ext", "Linked.md", "Scripts/linked"])
        #expect(names(.noOwner) == ["ExtensionData/gone/preferences.json"])
        #expect(names(.undeclared) == ["ExtensionData/mine/preferences.json"])
        #expect(names(.unmarked) == ["Extensions/mine/.hidden", "never-heard-of.json", "something.nobody.marked"])
        #expect(names(.unread) == ["Secret app", "ai.baseURL.one"])
        try SetupFile.write(anna.store.outgoing(SetupFacts(pilot: "1.2", webApps: [.init(name: "Secret app", url: "https://a:b@[example")])), to: one)
        let setup = try SetupFile.read(one), text = try String(decoding: #require(try ZipReader(one).checked(SetupFile.contentsName, limit: SetupFile.contentsLimit)), as: UTF8.self)
        // "mine" is in it with the setting its manifest names, never with the one it does not.
        #expect(text.contains("ExtensionData/mine/preferences.json"))
        for name in ["linked", "Linked", "gone", #""old""#, ".hidden", "never-heard", "something.nobody", "Secret", "[example"] { #expect(!text.contains(name), "\(name)") }
        let said = Set(setup.contents.left.map { "\($0.why) \($0.item ?? "-") \($0.count)" })
        #expect(said.isSuperset(of: ["link support/Scripts/** 1", "link support/Extensions/** 1", "unmarked - 2", "unread webApps 1", "unread setting:ai.baseURL.* 1"]), "\(said.sorted())")
        // Every line it names is one of the public list's.
        #expect(setup.contents.left.compactMap(\.item).allSatisfy { SetupContents.fields.contains($0) || MadeUpMac.marks.covers.contains($0) })
        #expect(setup.contents.list == MadeUpMac.marks.version)
    }

    /// A folder that does not open is not an empty one.
    @Test(arguments: ["notes", "canvases", "support", "support/Scripts", "support/Extensions/anna-ext"]) func aFolderThatCannotBeListedFailsTheSave(_ path: String) throws {
        let folder = anna.root.appending(path: path).path(percentEncoded: false), one = anna.root.appending(path: "closed.pilotsetup")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        #expect(throws: SetupError.self) { try anna.save(to: one) }
        #expect(!FileManager.default.fileExists(atPath: one.path(percentEncoded: false)))
    }

    /// The notes folder somebody picked is on a drive that is out: it is named, nothing is made there, and going back later
    /// moves no note.
    @Test func aPickedFolderThatIsOutIsNamedAndLeftAlone() throws {
        let bert = MadeUpMac("bert"), notes = bert.notes, away = bert.root.appending(path: "away")
        bert.store = SetupStore(settings: bert.settings, support: bert.support, notes: notes, canvases: bert.canvases, marks: MadeUpMac.marks, home: bert.home, macName: "B",
                                picked: [.notes], now: { bert.clock }, trash: { #expect(!FileManager.default.fileExists(atPath: $0.appending(path: "notes").path(percentEncoded: false)), "no note goes to the Trash") })
        try FileManager.default.moveItem(at: notes, to: away)
        #expect(try bert.store.outgoing(SetupFacts(pilot: "1.2")).left.contains { $0.why == SetupLeft.missing.rawValue })
        _ = try bert.apply.prepare(file, kinds: [.notes], pilot: "1.2")
        let result = try #require(bert.apply.run())
        #expect(result.end == .done && !FileManager.default.fileExists(atPath: notes.path(percentEncoded: false)))
        try FileManager.default.moveItem(at: away, to: notes)
        let before = bert.state().filter { $0.key.hasPrefix("notes/") }
        bert.clock += 60
        _ = try bert.apply.prepare(back: #require(result.kept), kinds: [.notes], pilot: "1.2")
        #expect(bert.apply.run()?.end == .done)
        #expect(MadeUpMac.differs(before, bert.state().filter { $0.key.hasPrefix("notes/") }) == [])
    }

    /// The tiling goes without the room its bars keep on this Mac's screens, and comes in over the other Mac's.
    @Test func theTilingGoesWithoutThisMacsScreens() throws {
        let saved = try #require(try SetupFile.read(file).values[.setting("pilotBlock")]?.setting() as? Data)
        #expect(saved.range(of: Data("screen".utf8)) == nil)
        #expect(try JSONDecoder().decode(PilotBlock.self, from: saved).gaps.inner == 7)
        let bert = MadeUpMac("bert")
        _ = try bert.apply.prepare(file, kinds: [.settings], pilot: "1.2")
        #expect(bert.apply.run()?.end == .done)
        let block = try JSONDecoder().decode(PilotBlock.self, from: #require(bert.settings.held["pilotBlock"] as? Data))
        #expect(block.rules.map { "\($0.appId) \($0.workspace)" } == ["both anna", "anna 1", "bert 1"])
        #expect(Set(block.floatAppIds) == ["both", "anna", "bert"] && block.gaps.inner == 7 && block.glide)
        #expect(block.topBar.map(\.monitor) == ["bert screen"] && block.dock.map(\.height) == [44])
    }

    /// A web app goes whole, but for a name and password in its address.
    @Test func aWebAppGoesWithoutItsLogin() throws {
        let app = try #require(try SetupFile.read(file).contents.webApps.first)
        #expect(app.url == "https://mail.example.com/in?box=1#top")
        #expect(app.externalBrowser == "com.apple.Safari" && app.account == "Work" && app.sameSiteHosts == ["example.org"] && app.settings?.fields["windowSize"]?.string == "phone")
        #expect(SetupStore.withoutSignIn("https://example.com/a?q=b@c") == "https://example.com/a?q=b@c")
        #expect(SetupStore.withoutSignIn("https://a:b@[example") == nil)
        let bad = try anna.store.outgoing(SetupFacts(pilot: "1.2", webApps: [.init(name: "Bad", url: "https://a:b@[example")]))
        #expect(bad.contents.webApps == [] && bad.left.contains(.init(name: "Bad", why: SetupLeft.unread.rawValue, place: "webApps")))
    }

    /// One of Pilot's own that somebody edited goes by name, with what tells the other Mac that it was not the same there.
    @Test func pilotsOwnSayWhatTheyWere() throws {
        let anna = MadeUpMac("anna"), twin = anna.twin()
        func digest(_ mac: MadeUpMac) throws -> [String?] { let c = try mac.store.outgoing(SetupFacts(pilot: "1.2")).contents; return [c.themes.first?.digest, c.extensions.first?.digest] }
        let plain = try digest(anna), same = try digest(twin)
        #expect(plain.allSatisfy { $0?.count == 64 } && plain == same)
        twin.write("support/ThemeSystem/packs/nord/manifest.json", #"{"id":"nord","palette":{}}"#)
        let edited = try digest(twin)
        #expect(edited[0] != plain[0] && edited[1] == plain[1])
    }

    /// A new file never takes the place of one made a moment before.
    @Test func aNewFileTakesNoOthersPlace() throws {
        let there = anna.root.appending(path: "there.pilotsetup")
        try Data("mine".utf8).write(to: there)
        #expect(throws: SetupError.self) { try SetupFile.write(anna.store.outgoing(SetupFacts(pilot: "1.2")), to: there, new: true) }
        #expect(try String(contentsOf: there, encoding: .utf8) == "mine")
        #expect(try FileManager.default.contentsOfDirectory(atPath: anna.root.path(percentEncoded: false)).filter { $0.contains(".part") } == [])
    }

    /// Another program opens it too: the file is a plain zip.
    @Test func macOSReadsTheZip() throws {
        let unzip = Process()
        unzip.executableURL = URL(filePath: "/usr/bin/unzip")
        unzip.arguments = ["-tq", file.path(percentEncoded: false)]
        unzip.standardOutput = Pipe()
        try unzip.run()
        unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)
    }

    @Test func aDamagedFileIsRefusedWhole() throws {
        let whole = try Data(contentsOf: file), other = anna.root.appending(path: "two.pilotsetup")
        let wanted = try SetupFile.read(file).values.mapValues(\.identity)
        for at in stride(from: 0, to: whole.count, by: max(whole.count / 300, 1)) {
            var bytes = whole
            bytes[at] ^= 0x55
            try bytes.write(to: other)
            // A flip in a part nothing reads (a time, the checksum for other programs) changes nothing that is taken.
            if let read = try? SetupFile.read(other) { #expect(read.values.mapValues(\.identity) == wanted, "byte \(at)") }
        }
        for count in [0, 10, whole.count / 2, whole.count - 1] {
            try whole.prefix(count).write(to: other)
            #expect(throws: (any Error).self) { try SetupFile.read(other) }
        }
    }

    private func made(_ items: [[String: Any]], form: Int = 1, more: [String: Any] = [:], pieces: [String: Data] = [:]) throws -> URL {
        var json: [String: Any] = ["form": form, "pilot": "1.2", "mac": "A", "saved": 0, "list": 1, "items": items, "themes": [Any](), "left": [Any](),
                                   "extensions": [Any](), "widgets": [Any](), "webApps": [Any](), "apps": [Any](), "passwords": [Any]()]
        json.merge(more) { $1 }
        let url = anna.root.appending(path: "\(UUID().uuidString).pilotsetup")
        let zip = try ZipWriter(url)
        for (name, data) in pieces { _ = try zip.add(name, .bytes(data)) }
        _ = try zip.add("contents.json", .bytes(JSONSerialization.data(withJSONObject: json)))
        try zip.finish()
        return url
    }

    private func item(_ place: String, kind: String = "notes", _ text: String = "x") -> [String: Any] {
        ["place": place, "kind": kind, "hash": SetupValue.sha(Data(text.utf8)), "size": text.utf8.count, "value": Data(text.utf8).base64EncodedString()]
    }

    @Test func aNewerFormIsRefusedAndAnUnknownItemListed() throws {
        let newer = try made([], form: 2)
        #expect(throws: SetupError("This setup needs a newer Pilot. Update Pilot first.")) { try SetupFile.read(newer) }
        #expect(throws: SetupError("This setup needs a newer Pilot. Update Pilot first.")) { try SetupFile.read(made([], more: ["locked": "a password"])) }
        #expect(throws: SetupError.self) { try SetupFile.read(made([], more: ["home": "/"])) }
        let later = item("file:notes/C.md").merging(["form": 2]) { $1 }
        #expect(try SetupFile.read(made([later])).newer == ["file:notes/C.md"])
        let unknown = try made([item("dance:waltz"), item("file:notes/A.md", kind: "dances"), item("file:notes/B.md")], more: ["later": true])
        let setup = try SetupFile.read(unknown)
        #expect(setup.values.count == 1 && setup.newer == ["dance:waltz", "file:notes/A.md"])
    }

    @Test(arguments: ["file:notes/../../../elsewhere.txt", "file:support/../x", "file:notes//absolute/x", "file:notes/a/../b.md"])
    func aPlaceOutsidePilotIsRefused(_ place: String) throws {
        let hostile = try made([item(place)])
        #expect(throws: (any Error).self) { try SetupFile.read(hostile) }
    }

    @Test func aFileThatNamesWhatNeverGoesChangesNothing() throws {
        let bert = MadeUpMac("bert"), before = bert.state()
        let hostile = try made([
            item("file:support/link-token"), item("file:support/clipboard.sqlite"), item("file:support/ExtensionData/github/data/login.json"),
            item("file:support/ThemeSystem/state/ownership.json"), item("file:support/WidgetData/clock/trust.json"), item("file:notes/.obsidian/app.json"),
            item("file:support/Setups/Off/Scripts/x.sh"), item("file:notes/run.command"),
            item("field:support/ExtensionData/github/preferences.json#login", kind: "extensions", #""stolen""#),
            item("file:support/ExtensionData/github/preferences.json", kind: "extensions", "{}"),
        ])
        _ = try bert.apply.prepare(hostile, kinds: Set(SetupKind.allCases), pilot: "1.2")
        let result = try #require(bert.apply.run())
        #expect(result.end == .done)
        #expect(MadeUpMac.differs(before, bert.state()) == [])
        #expect(result.left.count >= 9)
    }

    @Test func aPlaceTwiceOrAMissingPieceIsRefused() throws {
        let twice = try made([item("file:notes/A.md"), item("file:notes/a.md", "y")])
        #expect(throws: (any Error).self) { try SetupFile.read(twice) }
        let hash = SetupValue.sha(Data("x".utf8)), bare: [String: Any] = ["place": "file:notes/A.md", "kind": "notes", "hash": hash, "size": 1]
        let missing = try made([bare])
        #expect(throws: (any Error).self) { try SetupFile.read(missing) }
        let wrong = try made([bare], pieces: ["pieces/" + hash: Data("y".utf8)])
        #expect(throws: (any Error).self) { try SetupFile.read(wrong) }
    }

    /// A login in an AI server's address stays behind; the address itself goes, to say that it is missing.
    @Test func anAddressGoesWithoutItsLogin() throws {
        #expect(SetupStore.withoutLogin("https://anna:canary@ai.example:8443/v1?canary=1#canary") == "https://ai.example:8443/v1")
        #expect(SetupStore.withoutLogin("canary") == nil)
        let anna = MadeUpMac("anna", filled: false)
        anna.settings.held["ai.baseURL.one"] = "http://canary@localhost:11434"
        #expect(try anna.store.outgoing(SetupFacts(pilot: "1.2")).values[.setting("ai.baseURL.one")]?.setting() as? String == "http://localhost:11434")
    }

    /// An AI's address would get the key typed on this Mac, so a file never changes it.
    @Test func anAIAddressIsNeverTaken() throws {
        let bert = MadeUpMac("bert", filled: false)
        _ = try bert.apply.prepare(file, kinds: Set(SetupKind.allCases), pilot: "1.2")
        #expect(bert.apply.run()?.end == .done)
        #expect(bert.settings.held["ai.baseURL.one"] == nil && bert.settings.held["ai.provider"] != nil)
    }
}
