import Foundation
import Observation
import PilotCore

/// The optional abilities added (PilotCore's Abilities.optional; Sven 2026-10-10, abilities ship minimal): a string list
/// in Pilot's settings, so an id a later build drops is only a stale string. Its own store, as MenuRootSettings is.
@Observable @MainActor
final class AbilitySettings {
    static let shared = AbilitySettings()

    private(set) var added: Set<String> { didSet { defaults.set(added.sorted(), forKey: Self.addedKey) } }
    @ObservationIgnored private let defaults: UserDefaults
    /// The settings process's: an Add or Remove goes to the main app as `pilot add|remove abilities` (MainApp.route).
    @ObservationIgnored var mainApp = MainApp.route
    @ObservationIgnored private var found: [InstallCheck: (has: Bool, at: Date)] = [:]
    static let addedKey = "abilities.added"

    init(defaults: UserDefaults = .pilot()) {
        self.defaults = defaults
        added = Set(defaults.stringArray(forKey: Self.addedKey) ?? [])
    }

    /// Once, before the first bind load: a Mac that already ran Pilot (its binds.json is there) keeps every optional
    /// ability it listed, so Sven's own setup loses none; a new Mac starts with none added.
    func seed(existingUser: @autoclosure () -> Bool) {
        guard defaults.object(forKey: Self.addedKey) == nil else { return }
        added = existingUser() ? Set(Abilities.optional.keys) : []
    }

    /// Bitwarden was one switch in Extras in dev builds 4154 and 4155. Off there takes its abilities off the list, as the
    /// switch did, but for one that holds a key, which is listed anyway; once, as the list then names it no more. On the
    /// main app's own store alone, before anything writes the list (SmallToolSettings drops an id it does not know).
    func leaveExtras() {
        guard mainApp == nil, var hidden = defaults.stringArray(forKey: SmallToolSettings.hiddenKey), let at = hidden.firstIndex(of: "bitwarden") else { return }
        hidden.remove(at: at)
        added = added.filter { !Self.bitwarden.contains($0) }
        defaults.set(hidden, forKey: SmallToolSettings.hiddenKey)
    }
    private static let bitwarden: Set = ["apps.bitwardenSearch", "apps.bitwardenGenerator", "apps.bitwardenLock", "apps.bitwardenFill",
                                         "apps.bitwardenForget", "apps.generatePassword"]

    /// The list as the main app holds it, for the settings process's copy.
    func adopt(added ids: some Sequence<String>) {
        let now = Set(ids)
        if now != added { added = now }
    }

    func add(_ id: String) {
        guard added.insert(id).inserted else { return }
        mainApp?("add", ["abilities", "--id", id])
    }
    func remove(_ id: String) {
        guard added.remove(id) != nil else { return }
        mainApp?("remove", ["abilities", id])
    }

    /// Whether the app or file is on this Mac, asked again after 30 s: the menu lists actions on every open, and an app
    /// installed from Install shows up without a relaunch.
    func has(_ need: InstallCheck) -> Bool {
        if let hit = found[need], hit.at.timeIntervalSinceNow > -30 { return hit.has }
        let has = need.isMet(bundleInstalled: AppsModule.isInstalled, fileExists: FileManager.default.fileExists(atPath:))
        found[need] = (has, Date())
        return has
    }
}
