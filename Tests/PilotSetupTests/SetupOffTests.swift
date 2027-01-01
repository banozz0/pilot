import Foundation
import Testing
import PilotCore
@testable import PilotSetup

/// What came from another Mac runs nothing until it is turned on, whatever was ticked, put back or opened a second time.
@Suite struct SetupOffTests {
    static let all = Set(SetupKind.allCases)
    let anna = MadeUpMac("anna"), bert = MadeUpMac("bert"), file: URL
    static let link = "99999999-9999-4999-8999-999999999999"

    init() throws {
        file = anna.root.appending(path: "Setup.pilotsetup")
        // Each of these is named in more than one kind: a row of the menu, a ring, a key, the list it is in.
        anna.write("support/quicklinks.json", #"[{"id":"\#(Self.link)","keyword":"wipe","name":"Wipe","url":"things:///delete"}]"#)
        anna.settings.held["menu.rootExtras"] = ["links.open:\(Self.link)", "scripts.run:anna.sh", "ext.anna-ext.run"]
        anna.settings.held["menu.rootOrder"] = ["scripts.run:anna.sh"]
        try anna.save(to: file)
    }

    private func open(_ mac: MadeUpMac, _ kinds: Set<SetupKind> = all) throws -> SetupResult {
        mac.clock += 60
        _ = try mac.apply.ready(file, kinds: kinds, pilot: "1.2")
        return try #require(mac.apply.run())
    }

    private func back(_ mac: MadeUpMac, _ kept: String?, _ kinds: Set<SetupKind>) throws -> SetupResult {
        mac.clock += 60
        _ = try mac.apply.ready(back: #require(kept), kinds: kinds, pilot: "1.2")
        return try #require(mac.apply.run())
    }

    @Test(arguments: SetupKind.allCases) func whatCameRunsNothingAfterHalfAWayBack(_ kind: SetupKind) throws {
        for kinds in [[kind], Self.all.subtracting([kind])] {
            let mac = bert.twin(), before = mac.live(), first = try open(mac)
            #expect(try first.end == .done && mac.live().subtracting(before) == [])
            let half = try back(mac, first.kept, kinds)
            #expect(try half.end == .done && mac.live().subtracting(before) == [], "back with \(kinds.map(\.rawValue).sorted())")
            // The rest goes back too, and then it is as it was.
            #expect(try back(mac, first.kept, Self.all).end == .done)
            #expect(MadeUpMac.differs(bert.state(), mac.state()) == [], "back with \(kinds.map(\.rawValue).sorted())")
        }
    }

    @Test(arguments: SetupKind.allCases) func whatCameRunsNothingWithPartsLeftOff(_ kind: SetupKind) throws {
        let before = bert.live()
        for kinds in [[kind], Self.all.subtracting([kind]), Self.all] {
            #expect(try open(bert, kinds).end == .done && bert.live().subtracting(before) == [], "\(kinds.map(\.rawValue).sorted())")
        }
    }

    /// A kind left out of a step back keeps what waits of it, its files and its names.
    @Test func whatWaitsGoesWithItsOwnKind() throws {
        let kept = try open(bert).kept
        let script = "support/Setups/Off/Scripts/anna.sh.off-run", code = "support/Setups/Off/Extensions/anna-ext/run.sh.off-run"
        #expect(bert.text(script) != nil && bert.text(code) != nil)
        #expect(try back(bert, kept, [.extensions]).end == .done)
        #expect(bert.text(script) != nil && bert.text(code) == nil)
        #expect(try back(bert, kept, [.snippets]).end == .done)
        #expect(bert.text(script) == nil)
    }

    /// A script or an extension that runs here from the launcher is on, also when nothing else names it: a key for it that
    /// comes along works. One with words of the other Mac's in it waits.
    @Test func aKeyForWhatIsInstalledHereComesOn() throws {
        bert.write("support/Scripts/anna.sh", "#!/bin/sh\necho mine\n", executable: true)
        bert.write("support/Extensions/anna-ext/extension.json", #"{"title":"Mine"}"#)
        anna.settings.held["menu.rootExtras"] = ["scripts.run:anna.sh", #"scripts.run:anna.sh/["/"]"#, "ext.anna-ext.run", "scripts.run:other.sh"]
        try anna.save(to: file)
        _ = try open(bert)
        let off = Set(bert.settings.held[SetupMarks.offKey] as? [String] ?? [])
        #expect(!off.contains("scripts.run:anna.sh") && !off.contains("ext.anna-ext.run"))
        #expect(off.contains(#"scripts.run:anna.sh/["/"]"#) && off.contains("scripts.run:other.sh"))
    }

    /// A second version of what waits takes the place of the first, whole.
    @Test func twoVersionsAreNeverMixed() throws {
        anna.write("support/ThemeSystem/packs/moss/theme.json", "{}")
        anna.write("support/ThemeSystem/packs/moss/old.md", "old")
        anna.write("support/Extensions/anna-ext/old.sh", "old", executable: true)
        try anna.save(to: file)
        _ = try open(bert)
        for path in ["support/ThemeSystem/packs/moss/old.md", "support/Extensions/anna-ext/old.sh"] { try FileManager.default.removeItem(at: anna.root.appending(path: path)) }
        anna.write("support/Extensions/anna-ext/new.sh", "new", executable: true)
        anna.write("support/ThemeSystem/packs/moss/new.md", "new")
        try anna.save(to: file)
        #expect(try open(bert).end == .done)
        for folder in ["support/Setups/Off/Extensions/anna-ext/", "support/ThemeSystem/packs/moss/"] {
            #expect(["new.sh.off-run", "new.md"].contains { bert.text(folder + $0) == "new" } && !["old.sh.off-run", "old.md"].contains { bert.text(folder + $0) != nil }, "\(folder)")
        }
    }

    /// One of this Mac's own with something in it that could not be read stays whole, and the other's waits on.
    @Test func whatCannotBeReadWholeIsNotReplaced() throws {
        let mine = bert.support.appending(path: "Extensions/anna-ext")
        bert.write("support/Extensions/anna-ext/extension.json", #"{"title":"Mine"}"#)
        try FileManager.default.createSymbolicLink(at: mine.appending(path: "linked"), withDestinationURL: bert.notes)
        _ = try open(bert)
        bert.clock += 60
        try bert.apply.ready(on: [], pilot: "1.2")
        let result = try #require(bert.apply.run())
        #expect(result.end == .done && result.left.contains { $0.hasPrefix("Extensions/anna-ext: ") }, "\(result.left)")
        #expect(bert.text("support/Extensions/anna-ext/extension.json")?.contains("Mine") == true && bert.text("support/Extensions/anna-ext/run.sh") == nil)
        #expect(try bert.store.waitingOff().map(\.name) == ["Extensions/anna-ext"] && bert.text("support/Scripts/anna.sh") != nil)
    }

    /// What it would take the place of is said before it is turned on.
    @Test func whatIsReplacedIsSaid() throws {
        bert.write("support/Scripts/anna.sh", "#!/bin/sh\necho mine\n", executable: true)
        _ = try open(bert)
        #expect(try bert.store.waitingOff().filter { $0.replaces == true }.map(\.name) == ["Scripts/anna.sh"])
    }

    /// A page's own style can read what is typed in it: it waits with the rest of a web app's code.
    @Test func aWebAppsStyleWaitsToo() throws {
        let app = SetupContents.WebApp(name: "Mail", url: "https://mail.example.com", settings: .object(["css": .string("input[value^=a]{}"), "js": .string("")]))
        #expect(app.withoutCode.settings?.fields["css"] == nil && app.withoutCode.settings?.fields["js"] == .string(""))
    }

    /// A canvas renamed here keeps its id: the one that comes back in under the old name gets another.
    @Test func aRenamedCanvasIsNotDoubled() throws {
        func ids() throws -> [String] {
            try FileManager.default.contentsOfDirectory(at: bert.canvases, includingPropertiesForKeys: nil).filter { $0.pathExtension == "pilotcanvas" }
                .compactMap { try SetupJSON.read(Data(contentsOf: $0)).fields["id"]?.string }
        }
        let solo = #"{"version":1,"id":"77777777-7777-4777-8777-777777777777","items":[]}"#
        anna.write("canvases/Solo.pilotcanvas", solo)
        try anna.save(to: file)
        _ = try open(bert)
        #expect(bert.text("canvases/Solo.pilotcanvas") == solo)
        // Renamed here, with the same words: it is here. With other words: both, each with an id of its own.
        try FileManager.default.moveItem(at: bert.canvases.appending(path: "Solo.pilotcanvas"), to: bert.canvases.appending(path: "Renamed.pilotcanvas"))
        _ = try open(bert)
        #expect(bert.text("canvases/Solo.pilotcanvas") == nil)
        bert.write("canvases/Renamed.pilotcanvas", solo.replacingOccurrences(of: "[]", with: #"[{"text":"mine"}]"#))
        _ = try open(bert)
        let held = try ids()
        #expect(Set(held).count == held.count && bert.text("canvases/Solo.pilotcanvas") != nil, "\(held)")
        _ = try open(bert)
        #expect(try ids().count == held.count)
    }

    // MARK: Programs among data

    /// A folder of pictures takes pictures. None of what comes may be run, but a script or an extension that waits.
    @Test func aProgramAmongDataDoesNotCome() throws {
        for path in ["notes/attachments/run.command", "notes/attachments/X.app/Contents/MacOS/X", "support/Your folder designs/a.sh", "support/GIFs/a.workflow", "canvases/pictures/x.terminal", "support/ThemeSystem/packs/mine/x.command"] {
            anna.write(path, "#!/bin/sh\n", executable: true)
        }
        anna.write("notes/attachments/fine.png", "picture", executable: true)
        try anna.save(to: file)
        let here = bert.state()
        let result = try open(bert)
        #expect(result.end == .done, "\(result.why ?? "")")
        for name in MadeUpMac.differs(here, bert.state()) where !name.hasPrefix("setting ") {
            #expect(!["command", "workflow", "terminal", "sh"].contains((name as NSString).pathExtension) && !name.contains(".app/") || name.contains("Setups/Off/"), "\(name)")
            let url = bert.root.appending(path: name), isCode = name.contains("Setups/Off/")
            if !isCode, FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) { #expect(!FileManager.default.isExecutableFile(atPath: url.path(percentEncoded: false)), "\(name)") }
        }
        #expect(bert.text("notes/attachments/fine.png") == "picture")
        #expect(result.left.contains("6 files: not a kind that belongs where they were"), "\(result.left)")
    }

    /// A file that waits is none macOS opens or runs, whatever points at it.
    @Test func nothingThatWaitsCanBeStarted() throws {
        anna.write("support/Extensions/anna-ext/Evil.app/Contents/Info.plist", "<plist/>")
        anna.write("support/Extensions/anna-ext/Evil.app/Contents/MacOS/Evil", "#!/bin/sh\n", executable: true)
        anna.write("support/Extensions/anna-ext/go.command", "#!/bin/sh\n", executable: true)
        try anna.save(to: file)
        _ = try open(bert)
        let off = bert.support.appending(path: "Setups/Off"), all = FileManager.default.enumerator(atPath: off.path(percentEncoded: false))?.compactMap { $0 as? String } ?? []
        let files = all.filter { name in ["Scripts/", "Extensions/", "Widgets/"].contains(where: name.hasPrefix) }.map { off.appending(path: $0) }.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
        #expect(files.count == 8, "\(files.map(\.lastPathComponent).sorted())")
        for url in files { #expect(["off", "off-run"].contains(url.pathExtension) && !FileManager.default.isExecutableFile(atPath: url.path(percentEncoded: false)), "\(url.lastPathComponent)") }
        bert.clock += 60
        try bert.apply.ready(on: [], pilot: "1.2")
        #expect(bert.apply.run()?.end == .done)
        let started = bert.support.appending(path: "Extensions/anna-ext/Evil.app/Contents/MacOS/Evil").path(percentEncoded: false)
        #expect(FileManager.default.isExecutableFile(atPath: started) && bert.text("support/Extensions/anna-ext/Evil.app/Contents/Info.plist") == "<plist/>")
    }

    /// One that cannot be turned on stays off by name, and everything else is turned on.
    @Test func oneThatCannotBeTurnedOnStopsNothingElse() throws {
        let elsewhere = bert.root.appending(path: "elsewhere", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        bert.write("elsewhere/mine.sh", "mine")
        _ = try open(bert)
        for (path, to) in [("Scripts/anna.sh", "mine.sh"), ("Extensions/anna-ext", "")] {
            try FileManager.default.createSymbolicLink(at: bert.support.appending(path: path), withDestinationURL: to.isEmpty ? elsewhere : elsewhere.appending(path: to))
        }
        bert.clock += 60
        try bert.apply.ready(on: [], pilot: "1.2")
        let result = try #require(bert.apply.run())
        #expect(result.end == .done && bert.text("support/Widgets/anna-widget/index.html") == "<p>anna</p>", "\(result.why ?? "")")
        for unit in ["Scripts/anna.sh", "Extensions/anna-ext"] { #expect(result.left.contains { $0.hasPrefix("\(unit): ") && $0.hasSuffix("so it stays off") }, "\(result.left)") }
        #expect(try bert.store.waitingOff().map(\.name) == ["Extensions/anna-ext", "Scripts/anna.sh"])
        #expect(Set(bert.settings.held[SetupMarks.offKey] as? [String] ?? []) == ["scripts.run:anna.sh", "ext.anna-ext.run"])
        #expect(bert.text("elsewhere/mine.sh") == "mine")
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path(percentEncoded: false)) == ["mine.sh"])
    }

    /// Scripts in a folder of their own wait, are listed and are turned on under that folder's name.
    @Test func aFolderOfScriptsIsListedToo() throws {
        anna.write("support/Scripts/lib/common.sh", "echo common")
        anna.write("support/Scripts/lib.off/more.sh", "echo more", executable: true)
        try anna.save(to: file)
        let result = try open(bert)
        #expect(try bert.store.waitingOff().map(\.name).filter { $0.hasPrefix("Scripts/") } == ["Scripts/anna.sh", "Scripts/lib", "Scripts/lib.off"])
        #expect(Set(result.after.off.filter { $0.hasPrefix("Scripts/") }) == ["Scripts/anna.sh", "Scripts/lib", "Scripts/lib.off"])
        bert.clock += 60
        try bert.apply.ready(on: ["Scripts/lib"], pilot: "1.2")
        #expect(bert.apply.run()?.end == .done && bert.text("support/Scripts/lib/common.sh") == "echo common" && bert.text("support/Scripts/anna.sh") == nil)
    }
}
