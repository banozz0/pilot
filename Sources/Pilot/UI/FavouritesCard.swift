import AppKit
import PilotCore
import SwiftUI

/// A favourite as the page lists it: what the launcher says of it (`pilot list favourites`).
struct FavouriteRow: Equatable, Identifiable {
    let key: String
    let title: String
    /// On the launcher's first screen now: one whose file is gone or whose ability is off keeps its place, with no number.
    let listed: Bool
    /// A bookmark, which stands last (Favourites.Named).
    var late = false
    var number: Int?

    var id: String { key }
    /// Why it has no number; nil for one the launcher lists.
    var note: String? { listed ? nil : Self.onlyFound(key) ? "Only when you search" : "Not there now" }
    /// The launcher finds these by a search alone.
    static func onlyFound(_ key: String) -> Bool { ["emoji:", "sticker:", "snippet:", "package:"].contains { key.hasPrefix($0) } }
    var named: Favourites.Named { (key, title, late) }
    var entry: MenuEntry { MenuEntry(title: title, target: .told(key)) }

    var json: JSONValue {
        .object(["row": .string(key), "title": .string(title), "listed": .bool(listed), "bookmark": .bool(late),
                 "shortcut": number.map { .string("⌘\($0)") } ?? .null])
    }

    init(key: String, title: String, listed: Bool, late: Bool = false) { (self.key, self.title, self.listed, self.late) = (key, title, listed, late) }

    init?(_ json: JSONValue) {
        let fields = json.fields
        guard let key = fields["row"]?.string, let title = fields["title"]?.string else { return nil }
        self.init(key: key, title: title, listed: fields["listed"] == .bool(true), late: fields["bookmark"] == .bool(true))
    }

    /// One the launcher does not list now, by what its key says.
    @MainActor init(unlisted key: String) {
        let word = String(key.drop { $0 != ":" }.dropFirst())
        let title = switch MenuEntry.Target.told(key) {
        case .app(let bundle): AppsModule.displayName(bundle)
        case .file(let path): URL(filePath: path).lastPathComponent
        case .action(let id): Engine.shared?.registered(id)?.label ?? word
        case .branch(let branch): branch.title
        default: word
        }
        self.init(key: key, title: title, listed: false)
    }

    /// `rows` in the order the launcher gives them, the first nine it lists numbered.
    static func ordered(_ rows: [FavouriteRow], by favourites: Favourites) -> [FavouriteRow] {
        var number = 0
        return rows.sorted { favourites.leads($0.named, $1.named) }.map { row in
            var row = row
            if row.listed { number += 1 }
            row.number = row.listed && number <= 9 ? number : nil
            return row
        }
    }
}

extension MenuEntry.Target {
    /// What a row's key names, for its icon alone.
    static func told(_ key: String) -> Self {
        self.init(key: key) ?? (key.hasPrefix("file:") ? .file(String(key.dropFirst(5))) : key.hasPrefix("emoji:") ? .emoji(String(key.dropFirst(6))) : .action(key))
    }
}

/// The page's favourites: which and in what order are the book's, so an edit shows at once; their names the launcher's.
@MainActor @Observable
final class FavouriteList {
    let book: FavouriteBook
    private var told: [String: FavouriteRow] = [:]
    /// What Add's search found.
    private(set) var found: [FavouriteRow] = []
    private(set) var refusal: String?

    var rows: [FavouriteRow] { FavouriteRow.ordered(book.rows.map { told[$0] ?? FavouriteRow(unlisted: $0) }, by: book.favourites) }

    init(book: FavouriteBook = .shared, told: [FavouriteRow] = [], found: [FavouriteRow] = []) {
        (self.book, self.found) = (book, found)
        self.told = Dictionary(told.map { ($0.key, $0) }) { a, _ in a }
    }

    private static func ask(_ verb: String, _ args: [String]) async -> JSONValue? {
        PilotFolder.readOnly ? try? await MainApp.press(verb, args, quiet: true) : await ControlSocket.own(verb, args).result
    }

    func read() async {
        guard !book.rows.isEmpty, let answer = await Self.ask("list", ["favourites"]), !Task.isCancelled else { return }
        for row in (answer.items ?? []).compactMap(FavouriteRow.init) { told[row.key] = row }
    }

    /// The launcher's own search, its rows that can be a favourite.
    func search(_ words: String) async {
        try? await Task.sleep(for: .milliseconds(words.isEmpty ? 0 : 120))
        guard !Task.isCancelled, let rows = await Self.ask("menu", ["search", "--", words])?.fields["rows"]?.items, !Task.isCancelled else { return }
        found = rows.map(\.fields).compactMap { row in
            guard let key = row["frecencyKey"]?.string, let title = row["title"]?.string, row["offer"] != .bool(true) else { return nil }
            return FavouriteRow(key: key, title: title, listed: !FavouriteRow.onlyFound(key), late: row["kind"]?.string == MenuEntry.Kind.bookmark.rawValue)
        }
    }

    func add(_ row: FavouriteRow) {
        if told[row.key] == nil { told[row.key] = row }
        refusal = book.set(row.key, true)
    }

    func remove(_ row: FavouriteRow) { refusal = book.set(row.key, false) }

    /// Puts the row at `from` where the one at `to` stands.
    func move(from: Int, to: Int) {
        let keys = rows.map(\.key)
        guard from != to, keys.indices.contains(from), keys.indices.contains(to) else { return }
        let next = to < from ? to : to + 1
        refusal = book.move(keys[from], before: keys.indices.contains(next) ? keys[next] : nil, shown: keys)
    }
}

/// Launcher › More's Favourites (Sven, 2027-01-01: how do I add one or take one out?): how many, the first three, and the
/// popup that adds, orders and takes them out.
struct FavouritesCard: View {
    @State var list = FavouriteList()
    @State private var open = false

    var body: some View {
        let rows = list.rows
        FoldedCard(title: AppSection.favourites.title, symbol: "star", line: rows.isEmpty ? "None yet" : rows.count == 1 ? "1 favourite" : "\(rows.count) favourites",
                   detail: "⌘1 to ⌘9 open them", open: $open, place: .favourites) {
            ForEach(rows.prefix(3)) { Chip(text: $0.title) }
        } popup: { FavouritesPopup(list: list) }
        // Again after each change the main app saved: a name it alone knows, or a row it no longer lists.
        .task(id: list.book.saves) { await list.read() }
    }
}

struct FavouritesPopup: View {
    @Environment(\.ink) private var ink
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let list: FavouriteList
    @State var adding = false
    @State private var query = ""
    @State private var held: (key: String, by: CGFloat)?
    @FocusState private var typing: Bool

    private static let height: CGFloat = 40

    var body: some View {
        SettingsPopup(title: adding ? "Add favourites" : AppSection.favourites.title, detail: adding || list.book.rows.isEmpty ? nil : "Drag them into your order. The numbers follow.", size: CGSize(width: 560, height: 500)) {
            if adding { Button("Back") { adding = false }.buttonStyle(.pilot) } else if !list.book.rows.isEmpty { Button("Add") { adding = true }.buttonStyle(.pilotPrimary) }
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                if let refusal = list.refusal { Text(refusal).font(ink.ui(12)).foregroundStyle(ink.destructive) }
                if adding { search } else if list.book.rows.isEmpty {
                    EmptyState(title: "No favourites yet", line: "Favourites come first in Hyper+Space, and ⌘1 to ⌘9 open them.", action: ("Add", { adding = true }))
                } else { favourites }
            }
        } foot: {
            if adding { Button("Folder or file…", action: pick).buttonStyle(.pilot) } else if list.rows.contains(where: \.late) { FinePrint(text: "Bookmarks always come last.") }
        }
    }

    // MARK: The list

    private var favourites: some View {
        // Where the held row is now: Cmd+K may add or take one out above it meanwhile.
        let rows = list.rows, from = rows.firstIndex { $0.key == held?.key }, to = from.map { Self.landing($0, held!.by, rows.count) }
        return ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                    let inHand = held?.key == row.key
                    line(row, at: i, last: rows.count - 1)
                        .background { if inHand { RoundedRectangle(cornerRadius: ink.radius(8), style: .continuous).fill(ink.accent.opacity(0.14)) } }
                        .offset(y: inHand ? held!.by : Self.shift(i, from, to) * Self.height)
                        .zIndex(inHand ? 1 : 0)
                        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
                            .onChanged { drag in
                                withAnimation(reduceMotion ? nil : Kit.change) { held = (row.key, drag.translation.height) }
                            }
                            .onEnded { drag in
                                held = nil
                                let now = list.rows
                                guard let from = now.firstIndex(where: { $0.key == row.key }) else { return }
                                list.move(from: from, to: Self.landing(from, drag.translation.height, now.count))
                            })
                }
            }
            .blockSurface()
        }
    }

    /// Where a row let go `by` points from its place lands.
    static func landing(_ from: Int, _ by: CGFloat, _ count: Int) -> Int { min(max(from + Int((by / height).rounded()), 0), count - 1) }

    /// How many places the row at `i` makes way while the one at `from` is held over `to`.
    private static func shift(_ i: Int, _ from: Int?, _ to: Int?) -> CGFloat {
        guard let from, let to else { return 0 }
        return i > from && i <= to ? -1 : i < from && i >= to ? 1 : 0
    }

    private func line(_ row: FavouriteRow, at i: Int, last: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal").font(ink.ui(11)).foregroundStyle(ink.muted).accessibilityHidden(true)
            InstrumentRowIcon(row: row.entry, on: false, tile: nil)
            Text(row.title).lineLimit(1)
            if let note = row.note { Text(note).font(ink.ui(12)).foregroundStyle(ink.muted).lineLimit(1) }
            Spacer(minLength: 8)
            if let number = row.number { CommandNumber(number: number) }
            IconButton(symbol: "minus.circle", label: "Remove \(row.title)") { list.remove(row) }
        }
        .padding(.horizontal, 12).frame(height: Self.height).contentShape(Rectangle())
        .contextMenu {
            Button("Move to top") { list.move(from: i, to: 0) }.disabled(i == 0)
            Button("Move up") { list.move(from: i, to: i - 1) }.disabled(i == 0)
            Button("Move down") { list.move(from: i, to: i + 1) }.disabled(i == last)
            Button("Remove") { list.remove(row) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Move up") { list.move(from: i, to: i - 1) }
        .accessibilityAction(named: "Move down") { list.move(from: i, to: i + 1) }
    }

    // MARK: Add

    private var search: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("", text: $query, prompt: Text("Search apps, actions and more").foregroundStyle(ink.muted))
                .pilotField().focused($typing).accessibilityLabel("Search apps, actions and more")
                .onSubmit { if let first = list.found.first(where: { !list.book.rows.contains($0.key) }) { list.add(first) } }
                .onExitCommand { adding = false }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(list.found) { row in
                        let on = list.book.rows.contains(row.key)
                        Button { on ? list.remove(row) : list.add(row) } label: {
                            HStack(spacing: 10) {
                                InstrumentRowIcon(row: row.entry, on: false, tile: nil)
                                Text(row.title).lineLimit(1)
                                Spacer(minLength: 8)
                                Image(systemName: on ? "star.fill" : "plus").foregroundStyle(on ? ink.accent : ink.muted)
                            }
                            .padding(.horizontal, 12).frame(height: Self.height).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(on ? "Remove \(row.title) from favourites" : "Add \(row.title) to favourites")
                    }
                }
                .blockSurface()
            }
        }
        // The field is in the window only after this pass.
        .onAppear { Task { @MainActor in typing = true } }
        .task(id: query) { await list.search(query) }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let path = url.standardizedFileURL.path
            if url.pathExtension == "app", let bundle = Bundle(url: url)?.bundleIdentifier {
                list.add(FavouriteRow(key: MenuEntry.Target.app(bundle).key!, title: AppsModule.appName(at: url), listed: true))
            } else { list.add(FavouriteRow(key: "file:\(path)", title: url.lastPathComponent, listed: true)) }
        }
        adding = false
    }
}
