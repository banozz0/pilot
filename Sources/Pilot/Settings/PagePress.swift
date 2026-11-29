import Foundation
import PilotCore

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
            guard let control = words.first else { throw ControlError(.badRequest, "say which control") }
            return try await press(control, Array(words.dropFirst()))
        })
    }

    private static func press(_ control: String, _ words: [String]) async throws(ControlError) -> JSONValue {
        switch (control, words.first) {
        // Update & Clean's Update… and Clean all…: the launcher's branch, whose preview, confirm and run are its own.
        case ("menu", "update"?): PilotMenu.shared.open(branch: .update)
        case ("menu", "clean"?): PilotMenu.shared.open(branch: .clean)
        // Install Mole…: Install's own confirm step in the launcher.
        case ("install-mole", nil): CleanModule.pick(.install)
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
        // Files › Text in images' Clear text index, after its confirm.
        case ("image-text-clear", nil): ImageTextReader.shared.clear()
        // Captures › History's Move to Trash, through the history's own store.
        case ("capture-trash", _):
            let moved = await CaptureHistoryStore.shared.trash(words.map { URL(filePath: $0) })
            return .object(["moved": .number(Double(moved))])
        // Files › Folders: dress, reset, and Your designs' add and remove.
        case ("folders-apply", let choice?):
            guard let picked = folderChoice(choice) else { throw ControlError(.badValue, "no design \(choice)") }
            return outcome(await FolderDesigns.apply(picked, to: words.dropFirst().map { URL(filePath: $0) }))
        case ("folders-reset", _): return outcome(await FolderDesigns.reset(words.map { URL(filePath: $0) }))
        case ("folders-add", _):
            let added = await Task.detached(priority: .userInitiated) { YourFolderDesigns.standard.add(words.map { URL(filePath: $0) }) }.value
            return .object(["added": .array(added.map { .string($0.file.path(percentEncoded: false)) })])
        case ("folders-remove", let id?): await Task.detached(priority: .userInitiated) { YourFolderDesigns.standard.remove(id) }.value
        default: throw ControlError(.badValue, "no page press \(([control] + words).joined(separator: " "))")
        }
        return control == "terminal" ? terminalState : .object(["pressed": .string(control)])
    }

    /// The terminal row's state as Pilot holds it: its download's, then whether the pack is on this Mac.
    private static var terminalState: JSONValue {
        let state: String = switch ExtrasDownloads.shared.terminal {
        case .downloading(let share)?: "downloading:\(share)"
        case .preparing?: "preparing"
        case .failed(let why)?: "failed:\(why)"
        case .ready?, .absent?, nil: TerminalPack.isInstalled() ? "ready" : "absent"
        }
        return .object(["state": .string(state)])
    }

    /// A design as the settings process names it: `design:<id>`, `yours:<file>` or `own:<file>`.
    private static func folderChoice(_ word: String) -> FolderDesigns.Choice? {
        let parts = word.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "design": return FolderDesign.all.first { $0.id == parts[1] }.map { .design($0) }
        case "yours": return YourFolderDesigns.standard.list().first { $0.file.path(percentEncoded: false) == parts[1] }.map { .yours($0.design, $0.file) }
        case "own": return .own(URL(filePath: parts[1]))
        default: return nil
        }
    }

    private static func outcome(_ outcome: FolderDesigns.Outcome) -> JSONValue {
        .object(["done": .array(outcome.done.map { .string($0.path(percentEncoded: false)) }),
                 "left": .array(outcome.left.map { .array([.string($0.0.path(percentEncoded: false)), .string($0.1)]) })])
    }
}
