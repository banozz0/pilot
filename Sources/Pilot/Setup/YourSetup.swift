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

    /// What arrived in a setup and waits to be turned on. Read once: it changes only while Pilot is shut.
    private static let off = Set(UserDefaults.pilot().stringArray(forKey: ArrivedOff.key) ?? [])
    static func isOff(_ id: String) -> Bool { ArrivedOff.holds(id, in: off) }
    static let offTip = "This came from your other Mac and is off. Turn it on in Pilot › Your setup."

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
        if picked != nil { places["picked"] = .array([.string("notes")]) }
        if let sandbox = PilotStore.folder { places["trash"] = path(sandbox.appending(path: "trash")) }
        return .object(places)
    }

    /// What only Pilot knows of the setup: its version, the theme in use and the web apps, which are made again on the other
    /// Mac. Read off the main thread, which runs the key tap, and nothing is put right on the way. What does not read is left
    /// out by name.
    @concurrent nonisolated private static func facts(pilot: String, id: String?) async -> JSONValue {
        var left: [JSONValue] = [], theme: JSONValue = .null
        do {
            let worn = try ThemeCoordinator.persistedPack().map { ($0.id, $0.title) }
                ?? UserDefaults.pilot().string(forKey: "look.theme").flatMap(PilotTheme.named).map { ($0.id, $0.name) }
            theme = worn.map { .object(["id": .string($0.0), "title": .string($0.1)]) } ?? .null
        } catch { left.append(.object(["name": .string("The theme in use"), "why": .string("unread"), "place": .string("theme")])) }
        let apps = PilotStore.folder == nil && !isTestRun ? WebAppDirectory.list() : []
        let web = apps.map { app -> JSONValue in
            var fields: [String: JSONValue] = ["name": .string(app.name), "url": .string(app.url.absoluteString)]
            fields["externalBrowser"] = app.spec.externalBrowser.map(JSONValue.string)
            fields["account"] = app.spec.account.map(JSONValue.string)
            if !app.spec.sameSiteHosts.isEmpty { fields["sameSiteHosts"] = .array(app.spec.sameSiteHosts.map(JSONValue.string)) }
            do { fields["settings"] = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(app.spec.settings)) } catch {
                left.append(.object(["name": .string("Settings of \(app.name)"), "why": .string("unread"), "place": .string("webApps")]))
            }
            return .object(fields)
        }
        let keys = keysHere().map(JSONValue.string)
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return .object(["pilot": .string(pilot), "theme": theme, "webApps": .array(web), "left": .array(left), "keys": .array(keys),
                        "macOS": .string("\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"), "macID": id.map(JSONValue.string) ?? .null])
    }

    /// What a list or a preview needs: the keys that need not be typed again.
    @concurrent nonisolated private static func keyFacts(pilot: String) async -> JSONValue {
        .object(["pilot": .string(pilot), "webApps": .array([]), "keys": .array(keysHere().map(JSONValue.string))])
    }

    /// The keys typed into Pilot itself, by name; macOS is asked whether they are there, never for them.
    nonisolated private static func keysHere() -> [String] {
        guard PilotStore.folder == nil, !isTestRun else { return [] }
        let store = KeychainAIKeys()
        return AIProvider.allCases.filter { $0.key != .none && store.hasKey($0) }.map { $0.title.hasSuffix("key") ? $0.title : "\($0.title) API key" }
            + (Giphy.keychain.exists() ? ["GIPHY key"] : [])
    }

    /// This Mac's own name in every file it saves, whatever the computer is called then: made at random at the first save.
    private static var macID: String {
        let key = "setup.macID", defaults = UserDefaults.pilot()
        if let id = defaults.string(forKey: key) { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: key)
        return id
    }

    /// One request to pilot-setup and its answer, or its own words on why not.
    static func ask(_ verb: String, _ more: [String: JSONValue] = [:]) async throws(ControlError) -> JSONValue {
        guard let helper else { throw ControlError(.notReady, "pilot-setup is not in the app") }
        let pilot = GeneralPage.shortVersion, places = try places()
        let facts: JSONValue = switch verb {
        case "look", "save": await facts(pilot: pilot, id: verb == "save" ? macID : nil)
        case "list", "preview": await keyFacts(pilot: pilot)
        default: .null
        }
        let request = JSONValue.object(["verb": .string(verb), "pilot": .string(pilot), "places": places, "facts": facts].merging(more) { $1 })
        do {
            let answer = try await ChildProcess.data(helper.path(percentEncoded: false), [], input: JSONEncoder().encode(request), timeout: .seconds(600))
            return try JSONDecoder().decode(JSONValue.self, from: answer)
        } catch {
            let said = (error as? ChildProcess.Failure).flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.message.utf8)) }?.fields["problem"]?.string
            ylog.error("setup \(verb, privacy: .public): \(said ?? String(describing: error), privacy: .private)")
            throw ControlError(.badValue, said ?? "pilot-setup did not finish")
        }
    }

    /// The same at the start, before the run loop: it waits for the answer, and ends a pilot-setup that takes longer than
    /// `seconds`. Nil when it gave none. No store is opened for it.
    static func askNow(_ verb: String, within seconds: TimeInterval) -> JSONValue? {
        guard let helper, let places = try? places(),
              let request = try? JSONEncoder().encode(JSONValue.object(["verb": .string(verb), "pilot": .string(GeneralPage.shortVersion), "places": places])) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: answer(of: helper, to: request, within: seconds))
    }

    /// What `helper` says to `request`; it is ended once `seconds` are over.
    static func answer(of helper: URL, to request: Data, within seconds: TimeInterval) -> Data {
        let task = Process(), input = Pipe(), output = Pipe()
        task.executableURL = helper
        (task.standardInput, task.standardOutput) = (input, output)
        do { try task.run() } catch { return Data() }
        let pid = task.processIdentifier, end = DispatchWorkItem { @Sendable in kill(pid, SIGKILL) }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: end)
        // A pilot-setup that ends before it reads must not end Pilot with it.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? input.fileHandleForWriting.write(contentsOf: request)
        try? input.fileHandleForWriting.close()
        let answer = output.fileHandleForReading.readDataToEndOfFile()
        end.cancel()
        return answer
    }

    /// `pilot setup`: what the file would hold, the file itself, and what opening one does. Outside Pilot's own window each
    /// that writes asks Allow: the file has notes and snippets in it, and a change closes Pilot for a moment.
    static func registerVerb(_ verbs: ControlVerbs, gate: ControlGate = AllowPrompt.gate) {
        verbs.register(ControlVerb("setup", help: "Your whole Pilot setup as one file: what goes along, and the file.",
                                   usage: usage, flags: [.init("kinds", help: "only these parts, by comma: \(SaveSetupSheet.kinds.map(\.id).joined(separator: ", "))")]) { call throws(ControlError) in
            let words = call.arguments().positional
            var more: [String: JSONValue] = [:]
            if let kinds = call.arguments().value("kinds") { more["kinds"] = .array(kinds.split(separator: ",").map { .string(String($0)) }) }
            func path(_ word: String) -> String { URL(filePath: word, relativeTo: call.cwd.map { URL(filePath: $0, directoryHint: .isDirectory) }).absoluteURL.path(percentEncoded: false) }
            switch (words.first, words.count) {
            case ("look", 1): return try await ask("look")
            case ("list", 1): return try await SetupChange.list()
            case ("busy", 1): return .object(["busy": SetupChange.busy().map(JSONValue.string) ?? .null])
            case ("save", 2):
                let file = path(words[1])
                guard !FileManager.default.fileExists(atPath: file) else { throw ControlError(.badValue, "\(file) exists; give a new path") }
                return try await gate.allow(.init("Save your setup", file), peer: call.peer) { () throws(ControlError) in try await ask("save", ["file": .string(file)]) }
            case ("preview", 2): return try await SetupChange.preview(more.merging(["file": .string(path(words[1]))]) { $1 })
            case ("preview-back", 2): return try await SetupChange.preview(more.merging(["back": .string(words[1])]) { $1 })
            case ("open", 2), ("back", 2), ("on", 1):
                if words[0] == "open" { more["file"] = .string(path(words[1])) } else if words[0] == "back" { more["back"] = .string(words[1]) }
                let what = words[0] == "on" ? "Turn on what came from another Mac" : words[0] == "open" ? "Use the setup in" : "Put back the setup kept as"
                return try await gate.allow(.init(what, (words.count > 1 ? words[1] : "all of it") + "; Pilot closes for a moment and comes back"), peer: call.peer) { () throws(ControlError) in
                    let answer = try await SetupChange.prepare(words[0], more)
                    // A page closes Pilot itself, once what it changed last has been sent.
                    if call.peer?.trusted != true { try SetupChange.close() }
                    return answer
                }
            case ("again", 1):
                await SetupChange.bring(try await SetupChange.list().fields["result"]?.fields["after"]?.fields ?? [:], again: true)
                return try await SetupChange.list()
            default: throw ControlError(.badValue, usage)
            }
        })
    }

    private static let usage = "pilot setup look | save <file> | list | preview <file> | preview-back <kept> | open <file> | back <kept> | on | again"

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
