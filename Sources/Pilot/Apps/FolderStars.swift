import Foundation
import Observation
import PilotCore

/// Starred folder designs (folder-ideas T2, Sven 2026-12-19): a star puts a design first, in Files › Folders' grid under
/// Starred in every tab and in the menu's picker under Starred; ⌘S there stars or unstars the row. Kept by design id in
/// the order starred, in Pilot's defaults; the settings process sends its list whole as `value:folders.starred`, as Look's
/// theme favourites go. A star on a design Pilot no longer has is skipped when read; removing one of Your designs drops it.
@Observable @MainActor
final class FolderStars {
    static let shared = FolderStars()
    static let key = "folders.starred"

    private(set) var ids: [String] { didSet { defaults.set(ids, forKey: Self.key) } }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored var mainValue = MainApp.valueRoute

    init(defaults: UserDefaults = .pilot()) {
        self.defaults = defaults
        ids = defaults.stringArray(forKey: Self.key) ?? []
    }

    func contains(_ id: String) -> Bool { ids.contains(id) }

    /// Stars `id`, or takes its star off; true when it is starred after.
    @discardableResult func toggle(_ id: String) -> Bool {
        if let at = ids.firstIndex(of: id) { ids.remove(at: at) } else { ids.append(id) }
        send()
        return contains(id)
    }

    /// A design gone (one of Your designs removed) takes its star with it.
    func forget(_ id: String) {
        guard contains(id) else { return }
        ids.removeAll { $0 == id }
        send()
    }

    /// The main app's: the settings process's list.
    func adopt(_ data: Data) throws { ids = try JSONDecoder().decode([String].self, from: data) }

    /// The starred ones among `designs`, in the order starred.
    func starred(_ designs: [FolderDesign]) -> [FolderDesign] { ids.compactMap { id in designs.first { $0.id == id } } }

    private func send() {
        if let mainValue, let data = try? JSONEncoder().encode(ids) { mainValue(Self.key, data) }
    }
}
