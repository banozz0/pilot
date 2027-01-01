import Foundation
@testable import Pilot
import PilotCore
import SwiftUI
import Testing

/// The Save your setup popup (Sven 2027-01-01, build 4295: a row over its neighbours, its amount under it).
@Suite(.serialized) @MainActor struct SaveSetupSheetTests {
    /// A card's inside at the popup's 720 points: two cards with 14 between them, 18 around everything.
    static let inside: CGFloat = (720 - 2 * 18 - 14) / 2 - 2 * 18

    /// `row`'s height where the popup is short of room: beside a higher card, with lines above and below.
    private func height(_ row: SetupRow) throws -> CGFloat {
        let box = ExtensionDetailViewTests.Box()
        _ = try drawnSize(of: VStack(spacing: 12) {
            Text("Save your setup")
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 0) { ForEach(0..<6) { _ in SetupRow(title: "Notes") }; ExtensionDetailViewTests.measured(row, box) }.frame(width: Self.inside)
                VStack(spacing: 0) { ForEach(0..<12) { _ in SetupRow(title: "Notes") } }
            }
            Text("Foot").frame(minHeight: 34)
        }.frame(width: 720))
        return box.size.height
    }

    @Test func aRowIsAsHighAsItsWords() throws {
        #expect(try height(SetupRow(symbol: "command", title: "Keys", amount: "74")) == 40)
        // A title and a detail of two lines; then the longest amount, which leaves the title two lines as well.
        #expect((52...58).contains(try height(SetupRow(symbol: "paintpalette", title: "Themes and folder designs", detail: "Your own themes with their wallpapers", amount: "84, 28.6 MB"))))
        #expect((52...74).contains(try height(SetupRow(symbol: "paintpalette", title: "Themes and folder designs", detail: "Your own themes with their wallpapers", amount: "12,345, 999.9 MB"))))
    }

    /// Room for any height: an amount on a line of its own would make the row higher than its words.
    @Test func anAmountStandsBesideTheWords() throws {
        let row = SetupRow(symbol: "paintpalette", title: "Themes and folder designs", detail: "Your own themes with their wallpapers", amount: "84, 28.6 MB")
        #expect((52...58).contains(try drawnSize(of: row.frame(width: Self.inside)).height))
    }

    @Test func whatStaysIsSaidByNameNeverByPath() throws {
        let left = #"[{"name":"ExtensionData/news/preferences.json","why":"noOwner","place":"file:support/ExtensionData/news/preferences.json"},{"name":"WidgetData/desk-clock/settings.json","why":"noOwner","place":"file:support/WidgetData/desk-clock/settings.json"},{"name":"a.b","why":"unmarked","place":"setting:a.b"},{"name":"c.d","why":"unmarked","place":"field:support/x.json#c.d"},{"name":"Old/list.json","why":"unmarked","place":"file:support/Old/list.json"},{"name":"Your notes folder","why":"missing","place":"file:notes"}]"#
        let rows = SaveSetupSheet.staying(try JSONDecoder().decode(JSONValue.self, from: Data(left.utf8)).items) { $0 == "news" ? "News" : nil }
        #expect(rows.map { "\($0.title): \($0.detail)" } == ["Not there right now: Your notes folder", "Settings of extensions and widgets you removed: News, desk clock", "Things Pilot does not know: list.json, 2 settings"])
    }

    /// Every reason at once made the popup higher than a laptop's screen.
    @Test func manyReasonsAreThreeRows() {
        let left = ["missing", "unread", "oddName", "link", "new"].map { JSONValue.object(["name": .string("\($0).txt"), "why": .string($0), "place": .string("file:support/\($0).txt")]) }
        #expect(SaveSetupSheet.staying(left).map { "\($0.title): \($0.detail)" } == ["Not there right now: missing.txt", "Could not be read: unread.txt", "Other: oddName.txt, link.txt, new.txt"])
    }
}
