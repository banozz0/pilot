#if DEBUG
import AppKit
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// The top bar's Other apps chevron as Sven clicks it: the real item in the bar's own hidden window, a click sent as the
/// window server sends one, the panel on a fake presenter, so nothing shows.
@MainActor
@Suite("Other apps chevron", .serialized)
struct OtherAppsChevronTests {
    /// The slot as TopBarSlotView draws it: one TopBarMenuApps whose one-button flag follows the store's style, so a style
    /// change keeps the view (and its state) as the bar does.
    struct Slot: View {
        let apps: MenuApps
        let store: BarItemsStore
        var body: some View {
            TopBarMenuApps(apps: apps, store: store, oneButton: store.settings.entry(.otherApps).style == .oneButton)
                .environment(\.inTopBar, true)
        }
    }

    @Test("After One button and back to Drop grid, a click on the chevron and Hyper K still open the panel (Sven on build 3938)")
    func afterOneButton() async throws {
        let fake = BarPanelTests.FakePresenter()
        OtherAppsPanelController.panel = BarPanel(presenter: fake)
        defer { OtherAppsPanelController.panel = BarPanel.shared }
        let apps = MenuApps(reader: MenuAppsTests.FakeExtras(), ownPid: 13, watchLaunches: { _ in NSObject() },
                            readCapturing: { MenuApps.Capturing(mic: false, camera: false) }, watchCapture: { _ in [] })
        await apps.refresh()
        let store = BarItemsStore(defaults: try MenuBarStatusItemsTests.defaults()) { [:] }
        store.settings.set(.otherApps, style: .grid)
        let panel = PanelTestSupport.bar(HStack { Slot(apps: apps, store: store) }.frame(width: 300, height: 30), size: CGSize(width: 300, height: 30))
        defer { panel.close() }
        store.settings.set(.otherApps, style: .oneButton)
        PanelTestSupport.pump()
        store.settings.set(.otherApps, style: .grid)
        PanelTestSupport.pump()
        // Nothing kept and no mic or camera in use: the chevron alone, in the middle of the bar.
        PanelTestSupport.click(panel, at: CGPoint(x: 150, y: 15))
        #expect(OtherAppsPanelController.isOpen, "the click opened nothing: \(fake.presented)")
        OtherAppsPanelController.close()
        OtherAppsPanelController.toggleFromKey()
        #expect(OtherAppsPanelController.isOpen, "Hyper K opened nothing: \(fake.presented)")
        OtherAppsPanelController.close()
    }

    @Test("A right-click on an app's icon in the bar offers its menu and Move back to Other apps, in every style, on a second display and with several items (Sven, 2026-12-27)", arguments: [BarStyle.list, .oneButton])
    func moveBackFromTheBar(style: BarStyle) async throws {
        // Bitdefender with one item, Stats with two, each hosted by MenuBarAgent, so a press is the fake's alone. Bundles
        // every Mac has, so each draws its icon.
        let fake = MenuAppsTests.FakeExtras()
        let shield = MenuItemHandle("shield" as NSString)
        fake.apps = [MenuExtrasApp(pid: 10, name: "Bitdefender", bundleId: "com.apple.TextEdit"), MenuExtrasApp(pid: 11, name: "Stats", bundleId: "com.apple.finder"),
                     MenuExtrasApp(pid: 14, name: "MenuBarAgent", bundleId: MenuApps.menuBarAgent)]
        fake.trees = [:]
        fake.agentItems = [10: [MenuExtrasRaw(title: nil, description: "Shield", help: nil, handle: shield)],
                           11: ["CPU", "RAM"].map { MenuExtrasRaw(title: nil, description: $0, help: nil, handle: MenuItemHandle($0 as NSString)) }]
        let apps = MenuApps(reader: fake, ownPid: 13, watchLaunches: { _ in NSObject() },
                            readCapturing: { MenuApps.Capturing(mic: false, camera: false) }, watchCapture: { _ in [] })
        await apps.refresh()
        let store = BarItemsStore(defaults: try MenuBarStatusItemsTests.defaults()) { [:] }
        store.settings.set(.otherApps, style: style)
        store.settings.keep("com.apple.TextEdit")
        store.settings.keep("com.apple.finder")

        var menu: [(title: String, run: () -> Void)] = []
        let shown = OtherAppsActions.present
        OtherAppsActions.present = { rows, _ in menu = rows.compactMap { if case .pick(let title, _, _, let run) = $0 { (title, run) } else { nil } } }
        defer { OtherAppsActions.present = shown }
        let size = CGSize(width: 300, height: 30)
        let screens = (0..<2).map { _ in PanelTestSupport.bar(HStack { Slot(apps: apps, store: store) }.frame(width: 300, height: 30), size: size) }
        defer { screens.forEach { $0.close() } }

        #expect(Self.icons(screens[0]).count == 2 && Self.icons(screens[1]).count == 2)
        PanelTestSupport.click(screens[1], at: try #require(Self.icons(screens[1]).last), right: true)
        #expect(menu.map(\.title) == ["CPU", "RAM", "Move back to Other apps"])
        PanelTestSupport.click(screens[1], at: try #require(Self.icons(screens[1]).first), right: true)
        #expect(menu.map(\.title) == ["Open Bitdefender’s menu", "Move back to Other apps"])
        #expect(fake.pressed.isEmpty, "the right-click pressed the app's own item")
        try #require(menu.last).run()
        PanelTestSupport.pump()
        #expect(store.settings.entry(.otherApps).keptApps == ["com.apple.finder"])
        #expect(Self.icons(screens[0]).count == 1 && Self.icons(screens[1]).count == 1)
    }

    /// The middle of each icon in `bar` that takes a right-click, left to right: the apps kept beside the chevron.
    static func icons(_ bar: NSPanel) -> [CGPoint] {
        func anchors(_ view: NSView) -> [ScreenAnchor.AnchorView] {
            ((view as? ScreenAnchor.AnchorView).map { [$0] } ?? []) + view.subviews.flatMap(anchors)
        }
        let middles = (bar.contentView.map(anchors) ?? []).filter { $0.rightClick != nil }.map { $0.convert($0.bounds, to: nil) }.map { CGPoint(x: $0.midX, y: $0.midY) }
        return Set(middles.map(\.x)).sorted().compactMap { x in middles.first { $0.x == x } }
    }
}
#endif
