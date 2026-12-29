import PilotCore
import SwiftUI

/// Pilot › Hidden apps (Pilot 1.0.2, Sven Q713; one small card since build 4160's long column, Sven 2026-12-27): how many
/// apps are hidden, a few of their icons and one button, the same height with none or sixty. The button opens the list
/// (HiddenAppsSheet), where they are searched, unhidden and hidden.
struct HiddenAppsBlock: View {
    @Environment(\.ink) private var ink
    let store: HiddenApps
    @State private var listed = false
    /// The apps whose icons show, read again only while the list is closed, so working through it keeps no more icons.
    @State private var few: [(name: String, bundle: String)] = []

    var body: some View {
        let count = store.bundles.count
        KitBlock(title: "Hidden apps", symbol: "eye.slash") {
            BlockRow(first: true) {
                TitledText(title: count == 0 ? "No hidden apps" : count == 1 ? "1 app hidden" : "\(count) apps hidden",
                           detail: count == 0 ? "Hide one from Pilot's lists" : "Not in Pilot's search or lists")
                    .lineLimit(1).frame(height: 44).layoutPriority(1)
                Spacer()
                if !few.isEmpty {
                    CompactApps(names: few.map(\.name), bundles: Dictionary(few.map { ($0.name, $0.bundle) }) { a, _ in a }, size: 22)
                        .accessibilityHidden(true)
                }
                Button(count == 0 ? "Hide an app…" : "Show all…") { listed = true }.buttonStyle(.pilot)
            }
        }
        .onFirstShown { store.reflag(); pickFew() }
        .onChange(of: store.bundles) { if !listed { pickFew() } }
        .onChange(of: listed) { if !listed { pickFew() } }
        .sheet(isPresented: $listed) { HiddenAppsSheet(store: store).pilotSheet() }
    }

    /// The first five with an icon.
    private func pickFew() {
        few = []
        for bundle in store.bundles.sorted() where AppsModule.icon(bundle: bundle) != nil {
            few.append((AppsModule.appName(bundle) ?? bundle, bundle))
            if few.count == 5 { break }
        }
    }
}

/// The hidden apps as a grid, and beside it the apps that could be hidden: type to search, the arrows pick, Return or a
/// click takes the app off the grid it is on, and the foot puts the last one back. The icons are the sheet's own
/// (AppsModule.freshIcon), read once as their rows show and gone with it.
struct HiddenAppsSheet: View {
    @Environment(\.ink) private var ink
    @Environment(\.dismiss) private var dismiss
    enum Side { case hidden, more }
    typealias Item = HiddenApps.Row

    let store: HiddenApps
    @State private var side: Side
    @State private var query = ""
    /// The app the arrows or the search picked; none as a side opens, so a stray Return takes nothing.
    @State private var picked: Int?
    /// The hidden apps by name, read as the sheet opens; a change reads only the app it moved (HiddenApps.rows).
    @State private var hidden: [Item] = []
    /// Every installed app, read the first time Hide more shows; a render passes its own.
    @State private var installed: [Item]?
    /// The app moved last, which the foot puts back.
    @State private var moved: Item?
    @State private var icons = Icons()
    @State private var asking = false
    @FocusState private var searching: Bool

    static let columns = 6
    static let note = "Built-in apps are hidden in Pilot only. The others are hidden in Finder too. Spotlight still finds them all."

    /// All but the store are for the renders.
    init(store: HiddenApps, side: Side? = nil, query: String = "", installed: [Item]? = nil, picked: Int? = nil, moved: Item? = nil) {
        self.store = store
        _side = State(initialValue: side ?? (store.bundles.isEmpty ? .more : .hidden))
        _query = State(initialValue: query)
        _installed = State(initialValue: installed)
        _picked = State(initialValue: picked)
        _moved = State(initialValue: moved)
    }

    private func read() { hidden = store.rows(kept: hidden, name: AppsModule.appName) }

    /// The side's apps the search finds, best first.
    private var items: [Item] {
        let all = (side == .hidden ? hidden : installed ?? []).filter { store.isHidden($0.bundle) == (side == .hidden) }
        return query.isEmpty ? all : FuzzyRanker.rank(all, query: query, title: \.name)
    }

    var body: some View {
        let items = items
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TitledText(title: Text("Hidden apps").font(ink.ui(15, .semibold)),
                           detail: "Click an app to \(side == .hidden ? "unhide" : "hide") it, or use the arrow keys and Return.")
                Spacer()
                Segments(selection: $side, options: [(.hidden, "Hidden (\(hidden.count))"), (.more, "Hide more")], label: "Apps shown")
            }
            search(items)
            grid(items)
            foot(items)
        }
        .padding(18)
        .frame(width: 640, height: 500)
        .bareSheetGlass()
        // The field is in the window only after this pass; set now, the focus is dropped.
        .defaultFocus($searching, true)
        .onAppear { read(); Task { @MainActor in searching = true } }
        .onChange(of: side) { query = ""; picked = nil; searching = true }
        .onChange(of: query) { picked = query.isEmpty ? nil : 0 }
        .onChange(of: store.bundles) { read() }
        .task(id: side) {
            guard side == .more, installed == nil else { return }
            installed = await AppsModule.pickableAppsOffMain(hidden: true).map { Item(bundle: $0.bundle, name: $0.name) }
        }
        .confirmationDialog("Unhide all \(hidden.count) apps?", isPresented: $asking) {
            Button("Unhide all") { moved = nil; store.set([]) }
        } message: {
            Text("They come back to Pilot's search and app lists, and to Finder where Pilot hid them there.")
        }
    }

    private func chosen(_ items: [Item]) -> Item? { picked.flatMap { items.indices.contains($0) ? items[$0] : nil } }

    private func search(_ items: [Item]) -> some View {
        let prompt = side == .hidden ? "Search hidden apps" : "Search apps to hide"
        return SearchBox(prompt: prompt, text: $query, focused: $searching)
            .accessibilityLabel(prompt)
            .onSubmit { if let item = chosen(items) { take(item) } }
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                guard !items.isEmpty, press.modifiers.isDisjoint(with: [.command, .option, .shift]) else { return .ignored }
                let key: MenuNavigator.Key = switch press.key { case .leftArrow: .left; case .rightArrow: .right; case .upArrow: .up; default: .down }
                if let at = picked {
                    picked = EmojiGrid.move(from: at, key, sections: Array(repeating: nil, count: items.count), columns: Self.columns) ?? at
                } else { picked = 0 }
                return .handled
            }
    }

    @ViewBuilder private func grid(_ items: [Item]) -> some View {
        if items.isEmpty {
            Text(empty).font(ink.ui(13)).foregroundStyle(ink.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: Self.columns), spacing: 4) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                            HiddenAppTile(item: item, hides: side == .more, picked: i == picked, icons: icons) { take(item) }
                        }
                    }
                }
                .onChange(of: picked) { if let item = chosen(items) { scroll.scrollTo(item.id) } }
            }
            // Each side opens at its top.
            .id(side)
        }
    }

    private var empty: String {
        if !query.isEmpty { return "No app called “\(query)”" }
        if side == .hidden { return "No hidden apps. Choose Hide more to hide one." }
        return installed == nil ? "Reading your apps…" : "Every app is hidden."
    }

    /// The app moved last with Undo, else what is wrong with the picked one, else where hidden apps hide.
    private func foot(_ items: [Item]) -> some View {
        HStack(spacing: 8) {
            if let moved {
                Text("\(moved.name) is \(store.isHidden(moved.bundle) ? "hidden" : "back").").foregroundStyle(ink.text2).lineLimit(1)
                Button("Undo") { flip(moved); self.moved = nil }.buttonStyle(.pilot)
            } else if side == .hidden, let item = chosen(items), let problem = item.problem {
                Text("\(item.name): \(problem)").foregroundStyle(ink.text2).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(Self.note).foregroundStyle(ink.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if side == .hidden { Button("Unhide all…") { asking = true }.buttonStyle(.pilot).disabled(hidden.isEmpty) }
            Button("Done") { dismiss() }.buttonStyle(.pilotPrimary).keyboardShortcut(.cancelAction)
        }
        .font(ink.ui(12))
        .frame(height: 34)
    }

    private func take(_ item: Item) {
        flip(item)
        moved = item
        picked = picked.flatMap { items.isEmpty ? nil : min($0, items.count - 1) }
        searching = true
    }

    private func flip(_ item: Item) {
        if store.isHidden(item.bundle) { store.unhide(item.bundle) } else { store.hide(item.bundle) }
    }

    /// The sheet's icons, each read once and gone when it closes.
    @MainActor final class Icons {
        private(set) var read: [String: NSImage] = [:]
        func icon(_ bundle: String) -> NSImage? {
            if read[bundle] == nil { read[bundle] = AppsModule.freshIcon(bundle: bundle) }
            return read[bundle]
        }
    }
}

/// One app of the grid; pointed at or picked, its eye says what a click does.
private struct HiddenAppTile: View {
    @Environment(\.ink) private var ink
    let item: HiddenAppsSheet.Item
    let hides: Bool
    let picked: Bool
    let icons: HiddenAppsSheet.Icons
    let take: () -> Void
    @State private var icon: NSImage?
    @State private var pointed = false

    private var badge: String? { pointed || picked ? (hides ? "eye.slash" : "eye") : item.problem == nil ? nil : "exclamationmark" }

    var body: some View {
        let shows = AppsShowAs.current.shows()
        let shape = RoundedRectangle(cornerRadius: ink.radius(9), style: .continuous)
        Button(action: take) {
            VStack(spacing: 5) {
                if shows.icon {
                    Group {
                        if let icon = icon ?? icons.read[item.bundle] { Image(nsImage: icon).resizable().interpolation(.high) } else { KitTile(symbol: "app.dashed", colour: .neutral, size: 36) }
                    }
                    .frame(width: 36, height: 36)
                    .overlay(alignment: .topTrailing) {
                        if let badge {
                            Image(systemName: badge).font(ink.ui(9.5, .semibold)).foregroundStyle(ink.text)
                                .frame(width: 18, height: 18).background(ink.background, in: .circle).overlay { Circle().strokeBorder(ink.line2) }
                                .offset(x: 8, y: -5)
                        }
                    }
                }
                if shows.title { Text(item.name).font(ink.ui(11.5)).foregroundStyle(ink.text2).lineLimit(2).multilineTextAlignment(.center) }
            }
            .padding(.horizontal, 4).padding(.top, shows.icon ? 9 : 0)
            .frame(maxWidth: .infinity).frame(height: !shows.icon ? 38 : shows.title ? 86 : 54, alignment: shows.icon ? .top : .center)
            .background { if picked || pointed { shape.fill(ink.selected) } }
            .overlay { if picked { shape.strokeBorder(ink.accent, lineWidth: ink.pickedStroke) } }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { pointed = $0 }
        .help(item.problem.map { "\(item.name): \($0)" } ?? item.name)
        .task { if shows.icon, icon == nil { icon = icons.icon(item.bundle) } }
        .accessibilityLabel("\(hides ? "Hide" : "Unhide") \(item.name)").accessibilityValue(item.problem ?? "")
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}
