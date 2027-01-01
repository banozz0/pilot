import AppKit
import PilotCore
import SwiftUI

/// Tiling's Always float (C8; one short card since Sven, 2026-12-29, Q872): how many apps keep their own size and place, a
/// few of them, and the popup that picks them and the window titles that float whatever the app.
struct AlwaysFloatCard: View {
    let block: PilotBlockStore
    /// The apps the popup lists; renders pass their own.
    var apps: [(name: String, bundle: String)]? = nil
    @State private var open = false
    @State private var titles = false

    var body: some View {
        let held = block.block, count = held.floatAppIds.count + held.floatApps.count
        FoldedCard(title: "Always float", symbol: "macwindow.on.rectangle",
                   line: count == 0 ? "No app floats" : count == 1 ? "1 app floats" : "\(count) apps float",
                   detail: held.floatTitles.isEmpty ? (count == 0 ? "Pick the apps that tiling leaves alone" : "Keep their own size and place")
                       : "\(count == 0 ? "Only" : "And") \(held.floatTitles.count == 1 ? "1 window title" : "\(held.floatTitles.count) window titles")",
                   open: $open, place: .floatApps, asked: { titles = $0 == .floatTitles }) {
            FewApps(bundles: held.floatAppIds, most: 3, paused: open)
        } popup: {
            AlwaysFloatPopup(block: block, apps: apps, titles: $titles)
        }
        .onChange(of: open) { if !open { titles = false } }
    }
}

/// Always float's popup: every app as a grid, a click floats one or tiles it again, and the window titles behind the foot's
/// button. The icons are the popup's own, gone with it.
struct AlwaysFloatPopup: View {
    @Environment(\.ink) private var ink
    let block: PilotBlockStore
    @State private var apps: [(name: String, bundle: String)]?
    @Binding private var titles: Bool
    @State private var floating = false
    @State private var query = ""
    @State private var typed = ""
    @State private var icons = HiddenAppsSheet.Icons()
    @FocusState private var searching: Bool

    static let titlePrompt = "Part of a window title, e.g. Google Accounts"

    init(block: PilotBlockStore, apps: [(name: String, bundle: String)]? = nil, titles: Binding<Bool> = .constant(false)) {
        self.block = block
        _apps = State(initialValue: apps)
        _titles = titles
    }

    /// The apps shown: by name, only the floating ones on their side.
    private var rows: [FloatApps.Row] {
        FloatApps.rows(apps: apps ?? [], block: block.block, query: query).filter { !floating || $0.floats }
    }

    var body: some View {
        SettingsPopup(title: titles ? "Always float: window titles" : "Always float",
                      detail: titles ? "A window floats when its title has these words in it." : "Click an app to float it, or to tile it again.") {
            if !titles { Segments(selection: $floating, options: [(true, "Floating"), (false, "All apps")], label: "Apps shown") }
        } content: {
            if titles { titleList } else { grid }
        } foot: {
            Button(titles ? "Apps…" : "Window titles…") { titles.toggle() }.buttonStyle(.pilot)
            if let error = block.lastError { Text(error).foregroundStyle(ink.red).lineLimit(2) }
        }
        .task { if apps == nil { apps = await AppsModule.pickableAppsOffMain() } }
        .defaultFocus($searching, true)
    }

    private var grid: some View {
        let rows = rows
        return VStack(spacing: 12) {
            SearchBox(prompt: "Search apps", text: $query, focused: $searching).accessibilityLabel("Search apps")
                .onSubmit { if !query.isEmpty, let first = rows.first { flip(first) } }
            if rows.isEmpty {
                Text(!query.isEmpty ? "No app called “\(query)”" : apps == nil ? "Reading your apps…" : "No app floats. Choose All apps to pick one.")
                    .font(ink.ui(13)).foregroundStyle(ink.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: HiddenAppsSheet.columns), spacing: 4) {
                        ForEach(rows) { row in
                            AppTile(item: HiddenApps.Row(bundle: row.bundle ?? row.id, name: row.name), verb: row.floats ? "Tile" : "Float",
                                    badge: row.floats ? "checkmark" : "plus", picked: row.floats, icons: icons) { flip(row) }
                        }
                    }
                }
                .id(floating)
            }
        }
    }

    private func flip(_ row: FloatApps.Row) { block.edit { FloatApps.set(row, on: !row.floats, in: &$0) } }

    /// The titles typed, each with its ×, and the field that adds one: Pilot has no list of titles to offer.
    private var titleList: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                TextField(Self.titlePrompt, text: $typed, prompt: Text(Self.titlePrompt).foregroundStyle(ink.muted)).pilotField().onSubmit(add)
                Button("Add", action: add).buttonStyle(.pilot).disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(block.block.floatTitles.enumerated()), id: \.element) { i, title in
                        BlockRow(first: i == 0) {
                            Text(title).font(ink.mono(12.5))
                            Spacer()
                            Button { block.edit { $0.floatTitles.removeAll { $0 == title } } } label: { Image(systemName: "xmark").foregroundStyle(ink.muted) }
                                .buttonStyle(.plain).accessibilityLabel("Remove \(title)")
                        }
                    }
                }
            }
        }
    }

    private func add() {
        let title = typed.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        if !block.block.floatTitles.contains(title) { block.edit { $0.floatTitles.append(title) } }
        typed = ""
    }
}
