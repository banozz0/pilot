import Foundation
import Testing
import PilotCore
@testable import PilotSetup

/// What goes wrong under a change: a disk that is full and stays full, a Trash that refuses, a power cut. There is the setup
/// from before, the whole new one, or the list of steps that gets back to one of them; never a mix nobody can undo.
@Suite struct SetupStopTests {
    static let all = Set(SetupKind.allCases)
    let anna = MadeUpMac("anna"), bert = MadeUpMac("bert"), file: URL

    init() throws {
        file = anna.root.appending(path: "Setup.pilotsetup")
        try anna.save(to: file)
    }

    private func ready(_ mac: MadeUpMac) throws { _ = try mac.apply.ready(file, kinds: Self.all, pilot: "1.2") }

    /// From one write on nothing can be written any more, not even what the change keeps for itself.
    @Test(arguments: 0..<4) func aFullDiskNeverLeavesAMix(_ part: Int) throws {
        let whole = bert.twin(), before = bert.state()
        var count = 0
        try ready(whole)
        whole.apply.halt = { _ in count += 1 }
        #expect(whole.apply.run()?.end == .done)
        let after = whole.state()
        for stop in stride(from: part, to: count, by: count / 24 * 4 + 4) {
            let mac = bert.twin()
            var seen = 0
            try ready(mac)
            mac.apply.halt = { _ in seen += 1; if seen > stop { throw POSIXError(.ENOSPC) } }
            let result = try #require(mac.apply.run())
            if mac.apply.isWaiting { #expect(result.end == .partly && result.why?.contains("Make room") == true, "\(stop): \(result)") }
            mac.apply.halt = { _ in }
            let end = mac.apply.run() ?? result
            let isBack = MadeUpMac.differs(before, mac.state()).isEmpty, isNew = MadeUpMac.differs(after, mac.state()).isEmpty
            #expect(!mac.apply.isWaiting && (isBack && end.end == .unchanged || isNew && end.end == .done), "stopped at \(stop) of \(count): \(end.end)")
        }
    }

    /// The list of steps alone cannot be written again: the change is not begun on a count nobody keeps.
    @Test func aListThatCannotBeWrittenAgainGoesBack() throws {
        let before = bert.state()
        try ready(bert)
        var saved = 0
        bert.apply.halt = { step in
            guard step == "save ledger.json" else { return }
            saved += 1
            if saved > 1 { throw POSIXError(.ENOSPC) }
        }
        #expect(bert.apply.run()?.end == .unchanged && saved > 1)
        #expect(MadeUpMac.differs(before, bert.state()) == [] && !bert.apply.isWaiting)
    }

    /// What left Pilot the last time and could not be moved on is not lost to the next change.
    @Test func whatLeftBeforeIsNotDeletedByTheNext() throws {
        bert.write("support/Setups/Now/Removed/notes/Precious.md", "mine")
        try ready(bert)
        #expect(bert.apply.run()?.end == .done)
        let found = FileManager.default.enumerator(at: bert.trash, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.filter { $0.lastPathComponent == "Precious.md" } ?? []
        #expect(try found.map { try String(contentsOf: $0, encoding: .utf8) } == ["mine"])
    }

    @Test func aTrashThatRefusesKeepsWhatLeft() throws {
        try Data().write(to: bert.trash)
        bert.write("support/Setups/Now/Removed/notes/Precious.md", "mine")
        try ready(bert)
        let result = try #require(bert.apply.run())
        let left = try #require(result.removed)
        #expect(result.end == .done && FileManager.default.fileExists(atPath: left))
        let all = FileManager.default.enumerator(at: bert.store.setups, includingPropertiesForKeys: nil)?.compactMap { ($0 as? URL)?.lastPathComponent } ?? []
        #expect(all.contains("Precious.md"))
        // Once it takes them, they go.
        try FileManager.default.removeItem(at: bert.trash)
        bert.clock += 60
        _ = try bert.apply.ready(back: #require(result.kept), kinds: Self.all, pilot: "1.2")
        #expect(bert.apply.run()?.removed == nil)
    }

    /// Every file is on the disk itself before the list of steps goes.
    @Test func theListGoesLast() throws {
        var steps: [String] = []
        try ready(bert)
        bert.apply.halt = { steps.append($0) }
        #expect(bert.apply.run()?.end == .done)
        let synced = try #require(steps.lastIndex(of: "settle")), cleared = try #require(steps.lastIndex(of: "clear"))
        #expect(try #require(steps.lastIndex { $0.hasPrefix("part ") || $0.hasPrefix("take ") }) < synced && synced < cleared)
    }

    /// A file that is replaced keeps who may read it and its Finder tags.
    @Test func aReplacedFileKeepsItsOwnModeAndTags() throws {
        let note = bert.notes.appending(path: "Inbox.md"), path = note.path(percentEncoded: false), tag = Data("tag".utf8)
        try #require(FileManager.default.fileExists(atPath: path))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        let list = bert.support.appending(path: "widgets.json").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: list)
        #expect(tag.withUnsafeBytes { setxattr(list, "com.apple.metadata:_kMDItemUserTags", $0.baseAddress, $0.count, 0, 0) } == 0)
        try ready(bert)
        #expect(bert.apply.run()?.end == .done)
        #expect(try FileManager.default.attributesOfItem(atPath: list)[.posixPermissions] as? Int == 0o600)
        #expect(getxattr(list, "com.apple.metadata:_kMDItemUserTags", nil, 0, 0, 0) == tag.count)
    }

    /// Cancel, a closed window, a crash before Pilot closes for it: a change nobody let go is dropped at the next start.
    @Test func aChangeThatWasNotLetGoIsDropped() throws {
        let before = bert.state()
        _ = try bert.apply.prepare(file, kinds: Self.all, pilot: "1.2")
        #expect(bert.apply.run() == nil && !bert.apply.isWaiting)
        #expect(MadeUpMac.differs(before, bert.state()) == [] && bert.text("support/Setups/Incoming.pilotsetup") == nil)
        // Nor does it stand in the way of the next press.
        _ = try bert.apply.prepare(file, kinds: Self.all, pilot: "1.2")
        bert.clock += 60
        try ready(bert)
        #expect(throws: (any Error).self) { try self.bert.apply.prepare(self.file, kinds: Self.all, pilot: "1.2") }
        #expect(bert.apply.run()?.end == .done)
        #expect(throws: (any Error).self) { try WaitingSetup(in: self.bert.store.setups).letGo() }
    }
}
