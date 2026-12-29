import Foundation
import PilotCore

extension ControlVerbs {
    /// `pilot dmg` (spec dmg-install): with no word, the DMGs whose ask still waits on an answer; `plan <file>` reads a disk image on Pilot's own hidden mount and says what DMG
    /// install would do with it, writing nothing; `install <file>` does it after Allow; `undo` takes back the last install
    /// after Allow.
    func registerDMG(gate: ControlGate = AllowPrompt.gate) {
        let subcommands = ["list", "plan", "install", "undo"]
        register(ControlVerb("dmg", help: "DMG auto install: the downloaded disk images waiting on an answer (list), what one holds and what Pilot would do with it (plan, which writes nothing), the install itself after Allow, and undo of the last one.",
                             usage: "pilot dmg [list] | dmg plan <file.dmg> | dmg install <file.dmg> | dmg undo",
                             flags: [],
                             schema: { .object(["subcommands": .array(subcommands.map(JSONValue.string))]) },
                             detail: { word in
                                 switch word {
                                 case "list": "pilot dmg [list]: the images DMG install asked about and no one has answered yet, each with why; an image no longer there drops off"
                                 case "plan": "pilot dmg plan <file.dmg>: reads the image on Pilot's own hidden, read-only mount (ejected before it answers) and says install, ask (<reason>) or skip (<why>); writes nothing"
                                 case "install": "pilot dmg install <file.dmg>: when its plan is install, asks Allow, then copies the app into Applications with the image's quarantine (Gatekeeper still checks its first launch), sends any copy it replaces and then the image to the Trash; any other plan is answered and writes nothing"
                                 case "undo": "pilot dmg undo: asks Allow, then sends the last installed app to the Trash and brings back the copy it replaced"
                                 default: nil
                                 }
                             }) { call throws(ControlError) in
            let args = call.arguments()
            guard DMGInstall.available else { throw ControlError(.notReady, "DMG auto install has no stand-in Mac in this test run (PILOT_SANDBOX_DMG)") }
            switch args.positional.first ?? "list" {
            case "list":
                return .object(["waiting": .array(DMGInstallSwitch.shared.waiting.map { w in
                    .object(["file": .string(w.file.path(percentEncoded: false)), "reason": .string(w.reason.rawValue),
                             "app": w.app.map { .string($0.name) } ?? .null, "opened": .bool(w.volume != nil)])
                })])
            case "plan": return Self.answer(try await Self.dmgReading(try Self.dmgFile(args.word(1, "file"), cwd: call.cwd)))
            case "install": return try await Self.dmgInstall(try Self.dmgFile(args.word(1, "file"), cwd: call.cwd), gate: gate, peer: call.peer)
            case "undo": return try await Self.dmgUndo(gate: gate, peer: call.peer)
            default: throw ControlError(.badValue, "no dmg \(args.positional.first ?? ""); subcommands: \(subcommands.joined(separator: ", "))")
            }
        })
    }

    /// A `.dmg` file that is there, relative to the caller's folder.
    private static func dmgFile(_ word: String, cwd: String?) throws(ControlError) -> URL {
        let file = URL(fileURLWithPath: word, relativeTo: cwd.map { URL(fileURLWithPath: $0, isDirectory: true) }).standardizedFileURL
        guard file.pathExtension.lowercased() == "dmg", FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            throw ControlError(.badValue, "no disk image at \(file.path(percentEncoded: false))")
        }
        return file
    }

    private static func dmgReading(_ file: URL) async throws(ControlError) -> DMGInstall.Reading {
        try await refused("\(file.lastPathComponent) not read") { try await DMGInstall.plan(file) }
    }

    /// `body`'s answer, or its failure as bad-value after `what`.
    private static func refused<T>(_ what: String, _ body: () async throws -> T) async throws(ControlError) -> T {
        do { return try await body() } catch { throw ControlError(.badValue, "\(what): \(error)") }
    }

    /// The install after Allow, when the plan is install; the plan as it is otherwise. The Allow names the app, its version,
    /// the copy it replaces and the image; the install reads its own mount again and refuses a different app.
    private static func dmgInstall(_ file: URL, gate: ControlGate, peer: ControlPeer?) async throws(ControlError) -> JSONValue {
        let reading = try await dmgReading(file)
        guard reading.decision == .install, let app = reading.app else { return answer(reading, installed: nil) }
        let target = DMGInstall.applications.appending(path: "\(app.name).app").path(percentEncoded: false)
        var lines = ["\(app.name) \(app.version ?? "")".trimmingCharacters(in: .whitespaces) + " from \(file.lastPathComponent) into \(target)"]
        if let old = app.installed { lines.append("The installed \(app.name) \(old.version ?? "") goes to the Trash") }
        lines.append("\(file.lastPathComponent) is ejected and goes to the Trash")
        return try await gate.allow(ControlGate.Ask("Install \(app.name)", lines: lines), peer: peer) { () throws(ControlError) in
            let (read, done) = try await refused("\(file.lastPathComponent) not installed") { try await DMGInstall.install(file, expected: app) }
            return answer(read, installed: done)
        }
    }

    /// The last install taken back after Allow.
    private static func dmgUndo(gate: ControlGate, peer: ControlPeer?) async throws(ControlError) -> JSONValue {
        guard let last = DMGInstall.last else { throw ControlError(.notReady, "no DMG install to undo") }
        var lines = ["\(last.app) goes to the Trash"]
        if let replaced = last.replaced { lines.append("The copy it replaced comes back from the Trash to \(replaced.from)") }
        return try await gate.allow(ControlGate.Ask("Undo installing \(last.name)", lines: lines), peer: peer) { () throws(ControlError) in
            let (done, trashed) = try await refused("not undone") { try await DMGInstall.undo() }
            return .object(["undone": .string(done.name), "trashed": moved(trashed), "restored": done.replaced.map(moved) ?? .null])
        }
    }

    private static func moved(_ m: DMGInstall.Moved) -> JSONValue { .object(["from": .string(m.from), "to": .string(m.to)]) }

    /// A reading as the command prints it.
    static func answer(_ r: DMGInstall.Reading, installed done: DMGInstall.Done? = nil) -> JSONValue {
        var fields: [String: JSONValue] = ["file": .string(r.file.lastPathComponent), "plan": .string(r.decision.words)]
        if let done {
            fields["installed"] = .object(["app": .string(done.app), "replaced": done.replaced.map(moved) ?? .null,
                                           "dmg": done.dmg.map(moved) ?? .null, "dmgLeft": done.dmgLeft.map(JSONValue.string) ?? .null])
        }
        switch r.decision {
        case .install: fields["decision"] = .string("install")
        case .ask(let reason): fields["decision"] = .string("ask"); fields["reason"] = .string(reason.rawValue)
        case .skip(let why): fields["decision"] = .string("skip"); fields["reason"] = .string(why.rawValue)
        }
        if let app = r.app {
            fields["app"] = .object(["name": .string(app.name), "version": app.version.map(JSONValue.string) ?? .null,
                                     "team": app.team.map(JSONValue.string) ?? .null, "accepted": .bool(app.accepted)])
            fields["present"] = app.installed.map { i in
                .object(["version": i.version.map(JSONValue.string) ?? .null, "team": i.team.map(JSONValue.string) ?? .null, "running": .bool(i.running)])
            } ?? .null
        }
        if let c = r.contents {
            fields["holds"] = .object(["apps": .array(c.apps.map { .string($0.name) }), "installers": .array(c.installers.map(JSONValue.string))])
        }
        return .object(fields)
    }
}
