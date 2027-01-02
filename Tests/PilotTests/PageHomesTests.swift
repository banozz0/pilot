import PilotCore
import Testing
@testable import Pilot

/// A setting whose row moved off a page's front must still be found by its `pilot` name.
extension SharedLook {
@MainActor @Suite("Where a page's settings are")
struct PageHomesTests {
    @Test("A search for a Captures setting opens the page, its popup or History")
    func captures() {
        let schema = SettingsSchema()
        schema.registerCaptures(CaptureSettingsStore(defaults: MenuRootSettingsTests.defaults()))
        let places = Dictionary(grouping: schema.sorted) { AppPlace.named($0.page) }
        #expect(places.keys.allSatisfy { $0?.page == .captures })
        let popups = places.keys.compactMap { $0?.section.flatMap(CapturesPageState.Popup.init) }
        #expect(Set(popups) == [.options, .recording, .camera, .talk])
        #expect(Set(places.keys.compactMap { $0?.section }.filter { $0.popupCard == nil }) == [.recording, .captureHistory])
        #expect((try? schema.on("captures").count) == schema.sorted.count)
    }
}
}
