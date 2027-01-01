import Foundation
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
        #expect(setup.contents.extensions == [.init(id: "github", title: "GitHub", version: "2")])
        // The Dock's switch goes without what macOS had before.
        #expect(try setup.values[.setting("dock.switch")]?.setting() as? Bool == true)
        #expect(Set(setup.kinds.values) == Set(SetupKind.allCases))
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
        var json: [String: Any] = ["form": form, "pilot": "1.2", "mac": "A", "saved": 0, "items": items,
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
