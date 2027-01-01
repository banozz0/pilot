import PilotCore
import SwiftUI

/// Launcher (C3, Sven 2026-10-10, design Wa6fPGPUhV2VcmJ4vGXZQ5; titled Menu until the page map, Sven 2026-10-17):
/// everything Hyper+Space shows, on one page with its tabs. Your menu is the launcher itself, its rows the setting (DrawnLauncherPage);
/// Abilities every ability Pilot has (AbilitiesList, story 155), with Folders and Passwords (story 160) under the
/// abilities they configure since the page map. More holds the favourites (FavouritesCard), Translate's pair (TranslateBlock), Aliases and quicklinks as
/// one card; and how apps show (Sven's notes on build 19).
struct MenuPage: View {
    /// None offscreen without one: Translate's block needs the engine's settings.
    @Environment(Engine.self) private var engine: Engine?
    let section: AppSection?
    /// The window's search, which Abilities filters by.
    var search = ""
    /// The row whose alias editor Aliases opens (the menu's Set alias…); `tookAlias` clears it as Aliases opens it. A
    /// value and a closure, not a binding: a binding is a dynamic property, and one made again with the window's part
    /// runs the page again whatever `==` says (topbar-search, after page-switch-4's Binds fix).
    var editAlias: Alias? = nil
    var tookAlias: () -> Void = {}
    /// Abilities' Set key: Binds' editor on that action.
    var editBind: (String) -> Void = { _ in }
    /// The books Aliases and Quicklinks edit; a render passes its own.
    var aliases: AliasBook = .shared
    var links: QuicklinkBook = .shared

    /// More's index (simplify-pages T15). A row added to or moved off a block changes its count here.
    static let entries = [
        MoreEntry(id: .favourites, symbol: "star", controls: 1),
        MoreEntry(id: .translate, symbol: "character.bubble", controls: 2),
        MoreEntry(id: .aliases, symbol: "character.textbox", controls: 1, name: AliasesCard.title),
        MoreEntry(id: .appsShowAs, symbol: "square.grid.2x2", controls: 1),
    ]

    var body: some View {
        switch section {
        case .abilities: AbilitiesList(search: search, setKey: editBind)
        // More, or a place on it a render names (the window turns a place into its More).
        case let place? where (place.onMore ?? place) == .menuMore:
            let settings = engine?.settings
            // Translate shows only with the engine's settings.
            KitMore(entries: Self.entries.filter { settings != nil || $0.id != .translate }) {
                FavouritesCard().moreBlock(.favourites)
                if let settings { TranslateBlock(settings: settings).moreBlock(.translate) }
                AliasesCard(aliases: aliases, links: links, asked: Binding(get: { editAlias }, set: { if $0 == nil { tookAlias() } }))
                    .moreBlock(.aliases)
                AppsShowAsBlock(look: .shared)
            }
        default: DrawnLauncherPage()
        }
    }
}

/// Equal on what it shows from (the part, the words, the alias asked for, its books),
/// shown `.equatable()` by the window's part: its closures, made again with the part, never compare equal, so the
/// whole page was built again as its kept part was hidden, shown or put back (topbar-search; page-switch-4's Binds fix).
extension MenuPage: Equatable {
    nonisolated static func == (a: Self, b: Self) -> Bool {
        MainActor.assumeIsolated {
            a.section == b.section && a.search == b.search && a.editAlias == b.editAlias && a.aliases === b.aliases && a.links === b.links
        }
    }
}
