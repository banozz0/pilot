import Testing
@testable import PilotCore

@Suite("The page that lets Pilot see keys")
struct AccessPageTests {
    @Test("Each macOS has the name its System Settings shows, and only 27.3 on gives steps in place of the drag",
          arguments: [(15, 6, AccessPage.accessibility), (26, 4, .accessibility), (27, 0, .deviceControl), (27, 2, .deviceControl),
                      (27, 3, .protectionOverride), (27, 10, .protectionOverride), (28, 0, .protectionOverride)])
    func byVersion(major: Int, minor: Int, page: AccessPage) {
        #expect(AccessPage(major: major, minor: minor) == page)
        #expect(page.takesDrag == page.steps.isEmpty && page.takesDrag == (page != .protectionOverride))
    }

    @Test("A search finds the page and Pilot's Permissions by every name it has had", arguments: AccessPage.allCases)
    func search(page: AccessPage) {
        #expect(SettingsSearch.panes(page.name).contains { $0.title == AccessPage.current.name && $0.id.hasSuffix("Privacy_Accessibility") })
        #expect(AppPlace.search(page.name).contains(AppPlace(.permissions)))
    }
}
