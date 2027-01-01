import Foundation
import Observation
import PilotCore

/// Defaults › File search (N5, Sven 2026-10-09): whether the Files view opens with hidden and system files shown, and
/// the never-index list (FileExclusions), which the file index skips entirely. A changed list stops the running helper,
/// so the next file search walks with it. Its own store, as PilotFolders is, so pages that render without an engine
/// read it.
@Observable @MainActor
final class FileSearchSettings {
    static let shared = FileSearchSettings()

    /// The Files view opens with dot names and bundle insides shown; ⌘⇧. flips it for one menu.
    var showHidden: Bool { didSet { defaults.set(showHidden, forKey: Self.hiddenKey) } }
    /// ⌘X then ⌘V moves files in Finder (FinderCut), the switch of its card on Tools › Extras; on at first.
    var finderCut: Bool {
        didSet {
            defaults.set(finderCut, forKey: Self.finderCutKey)
            FinderCut.switched(finderCut)
        }
    }
    /// The never-index list, as Sven sees it: `~/Library`, `node_modules`.
    private(set) var excluded: [String] {
        didSet {
            defaults.set(excluded, forKey: Self.excludedKey)
            if let mainApp {
                MainApp.send(mainApp, from: oldValue, to: excluded, remove: { ["excluded-folders", $0] }, add: { ["excluded-folders", "--folder", $0] })
            }
            onExcludedChange()
        }
    }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let home: String
    /// Stops the running helper; a test passes its own.
    @ObservationIgnored var onExcludedChange: () -> Void = { FileIndex.shared.restart() }
    /// The settings process's: a folder added or removed goes to the main app as `pilot add|remove excluded-folders`
    /// (MainApp.route), whose index restarts.
    @ObservationIgnored var mainApp = MainApp.route
    private static let hiddenKey = "files.showHidden", excludedKey = "files.excluded"
    static let finderCutKey = "finder.cut"

    init(defaults: UserDefaults = .pilot(), home: String = NSHomeDirectory()) {
        self.defaults = defaults
        self.home = home
        showHidden = defaults.bool(forKey: Self.hiddenKey)
        finderCut = defaults.object(forKey: Self.finderCutKey) as? Bool ?? true
        excluded = defaults.stringArray(forKey: Self.excludedKey) ?? FileExclusions.defaults
    }

    /// Adds a typed folder name or path; why not when it is refused, nil when it was added.
    func add(_ typed: String) -> String? {
        guard let entry = FileExclusions.entry(typed, home: home) else {
            return "Type a folder name, like node_modules, or a folder in your home folder, like ~/Movies."
        }
        guard !excluded.contains(entry) else { return "\(entry) is already left out." }
        excluded.append(entry)
        return nil
    }

    func remove(_ entry: String) { excluded.removeAll { $0 == entry } }

    /// The shipped list again.
    func reset() { if excluded != FileExclusions.defaults { excluded = FileExclusions.defaults } }
}
