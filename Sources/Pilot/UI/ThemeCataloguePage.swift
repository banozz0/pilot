import AppKit
import PilotCore
import SwiftUI

/// Themes › Catalogue (public-repo-catalogue T22, Sven's variant C of T21's round): every theme pack in Pilot's catalogue as
/// a gallery of desks, each its palette over its wallpaper (LookDesk), its name in its own face and who made it, acting
/// from its own tile: Get, Update, Apply, Remove. All, Installed, Updates and From others filter it, a search narrows it.
/// The themes Pilot ships show Built in; Remove hides one (Sven on build 2445) and Get brings it back. Never the one in use
/// (apply another or Restore default first, `theme delete`'s rule). Nothing is fetched before the tab shows: the index as it
/// opens, each tile's picture as the tile scrolls in, a pack's files once the pointer rests on its Get (speed spec T13).
struct ThemeCataloguePage: View {
    let model: ThemeCatalogueModel
    let look: Look

    init(model: ThemeCatalogueModel = .shared, look: Look = .shared) { self.model = model; self.look = look }

    var body: some View {
        ThemeCatalogueGallery(tiles: tiles, load: model.load, readAt: model.readAt, actions: .init(
            get: { id in run(id) { await model.get($0) } },
            apply: { id in run(id) { await model.apply($0.id) } },
            remove: { id in run(id) { await model.remove($0) } },
            retry: { Task { await model.open(refresh: true) } },
            appear: { id in if let theme = model.catalogue.index?.theme(id) { await model.picture(for: theme) } },
            rest: { id, on in if let theme = model.catalogue.index?.theme(id) { model.rest(on: theme, on) } }))
        .task { await model.open() }
        .onDisappear { model.close(); TileDesks.shared.drop() }
    }

    /// The catalogue's themes this style can wear, as tiles.
    private var tiles: [ThemeCatalogueTile] {
        let style = look.style.rawValue
        return model.themes.compactMap { theme in
            let pack = ThemePack(id: theme.id, title: theme.title, dark: theme.dark, palette: theme.palette, styles: theme.styles)
            guard pack.compatible(with: style) else { return nil }
            return ThemeCatalogueTile(id: theme.id, theme: PilotTheme.named(theme.id) ?? pack.appearance(keeping: .standard), author: theme.author,
                                      standing: model.standing(of: theme), applied: model.inUse(theme.id),
                                      busy: model.working(theme.id), failure: model.failures[theme.id], card: model.card(theme.id))
        }
    }

    private func run(_ id: String, _ work: @escaping (ExtensionCatalogue.Theme) async -> String?) {
        guard let theme = model.catalogue.index?.theme(id) else { return }
        Task { if let said = await work(theme) { HUD.tip(said) } }
    }
}

/// One tile: what the gallery draws, from the model in Pilot and from a fixture in a render.
struct ThemeCatalogueTile: Identifiable, Equatable {
    let id: String
    /// Its colours and display face.
    let theme: PilotTheme
    /// Who made it, a GitHub handle; nil for Pilot's own.
    let author: String?
    let standing: ThemeCatalogueModel.Standing
    var applied = false
    /// What it is doing now ("Getting 2 of 5…"), and why its last press failed.
    var busy: String?
    var failure: String?
    /// Its card picture, which its desk alone reads, so the tiles never change as pictures land.
    var card: ThemeCatalogueModel.Card?

    /// In your themes, downloaded or built in: what Installed lists and Remove takes.
    var inYourThemes: Bool { standing != .get }

    /// The same card is the same object, never its picture compared.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.theme == b.theme && a.author == b.author && a.standing == b.standing && a.applied == b.applied
            && a.busy == b.busy && a.failure == b.failure && a.card === b.card
    }
}

/// The gallery under Look's bar: its filters and search, then the tiles, or a line while the index is read, out of reach
/// or empty.
struct ThemeCatalogueGallery: View {
    @Environment(\.ink) private var ink
    let tiles: [ThemeCatalogueTile]
    let load: ExtensionCatalogueModel.Load
    /// When the tiles' catalogue was read, while Pilot can't read it again; nil while it is current.
    var readAt: Date?
    var actions = Actions()
    @State private var filter = Filter.all
    @State private var query = ""
    /// The tile Remove asks about.
    @State private var removing: ThemeCatalogueTile?
    /// A part built a piece at a time fills the grid a row a frame (`grid`); one built whole, and a render, has no stage.
    @Environment(\.buildStage) private var stage
    /// The rows shown while the grid first fills; nil once filled.
    @State private var rows: Int? = 1
    /// The grid's columns at its width while it fills.
    @State private var columns = 4

    struct Actions {
        var get: (String) -> Void = { _ in }
        var apply: (String) -> Void = { _ in }
        var remove: (String) -> Void = { _ in }
        var retry: () -> Void = {}
        /// A tile scrolled in: its picture is wanted while it shows; the work stops as it leaves.
        var appear: (String) async -> Void = { _ in }
        /// The pointer rested on a tile's Get, or left it: its files come ahead of the click.
        var rest: (String, Bool) -> Void = { _, _ in }
    }

    enum Filter: CaseIterable {
        case all, installed, updates, others

        var title: String {
            switch self {
            case .all: "All"
            case .installed: "Installed"
            case .updates: "Updates"
            case .others: "From others"
            }
        }

        func holds(_ tile: ThemeCatalogueTile) -> Bool {
            switch self {
            case .all: true
            case .installed: tile.inYourThemes
            case .updates: tile.standing == .update
            case .others: tile.author != nil
            }
        }
    }

    static let others = "From others: packs that other people made and sent in as pull requests. Each one was checked before it was added, and has no scripts, links or templates."

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            EdgeRule()
            if !tiles.isEmpty {
                if let readAt {
                    Text("Pilot can't reach the catalogue right now. You see it as it was on \(readAt.formatted(date: .abbreviated, time: .shortened)).")
                        .font(ink.ui(12)).foregroundStyle(ink.muted).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.top, 10)
                }
                let shown = shown
                if shown.isEmpty { line(query.isEmpty ? "None here yet." : "No theme matches.") } else { grid(shown) }
            } else if case .failed(let why) = load {
                line("Pilot can't reach the catalogue right now.", detail: "Your themes still work. Pilot tries again when you come back here.", why: why, retry: true)
            } else if load == .loaded {
                line("Pilot's catalogue has no themes for this style yet.")
            } else {
                line("Reading Pilot's catalogue…")
            }
        }
        .confirmationDialog("Remove \(removing?.theme.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) { if let id = removing?.id { actions.remove(id) }; removing = nil }
        } message: {
            // An Update tile's pack differs from the catalogue's (an older copy, or one you edited): Get brings back only theirs.
            Text(Self.removeNote(removing?.standing))
        }
    }

    /// Remove's question: what goes, and whether Get brings it back.
    static func removeNote(_ standing: ThemeCatalogueModel.Standing?) -> String {
        switch standing {
        case .update: "This deletes its folder and pictures, with any change you made to it. You can't undo it."
        // One of Pilot's own is only hidden: its pack stays in the app.
        case .builtIn: "This removes it from your themes. Press Get to bring it back."
        default: "This deletes its folder and pictures. Press Get to bring it back from the catalogue."
        }
    }

    private var shown: [ThemeCatalogueTile] {
        let picked = tiles.filter(filter.holds), q = query.trimmingCharacters(in: .whitespaces)
        // Extensions' search (ExtensionCatalogue.search): the same ranking and typo tolerance.
        return q.isEmpty ? picked : FuzzyRanker.Filter(q).filter(picked) { [$0.theme.name, $0.id, $0.author ?? "Pilot"] }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(Filter.allCases, id: \.self) { f in
                    let count = tiles.filter(f.holds).count
                    Button { withAnimation(Kit.change) { filter = f } } label: { Chip(text: f.title, on: filter == f, count: "\(count)") }
                        .buttonStyle(.kitPress)
                        .accessibilityLabel("\(f.title), \(count)")
                        .accessibilityAddTraits(filter == f ? .isSelected : [])
                }
                InfoMark(text: Self.others)
            }
            Spacer(minLength: 12)
            SearchBox(prompt: "Search \(ExtensionsPageView.plural(tiles.count, "theme"))", text: $query).frame(maxWidth: 220)
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
    }

    static let tileWidth: CGFloat = 270, spacing: CGFloat = 14, inset: CGFloat = 18

    private func grid(_ shown: [ThemeCatalogueTile]) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.tileWidth), spacing: Self.spacing, alignment: .top)], spacing: Self.spacing) {
                ForEach(shown.prefix(stage == nil ? .max : rows.map { $0 * columns } ?? .max)) { tile in
                    ThemeTile(tile: tile, actions: actions) { removing = tile }.equatable().task(id: tile.id) { await actions.appear(tile.id) }
                }
            }
            .padding(Self.inset)
        }
        .fadesAtEdges(.top)
        .onGeometryChange(for: Int.self) {
            PageFlow.columns($0.size.width - Self.inset * 2, column: Self.tileWidth, gap: Self.spacing)
        } action: { if rows != nil { columns = $0 } }
        // The first fill, whether the index was read already or arrives now (the grid shows once there are tiles): the
        // top row in the page's first frame, then a row each frame after its commit (slow-pages: all 29 desks in one frame
        // held Sven's first visit 634 ms). Core Animation commits only as the run loop goes to sleep, so rows added back to
        // back were all built before the first was drawn.
        .onScrollPhaseChange { _, phase in TileDesks.shared.scrolling = phase.isScrolling }
        .task {
            // No desk is drawn while the grid fills: its width settles once the scroller shows, and one drawn before
            // would be drawn again.
            TileDesks.shared.filling = stage != nil
            while stage != nil, let row = rows, row * columns < shown.count, !Task.isCancelled {
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in AfterCommit.observe(repeats: false) { done.resume() } }
                rows = row + 1
            }
            rows = nil
            TileDesks.shared.filling = false
            guard !Task.isCancelled else { return }
            // Then the desks no tile has asked for yet, so a scroll finds them drawn.
            TileDesks.shared.ahead(shown.map(\.theme))
        }
    }

    private func line(_ text: String, detail: String? = nil, why: String? = nil, retry: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).font(ink.ui(13, .medium)).foregroundStyle(ink.text)
            if let detail { Text(detail).font(ink.ui(12)).foregroundStyle(ink.muted).fixedSize(horizontal: false, vertical: true) }
            if let why { FinePrint(text: ExtensionsPageView.why(why)) }
            if retry { Button("Try again", action: actions.retry).buttonStyle(.pilot) }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A pack's tile: its desk, its name in its own face, who made it, and what it can do now. Drawn again only when its tile
/// changed or the window's style did: one tile's Get, Apply or picture never redraws the others.
private struct ThemeTile: View, Equatable {
    @Environment(\.ink) private var ink
    let tile: ThemeCatalogueTile
    let actions: ThemeCatalogueGallery.Actions
    let askRemove: () -> Void

    /// The actions are the page's, the same whatever the tile; `askRemove` holds only the tile.
    nonisolated static func == (a: Self, b: Self) -> Bool { a.tile == b.tile }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ink.blockRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            desk.frame(height: 150).padding(6)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(tile.theme.name).display(16, face: tile.theme.face).foregroundStyle(ink.text).lineLimit(1)
                    Spacer(minLength: 6)
                    action
                }
                .frame(height: 28)
                HStack(spacing: 6) {
                    author
                    Text("· \(standingWords)").font(ink.ui(11.5)).foregroundStyle(ink.text2).lineLimit(1)
                    Spacer(minLength: 6)
                    if tile.busy == nil, !tile.applied, tile.inYourThemes { quiet("Remove", askRemove) }
                }
                if let failure = tile.failure { FinePrint(text: failure, color: ink.red).lineLimit(3) }
            }
            .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 10)
        }
        .background(ink.raised, in: shape)
        .overlay { shape.strokeBorder(tile.applied ? ink.accent : ink.line, lineWidth: tile.applied ? 1.5 : 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(tile.theme.name), \(standingWords)")
    }

    private var desk: some View {
        let shape = RoundedRectangle(cornerRadius: ink.radius(6), style: .continuous)
        return TileDesk(theme: tile.theme, card: tile.card, scale: ink.style.scale).equatable()
            .clipShape(shape)
            .overlay { shape.strokeBorder(ink.line, lineWidth: 1) }
            .accessibilityHidden(true)
    }

    /// The tile's one button: Get, Update, Apply, or In use; what it is doing while it works.
    @ViewBuilder private var action: some View {
        if let busy = tile.busy {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(busy).font(ink.ui(12)).foregroundStyle(ink.text2).lineLimit(1)
            }
        } else if tile.applied {
            Label("In use", systemImage: "checkmark").font(ink.ui(12)).foregroundStyle(ink.text2)
        } else {
            switch tile.standing {
            case .get: Button("Get") { actions.get(tile.id) }.buttonStyle(.pilot).onHover { actions.rest(tile.id, $0) }
            case .update: Button("Update") { actions.get(tile.id) }.buttonStyle(.pilotPrimary)
            case .installed, .builtIn: Button("Apply") { actions.apply(tile.id) }.buttonStyle(.pilot)
            }
        }
    }

    private var standingWords: String {
        switch tile.standing {
        case .get: "Not installed"
        case .installed: "Installed"
        case .update: "Update out"
        case .builtIn: tile.standing.label
        }
    }

    /// "Pilot" for Pilot's own; "by <handle>" with a mark for someone else's, so only those carry one.
    private var author: some View {
        HStack(spacing: 4) {
            if let author = tile.author {
                Image(systemName: "person.crop.circle").font(ink.ui(11)).accessibilityHidden(true)
                Text("by \(author)").lineLimit(1)
            } else {
                Text("Pilot").lineLimit(1)
            }
        }
        .font(ink.ui(11.5))
        .foregroundStyle(ink.text2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tile.author.map { "By \($0), not by Pilot" } ?? "By Pilot")
    }

    private func quiet(_ title: String, _ press: @escaping () -> Void) -> some View {
        Button(title, action: press).buttonStyle(.plain).font(ink.ui(11.5, .medium)).foregroundStyle(ink.text2)
    }
}

/// A tile's desk, drawn in its own pack's style rather than the window's, so a theme switch redraws each tile's frame and
/// never its desk (W155 Q434, Sven 2026-11-28: a switch with the catalogue showing held the main thread, which runs the
/// key tap). Its windows are one picture (TileDesks) over its card picture, a layer of its own: a picture that lands
/// redraws that layer alone (speed spec T11). Drawn again only when its pack or the window's scale change.
private struct TileDesk: View, Equatable {
    let theme: PilotTheme
    let card: ThemeCatalogueModel.Card?
    let scale: Double

    nonisolated static func == (a: Self, b: Self) -> Bool { a.theme == b.theme && a.card === b.card && a.scale == b.scale }

    var body: some View {
        DeskPicture(theme: theme, scale: scale)
            .background { CardPicture(card: card) }
            .style(StyleTokens.of(.instrument, theme: theme).scaled(scale))
    }
}

/// A desk's windows as one picture at the desk's size: the one kept, else nothing until TileDesks has drawn it.
private struct DeskPicture: View {
    @Environment(\.displayScale) private var display
    let theme: PilotTheme
    let scale: Double
    /// Counts the pictures drawn for this tile, so one that lands draws it again.
    @State private var landed = 0

    var body: some View {
        GeometryReader { g in
            let desk = TileDesks.Desk(theme: theme, size: g.size, scale: scale, display: display)
            let _ = landed
            let picture = TileDesks.shared.kept(desk)
            Color.clear
                .overlay { if let picture { Image(nsImage: picture).resizable() } }
                .task(id: desk) { if picture == nil, await TileDesks.shared.draw(desk) { landed += 1 } }
        }
    }
}

/// Themes › Catalogue's desks, each drawn once into a picture at its tile's size and kept while the tab is open (Sven on
/// build 3995, 2026-12-21: scrolling the tab still lagged). A desk is a hundred-odd views: alive in the grid, every frame of
/// a scroll walked each one in view again (SwiftUI's display list), 8 to 10 ms of the main thread a 40 pt step, and a row
/// of four built as it scrolled in held a frame 100 to 180 ms. Drawn here a desk costs 15 to 30 ms once, so one is drawn
/// at a time with a refresh free after it, so a frame goes out between two: the newest a tile asked for first, as it is
/// the one in view, then those `ahead` asked for, never while the grid scrolls. A tile that leaves before its turn is let
/// go.
@MainActor
final class TileDesks {
    static let shared = TileDesks()

    /// A desk as drawn: its pack, its size and scale.
    struct Desk: Hashable {
        let theme: PilotTheme
        let size: CGSize
        let scale: Double
        let display: CGFloat

        nonisolated func hash(into hasher: inout Hasher) {
            hasher.combine(theme.id)
            hasher.combine(size.width)
            hasher.combine(size.height)
            hasher.combine(scale)
            hasher.combine(display)
        }
    }

    private var kept: [Desk: NSImage] = [:]
    /// The desks tiles are waiting for, the newest last.
    private var asked: [(desk: Desk, id: UUID, done: CheckedContinuation<Bool, Never>)] = []
    /// The packs whose desks are drawn when no tile waits, the first first, at the size the last tile asked at.
    private var later: [PilotTheme] = []
    private var last: Desk?
    private var turning = false
    /// While the grid fills a row a turn, nothing is drawn; while it scrolls, only the desks tiles wait for.
    var filling = false { didSet { turn() } }
    var scrolling = false { didSet { turn() } }

    /// `desk` as drawn before, nil when it is not.
    func kept(_ desk: Desk) -> NSImage? { kept[desk] }

    /// `desk` drawn in its turn; false when its tile left first or it has no size. A desk at a new size (the window
    /// resized) lets the pictures at the old one go.
    func draw(_ desk: Desk) async -> Bool {
        guard desk.size.width >= 1, desk.size.height >= 1 else { return false }
        if kept[desk] != nil { return true }
        if let last, last.size != desk.size || last.scale != desk.scale || last.display != desk.display { kept = [:] }
        last = desk
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                asked.append((desk, id, done))
                turn()
            }
        } onCancel: {
            Task { @MainActor in self.letGo(id) }
        }
    }

    /// `themes`' desks drawn at the size the last tile asked at, once no tile waits.
    func ahead(_ themes: [PilotTheme]) {
        later = themes
        turn()
    }

    /// The tab closed: the pictures go, and every tile still waiting hears nil.
    func drop() {
        kept = [:]
        later = []
        filling = false
        for wait in asked { wait.done.resume(returning: false) }
        asked = []
    }

    private func letGo(_ id: UUID) {
        guard let i = asked.firstIndex(where: { $0.id == id }) else { return }
        asked.remove(at: i).done.resume(returning: false)
    }

    /// The next desk to draw: the newest a tile waits for, else the first drawn ahead not kept yet (not while the grid
    /// scrolls); nil for none.
    private func next() -> Desk? {
        guard !filling else { return nil }
        if let wait = asked.last { return wait.desk }
        guard !scrolling, let last else { return nil }
        later.removeAll { kept[Desk(theme: $0, size: last.size, scale: last.scale, display: last.display)] != nil }
        return later.first.map { Desk(theme: $0, size: last.size, scale: last.scale, display: last.display) }
    }

    /// One desk after a frame's worth of free time, then the next turn.
    private func turn() {
        guard !turning, next() != nil else { return }
        turning = true
        Task {
            try? await Task.sleep(for: Self.free)
            turning = false
            guard let desk = next() else { return }
            if kept[desk] == nil { make(desk) }
            if let wait = asked.popLast() { wait.done.resume(returning: true) } else { later.removeFirst() }
            turn()
        }
    }

    /// The main thread left free before each desk: a frame at 60 Hz, two at 120.
    private static let free = Duration.milliseconds(17)

    /// The desk's windows over a clear wallpaper, drawn at its size.
    private func make(_ desk: Desk) {
        let renderer = ImageRenderer(content: LookDesk(colors: ThemeColors(desk.theme), picture: Self.clear)
            .style(StyleTokens.of(.instrument, theme: desk.theme).scaled(desk.scale))
            .frame(width: desk.size.width, height: desk.size.height))
        renderer.scale = desk.display
        renderer.isOpaque = false
        kept[desk] = renderer.nsImage
        SpeedCounts.add("catalogue desks drawn")
    }

    /// A wallpaper that draws nothing, so LookDesk's own fills none of the desk and the card shows through.
    private static let clear = Image(nsImage: NSImage(size: NSSize(width: 1, height: 1)))
}

/// The card's picture filling the desk over the pack's well, cut at the desk's edge to its corners as LookDesk's
/// wallpaper is: the one view of a tile that reads its card.
private struct CardPicture: View {
    @Environment(\.ink) private var ink
    let card: ThemeCatalogueModel.Card?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ink.radius(8), style: .continuous)
        // Hits cut at the desk too, as MiniDesktop's: the clip alone leaves a filled picture's overflow taking clicks.
        ink.well
            .overlay { if let image = card?.image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) } }
            .clipShape(shape)
            .contentShape(shape)
    }
}
