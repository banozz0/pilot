import Foundation
import Testing
@testable import Pilot

/// Stars have two writers: the menu's ⌘S in the main app and Extras › Folder designs in the settings process, whose list is the
/// one it opened with. A star the window sends never drops one the menu added meanwhile (folder-ideas review, 2026-12-20).
@Suite("Folder stars")
@MainActor
struct FolderStarsTests {
    @Test("A star from the settings window keeps the star the menu added while it was open")
    func windowKeepsMenuStar() {
        let main = FolderStars(defaults: .pilot()), window = FolderStars(defaults: .pilot())
        main.mainValue = nil
        window.mainValue = { _, data in try? main.adopt(data) }
        main.toggle("lagoon")
        window.toggle("mint")
        #expect(main.ids == ["lagoon", "mint"])
        window.toggle("mint")
        #expect(main.ids == ["lagoon"])
    }
}
