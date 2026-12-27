import Foundation
import PilotCore
import Testing

/// The Other apps panel's apps as it lists them.
@Suite("Other apps panel")
struct OtherAppsPanelTests {
    @Test("An app shown in the bar is still in the panel, after the others and found by typing, running or not (Sven, 2026-12-27)")
    func keptAppsStayListed() {
        let apps = ["Bitdefender", "Drata Agent", "Shottr"].enumerated().map { i, name in
            OtherAppsPanel.App(name: name, bundleId: "app.\(i)", order: i, items: [name])
        }
        let listed = OtherAppsPanel.ordered(apps, kept: ["app.0", "app.gone"], sort: .bar, recent: [:])
        #expect(listed.map(\.name) == ["Drata Agent", "Shottr", "Bitdefender", "app.gone"])
        #expect(OtherAppsPanel.filter(listed, "bit").map(\.name) == ["Bitdefender"])
    }
}
