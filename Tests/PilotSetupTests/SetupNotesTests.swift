import Foundation
import Testing
import PilotCore
@testable import PilotSetup

/// Notes and canvases may be on another drive or beside another app's files: a setup only ever makes new files there.
/// Nothing that is there is written over, moved or removed, by nothing Pilot does and wherever it stops.
@Suite struct SetupNotesTests {
    static let all = Set(SetupKind.allCases)
    let anna = MadeUpMac("anna"), bert = MadeUpMac("bert"), file: URL

    init() throws {
        file = anna.root.appending(path: "Setup.pilotsetup")
        anna.write("notes/Scratch.md", "a thought of anna's")
        bert.write("notes/Scratch.md", "")
        bert.write("notes/Plan.canvas", "another app's")
        try anna.save(to: file)
    }

    private func next(_ mac: MadeUpMac) -> SetupApply { SetupApply(mac.opened(), hasApp: { _ in true }) }

    /// Every file in both folders, hidden ones too: its bytes, its dates, its mode and which file on the disk it is.
    private func held(_ mac: MadeUpMac, in folders: [URL]? = nil) -> [String: String] {
        var held: [String: String] = [:]
        for folder in folders ?? [mac.notes, mac.canvases] {
            for case let name as String in FileManager.default.enumerator(atPath: folder.path(percentEncoded: false)) ?? .init() {
                let url = folder.appending(path: name)
                var facts = stat()
                guard lstat(url.path(percentEncoded: false), &facts) == 0, facts.st_mode & S_IFMT == S_IFREG else { continue }
                held["\(folder.lastPathComponent)/\(name)"] = "\((try? SetupValue.sha(Data(contentsOf: url))) ?? "") \(facts.st_ino) \(facts.st_mode) \(facts.st_mtimespec.tv_sec).\(facts.st_mtimespec.tv_nsec)"
            }
        }
        return held
    }

    private func lost(_ before: [String: String], _ now: [String: String]) -> [String] { before.filter { now[$0.key] != $0.value }.keys.sorted() }

    /// The same notes and canvases on a Mac with little else.
    private func small(_ mac: MadeUpMac) -> MadeUpMac {
        let small = mac.twin()
        for name in try! FileManager.default.contentsOfDirectory(atPath: small.support.path(percentEncoded: false)) where !["Scripts", "GIFs", "snippets.json"].contains(name) {
            try! FileManager.default.removeItem(at: small.support.appending(path: name))
        }
        small.settings.held = mac.settings.held.filter { ["launcher.look", "notes.look", "canvas.pinned"].contains($0.key) }
        return small
    }

    /// A start of Pilot: the change while it is shut, then the notes.
    private func start(_ apply: SetupApply) { _ = apply.run(); _ = try? apply.addNotes() }

    @Test func nothingThereIsEverTouched() throws {
        let before = held(bert)
        let change = try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        start(bert.apply)
        let came = held(bert)
        #expect(lost(before, came) == [])
        // Beside his own: a note of the same name, the picture in it, the canvas and the scratch note.
        #expect(bert.text("notes/Inbox 2.md") == "# Inbox of anna\n![a](attachments/shot%201%202.png)\n" && bert.text("notes/attachments/shot 1 2.png") == "picture of anna")
        #expect(bert.text("notes/Scratch 2.md") == "a thought of anna's" && bert.text("notes/Scratch.md") == "")
        #expect(bert.text("canvases/Plan 2.pilotcanvas")?.contains("cat 2.png") == true && bert.text("notes/anna.md") == "# anna\n")
        #expect(bert.text("notes/pins.json") == #"["Inbox.md","bert.md"]"# && bert.text("canvases/.style.json") == #"{"by":"bert"}"#)
        bert.clock += 60
        try bert.apply.ready(back: change.kept, kinds: Self.all, pilot: "1.2")
        start(bert.apply)
        #expect(held(bert) == came)
    }

    /// A folder that is out when the notes would come: the setup is in, the page names it, and opening it again brings them.
    @Test func aFolderThatIsOutIsNamed() throws {
        bert.picked = [.notes]
        let out = bert.root.appending(path: "drive"), before = held(bert)
        try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        #expect(bert.apply.run()?.end == .done)
        try FileManager.default.moveItem(at: bert.notes, to: out)
        let came = try #require(try bert.apply.addNotes())
        #expect(came.left.contains { $0.contains("notes folder is not there") } && came.files.allSatisfy { $0.hasPrefix("canvases/") } && !came.files.isEmpty, "\(came)")
        #expect(!FileManager.default.fileExists(atPath: bert.notes.path(percentEncoded: false)) && !WaitingSetup(in: bert.store.setups).hasNotes)
        try FileManager.default.moveItem(at: out, to: bert.notes)
        bert.clock += 60
        try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        start(bert.apply)
        #expect(bert.text("notes/Inbox 2.md") != nil && lost(before, held(bert)) == [] && held(bert).count == before.count + 6)
    }

    /// Going back says which of them stay: what came since that copy, of every opening, and is still there.
    @Test func whatStaysIsNamed() throws {
        let first = try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        start(bert.apply)
        anna.write("notes/Second.md", "later")
        try anna.save(to: file)
        bert.clock += 60
        let second = try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        start(bert.apply)
        try FileManager.default.removeItem(at: bert.notes.appending(path: "anna.md"))
        func stays(_ kept: String) throws -> [String] { bert.store.stayed(since: try bert.store.kept(kept).setup.contents.saved).map { ($0 as NSString).lastPathComponent } }
        #expect(try stays(second.kept) == ["Second.md"])
        #expect(try Set(stays(first.kept)) == ["Plan 2.pilotcanvas", "Inbox 2.md", "Scratch 2.md", "cat 2.png", "shot 1 2.png", "Second.md"])
        bert.clock += 60
        try bert.apply.ready(back: first.kept, kinds: Self.all, pilot: "1.2")
        let back = try #require(bert.apply.run())
        #expect(try bert.store.stayed(since: #require(back.since)).count == 6)
    }

    /// Somebody makes a note of that name in the moment before ours gets it: theirs stays, and is not called one that came.
    @Test func aNameTakenMeanwhileIsLeft() throws {
        let change = try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        #expect(bert.apply.run()?.end == .done)
        bert.apply.halt = { [bert] in if $0 == "half notes/anna.md" { bert.write("notes/anna.md", "theirs") } }
        let came = try #require(try bert.apply.addNotes())
        #expect(bert.text("notes/anna.md") == "theirs" && came.left.contains { $0.hasPrefix("anna.md: did not come") } && !came.files.contains("notes/anna.md"), "\(came)")
        #expect(try bert.store.stayed(since: bert.store.kept(change.kept).setup.contents.saved).count == 5)
    }

    /// Without the box for notes none come, and the file does not wait for them.
    @Test func notesLeftOffDoNotCome() throws {
        let before = held(bert)
        try bert.apply.ready(file, kinds: Self.all.subtracting([.notes]), pilot: "1.2")
        start(bert.apply)
        #expect(held(bert) == before && !WaitingSetup(in: bert.store.setups).hasNotes)
    }

    /// Pilot stops before each thing it does, or the drive goes out then: opening, and going back.
    @Test(arguments: [(false, false), (false, true), (true, false), (true, true)]) func norWhereverItStops(_ way: (back: Bool, drive: Bool)) throws {
        // Few settings and lists, for each of their steps is a stop too: those are SetupWalkTests' to fill.
        let anna = small(anna), first = small(bert), file = anna.root.appending(path: "Small.pilotsetup")
        try anna.save(to: file)
        let change = try first.apply.ready(file, kinds: Self.all, pilot: "1.2")
        if way.back {
            start(first.apply)
            first.clock += 60
            try first.apply.ready(back: change.kept, kinds: Self.all, pilot: "1.2")
        }
        try first.settings.flush()
        var stops = 0, wrong: [String] = []
        for stop in 0... {
            let mac = first.twin(), before = held(mac), out = [mac.notes, mac.canvases].map { mac.root.appending(path: "out \($0.lastPathComponent)") }
            mac.picked = [.notes, .canvases]
            let apply = next(mac)
            var seen = 0, name = ""
            apply.halt = { step in
                defer { seen += 1 }
                guard seen == stop else { return }
                name = step
                guard way.drive else { throw SetupHalt() }
                for (folder, out) in zip([mac.notes, mac.canvases], out) { try FileManager.default.moveItem(at: folder, to: out) }
            }
            start(apply)
            if name.isEmpty { break }
            stops = stop
            if way.drive {
                for (folder, out) in zip([mac.notes, mac.canvases], out) {
                    if FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) { wrong.append("\(stop) \(name): a folder of Pilot's own"); try FileManager.default.removeItem(at: folder) }
                    try FileManager.default.moveItem(at: out, to: folder)
                }
            }
            let between = held(mac)
            start(next(mac))
            let end = held(mac)
            if !lost(before, between).isEmpty || !lost(before, end).isEmpty { wrong.append("\(stop) \(name): \(lost(before, between)) \(lost(before, end))") }
            // A drive that is pulled out in the middle of one file keeps that half one, hidden, until a setup is opened again.
            if next(mac).isWaiting || !way.drive && end.keys.contains(where: { $0.contains(".pilot-part-") }) { wrong.append("\(stop) \(name): not finished") }
            // After a stop all of them come at the next start, each once.
            if !way.back, !way.drive, end.count != before.count + 6 { wrong.append("\(stop) \(name): \(end.count - before.count) came") }
        }
        #expect(stops > (way.back ? 10 : 20) && wrong.prefix(5) == [], "\(stops) stops, \(wrong.count) wrong: \(wrong.prefix(5).joined(separator: "\n"))")
    }
}
