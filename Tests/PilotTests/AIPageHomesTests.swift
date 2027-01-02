import PilotCore
import Testing
@testable import Pilot

/// An AI setting must be found where it is: on Setup, or in its account's popup.
extension SharedLook {
@MainActor @Suite("Where AI's settings are")
struct AIPageHomesTests {
    @Test("A search for an AI setting opens Setup, and an account's setting its popup")
    func ai() {
        let schema = SettingsSchema(), kept = ControlVerbs.aiStore
        defer { ControlVerbs.aiStore = kept }
        schema.registerAI(AISettings(defaults: MenuRootSettingsTests.defaults(), keys: AISettingsTests.FakeKeys(), http: AISettingsTests.NoNetwork()))
        schema.registerSelection(SelectionTools(defaults: MenuRootSettingsTests.defaults()))
        let places = schema.sorted.map { AppPlace.named($0.page) }
        #expect(places.allSatisfy { $0?.page == .ai && ($0?.section == .aiSetup || $0?.section?.frontTab == .aiSetup) })
        #expect(schema.sorted.filter { AISetupPage.account(of: $0.key) == nil }.map(\.key) == ["ai.answerStyle", "ai.chatReset", "ai.fallback", "ai.provider", SelectionPill.skipKey])
        #expect((try? schema.on("ai").count) == schema.sorted.count)
    }
}
}
