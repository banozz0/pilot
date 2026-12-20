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
}
#endif
