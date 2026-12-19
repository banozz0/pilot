import AppKit
@testable import Clipboard
import Foundation
@testable import Pilot
import PilotCore
import Testing

/// Sandbox E2E's host (AGENTS.md), a harness, not a test: with PILOT_SANDBOX=<socket>, the app's whole verb set and an
/// Engine that never launches, served on that socket from this run's throwaway folder and defaults: never Sven's socket,
/// stores or running Pilot. It holds until the `<socket>.hold` file it writes is removed, or 10 minutes pass. Drive it
/// with `PILOT_SOCKET=<socket> .build/debug/PilotCLI …`; plain `swift test` skips it.
@MainActor
@Suite("sandbox host")
struct SandboxHost {
    /// PILOT_SANDBOX_ONBOARDING's model, held while the host serves.
    static var onboarding: OnboardingModel?
    private final class Marker {}
    nonisolated static let socket = ProcessInfo.processInfo.environment["PILOT_SANDBOX"] ?? ProcessInfo.processInfo.environment["PILOT_THEME_FIXTURE"] ?? ProcessInfo.processInfo.environment["PILOT_BAR_FIXTURE"]

    @Test("Serves the app's verbs on PILOT_SANDBOX until its hold file goes", .enabled(if: socket != nil))
    func serve() async throws {
        if let fixture = ProcessInfo.processInfo.environment["PILOT_BAR_FIXTURE"] {
            try await BarFixture.serve(fixture)
            return
        }
        if let fixture = ProcessInfo.processInfo.environment["PILOT_THEME_FIXTURE"] {
            try await ThemeFixture.serve(fixture)
            return
        }
        // PILOT_SANDBOX_KEYCHAIN=<file>: every Keychain item is read from and written to that keychain file (made and
        // unlocked beforehand, its items open to any app, so nothing asks), and ext run, page and act read back an
        // extension with a password set. Without it there is no keychain: a sandbox run never reaches the login keychain.
        let keychain = ProcessInfo.processInfo.environment["PILOT_SANDBOX_KEYCHAIN"]
        KeychainItem.store = keychain.map { .file($0) } ?? .none
        let path = URL(filePath: try #require(Self.socket))
        let hold = path.appendingPathExtension("hold")
        // PILOT_SANDBOX_AI=<provider>:<fallback>: the AI page's picks on its store (each store has its own throwaway suite here),
        // so a stand-in `claude` or `codex` first on the PATH answers an extension's `ai` action without a `set` (P95).
        if let picks = ProcessInfo.processInfo.environment["PILOT_SANDBOX_AI"]?.split(separator: ":").map(String.init) {
            AISettings.shared.provider = picks.first.flatMap(AIProvider.init(rawValue:)) ?? .claudeCode
            AISettings.shared.fallback = picks.count > 1 ? AIProvider(rawValue: picks[1]) : nil
        }
        // `pilot files open` makes its viewer here, and `pilot clip markup` its editor, but never puts either on Sven's screen
        // or activates Pilot.
        ImageViewer.onScreen = false
        CaptureEditor.onScreen = false
        // PILOT_SANDBOX_TILER=<folder>: a stand-in for Pilot's tiler with a file's windows (TilerFixture), made before the Engine
        // makes its tiler, so `pilot workspace move` carries those windows, never the Mac's.
        TilerFixture.install(ProcessInfo.processInfo.environment["PILOT_SANDBOX_TILER"])
        // PILOT_SANDBOX_PRIOR=1: an install that ran before, as an upgrade finds it: a binds.json in this run's folder before
        // the Engine's settings read it (PilotSettings' first tiling.on).
        if ProcessInfo.processInfo.environment["PILOT_SANDBOX_PRIOR"] == "1" {
            try FileManager.default.createDirectory(at: PilotFolder.support, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: Binds.url)
        }
        // The launch's defaults snapshot (ADR 0020), as PilotApp takes it before the Engine: on PILOT_STORE's one suite only,
        // so a second run on that store reads what the first wrote; without it each store has a suite of its own and none
        // is written, so PILOT_SANDBOX_PRIOR alone is no longer an update's switches.
        if UserDefaults.runStore != nil {
            print("SNAPSHOT \(DefaultsSnapshot.take())")
        } else {
            print("SNAPSHOT not taken (no PILOT_STORE)")
        }
        fflush(stdout)
        // PILOT_SANDBOX_TOOLS=<folder>: a stand-in Mac for where commands land: `<folder>/home` as home and Homebrew's
        // prefixes under `<folder>`, so `pilot list helpers` finds a fixture's npm (an nvm or Volta one), never the Mac's.
        if let tools = ProcessInfo.processInfo.environment["PILOT_SANDBOX_TOOLS"] { InstallCheck.standIn = ("\(tools)/home", tools) }
        // PILOT_SANDBOX_WEBAPPS=<folder>: the web apps the verbs list, stamp, rebuild and remove, and the folder Remove's list
        // (`pilot list removable`) and Uninstall's read for ~/Applications, never ~/Applications itself; remove trashes only
        // what is in it, into the run's throwaway Trash; unset,
        // a fresh folder of this run's, so no sandbox verb ever stamps there. Stamped from PILOT_SANDBOX_WEBAPP_TEMPLATE, else
        // the PilotWebApp this run built, signed ad hoc with no icon fetched; a rebuild quits nothing running on the Mac.
        let env = ProcessInfo.processInfo.environment
        AppCollectionStores.webAppsStandIn = (
            folder: URL(filePath: env["PILOT_SANDBOX_WEBAPPS"] ?? NSTemporaryDirectory() + "pilot-sandbox-webapps-\(UUID().uuidString)",
                        directoryHint: .isDirectory),
            template: env["PILOT_SANDBOX_WEBAPP_TEMPLATE"].map { URL(filePath: $0) }
                ?? Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appending(path: "PilotWebApp"))
        // Before the verbs: registering reads Engine.shared, which is weak.
        let engine = Engine()
        // PILOT_SANDBOX_CLEAN=<folder> (W89): Clean's stand-in Mac: `<folder>/mo` as Mole, run with `<folder>/home` as its
        // home, whose `.config/mole/clean-list.txt` is the file list read; `pilot clean <id>…` moves into FileOps' throwaway
        // Trash in this run's folder, never ~/.Trash. Without it the host runs the Mac's own Mole, so leave clean alone.
        // Its finished preview's tip is printed, never shown, and its button never pressed.
        if let clean = ProcessInfo.processInfo.environment["PILOT_SANDBOX_CLEAN"] {
            CleanModule.standIn = ("\(clean)/mo", "\(clean)/home")
            CleanModule.showTip = { text, action in print("TIP shows: \(text) [\(action.title)]") }
        }
        // PILOT_SANDBOX_DMG=<folder> (spec dmg-install): DMG install's stand-in Mac: `<folder>/Downloads` watched,
        // `<folder>/Applications` the install target, `<folder>/mnt` the mounts, `running.json` the running apps and
        // `verdict.json` codesign's and spctl's verdict for the apps it names. Without it DMG install refuses here.
        // Its watch starts as the launch starts it, by the switch and the mode. A person's open is a scratch image attached on a
        // mount point in `<folder>/mnt` not named `pilot-…`: the host posts its mount, as macOS would, on a centre of its own,
        // so no real mount of the Mac's ever reaches the watch.
        if let dmg = ProcessInfo.processInfo.environment["PILOT_SANDBOX_DMG"] {
            DMGInstall.standIn = URL(filePath: dmg, directoryHint: .isDirectory)
            // Its tips are printed, never shown, and their buttons never pressed.
            DMGInstallSwitch.showTip = { text, action, _ in print("TIP shows: \(text) [\(action.title)]"); fflush(stdout) }
            let notices = NotificationCenter()
            DMGInstallSwitch.mountNotices = notices
            DMGInstallSwitch.shared.start()
            Task { @MainActor in
                let mnt = DMGInstall.mounts
                var posted: Set<String> = []
                while true {
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: mnt.path(percentEncoded: false))) ?? []
                    let mounted = Set(names.filter { !$0.hasPrefix(DMGInstall.ownMountPrefix) }.map { mnt.appending(path: $0).path(percentEncoded: false) }
                        .filter(DMGInstall.isMountPoint))
                    for path in mounted.subtracting(posted) {
                        notices.post(name: NSWorkspace.didMountNotification, object: NSWorkspace.shared,
                                                                   userInfo: [NSWorkspace.volumeURLUserInfoKey: URL(filePath: path, directoryHint: .isDirectory)])
                    }
                    posted = mounted
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
        }
        // PILOT_SANDBOX_FOLDER_ART=<url>: GitHub's stand-in for the folder designs' full-size art (FolderArt), a folder URL
        // (file: or http:); without it a test run fetches none. PILOT_SANDBOX_FOLDERS_APPLY=<design id>:<folder>: the host
        // dresses that folder as Pilot does for the settings window's Apply (page-press folders-apply), downloading the art
        // first, and prints `FOLDERS <outcome>`; the folder is the run's own, never one of the Mac's. PILOT_SANDBOX_FOLLOW
        // (below) then reports theme packs applied, for the folders that follow the theme.
        if let art = ProcessInfo.processInfo.environment["PILOT_SANDBOX_FOLDER_ART"] { FolderArt.standIn = URL(string: art) }
        if let apply = ProcessInfo.processInfo.environment["PILOT_SANDBOX_FOLDERS_APPLY"]?.split(separator: ":", maxSplits: 1).map(String.init),
           apply.count == 2, let choice = FolderDesigns.Choice(word: "design:\(apply[0])") {
            let outcome = await FolderDesigns.apply(choice, to: [URL(filePath: apply[1], directoryHint: .isDirectory)])
            print("FOLDERS \(String(decoding: try JSONEncoder().encode(JSONValue.object(outcome.fields)), as: UTF8.self))")
            fflush(stdout)
            // PILOT_SANDBOX_FOLLOW=<pack id>,…: then each of the repo's theme packs in turn ("restore" for none) is reported
            // applied as a theme press's commit reports it (Look.packChanged), so a folder that follows the theme is dressed
            // again (folder-ideas T6); `FOLLOW <pack> <Pilot's stamp on the folder>` once each has settled. No theme is applied.
            for id in ProcessInfo.processInfo.environment["PILOT_SANDBOX_FOLLOW"]?.split(separator: ",").map(String.init) ?? [] {
                let manifest = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Packaging/ThemePacks/\(id)/manifest.json")
                SharedLook.reportPack(id == "restore" ? nil : try ThemePack.decode(Data(contentsOf: manifest)))
                try? await Task.sleep(for: .seconds(3))
                let path = apply[1], size = getxattr(path, "dev.banozz.pilot.folder-design", nil, 0, 0, 0)
                var stamp = Data(count: max(size, 0))
                _ = stamp.withUnsafeMutableBytes { getxattr(path, "dev.banozz.pilot.folder-design", $0.baseAddress, size, 0, 0) }
                print("FOLLOW \(id) \(String(decoding: stamp, as: UTF8.self))")
                fflush(stdout)
            }
        }
        // PILOT_SANDBOX_SECURE=1: a password field holds secure input (no app named), so `status --part problems` shows
        // what the dropdown offers there.
        if ProcessInfo.processInfo.environment["PILOT_SANDBOX_SECURE"] == "1" { engine.secureInput.seed(active: true) }
        // PILOT_SANDBOX_OBSERVERS=1: the window observers start and stop with what reads them (Engine.wantsObservers) though
        // the Engine never launched, and ask no app anything (EngineObservers.standIn), so `starts` shows their `running`.
        if ProcessInfo.processInfo.environment["PILOT_SANDBOX_OBSERVERS"] == "1" {
            engine.observers.standIn()
            engine.syncObservers()
        }
        // PILOT_SANDBOX_TILER_FOCUSED=<workspace>, with PILOT_SANDBOX_TILER: the stand-in answers with that workspace focused
        // (its event stream ends at once), so the settings process's Home and Workspaces show a running tiler; the occupied
        // workspaces come from the stand-in's windows. A `focused` file in its folder is the workspace switched to since.
        if let first = ProcessInfo.processInfo.environment["PILOT_SANDBOX_TILER_FOCUSED"] {
            let screens = ProcessInfo.processInfo.environment["PILOT_SANDBOX_DOCK"].map { URL(filePath: $0).appending(path: "screens.json") }
            let switched = ProcessInfo.processInfo.environment["PILOT_SANDBOX_TILER"].map { URL(filePath: $0).appending(path: "focused") }
            // Again whenever a start (Tiling's switch) ends the stand-in's stream, which clears it.
            Task { @MainActor in
                var main = first, shown: [AeroMonitorWorkspace] = []
                while true {
                    let focused = switched.flatMap { try? String(contentsOf: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? first
                    if engine.observers.tiler.focused != focused {
                        engine.observers.tiler.seed(focused: focused, occupied: [])
                        await engine.observers.tiler.refreshOccupied()
                    }
                    // Each monitor and its workspace: screens.json says the others'; one worked on there leaves the main one's.
                    let others = screens.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([[String: String]].self, from: $0) } ?? []
                    if !others.contains(where: { $0["workspace"] == focused }) { main = focused }
                    let rows = [["name": engine.dock.screen() ?? "", "workspace": main]] + others
                    let now = rows.enumerated().compactMap { i, row in
                        try? JSONDecoder().decode(AeroMonitorWorkspace.self, from: JSONSerialization.data(withJSONObject: [
                            "monitor-id": i + 1, "monitor-name": row["name"] ?? "", "workspace": row["workspace"] ?? "",
                        ] as [String: Any]))
                    }
                    if now != shown {
                        shown = now
                        engine.dock.see(now)
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
        // PILOT_SANDBOX_NOW=<ISO 8601 time>: the placeholders' clock ({date +7d} in `pilot list snippets`' preview), else now.
        // PILOT_SANDBOX_SELECTION=<text>: the selection {selection} reads, never the front app's (launcher-best T6).
        if let at = ProcessInfo.processInfo.environment["PILOT_SANDBOX_NOW"] {
            guard let now = try? Date(at, strategy: .iso8601) else { throw CocoaError(.formatting) }
            PlaceholderReads.now = { now }
        }
        if let selection = ProcessInfo.processInfo.environment["PILOT_SANDBOX_SELECTION"] { PlaceholderReads.selectionStandIn = selection }
        // PILOT_SANDBOX_DOCK=<folder>: a fake macOS Dock (DockFixture); without it every dock switch refuses, and the dock never draws.
        DockFixture.install(ProcessInfo.processInfo.environment["PILOT_SANDBOX_DOCK"], on: engine.dock)
        // PILOT_SANDBOX_BINDS=<file>: a copy of a bind file as this run's bind file, loaded again so the engine's load (and
        // its migrations) runs on it; the given file is only read.
        if let file = ProcessInfo.processInfo.environment["PILOT_SANDBOX_BINDS"] {
            try Data(contentsOf: URL(filePath: file)).write(to: engine.binds.fileURL)
            engine.binds.load()
        }
        // PILOT_SANDBOX_ONBOARDING=<step>[:<pick>] (pilot-ui-redesign T12): onboarding as a run cut off at <step> left it,
        // its saved resume point taken through the launch's own path and its model started, with no window; a pick (easy,
        // complex, scratch) is Keys' pick and its Continue, as a press makes them, Key binds and Keys' ticks written
        // (off-until-onboarding T5). `status --part onboarding` then reads it. Its Set up runs on SandboxSetup.
        if let seed = ProcessInfo.processInfo.environment["PILOT_SANDBOX_ONBOARDING"] {
            let words = seed.split(separator: ":").map(String.init), defaults = UserDefaults.pilot()
            defaults.set(true, forKey: OnboardingWindow.unfinishedKey)
            defaults.set(words[0], forKey: OnboardingWindow.stepKey)
            _ = OnboardingWindow.opensAtLaunch(defaults)
            let model = OnboardingModel(setup: OnboardingSetup(system: SandboxSetup(), defaults: defaults))
            model.start(engine)
            print("ONBOARDING resumed at \(model.step.rawValue), keys \(model.setup.keys?.rawValue ?? "none")")
            if words.count > 1 {
                model.setup.keys = try #require(Onboarding.Keys(rawValue: words[1]), "no preset \(words[1])")
                await model.useKeys().value
                print("ONBOARDING picked \(words[1]), now at \(model.step.rawValue)")
            }
            // PILOT_SANDBOX_SETUP=<item>,… (off-until-onboarding T5): Set up's Pick by hand ticks those and runs them, as
            // its press does, before the host serves. Only items SandboxSetup has a stand-in for; Stills' Screen Recording
            // ask is printed, never asked. A `<socket>.undo-setup` file then undoes the whole run, as each group's Undo does.
            if let picks = ProcessInfo.processInfo.environment["PILOT_SANDBOX_SETUP"] {
                let items = try picks.split(separator: ",").map { word in
                    let item = try #require(SetupItem(rawValue: String(word)), "no Set up item \(word)")
                    try #require(SandboxSetup.standIns.contains(item), "the sandbox has no stand-in for \(word)")
                    return item
                }
                ShelfPictures.shared.ask = { print("SETUP would ask Screen Recording, not asked"); fflush(stdout) }
                model.setup.load()
                for item in items { model.setup.set(item, true) }
                model.setup.start(Array(model.setup.picked))
                try await Self.settled(model.setup, "ran")
            }
            fflush(stdout)
            Self.onboarding = model
        }
        // PILOT_SANDBOX_ALLOW=1 answers every Allow yes and prints its question, so a gated verb runs on the throwaway stores
        // without a prompt on Sven's screen (P49's publish, against a local bare remote).
        if ProcessInfo.processInfo.environment["PILOT_SANDBOX_ALLOW"] == "1" {
            AllowPrompt.gate.decider = { ask, _ in
                print("ALLOW asked: \(ask.text)")
                if let message = ask.message { print("ALLOW shows:\n\(AllowPromptView.message(message))\nALLOW shows end") }
                fflush(stdout)
                return true
            }
        }
        // PILOT_SANDBOX_ALLOW_HOLD=<path> holds each Allow up as a prompt would, so a client can change files while it is up:
        // the nth question is printed and written to <path>.asked.<n>, and answered yes once <path>.go.<n> exists, or no
        // after 50 s.
        if let held = ProcessInfo.processInfo.environment["PILOT_SANDBOX_ALLOW_HOLD"] {
            let asked = Counter()
            AllowPrompt.gate.decider = { ask, _ in
                asked.n += 1
                let n = asked.n
                print("ALLOW asked: \(ask.text)"); fflush(stdout)
                try? Data(ask.text.utf8).write(to: URL(filePath: "\(held).asked.\(n)"))
                for _ in 0..<250 {
                    if FileManager.default.fileExists(atPath: "\(held).go.\(n)") { return true }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                return false
            }
        }
        // PILOT_SANDBOX_NOTIFICATIONS=<folder>: Notification Center's tree as a file there, read through the real reader and
        // feed; the live source is never made in a test run, so nothing on the Mac is observed or moved.
        if let folder = ProcessInfo.processInfo.environment["PILOT_SANDBOX_NOTIFICATIONS"] { NotificationFixture.install(folder) }
        // PILOT_SANDBOX_SPACES=<file.json>: the window server's Spaces layout as a file in CGSCopyManagedDisplaySpaces' shape,
        // read at each ask, so `pilot list top-bar-screens` shows which screens' bars a fullscreen Space hides. A changed file
        // posts the workspace's activeSpaceDidChange, as a Space change does, so `pilot dock`'s covered follows it.
        if let file = ProcessInfo.processInfo.environment["PILOT_SANDBOX_SPACES"] {
            DisplaySpaces.layout = {
                (try? Data(contentsOf: URL(filePath: file))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
            }
            let changed = { (try? FileManager.default.attributesOfItem(atPath: file)[.modificationDate]) as? Date }
            Task { @MainActor in
                var seen = changed()
                while true {
                    try? await Task.sleep(for: .milliseconds(200))
                    let now = changed()
                    guard now != seen else { continue }
                    seen = now
                    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
                }
            }
        }
        // A test run's bundle has no Pilot Info.plist: the app's, so `status --part update` names the feed a bundle would, or
        // PILOT_SANDBOX_INFO's, a built bundle's Contents/Info.plist, to read the route that build takes.
        let info = ProcessInfo.processInfo.environment["PILOT_SANDBOX_INFO"].map { URL(filePath: $0) }
            ?? URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Packaging/Info.plist")
        // That build's catalogue branch too (a test build's PilotCatalogueBranch), so `ext catalogue` reads what it reads.
        if ProcessInfo.processInfo.environment["PILOT_SANDBOX_INFO"] != nil {
            ExtensionCatalogue.branch = ExtensionCatalogue.branch(info: NSDictionary(contentsOf: info) as? [String: Any])
        }
        // The notes in this run's throwaway folder, never Sven's Documents › Pilot Notes, which a fresh Engine's nil setting
        // names; PILOT_SANDBOX_NOTES=<file.md> copies that note in first, so `pilot list notes` lists it.
        let notes = PilotFolder.support.appending(path: "Sandbox Notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        if let file = ProcessInfo.processInfo.environment["PILOT_SANDBOX_NOTES"].map({ URL(filePath: $0) }) {
            let copy = notes.appending(path: file.lastPathComponent)
            try FileManager.default.copyItem(at: file, to: copy)
            try FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: copy.path)
        }
        engine.settings.notesFolder = notes.path
        print("notes folder: \(notes.path)")
        fflush(stdout)
        let status = ControlStatus()
        status.updates = PilotUpdates(info: NSDictionary(contentsOf: info) as? [String: Any])
        // PILOT_SANDBOX_CLIPS=<file>: a throwaway clipboard history in this run's folder, one text copy a line (`\n` for a new
        // line in it), oldest first, timed as the app times them (P65), so `pilot clip list` reads it. A line starting `@old `
        // was copied an hour ago with no timer, as a row from before the timers or from while the switch was off. Other lines
        // may start `@app=<bundle id> ` and `@at=<ISO 8601 time> ` (P64's "hex from figma", "link from monday"); a colour
        // literal is a colour copy, as capture reads it. Its watcher
        // reads a pasteboard of its own, never the Mac's, so only the expiry runs: a due secret is deleted from the file.
        var clipWatcher: ClipboardWatcher?, clipBoard: NSPasteboard?
        if let file = ProcessInfo.processInfo.environment["PILOT_SANDBOX_CLIPS"] {
            let lines = try String(contentsOf: URL(filePath: file), encoding: .utf8).split(whereSeparator: \.isNewline)
                .map { $0.replacingOccurrences(of: "\\n", with: "\n") }
            let path = PilotFolder.support.appending(path: "clipboard.sqlite")
            let store = try ClipboardStore(path: path)
            let old = lines.filter { $0.hasPrefix("@old ") }, new = lines.filter { !$0.hasPrefix("@old ") }
            for (index, line) in old.enumerated() {
                try store.add(.plainText(String(line.dropFirst(5)), sourceApp: "dev.banozz.pilot.sandbox"),
                              at: Date().addingTimeInterval(-3600 + Double(index - old.count) / 1000))
            }
            try store.setSecretLifetime(ClipboardHistory.shared.settings.secretLifetime)
            let copies = new.enumerated().map { index, line in
                var text = Substring(line), app = "dev.banozz.pilot.sandbox", at = Date().addingTimeInterval(Double(index - new.count) / 1000)
                var image: String?
                while let space = text.firstIndex(of: " ") {
                    let field = text[..<space]
                    if field.hasPrefix("@image=") { image = String(field.dropFirst("@image=".count)) }
                    else if field.hasPrefix("@app=") { app = String(field.dropFirst("@app=".count)) }
                    else if field.hasPrefix("@at=") { at = (try? Date(String(field.dropFirst("@at=".count)), strategy: .iso8601)) ?? at }
                    else { break }
                    text = text[space...].dropFirst()
                }
                if let image, let png = FileManager.default.contents(atPath: image) {
                    return (ClipItem(kind: .image, text: "", contents: [["public.png": png]], sourceApp: app), at)
                }
                var item = ClipItem.plainText(String(text), sourceApp: app)
                if ClipboardCapture.colourValue(item.text) != nil { item.kind = .colour }
                return (item, at)
            }
            for (item, at) in copies.sorted(by: { $0.1 < $1.1 }) { try store.add(item, at: at) }
            ClipboardHistory.shared.useStore(store)
            let board = NSPasteboard(name: NSPasteboard.Name("dev.banozz.pilot.sandbox.\(UUID().uuidString)"))
            clipWatcher = ClipboardWatcher(pasteboard: board, store: store, sourceApp: { nil })
            clipWatcher?.start()
            clipBoard = board
            print("clipboard seeded: \(lines.count) copies, \(try store.recent().filter { $0.expiresAt != nil }.count) timed, at \(path.path)")
            fflush(stdout)
        }
        defer { clipWatcher?.stop(); clipBoard?.releaseGlobally() }
        // PILOT_SANDBOX_CLIPPANEL=<file>: the clipboard panel's openers (its binds, the launcher's row, `pilot run
        // apps.clipboard`) draw nothing; each opening is a line in that file, "shown, <n> rows" or the tip that refused it.
        if let file = ProcessInfo.processInfo.environment["PILOT_SANDBOX_CLIPPANEL"].map({ URL(filePath: $0) }) {
            ClipboardHistory.shared.offscreen = { line in
                print("CLIPPANEL \(line)"); fflush(stdout)
                let old = (try? Data(contentsOf: file)) ?? Data()
                try? (old + Data((line + "\n").utf8)).write(to: file)
            }
        }
        // PILOT_SANDBOX_PASTE=<folder>, with PILOT_SANDBOX_CLIPS (and PILOT_SANDBOX_ALLOW=1): `pilot clip paste --app <app>`
        // writes the run's own pasteboard, brings nothing to the front and posts no key. Each Cmd+V instead reads that
        // pasteboard as Ghostty reads one (its file URLs' paths, space-separated, else its text) and appends a line to
        // `<folder>/pasted.jsonl`: the app, the first item's types and what a terminal would paste. A terminal's images go
        // in `<folder>/images` (TerminalPaste). A line `@image=<png path> ` seeds an image copy (an `@image=` line
        // still needs a word after it).
        let clipboard = ClipboardTools()
        if let folder = ProcessInfo.processInfo.environment["PILOT_SANDBOX_PASTE"].map({ URL(filePath: $0, directoryHint: .isDirectory) }),
           let clipBoard {
            var front = ""
            clipboard.pasteboard = clipBoard
            clipboard.front = { app in front = app }
            // `--app` as a bundle id: a terminal is one of Open with's terminals, as the panel reads the app in front.
            clipboard.terminal = { AppRolePicks.candidates(.terminal).contains(front) ? folder.appending(path: "images") : nil }
            clipboard.post = {
                let urls = (clipBoard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
                let pasted = urls.isEmpty ? clipBoard.string(forType: .string) ?? "" : urls.map(\.path).joined(separator: " ")
                let line: [String: Any] = ["app": front, "types": clipBoard.pasteboardItems?.first?.types.map(\.rawValue) ?? [], "pasted": pasted]
                guard let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return }
                let log = folder.appending(path: "pasted.jsonl")
                if let handle = try? FileHandle(forWritingTo: log) {
                    handle.seekToEndOfFile(); handle.write(data + Data("\n".utf8)); try? handle.close()
                } else { try? (data + Data("\n".utf8)).write(to: log) }
            }
        }
        // A test run's bundle has no Resources: `pilot ext new` makes its folder from the repo's templates, as the app does from its own.
        let extensions = ExtensionTools()
        extensions.readsBackPasswords = keychain != nil
        extensions.templates = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Packaging/ext-template").standardizedFileURL
        // And no skills: `pilot guide` reads the repo's, at each ask, so an edited skill is what the next guide answers.
        let skills = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Packaging/skills").standardizedFileURL
        let guides: @Sendable @MainActor () -> [AISkill] = {
            AISkills.load { try? String(contentsOf: skills.appending(path: "\($0)/SKILL.md"), encoding: .utf8) }
        }
        let served = ControlSocket(path: path, verbs: ControlSocket.registered(status: status, clipboard: clipboard,
                                                                              extensions: extensions, guides: guides))
        #expect(served.start())
        defer { served.stop() }
        try Data().write(to: hold)
        let deadline = Date.now.addingTimeInterval(600)
        // PILOT_SANDBOX_EXTBAR=1: the extensions' bar items listed as the app's loop lists them (an unlaunched Engine runs
        // none), read again while none is listed, so ones installed with `pilot ext install` show in `pilot list
        // bar-extensions`; once one is, no more rounds, so no bar command runs on an item placed after.
        let listsBar = ProcessInfo.processInfo.environment["PILOT_SANDBOX_EXTBAR"] == "1"
        // A `<socket>.close-editors` file closes every capture editor, as Cancel would, and goes: `pilot clip markup` can
        // then be shown opening a copy's editor again (Q240).
        let closeEditors = path.appendingPathExtension("close-editors").path(percentEncoded: false)
        let undoSetup = path.appendingPathExtension("undo-setup").path(percentEncoded: false)
        // A `<socket>.stall` file holding seconds blocks the main thread that long; a `<socket>.spike` file holding megabytes
        // takes and touches that much memory for 8 s, past a tick of the checks. Each goes once read: the forced hang and
        // spike `pilot status --part problems` then shows (setup-overhaul T40). A `<socket>.draw-stall` file holding seconds
        // blocks that long inside the run loop's next beforeWaiting callout, at Core Animation's commit order, where layout
        // and drawing run; a `<socket>.after-commit-stall` file blocks inside Pilot's own AfterCommit, added after the checks.
        let stall = path.appendingPathExtension("stall").path(percentEncoded: false), spike = path.appendingPathExtension("spike").path(percentEncoded: false)
        let drawStall = path.appendingPathExtension("draw-stall").path(percentEncoded: false)
        let afterCommitStall = path.appendingPathExtension("after-commit-stall").path(percentEncoded: false)
        func take(_ file: String) -> Double? {
            guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return nil }
            try? FileManager.default.removeItem(atPath: file)
            return Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        while FileManager.default.fileExists(atPath: hold.path(percentEncoded: false)) && Date.now < deadline {
            if FileManager.default.fileExists(atPath: closeEditors) { CaptureEditor.closeAll(); try? FileManager.default.removeItem(atPath: closeEditors) }
            if FileManager.default.fileExists(atPath: undoSetup), let setup = Self.onboarding?.setup {
                try? FileManager.default.removeItem(atPath: undoSetup)
                for group in SetupGroup.allCases { setup.undo(setup.undoable(group)) }
                try await Self.settled(setup, "undone")
            }
            if let seconds = take(stall) { print("stall: \(seconds) s on the main thread"); fflush(stdout); usleep(useconds_t(seconds * 1_000_000)) }
            if let seconds = take(drawStall) {
                let commitOrder = 2_000_000
                let once = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, commitOrder) { _, _ in
                    print("draw-stall: \(seconds) s inside beforeWaiting at order \(commitOrder)"); fflush(stdout)
                    usleep(useconds_t(seconds * 1_000_000))
                }
                CFRunLoopAddObserver(CFRunLoopGetMain(), once, .commonModes)
            }
            if let seconds = take(afterCommitStall) {
                AfterCommit.observe(repeats: false) {
                    print("after-commit-stall: \(seconds) s inside AfterCommit"); fflush(stdout)
                    usleep(useconds_t(seconds * 1_000_000))
                }
            }
            if let megabytes = take(spike) {
                let bytes = Int(megabytes) << 20, memory = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 16_384)
                memory.initializeMemory(as: UInt8.self, repeating: 1, count: bytes)
                print("spike: \(Int(megabytes)) MB held 8 s"); fflush(stdout)
                try await Task.sleep(for: .seconds(8))
                memory.deallocate()
            }
            if listsBar, ExtensionBar.shared.items.isEmpty { await ExtensionBar.shared.round() }
            try await Task.sleep(for: .milliseconds(200))
        }
        withExtendedLifetime(engine) {}
    }
}

/// The sandbox's Allow hold's question count.
@MainActor private final class Counter { var n = 0 }

extension SandboxHost {
    /// Waits for Set up's run or undo to settle (its switches' writes are async), at most 5 s, and prints each state.
    static func settled(_ setup: OnboardingSetup, _ what: String) async throws {
        for _ in 0..<100 where setup.isLive { try await Task.sleep(for: .milliseconds(50)) }
        let states = SetupItem.allCases.compactMap { item in setup.ledger[item].map { "\(item.rawValue) \($0.state.words)" } }
        print("SETUP \(what): \(states.joined(separator: ", "))")
        fflush(stdout)
    }
}

/// Set up's Mac in the sandbox (off-until-onboarding T5): a feature switch goes through the app's own settings, on this
/// run's stores; launch at login, the pilot command, downloads and Terminal runs are only printed, never made.
@MainActor
private final class SandboxSetup: SetupSystem {
    /// What PILOT_SANDBOX_SETUP may pick: each acts on nothing outside this run's stores here (the dock needs
    /// PILOT_SANDBOX_DOCK's fake, or its switch refuses). No menu bar, cursor, wallpaper or tiler: the sandbox has no
    /// stand-in for those, and no helper or download.
    static let standIns: Set<SetupItem> = [.launcher, .clipboard, .dock, .shelfPictures, .notesKey, .launchAtLogin, .command]

    var picks: AppRolePicks { .shared }
    private var loginOn = false, linked = false
    /// The app's own settings path, on this run's stores.
    private let live = LiveSetupSystem()

    private func say(_ line: String) { print("SETUP mac: \(line)"); fflush(stdout) }
    func installed(_ item: SetupItem) -> Bool { false }
    func download(_ item: SetupItem) -> SpeechModel.State { .absent }
    var speechPick: String? { nil }
    var hasSpeechModel: Bool { false }
    func startDownloads(dictation: Bool, voices: Bool) { say("downloads dictation \(dictation), voices \(voices)") }
    func removeDownload(_ item: SetupItem, pick: String?) { say("remove download \(item.rawValue)") }
    var launchesAtLogin: Bool { loginOn }
    func launchAtLogin(_ on: Bool) -> String? { say("launch at login \(on ? "on" : "off")"); loginOn = on; return nil }
    var commandLinked: Bool { linked }
    func linkCommand(_ on: Bool) -> String? { say("pilot command \(on ? "link" : "unlink")"); linked = on; return nil }
    var statusPath: String { PilotFolder.support.appending(path: "setup-run.txt").path(percentEncoded: false) }
    func readStatus() -> String? { nil }
    func runScript(_ script: String, title: String) -> String? { say("terminal \(title), not run"); return "the sandbox runs no Terminal" }
    func runInTerminal(_ command: String, title: String, onSuccess: String) { say("terminal \(title): \(command), not run") }
    func setting(_ key: String) -> JSONValue? { live.setting(key) }
    func set(_ key: String, _ value: JSONValue) async -> String? { await live.set(key, value) }
}

extension SharedLook {
    /// PILOT_SANDBOX_FOLLOW's report of a theme pack applied. The sandbox host runs alone under its own filter, so no
    /// other suite draws on Look.shared meanwhile; the call sits here for LookIsolationTests.
    @MainActor static func reportPack(_ pack: ThemePack?) { Look.shared.packChanged(pack) }
}
