import AppKit

import PilotCore
import SwiftUI

/// Home in the panel (pilot-ui-redesign T6, round 2's shots 7c-home and 7c-search): the date and the greeting, Hyper's
/// state (or what needs you) beside them, one search over every setting, page and bind (⌘F), then the four switches
/// that matter, the Pilot menu's own (Dropdown.Switch.four), as tiles; Your keys, the keyboard coloured by how often each
/// key's bind ran, with one bind to try (Sven, Q887); Jump back in, the settings changed last with their values; the
/// workspaces, today's presses and the binds pressed most (home-layout: Home fills a big window). While the search holds
/// words its results take the switches' place, grouped by tab path with each value;
/// ↑↓ pick one, Return opens it. The switches carry the accent; the rest is neutral.
struct InstrumentHome: View {
    @Environment(Engine.self) private var engine
    @Environment(\.style) private var style
    @Environment(\.homeSources) private var sources
    /// The window: its words are the search's, so ⌘F on any tab and Home's field are one search. None in a page render.
    @Environment(AppWindowModel.self) private var model: AppWindowModel?
    @Environment(\.searchHits) private var windowHits
    let go: (AppPlace) -> Void
    @State private var ownQuery = ""
    @State private var ownHits = SearchHitsModel()
    @FocusState private var searching: Bool

    /// The panel's side margin, as drawn.
    static let side: CGFloat = 30

    /// The clock Home draws its date and today from. Reading the window's open hour draws them again at an open in a later
    /// hour: a warm spare built Home before its open (speed T24), and the open changes nothing else Home reads.
    private var now: Date {
        _ = model?.openHour
        return sources.now(.now)
    }

    var body: some View {
        let query = Binding(get: { model?.query ?? ownQuery }, set: { if let model { model.query = $0 } else { ownQuery = $0 } })
        let hits = windowHits ?? ownHits
        let typed = !query.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty
        VStack(alignment: .leading, spacing: 0) {
            head(hits: hits, typed: typed)
            field(query, hits: hits).padding(.top, 14)
            let now = self.now, recent = sources.recent()
            // The cards' arrangement follows the room under the search, known as it lays out: no size is read back into state,
            // so a first visit builds once.
            GeometryReader { room in
                ScrollView {
                    if typed {
                        SearchResultsList(hits: hits) { open($0) }.padding(.top, 12)
                    } else {
                        // Built a piece at a time on a first visit, as every page is (Staged, PageDeck.buildInView): the
                        // switches, then each card, so no frame waits on all of them.
                        VStack(spacing: HomeGrid.spacing) { Staged {
                            HomeSwitches()
                            HomeCards(mode: .init(room.size), now: now, recent: recent, schema: sources.schema, open: place) { key, place in
                                if let model { model.go(place); model.ring(key) } else { go(place) }
                            }
                            .equatable()
                        } }
                        .padding(.top, 14).padding(.bottom, 12)
                    }
                }
                .scrollIndicators(.never)
                .fadesAtEdges(.top)
            }
        }
        .padding(.horizontal, Self.side).padding(.top, 20)
        // A big window (Sven on build 3160, a tiled window about 1700 by 1290: "a lot of open space"): the grid fills it up
        // to HomeGrid.most wide, centred past that.
        .frame(maxWidth: HomeGrid.most + Self.side * 2, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: ownQuery, initial: true) { if windowHits == nil { ownHits.refresh(ownQuery, engine: engine, schema: sources.schema) } }
        .modifier(TakesSearchKey(requests: model?.searchRequests, searching: $searching))
        .onPageArrive { if model?.searchOpen == true { searching = true } }
    }

    /// The date line and the greeting; beside them Hyper's state, what needs you, or how many settings match.
    private func head(hits: SearchHitsModel, typed: Bool) -> some View {
        // The settings process shows the main app's problems: its own engine runs no tiler and reads no secure input.
        let problems = SettingsRole.isOn ? SettingsMirror.shared.problems
            : engine.homeProblems
        return HStack(alignment: .lastTextBaseline, spacing: 12) {
            // Now, not the schedule's date: a warm spare's window ticked before its open, if at all.
            TimelineView(.everyMinute) { _ in
                let date = now
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.stamp(date)).styleText(\.eyebrow).foregroundStyle(style.color(\.text3))
                    // The display face at the shot's 31 pt, so the switches and Jump back in fit the panel unscrolled.
                    Text(HomeGreeting.good(at: date)).font(style.font(\.display, size: 31)).tracking(-0.6).foregroundStyle(style.color(\.text))
                        .lineLimit(1).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                }
            }
            Spacer(minLength: 8)
            if typed {
                let n = hits.hits.matches
                Text(n == 1 ? "1 setting matches" : "\(n) settings match").styleText(\.body).foregroundStyle(style.color(\.text3))
            } else if let problem = problems.first {
                let fix = HomeFix.of(problem, go: go, restartTiler: HomeFix.restartTiler(engine))
                Button { fix?.run() } label: {
                    Text(problems.count > 1 ? "\(problems.count) things need you" : problem.title).styleText(\.body)
                        .foregroundStyle(style.color(\.warn)).lineLimit(1)
                }
                .buttonStyle(.plain).disabled(fix == nil).help(fix?.title ?? problem.detail ?? problem.title)
            } else if SettingsRole.isOn, let line = SettingsMirror.shared.statusLine {
                Text(line).styleText(\.body).foregroundStyle(style.color(\.text3)).lineLimit(1)
            } else {
                Text("Hyper \(engine.hyperSwitch.isOn ? "on" : "off") · \(engine.settings.layerKeys.label)")
                    .styleText(\.body).foregroundStyle(style.color(\.text3)).lineLimit(1)
            }
        }
    }

    /// Home's search field: the panel's width, ⌘F's cap while empty, a clear button once typed in; focused, an accent ring.
    private func field(_ query: Binding<String>, hits: SearchHitsModel) -> some View {
        let shape = RoundedRectangle(cornerRadius: style.radii.card, style: .continuous)
        return HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundStyle(style.color(\.text3)).accessibilityHidden(true)
            TextField("Search settings, pages, binds", text: query,
                      prompt: Text("Search settings, pages, binds").foregroundStyle(style.color(\.text3)))
                .textFieldStyle(.plain).styleText(\.search).foregroundStyle(style.color(\.text)).focused($searching)
                .onSubmit { if let hit = hits.picked { open(hit) } }
                .searchKeys(hits)
                .onExitCommand { query.wrappedValue = ""; model?.searchOpen = false; searching = false }
            if query.wrappedValue.isEmpty {
                InstrumentKey(text: "⌘F").accessibilityHidden(true)
            } else {
                Button { query.wrappedValue = "" } label: { Image(systemName: "xmark").font(.system(size: 14)) }
                    .buttonStyle(.plain).foregroundStyle(style.color(\.text3)).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 16).frame(height: style.points(44))
        .background(style.color(\.raised), in: shape)
        .overlay { shape.strokeBorder(style.color(searching ? \.accent : \.line), lineWidth: searching ? 1.5 : 1) }
        .contentShape(shape)
        .onTapGesture { searching = true }
    }

    /// Opens a page a card links to.
    private func place(_ place: AppPlace) {
        if let model { model.go(place) } else { go(place) }
    }

    private func open(_ hit: SearchHits.Hit) {
        if let model { model.open(hit); return }
        switch hit.target {
        case .setting(_, let place), .place(let place): go(place)
        case .bind, .pane: break
        }
        ownQuery = ""
    }

    /// "THU 19 NOV · 19:42", the eyebrow's capitals.
    static func stamp(_ date: Date) -> String {
        TopBarClockFormat.date.text(date) + " · " + TopBarClockFormat.time24.text(date)
    }
}

/// The cards under the switches, arranged for the window's room (HomeGrid.Mode). Equal while the room keeps its arrangement,
/// so a window being resized draws no card again.
private struct HomeCards: View, @MainActor Equatable {
    @Environment(Engine.self) private var engine
    let mode: HomeGrid.Mode
    let now: Date
    let recent: [String]
    let schema: () -> SettingsSchema
    let open: (AppPlace) -> Void
    let openSetting: (String, AppPlace) -> Void

    /// `now` is a new date each time Home draws; the cards show no more of it than the hour.
    static func == (a: HomeCards, b: HomeCards) -> Bool {
        a.mode == b.mode && a.recent == b.recent && Calendar.current.isDate(a.now, equalTo: b.now, toGranularity: .minute)
    }

    var body: some View {
        // The binds are read here and the presses under it: a press reads no bind again. Only the big board draws pictures.
        HomeCardsShown(cards: self, binds: HomeBinds(engine: engine, pictures: mode == .big))
    }
}

private struct HomeCardsShown: View {
    @Environment(Engine.self) private var engine
    @Environment(\.pageShown) private var shown
    let cards: HomeCards
    let binds: HomeBinds
    @State private var held = HomeHeld()
    /// The layout's letters, read again as Home shows and when the layout changes.
    @State private var boards = KeyboardCaptions.current

    var body: some View {
        let mode = cards.mode, now = cards.now, open = cards.open
        let use = HomeKeyUse(binds: binds, counts: held.counts(engine, shown: shown), board: boards.compact, functionRow: mode == .big, engine: engine)
        // Beside the keyboard the bind to try is the keyboard card's own.
        let never = mode == .big || mode == .small ? use.never : nil
        HomeCardGrid(mode: mode, never: never != nil) { Staged {
            if mode != .small { HomeKeysCard(use: use, boards: boards, mode: mode) }
            if mode.busiestOnTop { HomeBusiestCard(now: now, board: boards.compact, open: open) }
            if let never { HomeNeverCard(never: never, page: never.page(binds), row: mode == .small, open: open) }
            HomeJumpBack(keys: cards.recent, schema: cards.schema, open: cards.openSetting)
            HomeWorkspacesCard(open: open)
            HomeTodayCard(now: now, wide: mode == .big)
            if !mode.busiestOnTop { HomeBusiestCard(now: now, board: boards.compact, open: open) }
        } }
        .onPageArrive(readBoards)
        .onReceive(DistributedNotificationCenter.default().publisher(for: InstrumentBindsPage.inputSourceChanged)) { _ in readBoards() }
    }

    private func readBoards() {
        let read = KeyboardCaptions.reload()
        if read.compact != boards.compact { boards = read }
    }
}

/// A Home card (home-layout): its eyebrow, a link to the page it glances at, then its content, on the card surface and
/// as tall as the grid gives it, its content at the top.
struct HomeCard<Content: View>: View {
    @Environment(\.style) private var style
    let title: String
    var trailing: String?
    /// A quieter word after the eyebrow.
    var note: String?
    /// The keyboard's colours, from Rarely to Often, at the right.
    var heat = false
    /// The page the eyebrow's link opens, its title the link's words.
    var page: AppPage?
    var open: (AppPlace) -> Void = { _ in }
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                InstrumentEyebrow(text: title, role: \.text2)
                if let trailing { Text(trailing).styleText(\.small).foregroundStyle(style.color(\.text2)).lineLimit(1) }
                if let note { Text(note).styleText(\.small).foregroundStyle(style.color(\.quiet)).lineLimit(1) }
                Spacer(minLength: 8)
                if heat { HomeHeatScale() }
                if let page {
                    Button { open(AppPlace(page)) } label: {
                        HStack(spacing: 3) {
                            // The page's name, or Open when the eyebrow already says it.
                            Text(page.title.lowercased() == title.lowercased() ? "Open" : page.title)
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        }
                        .styleText(\.small).foregroundStyle(style.color(\.text2)).contentShape(.rect)
                    }
                    .buttonStyle(FacePress()).help("Open \(page.title)")
                }
            }
            .padding(.horizontal, 16).frame(height: style.points(40))
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .styleSurface(\.card)
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}

/// Home's four switches as tiles (Dropdown.Switch.four, T4's one model; the Pilot menu's tile, home-layout): the glyph
/// in its disc, ink while on, a hairline ring while off; the name over its state in mono, the launcher's key, how many
/// keys are bound, else on or off; the switch at the end is what you click.
private struct HomeSwitches: View {
    @Environment(Engine.self) private var engine
    @Environment(\.style) private var style

    var body: some View {
        let switches = engine.quickSwitches, layerKeys = engine.settings.layerKeys
        HomeTileRow {
            ForEach(Dropdown.Switch.four, id: \.self) { which in
                let on = switches[which].isOn
                let shape = RoundedRectangle(cornerRadius: style.radii.card, style: .continuous)
                HStack(spacing: 12) {
                    Image(systemName: which.symbol(layerKeys: layerKeys))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(style.color(on ? \.onInverse : \.text3))
                        .frame(width: 30, height: 30)
                        .background { if on { Circle().fill(style.color(\.inverse)) } }
                        .overlay { if !on { Circle().strokeBorder(style.color(\.line2)) } }
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(which.title).styleText(\.row).foregroundStyle(style.color(\.text)).lineLimit(1)
                        Text(state(which, on: on)).styleText(\.mono).foregroundStyle(style.color(\.text2)).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Toggle(which.title, isOn: Binding(get: { on }, set: { _ in switches[which].toggle() }))
                        .labelsHidden().toggleStyle(InstrumentSwitchStyle())
                }
                .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: style.points(58), alignment: .leading)
                .background(style.color(\.raised), in: shape)
                .overlay { shape.strokeBorder(style.color(\.line)) }
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Switches")
    }

    /// "Hyper+Space", "57 bound", "off".
    private func state(_ which: Dropdown.Switch, on: Bool) -> String {
        guard on else { return "off" }
        switch which {
        case .launcher: return engine.binds.store.trigger(for: Dropdown.launcherAction)?.label ?? "no key"
        case .hyper: return "\(engine.binds.store.binds.count) bound"
        default: return "on"
        }
    }
}

/// Jump back in: the settings changed last, newest first, each its name, its page and its value; a click opens its page
/// and rings its row. Until one changes, a line says what will show here.
private struct HomeJumpBack: View {
    @Environment(\.style) private var style

    /// The most it lists: what the window's first size holds beside the workspaces, the switches and the cards under them
    /// unscrolled (HomeRecent keeps six).
    static let most = 5
    let keys: [String]
    let schema: () -> SettingsSchema
    /// Opens a setting's page, its key to ring.
    let open: (String, AppPlace) -> Void

    var body: some View {
        let rows = keys.isEmpty ? [] : Self.rows(keys, schema: schema())
        HomeCard(title: "Jump back in") {
            if rows.isEmpty {
                Text("The settings you change show up here, with what you set them to.").styleText(\.caption).foregroundStyle(style.color(\.text3))
                    .padding(.horizontal, 16).frame(height: style.points(40))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { EdgeRule() }
            }
            ForEach(rows, id: \.key) { row in
                Button { open(row.key, row.place) } label: {
                    // Where not all of it fits, the page's name goes first.
                    ViewThatFits(in: .horizontal) {
                        line(row, page: true)
                        line(row, page: false)
                    }
                    .lineLimit(1)
                    .padding(.horizontal, 16).frame(height: style.points(40))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(row.label)
                .accessibilityLabel("\(row.name), \(row.place.page.title)").accessibilityValue(row.value).accessibilityHint(row.label)
                .overlay(alignment: .top) { RowRule(first: row.key == rows.first?.key) }
            }
        }
    }

    /// A long value shortens in its middle before the setting's name gives way; a short one stays whole.
    private func line(_ row: Row, page: Bool) -> some View {
        let short = row.value.count <= 12
        return HStack(spacing: 8) {
            Text(row.name).styleText(\.row).foregroundStyle(style.color(\.text)).layoutPriority(1)
            if page { Text(row.place.page.title).styleText(\.body).foregroundStyle(style.color(\.text3)).fixedSize() }
            Text(row.value).styleText(\.mono).foregroundStyle(style.color(\.text2)).truncationMode(.middle)
                .fixedSize(horizontal: short, vertical: false)
                .frame(minWidth: short ? nil : 80, maxWidth: 220, alignment: .trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    struct Row {
        let key: String
        let label: String
        let place: AppPlace
        let value: String
        var name: String { HomeJumpBack.name(label: label, key: key) }
    }

    /// The keys still in the schema, their labels, pages and values now; secrets never listed.
    @MainActor static func rows(_ keys: [String], schema: SettingsSchema) -> [Row] {
        let all = Dictionary(schema.sorted.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        return keys.compactMap { key -> Row? in
            guard let setting = all[key], setting.kind != .secret, let place = AppPlace.named(setting.page),
                  let value = try? schema.get(key) else { return nil }
            return Row(key: key, label: setting.label, place: place, value: SearchHits.words(value, kind: setting.kind))
        }
        .prefix(most).map(\.self)
    }

    /// A setting's name, short enough to scan (Sven on build 3160: a row was the setting's whole sentence): its label up
    /// to the first colon or semicolon when that is short ("Top bar background"), else its key's last word in plain words
    /// ("menu.browserHistory": "Browser history", "menu.fallbacks": "Fallbacks"). The whole label is the row's help.
    static func name(label: String, key: String) -> String {
        let lead = String(label.prefix { $0 != ":" && $0 != ";" }).trimmingCharacters(in: .whitespaces)
        if lead.count <= 34 { return lead }
        let last = key.split(separator: ".").last.map(String.init) ?? key
        // A run of capitals stays one word ("recordFPS": "Record FPS").
        var words = "", previous: Character?
        for c in last {
            if c.isUppercase, previous?.isUppercase == true { words.append(c) }
            else if c.isUppercase, !words.isEmpty { words += " " + c.lowercased() }
            else { words.append(c) }
            previous = c
        }
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

/// The workspaces at a glance (home-layout): each numbered tile, the focused one ringed in the signal's line, its apps'
/// icons and names; the tiler down, a line in their place. The menu's own cells (TilerService.homeCells).
private struct HomeWorkspacesCard: View {
    @Environment(Engine.self) private var engine
    @Environment(\.style) private var style
    let open: (AppPlace) -> Void

    @Environment(\.pageShown) private var shown
    @State private var held = HomeHeld()

    var body: some View {
        let (answering, cells, focused) = held.workspaces(engine, shown: shown)
        HomeCard(title: "Workspaces", trailing: answering ? nil : "Stopped", page: .workspaces, open: open) {
            if !answering {
                Text("Tiling is stopped. Your workspaces come back when it starts again.").styleText(\.caption).foregroundStyle(style.color(\.text3))
                    .padding(.horizontal, 16).frame(minHeight: style.points(40), alignment: .leading)
                    .overlay(alignment: .top) { EdgeRule() }
            }
            ForEach(cells, id: \.name) { cell in
                let current = cell.name == focused
                let shape = RoundedRectangle(cornerRadius: style.radii.control + 2, style: .continuous)
                HStack(spacing: 10) {
                    Text(cell.name).font(style.font(\.key, size: 12)).lineLimit(1)
                        .foregroundStyle(style.color(current ? \.text : cell.apps.isEmpty ? \.text3 : \.text2))
                        .frame(width: 26, height: 26)
                        .background(style.color(\.raised), in: shape)
                        .overlay { shape.strokeBorder(style.color(current ? \.accentLine : \.line), lineWidth: current ? 1.5 : 1) }
                    HStack(spacing: 3) {
                        ForEach(Array(cell.apps.prefix(4).enumerated()), id: \.offset) { _, name in
                            if let icon = cell.bundles[name].flatMap(AppsModule.icon(bundle:)) ?? AppsModule.icon(named: name) {
                                Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                            }
                        }
                    }
                    Text(cell.apps.isEmpty ? "Empty" : cell.apps.joined(separator: ", ")).styleText(\.body)
                        .foregroundStyle(style.color(cell.apps.isEmpty ? \.text3 : current ? \.text : \.text2)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16).frame(height: style.points(40))
                .overlay(alignment: .top) { RowRule(first: cell.name == cells.first?.name) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Workspace \(cell.name)\(current ? ", focused" : "")")
                .accessibilityValue(cell.apps.isEmpty ? "Empty" : cell.apps.joined(separator: ", "))
            }
        }
    }
}

/// Today (home-layout): how many binds ran, and when, as a bar an hour; the hour now a step brighter. Neutral ink, so the
/// signal stays Hyper's. The engine's own count (`pilot status --part today`).
private struct HomeTodayCard: View {
    @Environment(Engine.self) private var engine
    @Environment(\.style) private var style
    @Environment(\.pageShown) private var shown
    let now: Date
    /// Across the whole grid: the number at the left, the bars beside it.
    let wide: Bool
    @State private var held = HomeHeld()

    var body: some View {
        let today = held.today(engine, shown: shown)
        let total = today.total(now: now), hours = today.hours(now: now)
        let hour = Calendar.current.component(.hour, from: now)
        HomeCard(title: "Today") {
            let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 12)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            layout {
                HStack(alignment: .lastTextBaseline, spacing: 8) {
                    Text("\(total)").font(style.font(\.display, size: 30)).tracking(-0.6).foregroundStyle(style.color(\.text))
                    Text(total == 0 ? "No binds run yet today." : "binds run since midnight").styleText(\.body).foregroundStyle(style.color(\.text2))
                }
                .frame(width: wide ? 240 : nil, alignment: .leading)
                VStack(spacing: 6) {
                    // The hour now apart from the rest on glass too, where text3 is text2 (Transparency).
                    HomeHourBars(hours: hours, now: hour, bar: style.color(\.quiet), lit: style.color(\.text2), track: style.color(\.line))
                        .frame(minHeight: style.points(80), maxHeight: .infinity)
                    HStack(spacing: 0) {
                        ForEach(["00", "06", "12", "18"], id: \.self) { Text($0).frame(maxWidth: .infinity, alignment: .leading) }
                    }
                    .styleText(\.small).foregroundStyle(style.color(\.text2))
                }
                .accessibilityHidden(true)
            }
            .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 14)
        }
        // A full Most pressed's height: its eyebrow and five rows; alone in its row a little less.
        .frame(minHeight: wide ? style.points(210) : style.points(40) * CGFloat(HomeBusiestCard.most + 1))
    }
}

/// What a card last read from the engine, kept while Home is hidden behind another page: a hidden Home reads nothing
/// that changes on a press or a focus change, so none redraws it (pageShown, as HeldSearch keeps a page's words); shown
/// again, it reads afresh.
@MainActor
final class HomeHeld {
    // Each nil until read once: a page built hidden reads them then, so its first frame has them.
    private var presses: TodayPresses?
    private var all: [String: Int]??
    private var cells: (answering: Bool, cells: [OccupiedWorkspace], focused: String?)?

    func today(_ engine: Engine, shown: Bool) -> TodayPresses {
        if let presses, !shown { return presses }
        let now = engine.today
        presses = now
        return now
    }

    /// Every action's presses of all time; nil when they could not be read. They move with today's.
    func counts(_ engine: Engine, shown: Bool) -> [String: Int]? {
        if let all, !shown { return all }
        _ = (engine.today, engine.pressLog.countsRead)
        let now = engine.pressLog.counts?.counts
        all = .some(now)
        return now
    }

    func workspaces(_ engine: Engine, shown: Bool) -> (Bool, [OccupiedWorkspace], String?) {
        if let cells, !shown { return cells }
        let tiler = engine.observers.tiler
        let now = (tiler.isAnswering, tiler.isAnswering ? tiler.homeCells : [], tiler.focused)
        cells = now
        return now
    }
}

/// The day's 24 bars in one Canvas: one view however many hours, so the card costs a first visit next to nothing.
private struct HomeHourBars: View {
    let hours: [Int]
    let now: Int
    let bar: Color, lit: Color, track: Color

    var body: some View {
        Canvas { context, size in
            let most = max(hours.max() ?? 0, 1), gap: CGFloat = 4
            let width = (size.width - gap * 23) / 24
            context.fill(Path(CGRect(x: 0, y: size.height - 1, width: size.width, height: 1)), with: .color(track))
            for (i, count) in hours.prefix(24).enumerated() where count > 0 {
                let height = max(2, (size.height - 1) * CGFloat(count) / CGFloat(most))
                let rect = CGRect(x: CGFloat(i) * (width + gap), y: size.height - 1 - height, width: width, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: min(2, width / 2)), with: .color(i == now ? lit : bar))
            }
        }
    }
}

/// Most pressed today (home-layout): the binds run most since midnight, each its name, its keys and its count.
private struct HomeBusiestCard: View {
    @Environment(Engine.self) private var engine
    @Environment(\.style) private var style
    let now: Date
    /// Names the keys as the layout in use prints them.
    let board: BindsKeyboard.Board
    let open: (AppPlace) -> Void

    static let most = 5

    @Environment(\.pageShown) private var shown
    @State private var held = HomeHeld()

    var body: some View {
        let top = held.today(engine, shown: shown).top(Self.most, now: now)
        HomeCard(title: "Most pressed", page: .binds, open: open) {
            if top.isEmpty {
                Text("The binds you press most today show here.").styleText(\.caption).foregroundStyle(style.color(\.text3))
                    .padding(.horizontal, 16).frame(minHeight: style.points(40), alignment: .leading)
                    .overlay(alignment: .top) { EdgeRule() }
            }
            ForEach(Array(top.enumerated()), id: \.offset) { i, press in
                HStack(spacing: 10) {
                    Text(engine.action(press.action)?.label ?? press.action).styleText(\.row).foregroundStyle(style.color(\.text)).lineLimit(1)
                    Spacer(minLength: 8)
                    if let trigger = engine.binds.store.trigger(for: press.action) { HomeKeys(trigger: trigger, board: board) }
                    Text("\(press.count)").styleText(\.mono).foregroundStyle(style.color(\.text2)).frame(minWidth: 26, alignment: .trailing)
                }
                .padding(.horizontal, 16).frame(height: style.points(40))
                .overlay(alignment: .top) { RowRule(first: i == 0) }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// ⌘F gives Home's field the keyboard, only while Home shows: one kept hidden behind another page never takes it
/// (page-switch-3); its own modifier, so Home hidden or shown again redraws only this.
private struct TakesSearchKey: ViewModifier {
    @Environment(\.pageShown) private var shown
    let requests: Int?
    var searching: FocusState<Bool>.Binding

    func body(content: Content) -> some View {
        content.onChange(of: requests) { if shown { searching.wrappedValue = true } }
    }
}

// MARK: - The big window (home-layout)

/// Home's width at most, centred past it: a window across an ultrawide screen keeps its cards a readable size.
/// Below `wide` the switches go two to a row and the cards stack in one column.
enum HomeGrid {
    static let most: CGFloat = 1440
    static let wide: CGFloat = 860
    static let spacing: CGFloat = 12

    /// How the cards stand in the room under the search: `big` the keyboard with every name, `three` and `pairs` a smaller
    /// one over three columns or two, `small` one column and no keyboard.
    enum Mode: Equatable {
        case big, three, pairs, small

        /// Most pressed stands beside the keyboard, so it is built with it: what is under it never moves as it lands.
        var busiestOnTop: Bool { self == .big || self == .three }

        init(_ room: CGSize) {
            self = room.width < HomeGrid.wide ? .small : room.width < 1100 ? .pairs : room.width >= 1300 && room.height >= 800 ? .big : .three
        }
    }
}

/// The four switches as tiles: four to a row from `HomeGrid.wide`, two below it. A Layout, so the window's width picks the
/// columns as it lays out, with no state read back from the frame (a first visit builds once).
struct HomeTileRow: Layout {
    var spacing = HomeGrid.spacing

    private func columns(_ width: CGFloat, _ count: Int) -> Int { width >= HomeGrid.wide ? max(count, 1) : 2 }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? HomeGrid.wide
        return CGSize(width: width, height: frames(width, subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(bounds.width, subviews)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        let n = columns(width, subviews.count)
        let cell = ((width - spacing * CGFloat(n - 1)) / CGFloat(n)).rounded(.down)
        var frames: [CGRect] = [], y: CGFloat = 0
        for start in stride(from: 0, to: subviews.count, by: n) {
            let row = start..<min(start + n, subviews.count)
            let height = row.map { subviews[$0].sizeThatFits(ProposedViewSize(width: cell, height: nil)).height }.max() ?? 0
            for (i, _) in row.enumerated() {
                frames.append(CGRect(x: CGFloat(i) * (cell + spacing), y: y, width: cell, height: height))
            }
            y += height + spacing
        }
        return frames
    }
}

/// Home's cards, each row as tall as its tallest. In the order they are built: the keyboard (not in `small`), the binds
/// pressed most where they stand beside it, the bind to try where it has a card of its own (`never`), Jump back in, the
/// workspaces, today, and the binds pressed most in the other arrangements.
struct HomeCardGrid: Layout {
    let mode: HomeGrid.Mode
    let never: Bool
    var spacing = HomeGrid.spacing

    private enum Card { case keys, never, jump, workspaces, today, busiest }
    private var order: [Card] {
        (mode == .small ? [] : [.keys]) + (mode.busiestOnTop ? [.busiest] : []) + (never ? [.never] : [])
            + [.jump, .workspaces, .today] + (mode.busiestOnTop ? [] : [.busiest])
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? HomeGrid.wide
        return CGSize(width: width, height: frames(width, subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(bounds.width, subviews)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        // A card not built yet (Staged) has no height and leaves its place empty.
        let views = Dictionary(uniqueKeysWithValues: zip(order, subviews))
        var frames: [Card: CGRect] = [:], y: CGFloat = 0
        func height(_ card: Card, _ width: CGFloat) -> CGFloat { views[card]?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0 }
        /// One row: its cards and their widths, left to right.
        func row(_ cards: [(Card, CGFloat)]) {
            let tall = cards.map { height($0, $1) }.max() ?? 0
            var x: CGFloat = 0
            for (card, width) in cards {
                frames[card] = CGRect(x: x, y: y, width: width, height: tall)
                x += width + spacing
            }
            if tall > 0 { y += tall + spacing }
        }
        /// `width` less the gaps, split by `shares`.
        func split(_ shares: CGFloat...) -> [CGFloat] {
            let room = width - spacing * CGFloat(shares.count - 1), all = shares.reduce(0, +)
            let first = shares.dropLast().map { (room * $0 / all).rounded(.down) }
            return first + [room - first.reduce(0, +)]
        }
        switch mode {
        case .big:
            let w = split(2, 1), top = height(.busiest, w[1]), under = never ? height(.never, w[1]) : 0
            let tall = max(height(.keys, w[0]), top + (under > 0 ? spacing + under : 0))
            frames[.keys] = CGRect(x: 0, y: 0, width: w[0], height: tall)
            frames[.busiest] = CGRect(x: w[0] + spacing, y: 0, width: w[1], height: never ? top : tall)
            frames[.never] = CGRect(x: w[0] + spacing, y: top + spacing, width: w[1], height: max(0, tall - top - spacing))
            y = tall + spacing
            row([(.jump, w[0]), (.workspaces, w[1])])
            row([(.today, width)])
        case .three:
            let w = split(532, 340, 340)
            row([(.keys, w[0] + spacing + w[1]), (.busiest, w[2])])
            row([(.today, w[0]), (.jump, w[1]), (.workspaces, w[2])])
        case .pairs:
            let w = split(6, 4)
            row([(.keys, width)])
            row([(.jump, w[0]), (.workspaces, w[1])])
            row([(.today, w[0]), (.busiest, w[1])])
        case .small:
            for card in order { row([(card, width)]) }
        }
        return order.map { frames[$0] ?? .zero }
    }
}
