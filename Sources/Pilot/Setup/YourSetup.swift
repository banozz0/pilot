import AppKit
import OSLog
import PilotCore
import SystemConfiguration
import WebApps

private let ylog = Logger(subsystem: "dev.banozz.pilot", category: "your-setup")

/// Your setup (spec setup-on-every-mac): one file with everything set up on this Mac. All of it is done by pilot-setup, a
/// program of its own in Contents/Helpers, which gets one JSON request and gives one JSON answer; Pilot itself only says
/// where its stores are. The main app alone asks it: a page in the settings process sends `pilot setup`.
@MainActor
enum YourSetup {
    static let fileExtension = "pilotsetup"

    /// pilot-setup beside the app, or a sandbox run's own build of it.
    private static let helper: URL? = {
        let bundled = Bundle.main.bundleURL.appending(path: "Contents/Helpers/pilot-setup")
        if FileManager.default.isExecutableFile(atPath: bundled.path(percentEncoded: false)) { return bundled }
        return isSandboxHost ? ProcessInfo.processInfo.environment["PILOT_SANDBOX_SETUP"].map { URL(filePath: $0) } : nil
    }()

    /// Where this Pilot's setup is: its own stores, or the sandbox's.
    private static func places() throws(ControlError) -> JSONValue {
        guard let domain = UserDefaults.runStorePath ?? (isTestRun ? nil : Bundle.main.bundleIdentifier),
              let marks = BundledJSON.url("setup-items", "json") else { throw ControlError(.notReady, "Pilot does not find its setup list") }
        func path(_ url: URL) -> JSONValue { .string(url.path(percentEncoded: false)) }
        // Notes' own default is the real Documents in a sandbox too: one never reads or writes there.
        let picked = UserDefaults.pilot().string(forKey: "notes.folder")
        let notes = picked == nil && (isTestRun || PilotStore.folder != nil) ? PilotFolder.support.appending(path: "Notes", directoryHint: .isDirectory) : NotesFolder.folder(picked)
        var places: [String: JSONValue] = [
            "domain": .string(domain), "marks": path(marks), "support": path(PilotFolder.support), "notes": path(notes),
            "canvases": path(CanvasStore.standardFolder), "home": path(PilotFolder.home), "mac": .string(SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "My Mac"),
        ]
        if let sandbox = PilotStore.folder { places["trash"] = path(sandbox.appending(path: "trash")) }
        return .object(places)
    }

    /// What only the running Pilot knows of the setup: its version, the theme in use and the web apps, which are made again
    /// on the other Mac.
    private static func facts() -> JSONValue {
        let apps = PilotStore.folder == nil && !isTestRun ? WebAppDirectory.list() : []
        var theme: JSONValue = .null
        if let owner = try? ThemeCoordinator.production(), let id = try? owner.appliedTheme().id {
            theme = .object(["id": .string(id), "title": (try? owner.store.list())?.first { $0.id == id }.map { .string($0.title) } ?? .null])
        }
        return .object(["pilot": .string(GeneralPage.shortVersion), "theme": theme,
                        "webApps": .array(apps.map { .object(["name": .string($0.name), "url": .string($0.url.absoluteString)]) })])
    }

    /// One request to pilot-setup and its answer, or its own words on why not.
    static func ask(_ verb: String, _ more: [String: JSONValue] = [:]) async throws(ControlError) -> JSONValue {
        guard let helper else { throw ControlError(.notReady, "pilot-setup is not in the app") }
        let outgoing = verb == "look" || verb == "save" ? ["facts": facts()] : [:]
        let request = JSONValue.object(["verb": .string(verb), "pilot": .string(GeneralPage.shortVersion), "places": try places()].merging(outgoing) { $1 }.merging(more) { $1 })
        do {
            let answer = try await ChildProcess.data(helper.path(percentEncoded: false), [], input: JSONEncoder().encode(request), timeout: .seconds(600))
            return try JSONDecoder().decode(JSONValue.self, from: answer)
        } catch {
            let said = (error as? ChildProcess.Failure).flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.message.utf8)) }?.fields["problem"]?.string
            ylog.error("setup \(verb, privacy: .public): \(said ?? String(describing: error), privacy: .public)")
            throw ControlError(.badValue, said ?? "pilot-setup did not finish")
        }
    }

    /// `pilot setup`: what the file would hold, and the file itself. Saving asks Allow outside Pilot's own window: the file
    /// has notes and snippets in it.
    static func registerVerb(_ verbs: ControlVerbs, gate: ControlGate = AllowPrompt.gate) {
        verbs.register(ControlVerb("setup", help: "Your whole Pilot setup as one file: what goes along, and the file.",
                                   usage: "pilot setup look | save <file>", flags: []) { call throws(ControlError) in
            let words = call.arguments().positional
            func path(_ word: String) -> String { URL(filePath: word, relativeTo: call.cwd.map { URL(filePath: $0, directoryHint: .isDirectory) }).absoluteURL.path(percentEncoded: false) }
            switch (words.first, words.count) {
            case ("look", 1): return try await ask("look")
            case ("save", 2):
                let file = path(words[1])
                guard !FileManager.default.fileExists(atPath: file) else { throw ControlError(.badValue, "\(file) exists; give a new path") }
                return try await gate.allow(.init("Save your setup", file), peer: call.peer) { () throws(ControlError) in try await ask("save", ["file": .string(file)]) }
            default: throw ControlError(.badValue, "pilot setup look | save <file>")
            }
        })
    }

    /// A page's `pilot setup`: sent to the main app, or run here as the page's own press.
    static func press(_ words: [String]) async throws -> JSONValue {
        if PilotFolder.readOnly { return try await MainApp.press("setup", words) }
        let answer = await ControlSocket.own("setup", words)
        if let error = answer.error { throw MainApp.Failure(message: error.message) }
        return answer.result ?? .null
    }

    /// The setup at `url`, where the save panel said. Made in the temporary folder and moved there by the process the panel
    /// was in, which alone macOS lets into a folder it guards.
    static func save(to url: URL) async throws {
        let made = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(fileExtension)")
        defer { try? FileManager.default.removeItem(at: made) }
        _ = try await press(["save", made.path(percentEncoded: false)])
        let stage = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? FileManager.default.removeItem(at: stage) }
        let near = stage.appending(path: url.lastPathComponent)
        try FileManager.default.moveItem(at: made, to: near)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: near)
        ylog.notice("setup: saved")
    }
}
