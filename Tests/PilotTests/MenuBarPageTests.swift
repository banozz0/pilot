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
        for (key, kind) in [("bar.clockStyle", BarKind.clock), ("bar.clockZone", .clock), (MenuBarPageState.itemKey + BarTrayItem.kind(.cpu).rawValue, .cpu)] {
            _ = store.settings.drop(.kind(kind), on: .top(.right, index: .max), placement: .topBar)
            view.state.picked = nil
            view.ringed = key
            await DockRenders.settled(window, 0.3)
            #expect(view.state.picked?.item == .kind(kind), "\(key) did not pick \(kind.title)")
        }
    }

    /// The page on `placement` with `change` made to its items, which are put back after.
    private func opened(_ placement: BarPlacement, _ change: @MainActor (inout BarSettings) -> Void, _ check: @MainActor (MenuBarPageView, MenuBarStage) async throws -> Void) async throws {
        testApp()
        let store = BarItemsStore.shared, kept = store.settings
        defer { store.settings = kept }
        change(&store.settings)
        let window = hosted(MenuBarPage(model: AppWindowModel(), placement: placement).environment(Engine()).environment(\.pageShown, true)
            .styled(.window, look: .shared).pilotTheme(look: .shared).frame(width: 1400, height: 1200))
        defer { window.close() }
        await DockRenders.settled(window, 0.6)
        try await check(try #require(DockRenders.find(MenuBarPageView.self, in: window.contentView)), try #require(DockRenders.find(MenuBarStage.self, in: window.contentView)))
    }
    private func spot(_ panel: String, _ id: String, in view: NSView) -> DrawnSpot? {
        DockRenders.all(DrawnPanel.self, in: view).first { $0.name == panel }?.sheet.spots.first { $0.id == id }
    }

    @Test("Pressing the preset already on keeps its sizes")
    func chosenPresetKeepsItsSizes() async throws {
        var wide = BarPreset.pills.configuration
        wide.spacing += 5
        try await opened(.topBar) { $0.choose(wide) } _: { view, _ in
            try #require(spot("Look", "Preset Pills", in: view)).act()
            #expect(view.state.settings.preset?.spacing == wide.spacing)
        }
    }

    @Test("An item let go on the picked group's card joins the group")
    func groupCardTakesADrop() async throws {
        try await opened(.topBar) { $0.group(.cpu); $0.group(.memory) } _: { view, stage in
            let slot = view.state.slots(.top).first { $0.isGroup }, group = try #require(slot)
            let free = BarKind.allCases.first { $0.groupable && !$0.pinned && !group.kinds.contains($0) }, kind = try #require(free)
            view.state.picked = .init(item: group.item, bar: .top)
            await DockRenders.settled(view.window!, 0.4)
            let card = try #require(stage.subviews.last { $0 is NSHostingView<AnyView> }), at = card.convert(CGPoint(x: card.bounds.midX, y: card.bounds.midY), to: nil)
            let drag = try #require(spot("Items", "tile \(kind.title)", in: view)?.drag)
            drag.began(at)
            await DockRenders.settled(view.window!, 0.2)
            drag.moved(at)
            drag.ended(at)
            #expect(view.state.slots(.top).first(where: \.isGroup)?.kinds.contains(kind) == true, "\(kind.title) is not in the group")
        }
    }

    @Test("A divider in the macOS menu bar can be pressed, and an item's right click moves it")
    func dividerAndMoves() async throws {
        try await opened(.both) { _ = $0.drop(.kind(.divider), on: .menu(index: 1), placement: .both) } _: { view, _ in
            let divider = try #require(spot("Your bar", "\(MenuBarPageState.Pick(item: .kind(.divider), bar: .menu))", in: view))
            #expect(divider.rect.width >= 10)
            #expect(divider.menu?().map(\.title).prefix(2) == ["Move left", "Move right"])
            divider.act()
            await DockRenders.settled(view.window!, 0.3)
            let off = try #require(spot("Your bar", "off \(MenuBarPageState.Pick(item: .kind(.divider), bar: .menu))", in: view))
            for slot in view.state.slots(.menu) where slot.item != .kind(.divider) {
                let next = spot("Your bar", "\(MenuBarPageState.Pick(item: slot.item, bar: .menu))", in: view)
                #expect(next.map { off.rect.intersects($0.rect.insetBy(dx: 4, dy: 0)) } != true, "the minus takes a press from \(slot.item.rawValue)")
            }
            off.act()
            #expect(!view.state.slots(.menu).contains { $0.item == .kind(.divider) })
        }
    }

    @Test("A search finds an extension's item and lands on it")
    func searchFindsExtensions() async throws {
        let bar = ExtensionBar.shared, kept = bar.fields
        defer { bar.adopt(kept) }
        bar.adopt(["items": .string(#"[{"id":"zebra","title":"Zebra count","hasPage":false}]"#)])
        let hit = try #require(SearchHits("zebra", engine: Engine(), schema: SettingsSchema()).rows.first { $0.title == "Zebra count" })
        guard case .setting(let key, let place) = hit.target else { Issue.record("it opens no item"); return }
        #expect(place.page == .menuBar)
        try await opened(.topBar) { $0.toggle(extension: "zebra", in: .topBar) } _: { view, _ in
            view.ringed = key
            await DockRenders.settled(view.window!, 0.3)
            #expect(view.state.picked?.item == .extension("zebra"))
        }
    }

    /// A page that counts the links it landed on.
    private final class Landings: DrawnPageView {
        var count = 0
        override func frame(of place: AppSection) -> CGRect? { CGRect(x: 0, y: 0, width: 10, height: 10) }
        override func arrived(at place: AppSection) { count += 1 }
    }

    @Test("A link lands once, though SwiftUI hands it over again before the window lets go of it")
    func aLinkLandsOnce() async {
        testApp()
        let view = Landings(engine: Engine(), model: AppWindowModel(), style: StyleTokens.of(Look.shared.style, theme: Look.shared.theme)), link = BlockLanding(place: .notifications) {}
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        for (landing, count) in [(link, 1), (link, 1), (nil, 1), (link, 2)] as [(BlockLanding?, Int)] {
            view.landing = landing
            await DockRenders.settled(window, 0.2)
            #expect(view.count == count)
        }
    }
}
}
