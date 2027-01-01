import AppKit
import PilotCore
import PilotTiler

/// The main app's half of the settings process's presses that no other verb makes (settings-process, dead buttons):
/// `page-press <control> [words…]` runs what the control runs in Pilot's own window, Pilot's own surfaces included (the
/// launcher's confirm, Welcome), and answers only the settings process Pilot spawned, whose press in its window is the
/// confirmation, after any confirm the control shows there.
@MainActor
enum PagePress {
    static func registerVerb(_ verbs: ControlVerbs) {
        verbs.register(ControlVerb("page-press", help: "A settings page's press made in the settings process's window, run by Pilot itself; answers only the settings process Pilot spawned.",
                                   usage: "pilot page-press <control> [words…]", flags: []) { call throws(ControlError) in
            guard call.peer?.trusted == true else { throw ControlError(.denied, "page-press answers only the settings process Pilot spawned") }
            let words = call.arguments().positional
            guard let control = words.first, let peer = call.peer?.pid else { throw ControlError(.badRequest, "say which control") }
            // The window's own (recycle, Q470): its process out of use asks for a fresh one, which says when it drew.
            switch (control, words.count) {
            case ("swap", 5):
                guard let window = UInt32(words[3]) else { throw ControlError(.badValue, "swap <page> <tab|-> <window> <frame>") }
                return try await SettingsProcess.shared.swap(from: peer, page: words[1], tab: words[2], window: window, frame: words[4])
            case ("swapped", 1): try SettingsProcess.shared.swapped(by: peer); return .object(["pressed": .string(control)])
            default:
                // The asker ends after this app (SettingsRole.ending), so the quit never ends it (endForQuit).
                if ["quit", "relaunch", "close-for-setup"].contains(control) { SettingsProcess.shared.quitAsker = peer }
                do throws(ControlError) { return try await press(control, Array(words.dropFirst())) } catch {
                    // No quit after all: a later one ends this process with the others.
                    if SettingsProcess.shared.quitAsker == peer { SettingsProcess.shared.quitAsker = nil }
                    throw error
                }
            }
        })
    }

    private static func press(_ control: String, _ words: [String]) async throws(ControlError) -> JSONValue {
        switch (control, words.first) {
        // The launcher, on a branch (`root` for none) and with what is typed in it: Update & Clean's Update… and Clean
        // all…, Abilities' Try on a menu or a typed search. Its rows' runs and confirms are its own.
        case ("menu", let word?):
            let branch = MenuBranch.allCases.first { $0.rawValue == word }
            guard branch != nil || word == "root" else { throw ControlError(.badValue, "no launcher branch \(word)") }
            let typing = words.count > 1 ? words[1] : nil
            if isSandboxHost { FileHandle.standardError.write(Data("launcher: \(word)\(typing.map { " typing \($0)" } ?? "") opens (sandbox host, not drawn)\n".utf8)); break }
            if let typing { PilotMenu.shared.open(typing: typing, in: branch) } else if let branch { PilotMenu.shared.open(branch: branch) } else { PilotMenu.shared.toggle() }
        // A page's Try (Abilities) and an extension command's button, as Pilot's own window runs them: any action Try is
        // offered for (Abilities.canTry, the in-process Try rule, whose noTryPrefixes keep drive., scripts.run: and ext.
        // out), an app, link, workspace, ring or output row included; or a real extension command. Shell stays gated.
        case ("run", let id?):
            guard Abilities.canTry(id) || (id.hasPrefix(Extension.prefix) && Widget.isActionID(id)) else {
                throw ControlError(.denied, "\(id) is not run from a page's press; pilot run asks for it")
            }
            guard let action = Engine.shared?.action(id) else { throw ControlError(.unknownAction, "no action \(id)") }
            // The sandbox host runs only what acts on its own stand-ins (the tiler's), never on the Mac it runs on.
            let standIn = id.hasPrefix("workspaces.") && Engine.shared?.observers.tiler.engine.movesRealWindows == false
            if isSandboxHost, !standIn { FileHandle.standardError.write(Data("page run: \(id) runs (sandbox host, not run)\n".utf8)); break }
            RunCaller.with("settings page") { action.run() }
            return .object(["ran": .string(id)])
        // The AI page in the settings process (Q547): its Send, Stop and New chat run the main app's chat, the one Ask AI
        // shows, whose agent's `pilot` commands ask Allow as they always have; the page draws the `chat` feed. A sandbox
        // host sends nothing to a provider.
        case ("ai-chat", "send"?) where words.count == 2:
            if isSandboxHost { FileHandle.standardError.write(Data("ai chat: a message sent (sandbox host, not sent)\n".utf8)); break }
            AIChatPanel.shared.model.route = AIChatPanel.shared.routeName()
            AIChatPanel.shared.send(words[1])
        case ("ai-chat", "stop"?): AIChatPanel.shared.model.stop()
        case ("ai-chat", "new"?): AIChatPanel.shared.model.clear()
        // AI › Setup's Read my calendar without asking, switched on: as Pilot's own window's switch, which asks nothing.
        case ("calendar-remember", nil):
            CalendarAllow.shared.remembered = true
            return .object(["remembered": .bool(true)])
        // AI › Setup's Install…: Install's own confirm step in the launcher, for the command's Homebrew package.
        case ("ai-install", let word?):
            guard let package = AIProvider(rawValue: word)?.installPackage else { throw ControlError(.badValue, "\(word) installs nothing") }
            InstallModule.pick(package)
        // Desktop › Wallpapers: a picture from Browse all or dropped on a screen, by the screens' numbers; and My folder
        // picked with no theme in use. A sandbox host sets nothing on the Mac it runs on.
        case ("wallpaper-set", let path?):
            let url = URL(filePath: path), screens = words.dropFirst().compactMap(UInt32.init)
            guard path.hasPrefix("/"), WallpaperCycle.isImage(url), FileManager.default.fileExists(atPath: path), !screens.isEmpty else {
                throw ControlError(.badValue, "wallpaper-set <image, full path> <screen id>…")
            }
            if !isSandboxHost { WallpaperSwitch.set(url, on: screens) }
        case ("wallpaper-settle", nil): if !isSandboxHost { WallpaperSwitch.settle() }
        // Install Mole…: Install's own confirm step in the launcher.
        case ("install-mole", nil): CleanModule.pick(.install)
        // System › Sound's Hide and Show on a device, by its keys (HiddenRows).
        case ("hide-row", let word?):
            guard words.count > 2 else { throw ControlError(.badValue, "hide-row <list> on|off <key>…") }
            HiddenRows.shared.set(Array(words.dropFirst(2)), hidden: try ControlVerbs.onOff(words[1], "hide-row"), in: try ControlVerbs.choice(word, "list"))
        // General › Run setup again: Welcome from its first screen.
        case ("setup-again", nil):
            guard let engine = Engine.shared else { throw ControlError(.notReady, "Pilot has not started") }
            OnboardingWindow.again(engine: engine)
        // General › Terminal's Download, Cancel and Remove; `state` is what its row reads while it downloads.
        case ("terminal", "download"?): ExtrasDownloads.shared.fetchTerminal()
        case ("terminal", "cancel"?): ExtrasDownloads.shared.cancelTerminal()
        case ("terminal", "remove"?):
            do { try TerminalDrop.shared.removePack() } catch { throw ControlError(.badValue, error.localizedDescription) }
        case ("terminal", "state"?): break
        // Files › Text in images' Clear text index, after its confirm; Voice › Recent takes' Clear.
        case ("image-text-clear", nil): ImageTextReader.shared.clear()
        case ("takes-clear", nil): DictationTakes.shared.clear()
        // Captures › History's Move to Trash, through the history's own store.
        case ("capture-trash", _):
            let moved = await CaptureHistoryStore.shared.trashed(words.map { URL(filePath: $0) })
            return .object(["moved": .array(moved.map { .string($0.path(percentEncoded: false)) })])
        // Files › Folder designs: dress, reset, and Your designs' add and remove.
        case ("folders-apply", let choice?):
            guard let picked = FolderDesigns.Choice(word: choice) else { throw ControlError(.badValue, "no design \(choice)") }
            return .object(await FolderDesigns.apply(picked, to: words.dropFirst().map { URL(filePath: $0) }).fields)
        case ("folders-reset", _): return .object(await FolderDesigns.reset(words.map { URL(filePath: $0) }).fields)
        case ("folders-add", _):
            let added = await Task.detached(priority: .userInitiated) { YourFolderDesigns.standard.add(words.map { URL(filePath: $0) }) }.value
            return .object(["added": .array(added.map { .string($0.file.path(percentEncoded: false)) })])
        case ("folders-remove", let id?): await Task.detached(priority: .userInitiated) { YourFolderDesigns.standard.remove(id) }.value
        // From a photo's Save (folder-ideas T3): the background design's full art, fetched and checked here, as Apply does.
        case ("folders-art", let id?):
            do throws(FolderArt.Failure) { try await FolderArt.ensure(id) } catch { throw ControlError(.badValue, error.message) }
        // Its window closing gives the front back to the app before it (WindowFocus).
        case ("hand-back", let pid?):
            guard let pid = pid_t(pid) else { throw ControlError(.badValue, "hand-back <pid>") }
            TilerOwnWindows.handingBack(to: pid)
        // A quit of the settings process (Cmd+Q, Quit Pilot, Dock › Quit; Sven, 2026-12-06), sent once its window has sent
        // what changed: all Pilot quits, its children with it. From the run loop after this answer, as SIGTERM's terminate runs (AppDelegate).
        case ("quit", nil):
            if isSandboxHost { FileHandle.standardError.write(Data("quit: Pilot quits (sandbox host, not quit)\n".utf8)); break }
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { NSApp.terminate(nil) }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        // A Quit & Reopen pressed in the settings process (Shelf, Screen Recording), sent the same way: Pilot relaunches
        // itself, so the reopen waits until this process has gone.
        case ("relaunch", _):
            let reason = words.first ?? "Screen Recording"
            if isSandboxHost { FileHandle.standardError.write(Data("relaunch: Pilot quits and opens again for \(reason) (sandbox host, not relaunched)\n".utf8)); break }
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { PermissionDragPanel.relaunch(for: reason) }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        // A setup to take in or put back: Pilot closes for it the same way, or says now that it does not (SetupChange.letGo).
        case ("close-for-setup", nil):
            if isSandboxHost { FileHandle.standardError.write(Data("close-for-setup: Pilot quits and opens again (sandbox host, not relaunched)\n".utf8)); break }
            try SetupChange.letGo(asker: SettingsProcess.shared.quitAsker)
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { SetupChange.reopen() }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        default: throw ControlError(.badValue, "no page press \(([control] + words).joined(separator: " "))")
        }
        return control == "terminal" ? terminalState : .object(["pressed": .string(control)])
    }

    /// The terminal row's state as Pilot holds it: its download's while one runs or failed, else whether the pack is on
    /// this Mac; in `pilot model`'s row shape.
    private static var terminalState: JSONValue {
        let state = ExtrasDownloads.shared.terminal.flatMap { $0 == .ready || $0 == .absent ? nil : $0 }
        return .object((state ?? (TerminalPack.isInstalled() ? .ready : .absent)).fields)
    }
}
