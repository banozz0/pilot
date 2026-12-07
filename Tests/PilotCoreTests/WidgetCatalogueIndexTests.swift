import Foundation
import Testing
@testable import PilotCore

/// Widgets in the catalogue's index (Q512, 2026-12-07) leave a Pilot that reads schema 2 without them (1.4.5) reading it
/// as before: the repo's own catalogue/index.json, decoded with 1.4.5's top-level shape, and read with and without its
/// `widgets` key to the same extensions, themes and skips.
@Suite("Widget catalogue index")
struct WidgetCatalogueIndexTests {
    static let index = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../catalogue/index.json").standardized

    /// v1.4.5's `ExtensionCatalogue.Raw`, frozen: schema, extensions, themes, and nothing about widgets.
    private struct Raw145: Decodable {
        struct Named: Decodable { let id: String }
        let schema: Int
        let extensions: [Named]
        let themes: [Named]?
    }

    @Test func aPilotWithoutWidgetsReadsTheIndexAsBefore() throws {
        let data = try Data(contentsOf: Self.index)
        // 1.4.5's three gates: the shape decodes, the schema is not newer than 2, the file is within its limit.
        let old = try JSONDecoder().decode(Raw145.self, from: data)
        #expect(old.schema == 2 && ExtensionCatalogue.schema == 2)
        #expect(data.count <= ExtensionCatalogue.indexLimit)

        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((object["widgets"] as? [Any])?.isEmpty == false)
        object["widgets"] = nil
        let without = try ExtensionCatalogue.index(JSONSerialization.data(withJSONObject: object))
        let with = try ExtensionCatalogue.index(data)
        #expect(with.entries == without.entries)
        #expect(with.themes == without.themes)
        #expect(with.skipped == without.skipped && with.skipped.isEmpty)
        #expect(old.extensions.allSatisfy { with.entry($0.id) != nil })
        #expect(with.widgets.map(\.id).sorted() == ["countdown", "moon-phase"])
    }
}
