import Foundation
import Observation
import PilotCore

/// Defaults › Menu (story 152, task N6): the Hyper+Space root's order and hidden branches (MenuRoot), two string lists
/// of branch ids in Pilot's settings, so an id a later build drops is only a stale string; the extra rows switched on
/// (`menu.rootExtras`, Sven 2026-10-20) the same way, their places among the branches in the order. A `menu.pins` left by
/// Build 76's pins is never read.
/// Its own store, as FileSearchSettings is, so pages that render without an engine read it; the menu reads it as it
/// opens, and the Ring menu's Pilot ring reads `root.shownExtras()`.
/// The Bookmarks and History rows (MenuRoot.browserExtras, spec launcher-best T9) are on while BrowserSettings' switches
/// are, their one owner: `root` reads them from there, a switch on Your menu writes them there, and only their places
/// are kept here, forgotten when a switch goes off.
@Observable @MainActor
final class MenuRootSettings {
    static let shared = MenuRootSettings(browsers: .shared)

    var root: MenuRoot {
        get {
            var root = saved
            if let browsers {
                for (id, on) in [("bookmarks", browsers.bookmarks), ("history", browsers.history)] where on { root.extras.insert(id) }
            }
            return root
        }
        set {
            if mainApp != nil { send(MenuRoot.Change(from: root, to: newValue)) }
            if let browsers {
                let bookmarks = newValue.extras.contains("bookmarks"), history = newValue.extras.contains("history")
                if browsers.bookmarks != bookmarks { browsers.bookmarks = bookmarks }
                if browsers.history != history { browsers.history = history }
            }
            var kept = newValue
            kept.extras.subtract(MenuRoot.browserExtras)
            saved = kept
        }
    }
    /// The root as the launcher and the Pilot ring show it, less the rows of small tools switched off; Your menu keeps them.
    var offered: MenuRoot { root.offered(hiding: SmallToolSettings.shared.hidden) }
    private var saved: MenuRoot {
        didSet {
            defaults.set(saved.order, forKey: Self.orderKey)
            defaults.set(saved.hidden.sorted(), forKey: Self.hiddenKey)
            defaults.set(saved.extras.sorted(), forKey: Self.extrasKey)
        }
    }
    static let placesKey = "menu.rootPlaces"
    /// The settings process's: each edit of Your menu's order and hidden branches goes to the main app alone, as the
    /// menu-root verb changes them there too (that verb places only shown branches, and the page moves the extras too);
    /// which extras are on are settings, which the forwarder sends.
    @ObservationIgnored var mainApp = MainApp.changeRoute
    private func send(_ change: MenuRoot.Change?) {
        if let mainApp, let change, let data = try? JSONEncoder().encode(change) { mainApp(Self.placesKey, data) }
    }

    /// Your menu's move, sent as `row`'s own: from the two orders alone one step up looks the same as its neighbour's step down.
    func move(_ row: MenuRoot.Row, to index: Int) {
        let before = root
        var now = before
        now.move(row, to: index)
        if mainApp != nil { send(MenuRoot.Change(from: before, to: now, moved: row)) }
        saved.order = now.order
    }

    /// The main app's: an edit from the settings process, the extras switched on kept.
    func adopt(_ data: Data) throws {
        var root = root
        root.make(try JSONDecoder().decode(MenuRoot.Change.self, from: data))
        // The page keeps its last row by its own list, which may be older.
        if root.shownRows().isEmpty, !self.root.shownRows().isEmpty { throw ControlError(.badValue, "the last row stays") }
        root.extras = saved.extras
        saved = root
    }
    /// The settings window's: the order and the hidden branches as the main app holds them. Which extras are on comes as settings.
    func take(order: [String], hidden: [String]) {
        var now = saved
        (now.order, now.hidden) = (order, Set(hidden))
        saved = now
    }
    /// The browser switches the two browser rows follow; nil (a test's store) lists neither.
    @ObservationIgnored private let browsers: BrowserSettings?
    /// Your fallbacks (spec launcher-best T4): what a search that finds nothing offers, in order (MenuFallbacks ids);
    /// nil is Pilot's own offers.
    var fallbacks: [String]? { didSet { defaults.set(fallbacks, forKey: Self.fallbacksKey) } }
    @ObservationIgnored private let defaults: UserDefaults
    private static let orderKey = "menu.rootOrder", hiddenKey = "menu.rootHidden", extrasKey = "menu.rootExtras", fallbacksKey = "menu.fallbacks"

    init(defaults: UserDefaults = .pilot(), browsers: BrowserSettings? = nil) {
        self.defaults = defaults
        self.browsers = browsers
        saved = MenuRoot(order: defaults.stringArray(forKey: Self.orderKey) ?? [],
                         hidden: Set(defaults.stringArray(forKey: Self.hiddenKey) ?? []),
                         extras: Set(defaults.stringArray(forKey: Self.extrasKey) ?? []).subtracting(MenuRoot.browserExtras))
        fallbacks = defaults.stringArray(forKey: Self.fallbacksKey)
        browsers?.switchedOff = { [weak self] id in self?.saved.show(extra: id, false) }
    }

    /// The fallbacks there are to pick today: Pilot's four, your quicklinks taking words, your scripts asking for them.
    static func fallbackOptions(fills: [String: String] = ScriptCommand.fills(ScriptCommand.find())) -> [MenuFallbacks.Option] {
        MenuFallbacks.options(links: QuicklinkBook.shared.links, fills: fills)
    }

    /// Today's branches in today's order, all shown, the extras switched on after System; stale ids go too. Which extras
    /// are on stays: they have their own switches.
    func reset() {
        saved = MenuRoot(extras: saved.extras)
        send(.reset)
    }
}
