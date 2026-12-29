import Foundation
import PilotCore
import Testing
@testable import Pilot

/// The settings process's copy of the main app's settings (SettingsSeed): a page's change must read back from it, as that
/// is how SettingsForwarder sees it and sends it on (Sven, 2026-12-28: "topbar isnt changing when i change it from settings").
@MainActor
@Suite("The settings window's copy of the settings")
struct SettingsSeedTests {
    /// A suite never written before, as each settings process's is, filled from the main app's `domain`.
    private func seeded(_ domain: [String: Any]) throws -> (UserDefaults, remove: () -> Void) {
        let name = URL.temporaryDirectory.appending(path: "pilot-seed-\(UUID().uuidString)").path(percentEncoded: false)
        let suite = try #require(UserDefaults(suiteName: name))
        SettingsSeed.fill(suite, name: name, with: domain)
        return (suite, { suite.removePersistentDomain(forName: name); try? FileManager.default.removeItem(atPath: name + ".plist") })
    }

    @Test("Every bar layout picked in the settings window reads back from its copy, so it reaches the bar")
    func barLayoutReadsBack() throws {
        var saved = BarSettings.defaults
        saved.choose(BarPreset.threeIslands.configuration)
        let (suite, remove) = try seeded([BarItemsStore.key: JSONEncoder().encode(saved), BarItemsStore.markAloneKey: true,
                                          BarItemsStore.extensionsApartKey: true, BarItemsStore.geometryDefaultsKey: true])
        defer { remove() }
        let store = BarItemsStore(defaults: suite, statsPrefs: { [:] }, extensionOrder: { [] })
        func sent() throws -> BarSettings { try JSONDecoder().decode(BarSettings.self, from: #require(suite.data(forKey: BarItemsStore.key))) }
        #expect(try sent().preset?.preset == .threeIslands)
        for id in [BarPreset.fullStrip] + BarPreset.allCases.map(\.rawValue) {
            try store.choosePreset(id)
            #expect(try sent() == store.settings, "\(id) never left the settings window")
            for attached in [true, false] {
                try store.setAttached(attached)
                #expect(try sent() == store.settings, "\(id), attached \(attached), never left the settings window")
            }
        }
    }

    @Test("A setting changed after the fill reads back, whatever its type; the others keep the main app's values")
    func changesReadBack() throws {
        let (suite, remove) = try seeded(["launchAtLogin": false, "bar.background": "solid", "dock.settings": Data([1]), "kept": 7])
        defer { remove() }
        #expect(suite.integer(forKey: "kept") == 7 && !suite.bool(forKey: "launchAtLogin"))
        suite.set(true, forKey: "launchAtLogin")
        suite.set("glass", forKey: "bar.background")
        suite.set(Data([2]), forKey: "dock.settings")
        #expect(suite.bool(forKey: "launchAtLogin"))
        #expect(suite.string(forKey: "bar.background") == "glass")
        #expect(suite.data(forKey: "dock.settings") == Data([2]))
        #expect(suite.integer(forKey: "kept") == 7)
    }
}
