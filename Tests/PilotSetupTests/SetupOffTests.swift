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
        _ = try mac.apply.prepare(file, kinds: kinds, pilot: "1.2")
        return try #require(mac.apply.run())
    }

    private func back(_ mac: MadeUpMac, _ kept: String?, _ kinds: Set<SetupKind>) throws -> SetupResult {
        mac.clock += 60
        _ = try mac.apply.prepare(back: #require(kept), kinds: kinds, pilot: "1.2")
        return try #require(mac.apply.run())
    }

    /// Every command that would run now when it is pressed somewhere: read from what is saved, by nothing of the planner's.
    private func live(_ mac: MadeUpMac) throws -> Set<String> {
        let off = Set(mac.settings.held[SetupMarks.offKey] as? [String] ?? [])
        var found: Set<String> = []
        func look(_ value: Any) {
            switch value {
            case let text as String:
                let id = text.hasPrefix("action:") ? String(text.dropFirst(7)) : text
                // A link is judged below, where it leads: one that is not here opens nothing.
                if Quicklink.parse(id) == nil, BindStore.arrivesOff(id), !ArrivedOff.holds(id, in: off) { found.insert(id) }
            case let list as [Any]: list.forEach(look)
            case let fields as [String: Any]: if fields["disabled"] as? Bool != true { fields.values.forEach(look) }
            case let data as Data: if let json = try? JSONSerialization.jsonObject(with: data) { look(json) }
            default: break
            }
        }
        for (key, value) in mac.settings.held where key != SetupMarks.offKey { look(value) }
        for name in ["binds", "rings", "workspace-presets", "favourites", "aliases"] {
            if let data = try? Data(contentsOf: mac.support.appending(path: "\(name).json")) { look(data) }
        }
        if let links = try? JSONSerialization.jsonObject(with: Data(contentsOf: mac.support.appending(path: "quicklinks.json"))) as? [[String: Any]] {
            for link in links where (link["url"] as? String)?.hasPrefix("http") == false {
                let id = "links.open:\((link["id"] as? String ?? "").uppercased())"
                if !ArrivedOff.holds(id, in: off) { found.insert(id) }
            }
        }
        return Set(found.map { $0.uppercased() })
    }

    @Test(arguments: SetupKind.allCases) func whatCameRunsNothingAfterHalfAWayBack(_ kind: SetupKind) throws {
        for kinds in [[kind], Self.all.subtracting([kind])] {
            let mac = bert.twin(), before = try live(mac), first = try open(mac)
            #expect(try first.end == .done && live(mac).subtracting(before) == [])
            let half = try back(mac, first.kept, kinds)
            #expect(try half.end == .done && live(mac).subtracting(before) == [], "back with \(kinds.map(\.rawValue).sorted())")
            // The rest goes back too, and then it is as it was.
            #expect(try back(mac, first.kept, Self.all).end == .done)
            #expect(MadeUpMac.differs(bert.state(), mac.state()) == [], "back with \(kinds.map(\.rawValue).sorted())")
        }
    }

    @Test(arguments: SetupKind.allCases) func whatCameRunsNothingWithPartsLeftOff(_ kind: SetupKind) throws {
        let before = try live(bert)
        for kinds in [[kind], Self.all.subtracting([kind]), Self.all] {
            #expect(try open(bert, kinds).end == .done && live(bert).subtracting(before) == [], "\(kinds.map(\.rawValue).sorted())")
        }
    }

    /// A kind left out of a step back keeps what waits of it, its files and its names.
    @Test func whatWaitsGoesWithItsOwnKind() throws {
        let kept = try open(bert).kept
        let script = "support/Setups/Off/Scripts/anna.sh", code = "support/Setups/Off/Extensions/anna-ext/run.sh"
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
}
