import Foundation
import Testing
@testable import Pilot

/// Stars have two writers: the menu's ⌘S in the main app and Files › Folder designs in the settings process, whose list is the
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

    @Test("Two stars put on right after each other in the settings window both arrive")
    func quickStarsBothArrive() async throws {
        let main = FolderStars(defaults: .pilot()), window = FolderStars(defaults: .pilot()), real = StoreSync.writer
        defer { StoreSync.writer = real }
        StoreSync.writer = { request in
            if let data = Data(base64Encoded: request.args[1]) { try? main.adopt(data) }
            return nil
        }
        main.mainValue = nil
        window.mainValue = MainApp.change
        window.toggle("lagoon")
        window.toggle("mint")
        await StoreSync.drain()
        #expect(main.ids == ["lagoon", "mint"])
    }
}
