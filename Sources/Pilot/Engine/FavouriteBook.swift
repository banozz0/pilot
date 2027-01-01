import Foundation
import Observation
import OSLog
import PilotCore

private let favouriteLog = Logger(subsystem: "dev.banozz.pilot", category: "favourites")

/// The menu's favourites (Cmd+K, card agent-bo-95422968) and his order, by frecency key, read once and saved on every
/// change; the menu reads them as it opens. Cmd+K, `pilot add favourites` and the Launcher page each change one row, so none
/// saves over another: in the settings process the book saves nothing and sends that one change as the command (`mainApp`).
/// A file that does not decode loads as none and is never saved over: a change says so.
@MainActor
@Observable
final class FavouriteBook {
    static let shared = FavouriteBook(store: .standard, mainApp: MainApp.route) { PilotMenu.shared.take($0) }

    private(set) var favourites: Favourites
    var rows: Set<String> { favourites.rows }
    /// Moves on with each save the main app made, here or told by StoreSync: the page reads the names again.
    private(set) var saves = 0

    @ObservationIgnored private let store: FavouritesStore
    @ObservationIgnored private let readable: Bool
    /// The settings process's: where a change goes in place of the file.
    @ObservationIgnored private let mainApp: MainApp.Send?
    /// Told after each change saved here: an open launcher takes it at once.
    @ObservationIgnored private let changed: (Favourites) -> Void

    static let unreadable = "Pilot can't read favourites.json, so it won't save over it. Fix or move that file first."
    static let orderUnreadable = "Pilot can't read favourites-order.json, so it won't save over it. Fix or move that file first."

    init(store: FavouritesStore, mainApp: MainApp.Send? = nil, changed: @escaping (Favourites) -> Void = { _ in }) {
        self.store = store
        self.mainApp = mainApp
        self.changed = changed
        do {
            favourites = try store.load()
            readable = true
        } catch {
            favouriteLog.error("favourites: \(store.url.path, privacy: .public) unreadable, \(String(describing: error), privacy: .public)")
            favourites = []
            readable = false
        }
    }

    /// The files again, after the main app wrote them (StoreSync); ones that do not read change nothing.
    func reload() {
        guard let read = try? store.load() else { return }
        if read != favourites { favourites = read }
        saves += 1
    }

    /// Makes `row` a favourite or not; nil when done or nothing changed, else the line saying why not.
    @discardableResult func set(_ row: String, _ on: Bool) -> String? {
        change(on ? ("add", ["favourites", "--row", row]) : ("remove", ["favourites", "--", row])) { $0.set(row, on) }
    }

    /// Puts `row` before `next`, last with none, among the favourites as they are listed (`shown`).
    @discardableResult func move(_ row: String, before next: String?, shown: [String]) -> String? {
        guard favourites.orderReads else { return Self.orderUnreadable }
        return change(("add", ["favourites", "--row", row, "--before", next ?? Self.end])) { $0.move(row, before: next, shown: shown) }
    }

    /// `--before`'s word for the last place.
    static let end = "end"

    private func change(_ command: (verb: String, args: [String]), _ edit: (inout Favourites) -> Void) -> String? {
        guard readable else { return Self.unreadable }
        var now = favourites
        edit(&now)
        guard now != favourites else { return nil }
        if let mainApp { mainApp(command.verb, command.args) } else {
            do { try store.save(now, over: favourites) } catch {
                favouriteLog.error("favourites: not saved, \(error.localizedDescription, privacy: .public)")
                return "Pilot could not save favourites.json: \(error.localizedDescription)"
            }
        }
        favourites = now
        if mainApp == nil {
            saves += 1
            changed(now)
        }
        return nil
    }
}
