import Foundation
import Testing
@testable import PilotCore

struct ObsidianThemeTests {
    /// Obsidian takes a changed snippet by itself; only the theme that turns the snippet on in a vault needs it opened again.
    @Test func onlyAVaultsFirstThemeAsksForAReopen() throws {
        func plan(_ settings: String, removing: Bool = false) throws -> [ThemeMutation] {
            let bytes = Data(settings.utf8), on = try ThemeDigest.encoded(ObsidianThemeAdapter.element)
            let selector = ThemeSelector.jsonMembership(path: ObsidianThemeAdapter.membershipPath, element: ObsidianThemeAdapter.element, removeEmptyContainer: false)
            return [ThemeMutation(target: ThemeSnapshot(root: "/vault", path: ".obsidian/appearance.json", resolved: "/vault/.obsidian/appearance.json",
                                                         anchor: "/vault", inode: nil, mode: 0o644, bytes: bytes),
                                  selector: selector, before: try ThemeRegions.owned(selector, in: bytes), after: removing ? nil : on, replacement: nil)]
        }
        let first = try plan(#"{"enabledCssSnippets":["mine"]}"#), next = try plan(#"{"enabledCssSnippets":["mine","pilot-theme"]}"#)
        #expect(ObsidianThemeAdapter.followUp(first, root: "/vault")?.contains("open it again once") == true)
        #expect(ObsidianThemeAdapter.followUp(first, root: "/other") == nil)
        #expect(ObsidianThemeAdapter.followUp(next, root: "/vault") == nil)
        #expect(ObsidianThemeAdapter.followUp(try plan(#"{"enabledCssSnippets":["pilot-theme"]}"#, removing: true), root: "/vault") == nil)
    }
}
