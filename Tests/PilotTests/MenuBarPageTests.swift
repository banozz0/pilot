import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

extension SharedLook {
/// Nothing the Menu bar page held is lost on the drawn one: each item has its tile, its plus and minus work, and a search for
/// a setting lands on it.
@MainActor
@Suite("Menu bar page")
struct MenuBarPageTests {
    @Test("Every item has a tile, pressed on and off the bar, and every setting a search finds has its place")
    func nothingLost() async throws {
        testApp()
        let engine = Engine(), store = BarItemsStore.shared, kept = store.settings
        defer { store.settings = kept }
        let window = hosted(MenuBarPage(model: AppWindowModel(), placement: .topBar).environment(engine).environment(\.pageShown, true)
            .styled(.window, look: .shared).pilotTheme(look: .shared).frame(width: 1400, height: 1200))
        defer { window.close() }
        await DockRenders.settled(window, 0.6)
        let view = try #require(DockRenders.find(MenuBarPageView.self, in: window.contentView))
        func items() throws -> DrawnPanel { try #require(DockRenders.all(DrawnPanel.self, in: window.contentView!).first { $0.name == "Items" }) }
        for kind in BarKind.allCases where kind != .extensions && (kind != .pill || PillFeature.released) {
            #expect(try items().sheet.spots.contains { $0.id == "tile \(kind.title)" }, "\(kind.title) has no tile")
        }
        for kind in [BarKind.capture, .network] {
            let was = store.settings.onStrip(.kind(kind), placement: .topBar)
            for on in [!was, was] {
                try #require(items().sheet.spots.first { $0.id == "sign \(kind.title)" }).act()
                await DockRenders.settled(window, 0.2)
                #expect(store.settings.onStrip(.kind(kind), placement: .topBar) == on)
            }
        }
        for key in ["bar.preset", "bar.placement", "bar.background", "bar.colour", "bar.itemColours", "notifications"] {
            #expect(view.rows[key]?.isEmpty == false, "\(key) has no place")
        }
        for (key, kind) in [("bar.clockStyle", BarKind.clock), ("bar.clockZone", .clock), (MenuBarPageState.itemKey + "cpu", .cpu)] {
            _ = store.settings.drop(.kind(kind), on: .top(.right, index: .max), placement: .topBar)
            view.state.picked = nil
            view.ringed = key
            await DockRenders.settled(window, 0.3)
            #expect(view.state.picked?.item == .kind(kind), "\(key) did not pick \(kind.title)")
        }
    }
}
}
