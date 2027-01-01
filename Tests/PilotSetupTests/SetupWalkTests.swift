import Foundation
import Testing
import PilotCore
@testable import PilotSetup

/// The walk over every store and every kind, on two made-up Macs: nothing moves before the copy of this Mac is written and
/// read back, a change that stops anywhere is finished or undone, and the way back is exact (spec setup-on-every-mac, T3, T4).
@Suite struct SetupWalkTests {
    let anna = MadeUpMac("anna"), bert = MadeUpMac("bert")
    let file: URL
    static let all = Set(SetupKind.allCases)

    init() throws {
        file = anna.root.appending(path: "Anna's Pilot.pilotsetup")
        try anna.save(to: file)
    }

    private func open(_ mac: MadeUpMac, _ kinds: Set<SetupKind> = all) throws -> SetupResult {
        _ = try mac.apply.ready(file, kinds: kinds, pilot: "1.2")
        return try #require(try mac.apply.start())
    }

    private func back(_ mac: MadeUpMac, to kept: String?) throws -> SetupResult {
        mac.clock += 60
        _ = try mac.apply.ready(back: #require(kept), kinds: Self.all, pilot: "1.2")
        return try #require(mac.apply.run())
    }

    @Test func aWholeSetupComesInAndGoesBackExactly() throws {
        let before = bert.state(), canaries = bert.canaryState()
        let result = try open(bert)
        #expect(result.end == .done, "\(result.why ?? "")")
        #expect(bert.canaryState() == canaries)
        #expect(MadeUpMac.differs(before, bert.state()).count > 60)
        // Every list was read and merged: nothing is left but what never comes in.
        #expect(result.left == ["The address of an AI server. Type it again on this Mac", "The theme worn is in use on this Mac, so it stays as it is", "The pinned notes and the look of canvases on this Mac stay"])
        // Every setting that goes arrived, but those that only ever grow and the ones never written.
        for key in MadeUpMac.settingNames {
            let held = try SetupValue.setting(#require(bert.settings.held[key])).identity
            if MadeUpMac.marks.asks(key) { #expect(before["setting \(key)"] == held, "\(key)") }
            else if MadeUpMac.marks.isUnion(key) { #expect(bert.settings.held[key] as? [String] == ["bert-only", "both", "anna-only"], "\(key)") }
            else if !["capture.settings", "capture.backdropPresets", "capture.videoPresets", "files.imageTextFolders", "pilotBlock"].contains(key) { #expect(try held == SetupValue.setting(anna.settings.held[key]!).identity, "\(key)") }
        }
        #expect(bert.settings.held["files.imageTextFolders"] as? [String] == ["/Users/bert/Scans"])
        #expect(result.after.switches == ["dock.switch": true, "topBar.switch": true])

        let gone = try back(bert, to: result.kept)
        #expect(gone.end == .done, "\(gone.why ?? "")")
        #expect(MadeUpMac.lost(before, bert.state()) == [])
        #expect(gone.left == [])

        // Going back kept the other setup too, so that is a press away again.
        #expect(try back(bert, to: gone.kept).end == .done)
        #expect(bert.settings.held["launcher.look"] as? String == "launcher.look of anna")
        #expect(bert.canaryState() == canaries)
    }

    @Test(arguments: SetupKind.allCases) func aKindLeftOffIsNotTouched(_ off: SetupKind) throws {
        let before = bert.state()
        #expect(try open(bert, Self.all.subtracting([off])).end == .done)
        for name in MadeUpMac.differs(before, bert.state()) {
            let mark = name.hasPrefix("setting ") ? MadeUpMac.marks.mark(setting: String(name.dropFirst("setting ".count))) : MadeUpMac.marks.mark(file: name)
            if name.contains("ThemeSystem/packs/") || name.contains("Your folder designs/") { continue }
            #expect(mark != .goes(off), "\(name)")
        }
    }

    private func binds(_ mac: MadeUpMac) throws -> BindStore {
        try BindStore(json: Data(contentsOf: mac.support.appending(path: "binds.json")), presets: Dictionary(uniqueKeysWithValues: BindStore.Base.allCases.map { ($0, [:]) }))
    }

    // MARK: Stops

    /// Stops the change before each thing it writes, as a power cut does, then starts again.
    @Test(arguments: 0..<8) func aStopAtEveryStepIsFinishedAtTheNextStart(_ part: Int) throws {
        let whole = bert.twin()
        // The notes come after it, at every stop too: SetupNotesTests.
        _ = try whole.apply.ready(file, kinds: Self.all, pilot: "1.2")
        _ = whole.apply.run()
        let wanted = whole.state(dates: false)
        let pressed = bert.twin()
        _ = try pressed.apply.ready(file, kinds: Self.all, pilot: "1.2")
        for stop in stride(from: part, to: try steps(), by: 8) {
            let mac = pressed.twin()
            stopping(mac, at: stop, with: SetupHalt())
            _ = mac.apply.run()
            mac.settings.crash()
            let next = SetupApply(mac.store, hasApp: { _ in true })
            #expect(next.isWaiting, "stop \(stop)")
            #expect(next.run()?.end == .done, "stop \(stop)")
            #expect(MadeUpMac.differs(wanted, mac.state(dates: false)) == [], "stop \(stop)")
            #expect(!next.isWaiting)
        }
    }

    /// A step that fails puts everything back.
    @Test(arguments: 0..<8) func aStepThatFailsPutsEverythingBack(_ part: Int) throws {
        let before = bert.state()
        let pressed = bert.twin()
        _ = try pressed.apply.ready(file, kinds: Self.all, pilot: "1.2")
        for stop in stride(from: part, to: try steps() - 2, by: 8) {
            let mac = pressed.twin()
            stopping(mac, at: stop, with: SetupError("the disk is full"))
            let result = try #require(mac.apply.run())
            #expect(result.end == .unchanged && result.why == "the disk is full", "stop \(stop)")
            #expect(MadeUpMac.differs(before, mac.state()) == [], "stop \(stop)")
            #expect(result.after == SetupAfter())
        }
    }

    /// The way back is stopped half way, then finished at the next start.
    @Test func aStopWhilePuttingBackIsFinishedToo() throws {
        let before = bert.state(), mac = bert.twin()
        _ = try mac.apply.ready(file, kinds: Self.all, pilot: "1.2")
        var undone = 0
        mac.apply.halt = { step in
            if step.hasPrefix("undo ") {
                undone += 1
                if undone == 20 { throw SetupHalt() }
            } else if step == "taken" { throw SetupError("the disk is full") }
        }
        _ = mac.apply.run()
        #expect(undone == 20)
        mac.settings.crash()
        #expect(MadeUpMac.differs(before, mac.state()) != [])
        #expect(SetupApply(mac.store, hasApp: { _ in true }).run()?.end == .unchanged)
        #expect(MadeUpMac.differs(before, mac.state()) == [])
    }

    /// A step that ends the program each time is given up at the third start, and everything goes back.
    @Test func aStopAtTheSameStepEachTimeGoesBack() throws {
        let before = bert.state(), mac = bert.twin(), middle = try steps() / 2
        _ = try mac.apply.ready(file, kinds: Self.all, pilot: "1.2")
        stopping(mac, at: middle, with: SetupHalt())
        _ = mac.apply.run()
        mac.settings.crash()
        let second = SetupApply(mac.store, hasApp: { _ in true })
        second.halt = { if !$0.hasPrefix("save ") { throw SetupHalt() } }
        _ = second.run()
        mac.settings.crash()
        #expect(MadeUpMac.differs(before, mac.state()) != [])
        let third = SetupApply(mac.store, hasApp: { _ in true })
        #expect(third.run()?.end == .unchanged && !third.isWaiting)
        #expect(MadeUpMac.differs(before, mac.state()) == [])
    }

    private func steps() throws -> Int {
        let mac = bert.twin()
        var count = 0
        _ = try mac.apply.ready(file, kinds: Self.all, pilot: "1.2")
        mac.apply.halt = { _ in count += 1 }
        _ = mac.apply.run()
        try #require(count > 100)
        return count
    }

    private func stopping(_ mac: MadeUpMac, at stop: Int, with error: any Error) {
        var count = 0
        mac.apply.halt = { step in
            // Once all of it is there, a result that cannot be written undoes nothing.
            guard !step.hasPrefix("undo "), error is SetupHalt || !["save result.json", "clear"].contains(step) else { return }
            defer { count += 1 }
            if count == stop { throw error }
        }
    }

    // MARK: The kept copy comes first

    @Test func nothingMovesWithoutAWholeCopyOfThisMac() throws {
        let before = bert.state()
        // No place to write it.
        let full = bert.twin()
        full.write("support/Setups", "in the way")
        #expect(throws: (any Error).self) { try full.apply.ready(file, kinds: Self.all, pilot: "1.2") }
        #expect(!full.apply.isWaiting && full.apply.run() == nil)
        #expect(MadeUpMac.differs(before, full.state()) == [])

        // A list that cannot be read stops it, whatever was ticked: a copy without it would not be whole.
        let closed = bert.twin(), list = closed.root.appending(path: "support/snippets.json").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: list)
        #expect(throws: (any Error).self) { try closed.apply.ready(file, kinds: [.keys], pilot: "1.2") }
        #expect(!closed.apply.isWaiting)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: list)
        #expect(MadeUpMac.differs(before, closed.state()) == [])

        // The copy was removed between the press and Pilot's end.
        let mac = bert.twin(), waiting = try mac.apply.ready(file, kinds: Self.all, pilot: "1.2")
        try FileManager.default.removeItem(at: mac.store.setups.appending(path: waiting.kept))
        #expect(mac.apply.run()?.end == .unchanged)
        #expect(MadeUpMac.differs(before, mac.state()) == [])
    }

    /// One wrong byte anywhere in the copy between the press and Pilot's end: nothing changes, or the byte is one nothing
    /// reads and the way back is still exact.
    @Test(arguments: 0..<8) func aDamagedCopyNeverCostsAnything(_ part: Int) throws {
        let before = bert.state(), first = bert.twin()
        let size = try Data(contentsOf: first.store.setups.appending(path: first.apply.ready(file, kinds: Self.all, pilot: "1.2").kept)).count
        var refused = 0
        for n in stride(from: part, to: 96, by: 8) {
            let mac = bert.twin(), copy = try mac.store.setups.appending(path: mac.apply.ready(file, kinds: Self.all, pilot: "1.2").kept), at = size * n / 96
            var bytes = try Data(contentsOf: copy)
            bytes[at] ^= 0xFF
            try bytes.write(to: copy)
            let result = try #require(mac.apply.run())
            if result.end == .unchanged { refused += 1 } else { #expect(try back(mac, to: result.kept).end == .done, "byte \(at)") }
            #expect(MadeUpMac.lost(before, mac.state()) == [], "byte \(at)")
        }
        #expect(refused > 6)
    }

    /// What Pilot saved between the press and its end is in the copy the way back uses.
    @Test func whatPilotSavedAsItClosedIsKeptToo() throws {
        let waiting = try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        bert.settings.held["launcher.look"] = "picked at the last moment"
        bert.write("support/aliases.json", "[]")
        let before = bert.state()
        bert.clock += 5
        let result = try #require(bert.apply.run())
        #expect(result.end == .done && result.kept != waiting.kept)
        #expect(try back(bert, to: result.kept).end == .done)
        #expect(MadeUpMac.lost(before, bert.state()) == [])
    }

    @Test func settingsMacOSDoesNotSaveArePutBack() throws {
        let before = bert.state()
        _ = try bert.apply.ready(file, kinds: Self.all, pilot: "1.2")
        bert.settings.failsToSave = true
        #expect(bert.apply.run()?.end != .done)
        #expect(MadeUpMac.differs(before, bert.state()) == [])
    }

    /// Through macOS's own preferences, one value of each type a property list has: a yes stays a yes, not a 1.
    @Test func everyTypeOfSettingGoesBackAsItWas() throws {
        let to = MadeUpMac("bert", filled: false), from = MadeUpMac("anna", filled: false), domain = to.root.appending(path: "defaults").path(percentEncoded: false)
        let real = PreferencesSettings(domain: domain), names = ["launcher.look", "notes.look", "windows.swipeWorkspaces", "speech.rate", "workspaces.layouts", "layerKey.chosen", "look.windowBorderWidth"]
        #expect(names.allSatisfy { if case .goes? = MadeUpMac.marks.mark(setting: $0) { true } else { false } })
        let values: [Any] = [true, 1, 1.0, Date(timeIntervalSince1970: 1_700_000_000.25), Data([0, 1, 255]), ["a", 0, false] as [Any], ["n": ["on": true, "count": 1, "part": 0.5] as [String: Any]]]
        for (name, value) in zip(names, values) { real.set(value, name) }
        let coming: [Any] = ["a", "b", false, 0.75, Data(#"{"1":{"auto":true}}"#.utf8), true, 3]
        for (name, value) in zip(names, coming) { from.settings.held[name] = value }
        try real.flush()
        func all() throws -> Data {
            let held = CFPreferencesCopyMultiple(nil, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as! [String: Any]
            return try PropertyListSerialization.data(fromPropertyList: held, format: .xml, options: 0)
        }
        let before = try all()
        #expect(String(decoding: before, as: UTF8.self).contains("<true/>"))
        to.through = real
        let url = from.root.appending(path: "one.pilotsetup")
        try from.save(to: url)
        _ = try to.apply.ready(url, kinds: Self.all, pilot: "1.2")
        let result = try #require(to.apply.run())
        #expect(result.end == .done && real.value("launcher.look") as? String == "a" && real.value("look.windowBorderWidth") as? Int == 3)
        #expect(try back(to, to: result.kept).end == .done)
        #expect(try all() == before)
    }

    // MARK: What may only grow

    @Test func aLimitNeverGetsLower() throws {
        let limits: [(key: String, more: Int, less: Int)] = [("clipboard.keepCount", 5_000, 50), ("clipboard.keepDays", 0, 7), ("clipboard.secretMinutes", 60, 1), ("capture.historyCap", 0, 20)]
        for (key, more, less) in limits {
            for (coming, here) in [(more, less), (less, more)] {
                let from = MadeUpMac("anna", filled: false), to = MadeUpMac("bert", filled: false)
                from.settings.held[key] = coming
                to.settings.held[key] = here
                let url = from.root.appending(path: "one.pilotsetup")
                try from.save(to: url)
                _ = try to.apply.ready(url, kinds: Self.all, pilot: "1.2")
                let result = try #require(to.apply.run())
                #expect(to.settings.held[key] as? Int == more, "\(key)")
                // Nor by going back: the rows that came since would go.
                #expect(try back(to, to: result.kept).end == .done)
                #expect(to.settings.held[key] as? Int == more, "\(key), back")
            }
        }
        // A switch that deletes while it is on; unset is on.
        let from = MadeUpMac("anna", filled: false), to = MadeUpMac("bert", filled: false)
        from.settings.held["clipboard.expireSecrets"] = true
        to.settings.held["clipboard.expireSecrets"] = false
        let url = from.root.appending(path: "one.pilotsetup")
        try from.save(to: url)
        _ = try to.apply.ready(url, kinds: Self.all, pilot: "1.2")
        _ = to.apply.run()
        #expect(to.settings.held["clipboard.expireSecrets"] as? Bool == false)
    }

    // MARK: What arrives

    @Test func whatRunsCommandsArrivesOff() throws {
        let result = try open(bert)
        #expect(bert.text("support/Scripts/anna.sh") == nil)
        #expect(bert.text("support/Extensions/anna-ext/extension.json") == nil)
        #expect(bert.text("support/Setups/Off/Scripts/anna.sh.off-run")?.contains("echo anna") == true)
        #expect(bert.text("support/Setups/Off/Extensions/anna-ext/run.sh.off-run") != nil)
        let off = try #require(bert.settings.held[SetupMarks.offKey] as? [String])
        #expect(off.contains("scripts.run:anna.sh") && off.contains("links.open:33333333-3333-4333-8333-333333333333"))
        let binds = try binds(bert)
        #expect(binds.isDisabled("scripts.run:anna.sh"))
        // What ran here before still does.
        #expect(!binds.isDisabled("scripts.run:bert.sh") && !off.contains("scripts.run:bert.sh"))
        #expect(bert.text("support/Scripts/bert.sh")?.contains("echo bert") == true)
        #expect(result.after.extensions.isEmpty)
        // A web app comes by its name, address and account: what runs in it or widens its site is made again by hand.
        #expect(result.after.webApps == [.init(name: "Mail", url: "https://mail.example.com/in?box=1#top", account: "Work")])
        #expect(result.after.off.contains("Scripts/anna.sh") && result.after.off.contains("Extensions/anna-ext"))
    }

    /// A key in the file for something this Mac has already never stops it, and a link to a web page is no command.
    @Test func aKeyForWhatIsHereAlreadyStopsNothing() throws {
        let shell = "drive.shell:echo hi", web = "links.open:55555555-5555-4555-8555-555555555555", new = "links.open:66666666-6666-4666-8666-666666666666"
        let deep = "links.open:33333333-3333-4333-8333-333333333333"
        func add(_ mac: MadeUpMac, _ path: String, _ old: String, _ text: String) throws {
            let held = try #require(mac.text(path)), next = held.replacingOccurrences(of: old, with: text)
            #expect(held != next)
            mac.write(path, next)
        }
        func link(_ action: String) -> String { #"[{"id":"\#(action.dropFirst("links.open:".count))","keyword":"w","name":"Page \#(action.suffix(1))","url":"https://example.org/\#(action.suffix(1))"},"# }
        // Here: the command is in a ring alone, the page in the menu alone.
        try add(bert, "support/rings.json", "null,null,null,null,null,null,null", #"{"action":"\#(shell)"},null,null,null,null,null,null"#)
        try add(bert, "support/quicklinks.json", "[{", link(web) + "{")
        try add(anna, "support/quicklinks.json", "[{", link(web) + link(new).dropFirst() + "{")
        let keys = zip([shell, web, new, deep + ":milk"], ["1", "2", "3", "4"]).map { #"{"action":"\#($0)","custom":true,"trigger":\#(anna.key($1))},"# }.joined()
        try add(anna, "support/binds.json", #"{"action":"scripts.run:anna.sh""#, keys + #"{"action":"scripts.run:anna.sh""#)
        try anna.save(to: file)

        let result = try open(bert)
        #expect(result.end == .done, "\(result.why ?? "")")
        let off = Set(try #require(bert.settings.held[SetupMarks.offKey] as? [String]))
        for id in [shell, web, new] { #expect(try !binds(bert).isDisabled(id) && !ArrivedOff.holds(id, in: off), "\(id)") }
        // The deep link is another one than here: off, key and all, and named once.
        #expect(try binds(bert).isDisabled(deep + ":milk") && ArrivedOff.holds(deep + ":milk", in: off))
        #expect(try result.after.off.count == bert.store.waitingOff().count, "\(result.after.off)")
        bert.clock += 60
        _ = try bert.apply.ready(on: [], pilot: "1.2")
        #expect(bert.apply.run()?.end == .done)
        #expect(try binds(bert).switchedOff == [] && bert.settings.held[SetupMarks.offKey] == nil)
    }

    @Test func whatArrivedOffIsTurnedOnAndGoesBack() throws {
        _ = try open(bert)
        let before = bert.state()
        let waits = try bert.store.waitingOff()
        #expect(waits.map(\.name) == ["Extensions/anna-ext", "Scripts/anna.sh", "Widgets/anna-widget", "links.open:33333333-3333-4333-8333-333333333333"])
        bert.clock += 60
        _ = try bert.apply.ready(on: ["Scripts/anna.sh"], pilot: "1.2")
        #expect(bert.apply.run()?.end == .done)
        #expect(FileManager.default.isExecutableFile(atPath: bert.root.appending(path: "support/Scripts/anna.sh").path(percentEncoded: false)))
        #expect(try !binds(bert).isDisabled("scripts.run:anna.sh"))
        #expect(bert.settings.held[SetupMarks.offKey] as? [String] == ["links.open:33333333-3333-4333-8333-333333333333"])
        bert.clock += 60
        _ = try bert.apply.ready(on: [], pilot: "1.2")
        let all = try #require(bert.apply.run())
        #expect(all.end == .done)
        #expect(bert.text("support/Extensions/anna-ext/run.sh") != nil && bert.settings.held[SetupMarks.offKey] == nil)
        #expect(bert.text("support/ExtensionData/anna-ext/preferences.json")?.contains("anna") == true)
        #expect(try bert.store.waitingOff() == [])
        #expect(!FileManager.default.fileExists(atPath: bert.trash.path(percentEncoded: false)))
        // The copy kept before the first press holds all of it off.
        let first = try #require(bert.store.keptCopies().dropFirst().first?.name)
        #expect(try back(bert, to: first).end == .done)
        #expect(MadeUpMac.differs(before, bert.state()) == [])
        #expect(try bert.store.waitingOff() == waits)
    }

    @Test func keysAndNotesOfBothMacsStay() throws {
        #expect(try open(bert).end == .done)
        let binds = try binds(bert), actions = binds.binds.values
        #expect(actions.contains("apps.open:com.example.anna") && actions.contains("apps.open:com.example.bert"))
        // hyper+b is on both: the file's.
        #expect(actions.contains("apps.open:com.apple.Safari.anna") && !actions.contains("apps.open:com.apple.Safari.bert"))
        #expect(binds.appBinds.count == 2)
        #expect(binds.triggers(for: "scripts.run:anna.sh") == [Key("k"), Key("m")])
        // Her saved setup names the apps her keys open, the one with a key of its own too, and never the preset (W16).
        let apps = try SetupFile.read(file).contents.apps.map(\.id)
        #expect(apps.contains("com.apple.Safari") && apps.contains("com.example.anna") && !apps.contains { $0.hasPrefix("preset:") })
        #expect(bert.text("notes/Inbox.md")?.contains("Inbox of bert") == true)
        #expect(bert.text("notes/Inbox 2.md") == "# Inbox of anna\n![a](attachments/shot%201%202.png)\n")
        #expect(bert.text("notes/attachments/shot 1.png") == "picture of bert" && bert.text("notes/attachments/shot 1 2.png") == "picture of anna")
        #expect(bert.text("notes/Same 2.md") == nil)
        #expect(bert.text("notes/pins.json") == #"["Inbox.md","bert.md"]"#)
        #expect(bert.text("canvases/Plan.pilotcanvas")?.contains("bert") == true)
        let copy = try #require(bert.text("canvases/Plan 2.pilotcanvas"))
        #expect(copy.contains("anna") && copy.contains("cat 2.png") && !copy.contains("44444444-4444-4444-8444-444444444444"))
        #expect(bert.text("support/ThemeSystem/packs/worn/manifest.json")?.contains("bert") == true)

        // The same file a second time adds nothing.
        let once = bert.state()
        bert.clock += 60
        #expect(try open(bert).end == .done)
        #expect(MadeUpMac.differs(once, bert.state()) == [])
    }

    @Test func anEmptyMacTakesItAllAndGoesBackToEmpty() throws {
        let new = MadeUpMac("carl", filled: false), before = new.state()
        let result = try open(new)
        #expect(result.end == .done, "\(result.why ?? "")")
        #expect(result.after.extensions.map(\.id) == ["github"] && result.after.webApps.count == 1 && result.after.theme?.id == "void")
        #expect(new.text("support/snippets.json")?.contains("anna") == true && new.text("support/Extensions/github/extension.json") == nil)
        // The settings of what is not there yet wait with it.
        #expect(new.text("support/Setups/Off/ExtensionData/github/preferences.json")?.contains("anna") == true)
        #expect(try back(new, to: result.kept).end == .done)
        // A limit never gets lower, also not by going back.
        #expect(MadeUpMac.lost(before, new.state()) == ["setting clipboard.expireSecrets", "setting clipboard.keepCount", "setting clipboard.secretMinutes"])
        // What left is in the Trash, and the notes are where they came.
        let gone = FileManager.default.enumerator(atPath: new.trash.path(percentEncoded: false))?.compactMap { $0 as? String } ?? []
        #expect(gone.contains { $0.hasSuffix("support/snippets.json") } && !gone.contains { $0.contains("notes/") } && new.text("notes/pins.json") == nil)
    }

    @Test func aLinkInAFolderIsNeverFollowed() throws {
        let elsewhere = bert.root.appending(path: "elsewhere", directoryHint: .isDirectory), pictures = bert.root.appending(path: "notes/attachments")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: pictures)
        try FileManager.default.createSymbolicLink(at: pictures, withDestinationURL: elsewhere)
        let result = try open(bert)
        #expect(result.end == .done, "\(result.why ?? "")")
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path(percentEncoded: false)) == [])
    }

    @Test func oldCopiesGoOnlyWhenThereAreTenNewerOnes() throws {
        for _ in 0..<12 {
            _ = try bert.store.keep(before: "a try", pilot: "1.2")
            bert.clock += 86_400
        }
        bert.store.tidyKept()
        #expect(bert.store.keptCopies().count == 12)
        bert.clock += 40 * 86_400
        bert.store.tidyKept()
        #expect(bert.store.keptCopies().count == 10)
    }
}
