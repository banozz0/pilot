import Foundation
import PilotCore

extension ControlVerbs {
    /// `pilot dmg` (spec dmg-install): `plan <file>` reads a disk image on Pilot's own hidden mount and says what DMG
    /// install would do with it, writing nothing.
    func registerDMG() {
        let subcommands = ["plan"]
        register(ControlVerb("dmg", help: "DMG install: what a downloaded disk image holds and what Pilot would do with it (plan, which writes nothing).",
                             usage: "pilot dmg plan <file.dmg>",
                             flags: [],
                             schema: { .object(["subcommands": .array(subcommands.map(JSONValue.string))]) },
                             detail: { word in
                                 switch word {
                                 case "plan": "pilot dmg plan <file.dmg>: reads the image on Pilot's own hidden, read-only mount (ejected before it answers) and says install, ask (<reason>) or skip (<why>); writes nothing"
                                 default: nil
                                 }
                             }) { call throws(ControlError) in
            let args = call.arguments()
            guard DMGInstall.available else { throw ControlError(.notReady, "DMG install has no stand-in Mac in this test run (PILOT_SANDBOX_DMG)") }
            switch args.positional.first {
            case "plan": return Self.answer(try await Self.dmgReading(try Self.dmgFile(args.word(1, "file"), cwd: call.cwd)))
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
        do { return try await DMGInstall.plan(file) } catch {
            throw ControlError(.badValue, "\(file.lastPathComponent) not read: \(error)")
        }
    }

    /// A reading as the command prints it.
    static func answer(_ r: DMGInstall.Reading) -> JSONValue {
        var fields: [String: JSONValue] = ["file": .string(r.file.lastPathComponent), "plan": .string(r.decision.words)]
        switch r.decision {
        case .install: fields["decision"] = .string("install")
        case .ask(let reason): fields["decision"] = .string("ask"); fields["reason"] = .string(reason.rawValue)
        case .skip(let why): fields["decision"] = .string("skip"); fields["reason"] = .string(why.rawValue)
        }
        if let app = r.app {
            fields["app"] = .object(["name": .string(app.name), "version": app.version.map(JSONValue.string) ?? .null,
                                     "team": app.team.map(JSONValue.string) ?? .null, "accepted": .bool(app.accepted)])
            fields["installed"] = app.installed.map { i in
                .object(["version": i.version.map(JSONValue.string) ?? .null, "team": i.team.map(JSONValue.string) ?? .null, "running": .bool(i.running)])
            } ?? .null
        }
        if let c = r.contents {
            fields["holds"] = .object(["apps": .array(c.apps.map { .string($0.name) }), "installers": .array(c.installers.map(JSONValue.string))])
        }
        return .object(fields)
    }
}
