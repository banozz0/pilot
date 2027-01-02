import PilotCore
import SwiftUI

/// A long list as one short card (simpler Settings, Sven 2026-12-29, Q872; Hidden apps' card was the first): how much it
/// holds, what it does, a few of its entries and Show more, which opens the whole list in a popup. The card keeps its
/// height whatever the list holds, and nothing of the popup is built while it is closed.
struct FoldedCard<Few: View, Popup: View>: View {
    @Environment(\.ink) private var ink
    let title: String
    let symbol: String
    let line: String
    let detail: String
    @Binding var open: Bool
    /// Its place, when a link or a search opens the popup (`AppSection.popupCard`); `asked` is told for which part.
    var place: AppSection?
    var asked: (AppSection) -> Void = { _ in }
    @ViewBuilder let few: Few
    @ViewBuilder let popup: () -> Popup

    var body: some View {
        KitBlock(title: title, symbol: symbol) {
            BlockRow(first: true) {
                TitledText(title: Text(line).fontWeight(.medium), detail: detail).lineLimit(1).frame(height: 44).layoutPriority(1)
                Spacer()
                HStack(spacing: 6) { few }.fixedSize().accessibilityHidden(true)
                Button("Show more") { open = true }.buttonStyle(.pilot).accessibilityLabel("Show more, \(title)")
            }
        }
        .opensPopup($open, place: place, asked: asked, content: popup)
    }
}

extension View {
    /// The popup of a page's part, built while it is open; a link or a search for a part whose card is at `place` opens it.
    func opensPopup(_ open: Binding<Bool>, place: AppSection?, asked: @escaping (AppSection) -> Void = { _ in },
                    @ViewBuilder content: @escaping () -> some View) -> some View {
        modifier(PopupOpener(open: open, card: place, asked: asked, popup: content))
    }
}

private struct PopupOpener<Popup: View>: ViewModifier {
    @Environment(\.blockLanding) private var landing
    @Binding var open: Bool
    let card: AppSection?
    let asked: (AppSection) -> Void
    @ViewBuilder let popup: () -> Popup

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $open) { popup().pilotSheet() }
            .onChange(of: landing?.place, initial: true) {
                guard let card, let landing, let place = landing.place, place.popupCard == card else { return }
                asked(place)
                open = true
                landing.landed()
            }
    }
}

/// Closes the popup it stands in; Esc too.
struct PopupDone: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View { Button("Done") { dismiss() }.buttonStyle(.pilotPrimary).keyboardShortcut(.cancelAction) }
}

/// A settings popup: its title with what stands beside it, the part itself, and Done in the foot (Esc too).
struct SettingsPopup<Trailing: View, Content: View, Foot: View>: View {
    @Environment(\.ink) private var ink
    let title: String
    var detail: String?
    /// The glyph on the tile beside its title.
    var symbol: String?
    /// A picture in the glyph's place.
    var icon: MenuIcon?
    var size = CGSize(width: 640, height: 500)
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content
    @ViewBuilder var foot: Foot

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if let icon { IconTile(icon: icon, size: 42).padding(.trailing, 6) } else if let symbol { KitTile(symbol: symbol, colour: .neutral, size: 42).padding(.trailing, 6) }
                TitledText(title: Text(title).font(ink.ui(15, .semibold)), detail: detail)
                Spacer(minLength: 12)
                trailing
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            HStack(spacing: 8) {
                foot
                Spacer(minLength: 8)
                PopupDone()
            }
            .font(ink.ui(12)).frame(height: 34)
        }
        .padding(18)
        .frame(width: size.width, height: size.height)
    }
}

extension SettingsPopup where Trailing == EmptyView, Foot == EmptyView {
    init(title: String, detail: String? = nil, symbol: String? = nil, size: CGSize = CGSize(width: 640, height: 500), @ViewBuilder content: () -> Content) {
        self.init(title: title, detail: detail, symbol: symbol, size: size, trailing: { EmptyView() }, content: content, foot: { EmptyView() })
    }
}

extension SettingsPopup where Foot == EmptyView {
    init(title: String, detail: String? = nil, size: CGSize = CGSize(width: 640, height: 500), @ViewBuilder trailing: () -> Trailing,
         @ViewBuilder content: () -> Content) {
        self.init(title: title, detail: detail, size: size, trailing: trailing, content: content, foot: { EmptyView() })
    }
}

/// A few of a card's apps: the first `most` of `bundles` with an icon, read again only while its popup is closed (`paused`),
/// so working through the popup keeps no more icons.
struct FewApps: View {
    let bundles: [String]
    let most: Int
    let paused: Bool
    @State private var few: [(name: String, bundle: String)] = []

    var body: some View {
        // Never empty, so it is told when the page shows.
        ZStack {
            if !few.isEmpty { CompactApps(names: few.map(\.name), bundles: Dictionary(few.map { ($0.name, $0.bundle) }) { a, _ in a }, size: 22) }
        }
        .onFirstShown(pick)
        .onChange(of: bundles) { pick() }
        .onChange(of: paused) { pick() }
    }

    private func pick() {
        guard !paused else { return }
        few = bundles.lazy.filter { AppsModule.icon(bundle: $0) != nil }.prefix(most).map { (AppsModule.appName($0) ?? $0, $0) }
    }
}
