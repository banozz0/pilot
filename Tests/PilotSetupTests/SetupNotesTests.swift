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

    /// What going back to a copy says stays, by name, and what an opening put on record.
    private func stays(_ mac: MadeUpMac, _ kept: String) throws -> [String] { mac.opened().stayed(since: try #require(mac.store.kept(kept).setup.contents.kept).came).files.map { ($0 as NSString).lastPathComponent } }
    private func names(_ came: SetupCame) -> Set<String> { Set(came.files.keys) }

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
        #expect(came.left.contains { $0.contains("notes folder is not there") } && names(came).allSatisfy { $0.hasPrefix("canvases/") } && !came.files.isEmpty, "\(came)")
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
        #expect(try stays(bert, second.kept) == ["Second.md"])
        #expect(try Set(stays(bert, first.kept)) == ["Plan 2.pilotcanvas", "Inbox 2.md", "Scratch 2.md", "cat 2.png", "shot 1 2.png", "Second.md"])
        bert.clock += 60
        try bert.apply.ready(back: first.kept, kinds: Self.all, pilot: "1.2")
        let back = try #require(bert.apply.run())
        let stayed = try bert.store.stayed(since: #require(back.since))
        // anna.md was thrown away since.
        #expect(stayed.files.count == 6 && stayed.astray == 1)
    }

    /// Somebody makes a note of that name in the moment before ours gets it: theirs stays, and is not called one that came.
    @Test func aNameTakenMeanwhileIsLeft() throws {
        let change = try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        #expect(bert.apply.run()?.end == .done)
        bert.apply.halt = { [bert] in if $0 == "half notes/anna.md" { bert.write("notes/anna.md", "theirs") } }
        let came = try #require(try bert.apply.addNotes())
        #expect(bert.text("notes/anna.md") == "theirs" && came.left.contains { $0.hasPrefix("anna.md did not come over") } && !names(came).contains("notes/anna.md"), "\(came)")
        #expect(try stays(bert, change.kept).count == 5)
    }

    enum State: String, CaseIterable { case plain, notesShut, canvasesShut, longName, linkInPlace, clockWasAhead, noLooks }

    /// The page tells the truth (review 5): whatever this Mac is like, each note, canvas and picture of the file ends in one of
    /// three places. It is new here and on record, it is here already, or the page names it. The preview counts what comes.
    @Test(arguments: State.allCases) func eachIsInOrNamed(_ state: State) throws {
        let anna = small(anna), mac = small(bert), file = anna.root.appending(path: "Each.pilotsetup"), long = String(repeating: "n", count: 252) + ".md"
        anna.write("notes/\(long)", "long of anna")
        try anna.save(to: file)
        func shut(_ folder: URL, _ isShut: Bool) throws { try FileManager.default.setAttributes([.posixPermissions: isShut ? 0 : 0o755], ofItemAtPath: folder.path(percentEncoded: false)) }
        func shutAll(_ isShut: Bool) throws {
            if state == .notesShut { try shut(mac.notes, isShut) }
            if state == .canvasesShut { try shut(mac.canvases, isShut) }
        }
        switch state {
        case .longName: mac.write("notes/\(long)", "long of bert")
        case .linkInPlace: try FileManager.default.createSymbolicLink(at: mac.notes.appending(path: "anna.md"), withDestinationURL: mac.root.appending(path: "nowhere"))
        case .noLooks: for name in ["notes/pins.json", "canvases/.style.json"] { try FileManager.default.removeItem(at: mac.root.appending(path: name)) }
        case .clockWasAhead:
            // An earlier setup came while this Mac's clock was a year ahead.
            let early = self.anna.root.appending(path: "Early.pilotsetup"), other = MadeUpMac("carl", filled: false)
            other.write("notes/Early.md", "early")
            try other.save(to: early)
            mac.clock += 31_536_000
            try mac.apply.ready(early, kinds: Self.all, pilot: "1.2")
            start(mac.apply)
            mac.clock -= 31_536_000
        default: break
        }
        let before = held(mac)
        try shutAll(true)
        let setup = try SetupFile.read(file), counted = try SetupNotes(setup, store: mac.opened()).counts.total
        let change = try mac.apply.ready(file, kinds: Self.all, pilot: "1.2")
        start(mac.apply)
        try shutAll(false)
        let after = held(mac), came = try #require(mac.store.came(after: change.kept)), new = Set(after.keys).subtracting(before.keys)
        #expect(names(came) == new && counted == new.count && lost(before, after) == [], "\(names(came).symmetricDifference(new)) \(counted)")
        // What was renamed on the way in says so in its links and, for a canvas, in its id.
        // A canvas's fields may stand in another order.
        func plain(_ data: Data) -> String {
            String(String(decoding: data, as: UTF8.self).replacing(/(?:%20| )2\.(png|md)/) { ".\($0.1)" }.replacing(/"id"\s*:\s*"[^"]*"/, with: "").filter { !$0.isWhitespace }.sorted())
        }
        let here = try Set(after.keys.map { try plain(Data(contentsOf: mac.root.appending(path: $0))) })
        for (place, value) in setup.values {
            guard let (root, path) = place.path, root != .support else { continue }
            let isIn = try here.contains(plain(value.data())), name = (path as NSString).lastPathComponent
            let isNamed = came.left.contains { $0.contains(name) || $0.contains("Your \(root.rawValue) folder") || $0.contains("pinned notes") && ["pins.json", ".style.json"].contains(name) }
            #expect(isIn || isNamed, "\(root.rawValue)/\(name.prefix(20)) is not in and not named: \(came.left)")
        }
        if state == .clockWasAhead { #expect(try stays(mac, change.kept).count == new.count) }
        // This Mac's pins and look stay, also when it has none.
        #expect(new.isDisjoint(with: ["notes/pins.json", "canvases/.style.json"]))
        #expect(came.left.count <= 10)
    }

    /// The person moves the notes folder after an opening: going back still names what stays, where it is now.
    @Test func whatStaysIsFoundInAMovedFolder() throws {
        let change = try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        start(bert.apply)
        let all = try Set(stays(bert, change.kept)), moved = bert.root.appending(path: "Elsewhere", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: bert.notes, to: moved)
        bert.moved = moved
        #expect(try Set(stays(bert, change.kept)) == all && all.count == 6)
    }

    /// The preview counts a note and a setting of notes together: neither hides the other.
    @Test func aNoteAndASettingAreCountedTogether() throws {
        let (setup, plan) = try bert.apply.preview(file, kinds: Self.all), notes = try SetupNotes(setup, store: bert.store).counts
        let settings = try #require(SetupImport.make(store: bert.store, here: bert.store.snapshot(), file: setup, kinds: Self.all, hasApp: { _ in true }).counts[.notes])
        #expect(settings.total > 0 && plan.counts[.notes]?.total == settings.total + notes.total)
    }

    /// Pilot stops with the names written, and a note of one of them is made before it starts again: that one never came.
    @Test func aNameTakenAfterAStopIsNotOnRecord() throws {
        let change = try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        #expect(bert.apply.run()?.end == .done)
        bert.apply.halt = { if $0.hasPrefix("add ") { throw SetupHalt() } }
        _ = try? bert.apply.addNotes()
        bert.write("notes/anna.md", "theirs")
        let came = try #require(try next(bert).addNotes())
        #expect(names(came).contains("notes/anna 2.md") && !names(came).contains("notes/anna.md") && bert.text("notes/anna.md") == "theirs", "\(names(came).sorted())")
        #expect(try stays(bert, change.kept).count == 6)
    }

    /// Canvases that do not read, beside a picture that takes another name here: they come as they are, and so does the rest.
    @Test(arguments: ["", "{\"version\":1,\"marks\":[", "not a canvas"]) func aDamagedCanvasStopsNothing(_ text: String) throws {
        anna.write("canvases/Broken.pilotcanvas", text)
        try anna.save(to: file)
        let before = held(bert).count
        #expect(try bert.apply.preview(file, kinds: Self.all).plan.notes == 7)
        try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        start(bert.apply)
        #expect(held(bert).count == before + 7 && bert.text("canvases/Broken.pilotcanvas") == text)
    }

    /// Pilot stops halfway and the drive with the notes is out when it starts again: what came before the stop stays on record.
    @Test func whatCameBeforeAStopStaysOnRecord() throws {
        let change = try bert.apply.ready(file, kinds: Self.all, pilot: "1.2"), out = bert.root.appending(path: "drive")
        #expect(bert.apply.run()?.end == .done)
        let before = Set(held(bert).keys)
        bert.apply.halt = { if $0 == "came" { throw SetupHalt() } }
        _ = try? bert.apply.addNotes()
        let came = Set(held(bert).keys).subtracting(before)
        #expect(came.count == 6)
        try FileManager.default.moveItem(at: bert.notes, to: out)
        try FileManager.default.createSymbolicLink(at: bert.root.appending(path: "notes"), withDestinationURL: bert.root.appending(path: "nowhere"))
        try next(bert).addNotes()
        #expect(names(try #require(bert.opened().came(after: change.kept))) == came)
    }

    /// Only a canvas's pictures take the name they have here: a text on it that reads the same stays.
    @Test func aTextOnACanvasStays() throws {
        anna.write("canvases/Words.pilotcanvas", #"{"version":1,"id":"55555555-4444-4444-8444-444444444444","style":{"picture":"cat.png"},"marks":[{"shape":{"picture":{"_0":"cat.png"}}},{"shape":{"text":{"_0":"cat.png"}}}]}"#)
        try anna.save(to: file)
        try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        start(bert.apply)
        let words = try #require(bert.text("canvases/Words.pilotcanvas"))
        #expect(words.split(separator: "cat 2.png").count == 3 && words.split(separator: "\"cat.png\"").count == 2, "\(words)")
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
            // And each of them is on record, with nothing that did not come.
            if !way.back, let came = mac.opened().came(after: change.kept), names(came) != Set(end.keys).subtracting(before.keys).filter({ !$0.contains(".pilot-part-") }) { wrong.append("\(stop) \(name): on record \(names(came).sorted())") }
        }
        #expect(stops > (way.back ? 10 : 20) && wrong.prefix(5) == [], "\(stops) stops, \(wrong.count) wrong: \(wrong.prefix(5).joined(separator: "\n"))")
    }
}
