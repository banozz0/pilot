import PilotCore
import SwiftUI

/// Launcher › More's aliases and quicklinks as one short card (Sven, 2026-12-29, Q872): how many there are, a few of the
/// words, and the popup that holds both lists. The menu's Set alias… opens it on that row's editor (`asked`).
struct AliasesCard: View {
    let aliases: AliasBook
    let links: QuicklinkBook
    let asked: Binding<Alias?>
    @State private var open = false
    @State private var side = AppSection.aliases

    static let title = "Aliases and quicklinks"

    var body: some View {
        let all = aliases.aliases.all, count = links.links.count
        FoldedCard(title: Self.title, symbol: "character.textbox",
                   line: "\(all.count == 1 ? "1 alias" : "\(all.count) aliases"), \(count == 1 ? "1 link" : "\(count) links")",
                   detail: "Short words that open things", open: $open, place: .aliases, asked: { side = $0 }) {
            ForEach(AliasesList.sorted(all).prefix(3)) { Chip(text: $0.alias) }
        } popup: { AliasesPopup(aliases: aliases, links: links, asked: asked, side: $side) }
        .onChange(of: asked.wrappedValue, initial: true) { if asked.wrappedValue != nil { side = .aliases; open = true } }
    }
}

/// The two lists, one at a time.
struct AliasesPopup: View {
    let aliases: AliasBook
    let links: QuicklinkBook
    let asked: Binding<Alias?>
    @Binding var side: AppSection

    var body: some View {
        SettingsPopup(title: AliasesCard.title, size: CGSize(width: 720, height: 560)) {
            Segments(selection: $side, options: [(.aliases, "Aliases"), (.quicklinks, "Quicklinks")], label: "List shown")
        } content: {
            // The scroll brings the alias the menu asked for into view in its editor.
            ScrollViewReader { scroll in
                ScrollView {
                    Group {
                        if side == .aliases { AliasesList(book: aliases, asked: asked, page: scroll) } else { QuicklinksList(book: links) }
                    }
                    .padding(.horizontal, 2).padding(.bottom, 2)
                }
            }
        }
    }
}
