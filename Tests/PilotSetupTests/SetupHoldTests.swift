import Foundation
import Testing
import PilotCore
@testable import PilotSetup

/// A change that stops where Pilot then starts: what is off stays off, and nobody gives up on what is not back yet.
@Suite struct SetupHoldTests {
    static let all = Set(SetupKind.allCases)
    let anna = MadeUpMac("anna"), bert = MadeUpMac("bert"), file: URL

    init() throws {
        file = anna.root.appending(path: "Setup.pilotsetup")
        try anna.save(to: file)
    }

    private func next(_ mac: MadeUpMac) -> SetupApply { SetupApply(mac.opened(), hasApp: { _ in true }) }

    /// Whose folder it is: one the person picked, a link to it, or Pilot's own.
    enum Whose: CaseIterable { case picked, linked, own }
    private func put(_ mac: MadeUpMac, _ whose: Whose) throws {
        if whose == .picked { mac.picked = [.notes] }
        guard whose == .linked else { return }
        let link = mac.root.appending(path: "Linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: mac.notes)
        mac.notesLink = link
    }

    enum Way: CaseIterable { case `in`, inAndUndone, on, onAndUndone, back, backAndUndone }

    /// Before each thing that is written, a power cut: with the settings as they are, or those of them that were saved, no
    /// command that waits can be pressed until the whole change is there.
    @Test(arguments: Way.allCases) func whatIsOffIsOffAtEveryStop(_ way: Way) throws {
        let mac = bert.twin(), here = mac.live()
        try mac.apply.ready(file, kinds: Self.all, pilot: "1.2")
        if way != .in, way != .inAndUndone {
            let first = try #require(mac.apply.run())
            mac.clock += 60
            switch way {
            case .on, .onAndUndone: try mac.apply.ready(on: [], pilot: "1.2")
            default:
                // All of it on, then back to where all of it was off.
                try mac.apply.ready(on: [], pilot: "1.2")
                let on = try #require(mac.apply.run())
                #expect(first.end == .done && on.end == .done && !mac.live().subtracting(here).isEmpty)
                mac.clock += 60
                try mac.apply.ready(back: #require(on.kept), kinds: Self.all, pilot: "1.2")
            }
        }
        let fails = [.inAndUndone, .onAndUndone, .backAndUndone].contains(way), before = mac.live().subtracting(here)
        let kept = try mac.store.keptCopies().map(\.name), old = Set(mac.settings.held[SetupMarks.offKey] as? [String] ?? [])
        var isWritten = false, looks = 0, wrong: [String] = []
        mac.apply.halt = { step in
            let off = Set(mac.settings.held[SetupMarks.offKey] as? [String] ?? [])
            // The list as it will be is the last of all: then everything is there already.
            if step == "take \(SetupPlace.setting(SetupMarks.offKey))" { isWritten = true }
            if !isWritten, step.hasPrefix("take ") || step.hasPrefix("undo ") || step.hasPrefix("part ") || step == "settle" {
                looks += 1
                for (name, settings) in [("now", mac.settings.held), ("after a crash", mac.settings.saved)] {
                    let on = mac.live(settings).subtracting(here)
                    if !on.isEmpty { wrong.append("\(name), before \(step): \(on.sorted())") }
                }
                if !off.isSuperset(of: old) { wrong.append("the list lost \(old.subtracting(off).sorted()) before \(step)") }
            }
            if fails, step == "taken" { isWritten = false; throw SetupError("made up") }
        }
        let end = mac.apply.run()
        #expect(end?.end == (fails ? .unchanged : .done) && looks > 5 && wrong.prefix(3) == [], "\(looks) looks, \(wrong.count) wrong, \(kept.count) copies")
        #expect(mac.live().subtracting(here).isEmpty == (way == .onAndUndone || way == .in || way == .inAndUndone || way == .back) || fails && mac.live().subtracting(here) == before)
    }

    /// A drive that is out at the next start: nothing is counted, lost or made, and the change goes on once it is back.
    @Test(arguments: [false, true], Whose.allCases) func aDriveThatIsOutIsWaitedFor(_ undoing: Bool, _ whose: Whose) throws {
        try put(bert, whose)
        let before = bert.state(), whole = bert.twin()
        try whole.apply.ready(file, kinds: Self.all, pilot: "1.2")
        #expect(whole.apply.run()?.end == .done)
        try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        var notes = 0
        bert.apply.halt = { step in
            if step.hasPrefix(undoing ? "undo file:notes/" : "take file:notes/") { notes += 1; if notes == 2 { throw SetupHalt() } }
            if undoing, step == "taken" { throw SetupError("made up") }
        }
        _ = bert.apply.run()
        bert.settings.crash()
        #expect(notes == 2)
        let out = bert.root.appending(path: "drive")
        try FileManager.default.moveItem(at: bert.notes, to: out)
        for _ in 0..<10 {
            let held = try #require(next(bert).run())
            #expect(held.end == .partly && held.why?.contains("Connect its drive") == true && next(bert).isWaiting, "\(held)")
            #expect(!FileManager.default.fileExists(atPath: bert.notes.path(percentEncoded: false)))
        }
        try FileManager.default.moveItem(at: out, to: bert.notes)
        #expect(next(bert).run()?.end == (undoing ? .unchanged : .done) && !next(bert).isWaiting)
        #expect(MadeUpMac.differs(undoing ? before : whole.state(), bert.state()).filter { undoing || !$0.hasPrefix("notes/") && !$0.hasPrefix("support/") && !$0.hasPrefix("canvases/") } == [])
    }

    /// The drive goes out while the change is made, or while it goes back: nothing on it is called back before it is.
    @Test(arguments: [(false, 1), (false, 2), (false, 4), (true, 1), (true, 2), (true, 4)], Whose.allCases)
    func aDriveThatGoesOutMeanwhile(_ stop: (undoing: Bool, at: Int), _ whose: Whose) throws {
        let (undoing, at) = stop
        try put(bert, whose)
        let before = bert.state(), out = bert.root.appending(path: "drive"), notes = bert.notes
        try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        var seen = 0
        bert.apply.halt = { step in
            if step.hasPrefix(undoing ? "undo file:notes/" : "take file:notes/") { seen += 1; if seen == at { try FileManager.default.moveItem(at: notes, to: out) } }
            if undoing, step == "taken" { throw SetupError("made up") }
        }
        let held = try #require(bert.apply.run())
        #expect(held.end == .partly && held.why?.contains("Connect its drive") == true && next(bert).isWaiting, "\(held)")
        #expect(!FileManager.default.fileExists(atPath: notes.path(percentEncoded: false)))
        try FileManager.default.moveItem(at: out, to: notes)
        #expect(next(bert).run()?.end == .unchanged && !next(bert).isWaiting)
        #expect(MadeUpMac.differs(before, bert.state()) == [])
    }

    /// The drive goes out before each thing the change does, going in and going back: with it back in, all is new or all is old.
    @Test(arguments: [SetupRoot.notes, .canvases], [false, true]) func aDriveMayGoOutAtEveryStop(_ root: SetupRoot, _ undoing: Bool) throws {
        let anna = MadeUpMac("anna", filled: false), small = MadeUpMac("bert", filled: false), from = small.root.appending(path: "anna.pilotsetup")
        for (mac, text) in [(anna, "new"), (small, "old")] {
            mac.write("notes/Both.md", text)
            mac.write("canvases/Both.pilotcanvas", #"{"id":"44444444-4444-4444-8444-444444444445","marks":[],"title":"\#(text)"}"#)
            mac.settings.held["launcher.look"] = text
        }
        anna.write("notes/Only.md", "new")
        anna.write("canvases/Only.pilotcanvas", #"{"id":"44444444-4444-4444-8444-444444444446","marks":[]}"#)
        try anna.save(to: from)
        let old = small.state(), whole = small.twin()
        try whole.apply.ready(from, kinds: Self.all, pilot: "1.2")
        #expect(whole.apply.run()?.end == .done)
        let new = whole.state()
        try small.apply.ready(from, kinds: Self.all, pilot: "1.2")
        try small.settings.flush()
        var stops = 0
        for stop in 0... {
            let mac = small.twin(), folder = root == .notes ? mac.notes : mac.canvases, drive = mac.root.appending(path: "drive")
            var seen = 0, name = ""
            mac.apply.halt = { step in
                if seen == stop { name = step; try FileManager.default.moveItem(at: folder, to: drive) }
                seen += 1
                if undoing, step == "taken" { throw SetupError("made up") }
            }
            _ = mac.apply.run()
            if name.isEmpty { break }
            stops = stop
            #expect(!FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)), "\(stop) \(name)")
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.moveItem(at: drive, to: folder)
            let later = next(mac)
            if later.isWaiting { #expect([.done, .unchanged].contains(later.run()?.end), "\(stop) \(name)") }
            let end = mac.state()
            #expect(!next(mac).isWaiting && (MadeUpMac.differs(old, end) == [] || MadeUpMac.differs(new, end) == []), "\(stop) \(name): \(MadeUpMac.differs(old, end))")
        }
        #expect(stops > 8)
    }

    /// Nothing goes back without the kept copy: Pilot names it, and does not ask for room.
    @Test func aCopyThatIsGoneIsNamed() throws {
        let change = try bert.apply.ready(file, kinds: Self.all, pilot: "1.2"), copy = bert.store.setups.appending(path: change.kept)
        bert.apply.halt = { if $0 == "taken" { try FileManager.default.removeItem(at: copy); throw SetupHalt() } }
        _ = bert.apply.run()
        let later = next(bert)
        later.halt = { if $0 == "taken" { throw SetupError("made up") } }
        let result = try #require(later.run())
        #expect(result.end == .partly && result.why?.contains(change.kept) == true && result.why?.contains("Make room") == false && next(bert).isWaiting, "\(result)")
    }

    /// Another folder was picked in between: it is not touched, what it is about is named, and the rest goes back.
    @Test func anotherFolderIsNotTheChanges() throws {
        let before = bert.state()
        bert.picked = [.notes]
        try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        bert.apply.halt = { if $0 == "taken" { throw SetupHalt() } }
        _ = bert.apply.run()
        bert.settings.crash()
        let other = bert.root.appending(path: "other", directoryHint: .isDirectory)
        bert.write("other/Mine.md", "mine")
        let store = SetupStore(settings: bert.settings, support: bert.support, notes: other, canvases: bert.canvases, marks: MadeUpMac.marks, home: bert.home, macName: "Bert", picked: [.notes], trash: bert.store.trash)
        let apply = SetupApply(store, hasApp: { _ in true }), result = try #require(apply.run())
        #expect(result.end == .partly && !apply.isWaiting && result.left.contains { $0.contains("Inbox 2.md is not as it was") }, "\(result)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: other.path(percentEncoded: false)) == ["Mine.md"])
        #expect(MadeUpMac.differs(before, bert.state()).filter { !$0.hasPrefix("notes/") } == ["setting \(SetupMarks.offKey)"])
        #expect(bert.live().subtracting(MadeUpMac("bert").live()) == [])
    }

    /// The disk stays full for ten starts, for everything or for one file: the list of steps is there as long as it takes.
    @Test(arguments: ["", "undo file:notes/", "undo setting:launcher.look"]) func nobodyGivesUpOnWhatIsNotBack(_ stuck: String) throws {
        let before = bert.state(), whole = bert.twin()
        try whole.apply.ready(file, kinds: Self.all, pilot: "1.2")
        #expect(whole.apply.run()?.end == .done)
        try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        var begun = false, hits = 0
        let full: (String) throws -> Void = { step in
            if step == "taken" { begun = true }
            guard begun, step == "taken" || step.hasPrefix(stuck) else { return }
            hits += 1
            throw POSIXError(.ENOSPC)
        }
        bert.apply.halt = full
        #expect(bert.apply.run()?.end == .partly)
        for _ in 0..<10 {
            let later = next(bert)
            later.halt = full
            #expect(later.run()?.end == .partly && later.isWaiting)
        }
        // With nothing written at all, not even that it goes back, it may as well go on.
        let end = next(bert).run()?.end
        #expect(hits > 10 && !next(bert).isWaiting && (end == .unchanged || stuck.isEmpty && end == .done))
        #expect(MadeUpMac.differs(end == .done ? whole.state(dates: false) : before, bert.state(dates: end != .done)) == [])
    }

    /// One place that cannot be read while it goes back: everything else is back, and that one waits until it can be.
    @Test(arguments: ["notes/attachments", "canvases/.style.json"]) func onePlaceThatIsALinkHoldsNothingElseUp(_ at: String) throws {
        let before = bert.state(), held = bert.root.appending(path: at), aside = bert.root.appending(path: "aside")
        try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        bert.apply.halt = { step in
            guard step == "taken" else { return }
            try FileManager.default.moveItem(at: held, to: aside)
            try FileManager.default.createSymbolicLink(at: held, withDestinationURL: aside)
            throw SetupError("made up")
        }
        #expect(bert.apply.run()?.end == .partly && next(bert).isWaiting)
        #expect(MadeUpMac.differs(before, bert.state()).filter { !$0.hasPrefix(at) } == ["setting \(SetupMarks.offKey)"])
        try FileManager.default.removeItem(at: held)
        try FileManager.default.moveItem(at: aside, to: held)
        #expect(next(bert).run()?.end == .unchanged && MadeUpMac.differs(before, bert.state()) == [])
    }

    /// Pilot ran with the higher limit in between: going back to the lower one would delete what came since.
    @Test func aLimitStaysOncePilotRanWithIt() throws {
        bert.settings.held["clipboard.keepCount"] = 50
        try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        bert.apply.halt = { if $0 == "taken" { throw SetupHalt() } }
        _ = bert.apply.run()
        let later = next(bert)
        later.halt = { if $0 == "taken" { throw SetupError("made up") } }
        let result = try #require(later.run())
        #expect(result.end == .partly && result.left == ["How many copies Pilot keeps: a lower limit would delete what Pilot holds, so it stays"])
        #expect(bert.settings.held["clipboard.keepCount"] as? Int == 500_000)
    }

    /// A list of steps that does not read helps nobody at the next start, and is not thrown away either.
    @Test func aListThatDoesNotReadIsPutAside() throws {
        try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        bert.apply.halt = { if $0 == "taken" { throw SetupHalt() } }
        _ = bert.apply.run()
        bert.write("support/Setups/Now/ledger.json", "{")
        let result = try #require(next(bert).run())
        #expect(result.end == .partly && result.why?.contains("kept copy") == true && !next(bert).isWaiting)
        let aside = try FileManager.default.contentsOfDirectory(atPath: bert.store.setups.path(percentEncoded: false)).filter { $0.hasPrefix("Steps that do not read") }
        #expect(aside.count == 1 && bert.text("support/Setups/\(aside[0])") == "{")
    }
}
