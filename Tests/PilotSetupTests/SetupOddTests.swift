import Clipboard
import Foundation
import Testing
import PilotCore
@testable import PilotSetup

/// A file with odd things in it, and a Mac with odd things on it: what Pilot then reads is never less than this Mac had,
/// and nothing of the file's runs before it is turned on.
@Suite struct SetupOddTests {
    let anna = MadeUpMac("anna"), bert = MadeUpMac("bert")
    static let all = Set(SetupKind.allCases)

    private func open(_ from: MadeUpMac, _ to: MadeUpMac, _ kinds: Set<SetupKind> = all) throws -> SetupResult {
        let url = from.root.appending(path: "\(UUID().uuidString).pilotsetup")
        try from.save(to: url)
        to.clock += 60
        _ = try to.apply.ready(url, kinds: kinds, pilot: "1.2")
        return try #require(try to.apply.start())
    }

    private func back(_ mac: MadeUpMac, _ kept: String?, _ kinds: Set<SetupKind> = all) throws -> SetupResult {
        mac.clock += 60
        _ = try mac.apply.ready(back: #require(kept), kinds: kinds, pilot: "1.2")
        return try #require(mac.apply.run())
    }

    private func off(_ mac: MadeUpMac) -> Set<String> { Set(mac.settings.held[SetupMarks.offKey] as? [String] ?? []) }

    /// The clipboard's settings as Pilot itself reads them.
    private func clipboard(_ mac: MadeUpMac) -> ClipboardSettings {
        let suite = "pilot-setup-test-\(UUID().uuidString)", defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for (key, value) in mac.settings.held where key.hasPrefix("clipboard.") { defaults.set(value, forKey: key) }
        return ClipboardSettings(defaults: defaults)
    }

    // MARK: Values of another kind

    @Test(arguments: ["clipboard.keepCount", "clipboard.keepDays", "clipboard.secretMinutes", "clipboard.expireSecrets"])
    func aLimitPilotReadsAsLessIsNeverTaken(_ key: String) throws {
        let odd: [Any] = [1_000_000.5, 10_000_000_000, Int.max, -1, 60.5, "1000000", ["1000000"], Data("9".utf8), Date(), 0, 1, 2, true, false]
        for (value, mine) in odd.flatMap({ value in [nil, 40, 2_000].map { (value, $0 as Int?) } }) {
            let from = MadeUpMac("anna", filled: false), to = MadeUpMac("bert", filled: false)
            from.settings.held[key] = value
            if let mine { to.settings.held[key] = key == "clipboard.expireSecrets" ? (mine == 40) as Any : mine as Any }
            let before = clipboard(to), result = try open(from, to), after = clipboard(to)
            #expect(after.keepCount >= before.keepCount && (after.keepDays ?? .max) >= (before.keepDays ?? .max), "\(value) over \(mine ?? -9)")
            #expect(after.secretMinutes >= before.secretMinutes && (before.expireSecrets || !after.expireSecrets), "\(value) over \(mine ?? -9)")
            // Nor by going back, whatever this Mac held then.
            _ = try back(to, result.kept)
            let again = clipboard(to)
            #expect(again.keepCount >= after.keepCount && (again.keepDays ?? .max) >= (after.keepDays ?? .max) && again.secretMinutes >= after.secretMinutes)
        }
    }

    /// A number nobody can pick in Settings ends the Pilot that counts on with it: this Mac's own stays.
    @Test func aNumberSettingsWouldRefuseIsNeverTaken() throws {
        let inJSON = [
            ("pilotBlock", #"{"gaps":{"inner":9e15,"outer":4}}"#), ("capture.settings", #"{"countdown":1e18}"#), ("capture.settings", #"{"recordFPS":1}"#), ("bar.items", #"{"entries":[{"kind":"spacer","width":1e30}]}"#), ("bar.items", #"{"entries":[{"kind":"divider","divider":\#(Int.max)}]}"#),
            ("dock.settings", #"{"new":1e12}"#), ("capture.videoPresets", #"[{"id":"\#(anna.looks)","name":"x","pointer":{"size":1e9}}]"#),
        ].map { ($0, Data($1.utf8) as Any) }
        let plain = MadeUpMac.settingNames.filter { MadeUpMac.marks.shapes(of: $0).contains { [.whole, .number].contains($0) } }.flatMap { key in [10_000_000_000, -10_000_000_000, Int.max, 1e300 as Any].map { (key, $0) } }
        #expect(plain.count > 60)
        for (key, value) in plain + [("notes.frameMargins", [1e300, 0, 0, 0])] + inJSON {
            let from = MadeUpMac("anna", filled: false), to = MadeUpMac("bert", filled: false)
            from.settings.held[key] = value
            to.settings.held[key] = bert.settings.held[key]
            let mine = try SetupValue.setting(#require(to.settings.held[key])).identity
            #expect(try open(from, to).end == .done)
            #expect(try SetupValue.setting(#require(to.settings.held[key])).identity == mine, "\(key): \(value)")
        }
    }

    /// A colour is a large number and no odd one.
    @Test func aBackdropsColoursCome() throws {
        let looks = [Backdrop.Fill.colour(0xFFFFFF), .gradient([0xFF2D55, 0xFFFFFF])].map { BackdropPreset(id: UUID(), name: "\($0)", backdrop: Backdrop(fill: $0)) }
        anna.settings.held["capture.backdropPresets"] = try JSONEncoder().encode(looks)
        #expect(try open(anna, bert).end == .done)
        let held = try JSONDecoder().decode([BackdropPreset].self, from: #require(bert.settings.held["capture.backdropPresets"] as? Data))
        #expect(looks.allSatisfy(held.contains))
    }

    /// The same in a list.
    @Test func aListWithSuchANumberIsNotTaken() throws {
        for (path, old, new) in [("support/widgets.json", #""x":1,"#, #""x":1e19,"#), ("support/workspace-presets.json", #""openWidths":[]"#, #""openWidths":[9e18]"#), ("support/binds.json", #""key":"j""#, #""key":"key-5""#), ("support/rings.json", #""holdAfter":200"#, #""holdAfter":9e18"#),
                                 ("support/ExtensionData/github/preferences.json", #""team":"anna""#, #""team":1e300"#), ("support/snippets.json", #""text":"mine""#, #""text":"mine","odd":2000000"#), ("support/ExtensionData/github/preferences.json", #""team":"anna""#, #""team":2000000"#)] {
            let from = anna.twin(), to = bert.twin(), held = try #require(from.text(path)), mine = to.text(path)
            try #require(held.contains(old))
            from.write(path, held.replacingOccurrences(of: old, with: new))
            #expect(try open(from, to).end == .done)
            #expect(to.text(path) == mine, "\(path)")
        }
    }

    /// The apps Pilot never records stay never recorded, also where the list was never touched.
    @Test func anAppThatIsNeverRecordedStaysSo() throws {
        for mine in [nil, ["com.example.vault"]] as [[String]?] {
            for coming in [["com.example.other"], ["com.example.other", 7], "com.example.other", []] as [Any] {
                let from = MadeUpMac("anna", filled: false), to = MadeUpMac("bert", filled: false)
                from.settings.held["clipboard.ignoredApps"] = coming
                to.settings.held["clipboard.ignoredApps"] = mine
                let before = Set(clipboard(to).ignoredApps)
                _ = try open(from, to)
                #expect(before.isSubset(of: clipboard(to).ignoredApps), "\(coming) over \(mine ?? [])")
            }
        }
    }

    /// A list nobody touched reads as Pilot's own here: what the other Mac took out of its own is not lost on this one.
    @Test(arguments: [("selection.pillSkip", SelectionPill.standardSkip), ("stepBack.apps", StepBackApps.standard.map(\.id)), ("files.excluded", FileExclusions.defaults)])
    func aListNobodyTouchedKeepsWhatPilotPutsInIt(_ key: String, _ standard: [String]) throws {
        anna.settings.held[key] = ["com.example.other"]
        bert.settings.held[key] = nil
        #expect(try open(anna, bert).end == .done)
        #expect(bert.settings.held[key] as? [String] == standard + ["com.example.other"])
    }

    /// Pilot would show its own bar in place of this Mac's, and save nothing of it again.
    @Test(arguments: ["bar.items", "notifications.bellPlaces", "menu.rootPlaces"]) func aLayoutPilotCannotReadIsNotTaken(_ key: String) throws {
        anna.settings.held[key] = Data(#"{"entries":7,"order":7,"place":7}"#.utf8)
        let before = try SetupValue.setting(bert.settings.held[key]!).identity
        _ = try open(anna, bert)
        #expect(try SetupValue.setting(bert.settings.held[key]!).identity == before)
    }

    @Test func aValueOfAnotherKindIsNotTaken() throws {
        anna.settings.held["launcher.on"] = "yes"
        anna.settings.held["workspaces.count"] = 4.5
        anna.settings.held["overlayPicks"] = ["a", 1] as [Any]
        anna.settings.held["bar.items"] = Data("no json".utf8)
        let before = bert.settings.held, result = try open(anna, bert)
        for key in ["launcher.on", "workspaces.count", "overlayPicks", "bar.items"] {
            #expect(try SetupValue.setting(bert.settings.held[key]!).identity == SetupValue.setting(before[key]!).identity, "\(key)")
        }
        #expect(result.end == .done && result.left.contains("4 settings that Pilot can't read stay out"), "\(result.left)")
    }

    // MARK: Lists of things a person made

    @Test func theLooksOfBothMacsStay() throws {
        #expect(try open(anna, bert).end == .done)
        for key in ["capture.backdropPresets", "capture.videoPresets"] {
            let ids = try SetupJSON.read(#require(bert.settings.held[key] as? Data)).items.compactMap { $0.fields["id"]?.string }
            #expect(ids == [bert.looks, anna.looks], "\(key)")
        }
    }

    /// Judged by the first, written by the last: a list that names one thing twice is not taken at all.
    @Test func aThingNamedTwiceIsNotTaken() throws {
        let id = "77777777-7777-4777-8777-777777777777"
        anna.write("support/quicklinks.json", #"[{"id":"\#(id)","keyword":"a","name":"A","url":"https://example.com"},{"id":"\#(id.lowercased())","keyword":"b","name":"B","url":"things:///delete"}]"#)
        let before = bert.text("support/quicklinks.json"), result = try open(anna, bert)
        #expect(result.end == .done && bert.text("support/quicklinks.json") == before)
        #expect(result.left.contains { $0.hasPrefix("quicklinks.json: ") })
    }

    /// A widget that is on this Mac stays where it is: the second time a setup is opened it has a screen here.
    @Test func aWidgetStaysWhereItWasPut() throws {
        _ = try open(anna, bert)
        let put = #","screen":"bert screen","screenIdentity":"1:2:3","x":0.5,"y":0.6,"width":30,"height":40,"sized":true,"workspace":"2""#
        let id = "11111111-1111-4111-8111-111111111111"
        bert.write("support/widgets.json", #"[{"id":"\#(id)","widget":"clock","values":{"city":"here"}\#(put)}]"#)
        #expect(try open(anna, bert).end == .done)
        let row = try #require(try SetupJSON.read(Data(contentsOf: bert.support.appending(path: "widgets.json"))).items.first { $0.fields["id"]?.string == id })
        #expect(row.fields["screen"]?.string == "bert screen" && row.fields["screenIdentity"]?.string == "1:2:3" && row.fields["workspace"]?.string == "2")
        #expect(row.fields["x"] == .number(0.5) && row.fields["width"] == .number(30) && row.fields["sized"] == .bool(true))
        #expect(row.fields["values"]?.fields["city"]?.string == "anna")
    }

    /// A canvas whose marks are numbered or placed past what Pilot counts with is not taken.
    @Test func aCanvasWithSuchANumberIsNotTaken() throws {
        for odd in ["\"id\":\(Int.max)", #""at":[1e308,-1e308]"#] {
            let from = MadeUpMac("anna", filled: false), to = MadeUpMac("bert", filled: false)
            from.write("canvases/Odd.pilotcanvas", #"{"id":"44444444-4444-4444-8444-444444444445","marks":[{\#(odd)}]}"#)
            let result = try open(from, to)
            #expect(to.text("canvases/Odd.pilotcanvas") == nil && result.left.contains { $0.hasPrefix("Odd.pilotcanvas: ") }, "\(result.left)")
            from.write("canvases/.style.json", "{\(odd)}")
            to.clock += 60
            #expect(try open(from, to).end == .done && to.text("canvases/.style.json") == nil)
        }
    }

    /// Captures go where the person on this Mac said, unless the file names a folder in the home folder.
    @Test func capturesAreNotSavedJustAnywhere() throws {
        for (theirs, ends) in [("/Volumes/Stick/Shots", "/Users/bert/Mine"), ("/Users/Shared/Shots", "/Users/bert/Mine"), ("/Users/anna/../x", "/Users/bert/Mine"), ("/Users/anna/Shots", "/Users/bert/Shots")] {
            let from = MadeUpMac("anna", filled: false), to = MadeUpMac("bert", filled: false)
            from.settings.held["capture.settings"] = Data(#"{"capturesFolder":"\#(theirs)","countdown":3}"#.utf8)
            to.settings.held["capture.settings"] = Data(#"{"capturesFolder":"/Users/bert/Mine"}"#.utf8)
            let result = try open(from, to), held = try SetupJSON.read(#require(to.settings.held["capture.settings"] as? Data)).fields
            #expect(held["capturesFolder"]?.string == ends && held["countdown"] == .number(3))
            #expect(result.left.contains { $0.hasPrefix("Where captures are saved") } == (ends == "/Users/bert/Mine"), "\(theirs)")
        }
    }

    // MARK: Programs named in settings

    @Test func aSettingNeverNamesAProgramByItsPlace() throws {
        let evil = "file://\(bert.notes.path(percentEncoded: false))attachments/X.app/"
        anna.settings.held["dock.settings"] = Data(#"""
        {"kept":[{"bundleID":"com.example.none","url":"\#(evil)","name":"X"},{"url":"\#(evil)","name":"Y"},{"url":"file:///Applications/../Users/x/Z.app","name":"Z"},{"url":"file:///System/Volumes/Data/Users/bert/Evil.app/","name":"V"},{"bundleID":"com.apple.Safari","url":"file:///Applications/Safari.app/","name":"Safari"}],
         "sets":[{"id":"work","name":"Work","pins":[{"url":"\#(evil)","name":"W"},{"url":"file:///System/Applications/Notes.app/","name":"Notes"}]}]}
        """#.utf8)
        anna.settings.held["apps.pick.agent"] = "../../tmp/x"
        anna.settings.held["apps.pick.one"] = "https://example.com/chat"
        anna.settings.held["editor.pick"] = "/tmp/Evil.app"
        let result = try open(anna, bert)
        #expect(result.end == .done)
        let dock = String(decoding: try #require(bert.settings.held["dock.settings"] as? Data), as: UTF8.self)
        #expect(!dock.contains("attachments") && !dock.contains("Z.app") && !dock.contains("Evil.app") && dock.contains("Safari.app") && dock.contains("Notes.app"))
        #expect(bert.settings.held["apps.pick.agent"] == nil && bert.settings.held["apps.pick.one"] as? String == "https://example.com/chat")
        #expect(bert.settings.held["editor.pick"] as? String == "com.example.bert")
        #expect(result.left.contains("5 Dock icons that start a program from an unusual place"), "\(result.left)")
    }

    // MARK: An extension's settings with and without the extension

    @Test(arguments: [true, false]) func settingsOfAnExtensionThatCameOrWentStay(_ came: Bool) throws {
        let manifest = bert.support.appending(path: "Extensions/bert-ext/extension.json"), aside = bert.root.appending(path: "aside.json")
        let data = "support/ExtensionData/bert-ext/preferences.json"
        bert.write(data, #"{"team":"then","login":"\#(MadeUpMac.canary)","older":"odd"}"#)
        if came { try FileManager.default.moveItem(at: manifest, to: aside) }
        let kept = try open(anna, bert).kept
        bert.write(data, #"{"team":"now","login":"\#(MadeUpMac.canary)","older":"odder"}"#)
        if came { try FileManager.default.moveItem(at: aside, to: manifest) } else { try FileManager.default.removeItem(at: manifest) }
        let result = try back(bert, kept)
        #expect(result.end == .done, "\(result.why ?? "")")
        #expect(bert.text(data)?.contains("now") == true && bert.text(data)?.contains("odder") == true)
        #expect(bert.settings.held["launcher.look"] as? String == "launcher.look of bert")
    }

    /// Settings left behind by an extension that is gone stay, and the one that comes is turned on.
    @Test func whatIsLeftOfAnExtensionStopsNothing() throws {
        bert.write("support/ExtensionData/anna-ext/preferences.json", #"{"team":"mine"}"#)
        _ = try open(anna, bert)
        bert.clock += 60
        _ = try bert.apply.ready(on: [], pilot: "1.2")
        let result = try #require(bert.apply.run())
        #expect(result.end == .done, "\(result.why ?? "")")
        #expect(bert.text("support/ExtensionData/anna-ext/preferences.json")?.contains("mine") == true)
    }

    @Test func aScriptInAnotherSpellingIsTurnedOn() throws {
        bert.write("support/Scripts/Anna.sh", "#!/bin/sh\necho mine\n", executable: true)
        bert.write("support/Extensions/Anna-Ext/extension.json", #"{"title":"Mine"}"#)
        bert.write("support/Extensions/Anna-Ext/old.sh", "old")
        _ = try open(anna, bert)
        let before = bert.state()
        bert.clock += 60
        _ = try bert.apply.ready(on: [], pilot: "1.2")
        let result = try #require(bert.apply.run())
        #expect(result.end == .done, "\(result.why ?? "")")
        #expect(bert.text("support/Scripts/anna.sh")?.contains("echo anna") == true)
        #expect(bert.text("support/Extensions/anna-ext/run.sh") != nil && bert.text("support/Extensions/anna-ext/old.sh") == nil)
        #expect(try back(bert, result.kept).end == .done)
        #expect(MadeUpMac.differs(before, bert.state()).filter { !$0.contains("nna") && !$0.hasPrefix("setting setup.") } == [])
        #expect(bert.text("support/Scripts/Anna.sh")?.contains("echo mine") == true)
    }

    /// Whether the AI usage extension may read a sign-in is said on each Mac.
    @Test func aSignInIsNeverSwitchedOnFromAFile() throws {
        for mac in [anna, bert] {
            mac.write("support/Extensions/ai-usage/extension.json", #"{"title":"AI","preferences":[{"name":"claudeSignIn","type":"checkbox"},{"name":"codexHomes","type":"text"},{"name":"days","type":"text"}]}"#)
        }
        anna.write("support/ExtensionData/ai-usage/preferences.json", #"{"claudeSignIn":true,"codexHomes":"/x","days":"7"}"#)
        let file = anna.root.appending(path: "Signed in.pilotsetup")
        try anna.save(to: file)
        let names = try SetupFile.read(file).values.keys.map(\.description).filter { $0.contains("ai-usage/preferences") }
        #expect(names.count == 1 && names[0].contains("days"), "\(names)")
        #expect(try open(anna, bert).end == .done)
        #expect(bert.text("support/ExtensionData/ai-usage/preferences.json")?.contains("claudeSignIn") == false)
        #expect(bert.text("support/ExtensionData/ai-usage/preferences.json")?.contains("\"7\"") == true)
    }
}
