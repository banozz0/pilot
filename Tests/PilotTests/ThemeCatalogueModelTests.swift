import AppKit
import Foundation
import PilotCore
import Synchronization
import Testing
@testable import Pilot

/// Themes › Catalogue's card pictures (speed spec T11): a picture still coming when the tab closes is dropped, and a card
/// made small once is kept beside the card on disk, so a revisit decodes no wallpaper. A rest on Get (T13): a short one
/// fetches nothing, a leave drops what came, a click waits for files still coming. The theme and its card come from the
/// repo's catalogue folder; the cache is the test run's own; nothing reaches GitHub.
@MainActor
/// One at a time: a theme's rests share one stage on disk.
@Suite("Theme catalogue model", .serialized)
struct ThemeCatalogueModelTests {
    nonisolated static let repo = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../..").standardizedFileURL

    static func abyss() throws -> ExtensionCatalogue.Theme { try theme("abyss") }

    static func theme(_ id: String) throws -> ExtensionCatalogue.Theme {
        try #require(try ExtensionCatalogue.index(Data(contentsOf: repo.appending(path: "catalogue/index.json"))).theme(id))
    }

    @Test("A picture still coming when the tab closes is dropped; asked again, it lands")
    func droppedAfterClose() async throws {
        let theme = try Self.abyss()
        let model = ThemeCatalogueModel()
        let began = Mutex(false), closed = Mutex(false)
        let slow: ThemeCatalogueModel.CardLoader = { _, _, _ in
            began.withLock { $0 = true }
            while !closed.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(5)) }
            return NSImage(size: NSSize(width: 4, height: 4))
        }
        async let shown: Void = model.picture(for: theme, load: slow)
        let asked = try await SystemSamplerTests.wait(seconds: 10) { began.withLock { $0 } }
        model.close()
        closed.withLock { $0 = true }
        await shown
        #expect(asked && model.card(theme.id).image == nil)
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

    /// A rest's fetch as a test's own: counts each, waits `takes`, then leaves one file in the stage.
    final class Fetches: Sendable {
        let count = Mutex(0)
        let takes: Duration
        init(takes: Duration = .zero) { self.takes = takes }
        var fetch: ThemeCatalogueModel.RestFetch {
            { [self] _, stage in
                count.withLock { $0 += 1 }
                try? await Task.sleep(for: takes)
                try? FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: stage.appending(path: "landed").path, contents: Data())
            }
        }
    }

    @Test("A rest shorter than its wait fetches nothing; a longer one stages the files, and a leave drops them")
    func restThenLeave() async throws {
        let theme = try Self.theme("floe"), model = ThemeCatalogueModel(), stage = ThemeCatalogueModel.stage(theme)
        let fetches = Fetches(), fm = FileManager.default
        defer { try? fm.removeItem(at: stage) }
        // The tab's own wait, 300 ms: left at 100.
        model.rest(on: theme, true, fetch: fetches.fetch)
        try await Task.sleep(for: .milliseconds(100))
        model.rest(on: theme, false)
        try await Task.sleep(for: .milliseconds(400))
        let short = fetches.count.withLock { $0 }
        model.rest(on: theme, true, after: .zero, fetch: fetches.fetch)
        try await SystemSamplerTests.wait(seconds: 10) { fm.fileExists(atPath: stage.appending(path: "landed").path) }
        let staged = fm.fileExists(atPath: stage.appending(path: "landed").path)
        model.rest(on: theme, false)
        try await SystemSamplerTests.wait(seconds: 10) { !fm.fileExists(atPath: stage.path) }
        #expect(short == 0 && staged && !fm.fileExists(atPath: stage.path) && model.installed[theme.id] == nil)
    }

    @Test("A click while a rest's files come waits for them and keeps them; one during its wait lets it go at once")
    func clickDuringRest() async throws {
        let theme = try Self.theme("floe"), model = ThemeCatalogueModel(), stage = ThemeCatalogueModel.stage(theme)
        let slow = Fetches(takes: .milliseconds(200)), fm = FileManager.default
        defer { try? fm.removeItem(at: stage) }
        model.rest(on: theme, true, after: .zero, fetch: slow.fetch)
        try await SystemSamplerTests.wait(seconds: 10) { slow.count.withLock { $0 } == 1 }
        await model.take(theme.id)
        let waited = fm.fileExists(atPath: stage.appending(path: "landed").path)
        try? fm.removeItem(at: stage)
        let waiting = Fetches()
        model.rest(on: theme, true, after: SystemSamplerTests.hour, fetch: waiting.fetch)
        let clock = ContinuousClock(), began = clock.now
        await model.take(theme.id)
        let took = clock.now - began
        try await Task.sleep(for: .milliseconds(50))
        #expect(waited && took < .seconds(600) && waiting.count.withLock { $0 } == 0)
    }
}
