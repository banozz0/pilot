import PilotCore
import Testing
@testable import Pilot

/// A setting whose row moved off a page's front must still be found by its `pilot` name.
extension SharedLook {
@MainActor @Suite("Where a page's settings are")
struct PageHomesTests {
    @Test("Every Captures setting has a home on the page or in one of its popups")
    func captures() {
        let schema = SettingsSchema()
        schema.registerCaptures(CaptureSettingsStore(defaults: MenuRootSettingsTests.defaults()))
        #expect(Set(schema.sorted.map(\.key)) == Set(CapturesPage.homes.keys))
    }
}
}
