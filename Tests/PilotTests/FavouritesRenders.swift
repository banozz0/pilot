#if DEBUG
import AppKit
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// Launcher › More's Favourites, each drawn alone so no window opens: the card, the popup with his rows, Add, and with none.
/// `CFFIXED_USER_HOME=<tmp> PILOT_RENDER_DIR=<tmp> swift test --filter FavouritesRenders`
extension SharedLook {
@MainActor
@Suite("Favourites renders")
struct FavouritesRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment

    @Test("The Favourites card and its popup", .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil))
    func render() throws {
        let (look, dir) = try LookRenders.setUp()
        defer { LookRenders.resetShared() }
        let engine = try HomeRenders.engine()
        let folder = FileManager.default.temporaryDirectory.appending(path: "pilot-render-favourites-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let told = [("app:com.apple.Notes", "Notes"), ("file:/Applications", "Applications"), ("action:system.darkMode", "Toggle dark mode"), ("branch:update", "Update"),
                    ("app:com.apple.Safari", "Safari"), ("file:/Library", "Library"), ("app:com.apple.mail", "Mail"), ("app:com.apple.iCal", "Calendar"),
                    ("app:com.apple.Maps", "Maps"), ("app:com.apple.Music", "Music")].map { FavouriteRow(key: $0.0, title: $0.1, listed: true) }
        let gone = FavouriteRow(key: "file:/Volumes/Drive/Films", title: "Films", listed: false)
        func list(_ rows: [FavouriteRow]) -> FavouriteList {
            let book = FavouriteBook(store: FavouritesStore(url: folder.appending(path: "\(UUID().uuidString)/favourites.json")))
            for row in rows { book.set(row.key, true) }
            if let last = rows.last { book.move(last.key, before: nil, shown: rows.map(\.key)) }
            return FavouriteList(book: book, told: rows, found: told)
        }
        for theme in ["tokyo-night", "porcelain"] {
            look.themeID = theme
            LookRenders.mirror(look, spot: nil)
            func shot(_ name: String, _ view: some View) throws {
                try writeRender(view.environment(engine).styled(.page(.menu), look: look).pilotTheme(look: look).background(Theme.background),
                                to: dir.appendingPathComponent("favourites-\(name)-\(theme).png"), wait: 0.8)
            }
            try shot("card", FavouritesCard(list: list(Array(told.prefix(4)))).frame(width: 620).padding(20))
            try shot("list", FavouritesPopup(list: list(told + [gone])).pilotSheet())
            try shot("add", FavouritesPopup(list: list(Array(told.prefix(3))), adding: true).pilotSheet())
            try shot("none", FavouritesPopup(list: list([])).pilotSheet())
        }
    }
}
}
#endif
