import AppKit
import Foundation
import PilotCore
import Testing
@testable import Pilot

/// Look › Catalogue's card pictures (speed spec T11): a picture still coming when the tab closes is dropped, and a card
/// made small once is kept beside the card on disk, so a revisit decodes no wallpaper. The theme and its card come from
/// the repo's catalogue folder; the cache is the test run's own; nothing reaches GitHub.
@MainActor
@Suite("Theme catalogue model")
struct ThemeCatalogueModelTests {
    nonisolated static let repo = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../..").standardizedFileURL

    static func abyss() throws -> ExtensionCatalogue.Theme {
        try #require(try ExtensionCatalogue.index(Data(contentsOf: repo.appending(path: "catalogue/index.json"))).theme("abyss"))
    }

    @Test("A picture still coming when the tab closes is dropped; asked again, it lands")
    func droppedAfterClose() async throws {
        let theme = try Self.abyss()
        let model = ThemeCatalogueModel()
        let slow: ThemeCatalogueModel.CardLoader = { _, _, _ in
            try? await Task.sleep(for: .milliseconds(150))
            return NSImage(size: NSSize(width: 4, height: 4))
        }
        async let shown: Void = model.picture(for: theme, load: slow)
        try await Task.sleep(for: .milliseconds(30))
        model.close()
        await shown
        #expect(model.card(theme.id).image == nil)
        await model.picture(for: theme, load: slow)
        #expect(model.card(theme.id).image != nil)
    }

    @Test("A card made small once is kept small on disk: made again, it decodes no wallpaper")
    func keptSmall() async throws {
        let theme = try Self.abyss(), file = try #require(theme.picture)
        let folder = ThemeCatalogueModel.cached(theme, file), card = folder.appending(path: file.path)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: card.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.repo.appending(path: "catalogue/themes/abyss/\(file.path)"), to: card)
        // Dated now: the small copy is kept by the file's path, size and date, so a run never finds an earlier run's.
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: card.path)
        func decoded(_ work: () async -> NSImage?) async -> (NSImage?, Int) {
            let before = SpeedCounts.now()["pictures decoded"] ?? 0
            let made = await work()
            return (made, (SpeedCounts.now()["pictures decoded"] ?? 0) - before)
        }
        let (first, once) = await decoded { await ThemeCatalogueModel.loadCard(theme, file, nil) }
        let (again, twice) = await decoded { await ThemeCatalogueModel.loadCard(theme, file, nil) }
        #expect(first != nil && once == 1 && again?.size == first?.size && twice == 0)
    }
}
