import Foundation
import Observation
import PilotCore

/// Starred folder designs (folder-ideas T2, Sven 2026-12-19): a star puts a design first, in Files › Folder designs' grid under
/// Starred in every tab and in the menu's picker under Starred; ⌘S there stars or unstars the row. Kept by design id in
/// the order starred, in Pilot's defaults. The settings process sends each change alone (`value:folders.starred`, an id
/// and on or off), which the main app makes to its own list, so a star the menu added while the window was open stays.
/// The main app tells the window each change to its list. A star on a design Pilot no longer has is skipped when read; removing one of Your designs drops it.
@Observable @MainActor
final class FolderStars {
    static let shared = FolderStars()
    static let key = "folders.starred"
    /// What the menus' action on a design is called: one that puts its star on, one that takes it off.
    static let star = "Star", unstar = "Unstar"

    private(set) var ids: [String] { didSet { defaults.set(ids, forKey: Self.key) } }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored var mainValue = MainApp.changeRoute

    init(defaults: UserDefaults = .pilot()) {
        self.defaults = defaults
        ids = defaults.stringArray(forKey: Self.key) ?? []
    }

    func contains(_ id: String) -> Bool { ids.contains(id) }

    /// One star put on or taken off, as the settings process sends it.
    struct Change: Codable { let id: String, on: Bool }

    /// Stars `id`, or takes its star off; true when it is starred after.
    @discardableResult func toggle(_ id: String) -> Bool {
        let change = Change(id: id, on: !contains(id))
        make(change)
        send(change)
        return change.on
    }

    /// What a menu's Star or Unstar said as it opened.
    func set(_ id: String, _ on: Bool) { if contains(id) != on { toggle(id) } }

    /// A design gone (one of Your designs removed) takes its star with it.
    func forget(_ id: String) {
        guard contains(id) else { return }
        let change = Change(id: id, on: false)
        make(change)
        send(change)
    }

    /// The main app's: one change from the settings process.
    func adopt(_ data: Data) throws { make(try JSONDecoder().decode(Change.self, from: data)) }

    /// The settings window's: the list as the main app holds it.
    func take(_ now: [String]) { ids = now }

    private func make(_ change: Change) {
        if change.on { if !contains(change.id) { ids.append(change.id) } } else { ids.removeAll { $0 == change.id } }
    }

    private func send(_ change: Change) {
        if let mainValue, let data = try? JSONEncoder().encode(change) { mainValue(Self.key, data) }
    }
}
