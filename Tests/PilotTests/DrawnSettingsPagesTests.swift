import AppKit
import PilotCore
import Testing
@testable import Pilot

/// What the drawn settings pages share (DrawnPageView), on the Launcher page.
extension SharedLook {
    @MainActor @Suite("Drawn settings pages") struct DrawnSettingsPagesTests {
        @Test("A link to a card stays on it as what is above grows, until the page is scrolled or used")
        func landsAndStays() async throws {
            let look = Look.shared, home = LauncherHome.shared, was = (look.launcherLook, home.groups)
            defer { (look.launcherLook, home.groups) = was }
            look.launcherLook = .hub
            home.groups = ["apps": []]
            let view = DrawnLauncherView(engine: try HomeRenders.engine(), model: AppWindowModel(defaults: MenuRootSettingsTests.defaults()),
                                         settings: MenuRootSettings(defaults: MenuRootSettingsTests.defaults()), style: StyleTokens.of(look.style, theme: look.theme))
            view.frame = CGRect(x: 0, y: 0, width: 780, height: 560)
            var top: CGFloat { view.scroll.contentView.bounds.minY }
            func card() throws -> CGFloat { try #require(view.frame(of: .launcherLook)).minY }
            /// Other groups, until the page has heard of them (DrawnReads says it in a Task) and the card has moved.
            func stands(_ groups: [String]) async throws {
                let was = try card()
                home.groups = Dictionary(uniqueKeysWithValues: groups.map { ($0, []) })
                for _ in 0..<200 where try card() == was {
                    try await Task.sleep(for: .milliseconds(10))
                    view.layoutSubtreeIfNeeded()
                }
                try #require(try card() != was)
            }
            view.landing = BlockLanding(place: .launcherLook) {}
            view.layoutSubtreeIfNeeded()
            let first = try card()
            #expect(top == first)
            try await stands(["Suggestions", "apps", "actions"])
            #expect(try card() > first && top == card())
            view.scroll.contentView.scroll(to: .zero)
            try await stands(["apps"])
            #expect(top == 0)
            view.landing = BlockLanding(place: .launcherLook) {}
            view.layoutSubtreeIfNeeded()
            let again = try card()
            #expect(top == again)
            view.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                             characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 125)))
            try await stands(["Suggestions", "apps", "actions"])
            #expect(top == again)
        }
    }
}
