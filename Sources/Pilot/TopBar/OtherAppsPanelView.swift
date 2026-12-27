import AppKit
import Observation
import PilotCore
import SwiftUI

/// The open Other apps panel (spec dropdown-panel): what is typed, what is picked, and every press it makes. One at a
/// time, as BarPanel shows one panel; made at each open and dropped at its close, so nothing of it runs while shut.
@Observable @MainActor
final class OtherAppsPanelModel {
    let apps: MenuApps
    let store: BarItemsStore
    /// The chevron it hangs from: an app's menu opens under it once the panel has closed.
    @ObservationIgnored let chevron: ScreenAnchor.Box?
    /// The pointer over the panel, from where it was at the open: a hover picks only while the pointer moves, never a
    /// cell or row slid under a still pointer by typing or the keys (PointerTrack).
    @ObservationIgnored let track = PointerTrack()
    var query = "" { didSet { if query != oldValue { selection = 0 } } }
    var selection = 0

    init(apps: MenuApps, store: BarItemsStore, chevron: ScreenAnchor.Box?) {
        self.apps = apps
        self.store = store
        self.chevron = chevron
    }

    var entry: BarEntry { store.settings.entry(.otherApps) }
    var style: BarStyle { entry.style }

    /// Every app the panel could show, kept ones too, with its news.
    var all: [OtherAppsPanel.App] { apps.panelApps { [apps] in apps.news(for: $0) } }

    /// The panel's apps in its sort, the ones shown in the bar last, before any filter.
    var ordered: [OtherAppsPanel.App] {
        OtherAppsPanel.ordered(all, kept: entry.keptApps, sort: entry.appSort, recent: OtherAppsRecent.shared.record.pressed) { bundle in
            if let name = names[bundle] { return name }
            let name = AppsModule.displayName(bundle)
            names[bundle] = name
            return name
        }
    }

    /// The names of kept apps with no icon, asked of macOS once a panel: `ordered` runs on every key.
    @ObservationIgnored private var names: [String: String] = [:]

    /// Whether anything is typed: the matches are then one run with no headings.
    var isFiltering: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Where the grid's In the bar block starts in `shown`; nil without one.
    func split(_ shown: [OtherAppsPanel.App]) -> Int? { isFiltering ? nil : shown.firstIndex(where: \.inBar) }

    /// What the grid and the row show: `ordered` less what the filter leaves out.
    var shown: [OtherAppsPanel.App] { OtherAppsPanel.filter(ordered, query) }

    /// "4 of 13" while typing.
    var count: String? { OtherAppsPanel.count(shown: shown.count, of: ordered.count, query: query) }

    /// The list's sections (T6): News, Recently used, All; one flat list while typing.
    var sections: [OtherAppsPanel.Section] {
        OtherAppsPanel.sections(ordered, sort: entry.appSort, recent: OtherAppsRecent.shared.record.pressed, query: query)
    }

    /// What the arrows walk, in the order drawn.
    var selectable: [OtherAppsPanel.App] { style == .list ? sections.flatMap(\.apps) : shown }

    /// The footer's switch (T7): the item's style itself, grid or list.
    func show(_ style: BarStyle) {
        selection = 0
        store.settings.set(.otherApps, style: style)
    }

    /// The footer's sort (T7).
    func sort(_ sort: OtherAppsSort) {
        selection = 0
        store.settings.set(appSort: sort)
    }

    var selected: OtherAppsPanel.App? { selected(at: selection) }
    func selected(at index: Int) -> OtherAppsPanel.App? {
        let all = selectable
        return all.indices.contains(index) ? all[index] : nil
    }

    /// What an empty grid, list or row says.
    var emptyText: String { ordered.isEmpty ? "No other apps in the menu bar" : "No app matches" }

    /// Show in the bar (the right-click's, ⌘Return's, a drag up from the row's), or Move back to Other apps. The pick stays
    /// on the app, so ⌘Return again undoes it.
    func keep(_ app: OtherAppsPanel.App, _ kept: Bool = true) {
        guard let bundle = app.bundleId, app.inBar != kept else { return }
        store.settings.keep(bundle, kept)
        if let place = selectable.firstIndex(where: { $0.bundleId == bundle }) { selection = place }
    }

    /// The grid's columns, the list's one, the row's all.
    var columns: Int {
        switch style {
        case .list: 1
        case .row: max(selectable.count, 1)
        default: OtherAppsPanel.columns
        }
    }

    /// The app's entry as MenuApps lists it now, by its place there.
    func entry(_ app: OtherAppsPanel.App) -> MenuApps.Entry? {
        let folded = apps.folded
        return folded.indices.contains(app.order) && folded[app.order].app.name == app.name ? folded[app.order] : nil
    }

    // MARK: Keys

    func move(_ arrow: OtherAppsPanel.Arrow) {
        let all = selectable
        let next = OtherAppsPanel.move(selection, arrow, columns: columns, count: all.count, split: style == .row ? nil : split(all))
        if let next { selection = next }
    }

    /// Escape: clears what is typed, then closes.
    func escape() {
        if query.isEmpty { OtherAppsPanelController.close() } else { query = "" }
    }

    // MARK: Presses

    /// An app's own menu: the panel closes, then its one item is pressed, or its several listed under the chevron (Return
    /// or a click). On macOS 27.2 an item MenuBarAgent hosts still opens where it sits in macOS's bar. An app with no icon
    /// now is opened instead.
    func openMenu(_ app: OtherAppsPanel.App) {
        guard app.press == .menu else {
            OtherAppsPanelController.close()
            return OtherAppsActions.perform(app.press, self, app)
        }
        guard let entry = entry(app) else { return }
        if let bundle = app.bundleId { OtherAppsRecent.shared.pressed(bundle) }
        let view = chevron?.view
        OtherAppsPanelController.close()
        let under = view.map { (pid: entry.app.pid, view: $0) }
        guard entry.items.count > 1, let view else {
            if let item = entry.items.first { apps.press(item, under: under) }
            return
        }
        BarMenu.show(entry.items.map { item in (item.label, { [apps] in _ = apps.press(item, under: under) }) }, under: view)
    }
}

/// The Recently used record (T7), in Pilot's defaults under `otherApps.recent`: bundle id to the last press from the panel.
@MainActor
final class OtherAppsRecent {
    static let shared = OtherAppsRecent()
    private let defaults: UserDefaults
    static let key = "otherApps.recent"

    /// Read once, at first use; each press writes it through.
    private(set) lazy var record: RecentApps = defaults.data(forKey: Self.key)
        .flatMap { try? JSONDecoder().decode(RecentApps.self, from: $0) } ?? RecentApps()

    init(defaults: UserDefaults = .pilot()) { self.defaults = defaults }

    func pressed(_ bundle: String, at date: Date = Date()) {
        record.record(bundle, at: date)
        if let data = try? JSONEncoder().encode(record) { defaults.set(data, forKey: Self.key) }
    }
}

/// Opens and closes the Other apps panel: under the chevron clicked, or for Hyper K under the chevron on the screen with
/// the pointer (each bar registers its own), else under the first bar's. With Other apps in no bar, Hyper K opens it
/// under the main screen's top right corner.
@MainActor
enum OtherAppsPanelController {
    /// Hyper K's action (T2), in Classic and Complex (PilotDefault).
    static let actionID = "bar.otherApps"

    /// Each top bar's chevron, with the apps and store it draws.
    private static var chevrons: [(box: ScreenAnchor.Box, apps: MenuApps, store: BarItemsStore)] = []
    static func register(_ box: ScreenAnchor.Box, apps: MenuApps, store: BarItemsStore) {
        guard !chevrons.contains(where: { $0.box === box }) else { return }
        chevrons.append((box, apps, store))
    }
    static func unregister(_ box: ScreenAnchor.Box) { chevrons.removeAll { $0.box === box } }

    /// The open panel's model, while it shows.
    private(set) static weak var open: OtherAppsPanelModel?

    /// The bar's one panel; a fake presenter's in tests, so no test shows one.
    static var panel = BarPanel.shared

    static var isOpen: Bool { panel.shown == [.otherApps] }

    /// A click on a chevron: opens its panel, or closes the one showing.
    static func toggle(apps: MenuApps, store: BarItemsStore, under box: ScreenAnchor.Box?) {
        toggle(apps: apps, store: store, chevron: box, frame: box?.view?.screenFrame)
    }

    /// Hyper K (T2): the chevron on the pointer's screen, else any bar's, else the main screen's top right corner.
    static func toggleFromKey() {
        if isOpen { return close() }
        let mouse = NSEvent.mouseLocation
        let live = chevrons.filter { $0.box.view?.window?.isVisible == true }
        if let hit = live.first(where: { $0.box.view?.window?.screen?.frame.contains(mouse) == true }) ?? live.first {
            return toggle(apps: hit.apps, store: hit.store, under: hit.box)
        }
        guard let engine = Engine.shared, let screen = NSScreen.main else { return }
        let corner = CGRect(x: screen.visibleFrame.maxX - 40, y: screen.visibleFrame.maxY - 1, width: 24, height: 1)
        toggle(apps: engine.barSources.readings.menuApps, store: .shared, chevron: nil, frame: corner)
    }

    private static func toggle(apps: MenuApps, store: BarItemsStore, chevron: ScreenAnchor.Box?, frame: CGRect?) {
        let model = OtherAppsPanelModel(apps: apps, store: store, chevron: chevron)
        panel.toggle([.otherApps], under: frame, AnyView(OtherAppsPanelContent(model: model)))
        guard isOpen else { return }
        open = model
        OtherAppsNews.refresh(apps)
        apps.isPanelOpen = true
        // Listed and pictured afresh, as a click asked for them; a module not shown (Hyper K with Other apps off) scans once.
        if apps.isFollowing { apps.opened() } else { Task { await apps.refresh() } }
    }

    static func close() {
        if isOpen { panel.close() }
        closed()
    }

    /// The panel went, by a press, a click outside or Escape.
    static func closed() {
        open?.apps.isPanelOpen = false
        open = nil
    }
}

/// The panel's face, in the item's style: the grid (Drop grid), the list (Launcher list) or the row (Second row).
struct OtherAppsPanelContent: View {
    let model: OtherAppsPanelModel

    var body: some View {
        Group {
            switch model.style {
            case .list: OtherAppsList(model: model)
            case .row: OtherAppsRow(model: model)
            default: OtherAppsGrid(model: model)
            }
        }
        .tracksPointer(model.track)
        .background(OtherAppsPanelKeys(model: model))
        .onDisappear { OtherAppsPanelController.closed() }
    }
}

/// Drop grid (design round A): the filter, a grid of every hidden app's glyph and name, its news on it, the apps shown in
/// the bar in a block of their own, then the sort and the grid or list switch.
struct OtherAppsGrid: View {
    @Environment(\.style) private var style
    let model: OtherAppsPanelModel

    var body: some View {
        let shown = model.shown
        KitPopover(width: 392, inset: 12) {
            VStack(alignment: .leading, spacing: 10) {
                OtherAppsFilter(model: model, placeholder: "Type to filter")
                if shown.isEmpty {
                    Text(model.emptyText)
                        .font(style.font(\.caption)).foregroundStyle(style.color(\.text3))
                        .frame(maxWidth: .infinity, minHeight: 60)
                } else {
                    let split = model.split(shown) ?? shown.count
                    if split > 0 { cells(shown, 0..<split) }
                    if split < shown.count {
                        InstrumentEyebrow(text: OtherAppsPanel.inBarTitle)
                        cells(shown, split..<shown.count)
                    }
                }
                Divider().overlay(style.color(\.line))
                OtherAppsFooter(model: model)
            }
        }
    }

    private func cells(_ shown: [OtherAppsPanel.App], _ range: Range<Int>) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(68), spacing: 4), count: OtherAppsPanel.columns), alignment: .leading, spacing: 4) {
            ForEach(range, id: \.self) { i in
                OtherAppsCell(model: model, app: shown[i], selected: i == model.selection) { model.selection = i }
            }
        }
    }
}

/// The mark on an app shown in the bar where no heading says so: among typed matches, and in the row.
struct OtherAppsInBarMark: View {
    @Environment(\.style) private var style
    var body: some View {
        Image(systemName: "menubar.arrow.up.rectangle").font(.system(size: 9, weight: .medium)).foregroundStyle(style.color(\.text3))
    }
}

extension OtherAppsPanel.App {
    /// What VoiceOver reads, and a cell's tooltip: its name, its news, and whether it is in the bar.
    var spoken: String {
        [name, news.has ? "news" : nil, inBar ? "in the bar" : nil, hasMenu ? nil : "no icon right now"].compactMap { $0 }.joined(separator: ", ")
    }
}

/// The filter line: a magnifier, what is typed (or the placeholder) with a caret, then the count while typing, else the key.
struct OtherAppsFilter: View {
    @Environment(\.style) private var style
    @Bindable var model: OtherAppsPanelModel
    let placeholder: String
    /// The field has the keys from the panel's open: typing, paste, dead keys and input methods are the text field's.
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            SearchBox(prompt: placeholder, text: $model.query, focused: $focused)
            if let count = model.count {
                Text(count).font(style.font(\.small)).foregroundStyle(style.color(\.text3)).monospacedDigit().fixedSize()
            } else if model.style == .grid {
                Kbd(text: "Hyper+K", small: true)
            }
        }
        .onAppear { focused = true }
    }
}

/// One app in the grid: its glyph (or, with Show exact menu bar items on, its first item as macOS draws it), its name
/// under it, its news on its corner in the accent; picked, on a raised fill ringed in the accent. A click opens its menu,
/// a right-click its actions (T4).
struct OtherAppsCell: View {
    @Environment(\.style) private var style
    let model: OtherAppsPanelModel
    let app: OtherAppsPanel.App
    let selected: Bool
    let hover: () -> Void
    @State private var anchor = ScreenAnchor.Box()

    var body: some View {
        Button { model.openMenu(app) } label: {
            VStack(spacing: 6) {
                OtherAppsGlyph(model: model, app: app)
                    .frame(height: 20)
                    .overlay(alignment: .topTrailing) { OtherAppsNewsMark(news: app.news).offset(x: 12, y: -8) }
                    .overlay(alignment: .topLeading) { if app.inBar, model.isFiltering { OtherAppsInBarMark().offset(x: -14, y: -6) } }
                Text(app.name).font(style.font(\.small)).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(selected ? style.color(\.text) : style.color(\.text2))
            }
            .padding(.horizontal, 4)
            .frame(width: 68, height: 64)
            .background(selected ? style.color(\.raised) : .clear, in: .rect(cornerRadius: style.radii.card))
            .overlay { if selected { RoundedRectangle(cornerRadius: style.radii.card).strokeBorder(style.color(\.accentLine)) } }
            .contentShape(.rect)
            .background(ScreenAnchor(box: anchor, rightClick: { OtherAppsActions.show(model, app, under: anchor.view) }))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onContinuousHover { if case .active = $0, model.track.moved() { hover() } }
        .help(app.items.count > 1 ? app.items.joined(separator: ", ") : app.hasMenu ? app.name : app.spoken)
        .accessibilityLabel(app.spoken)
    }
}

/// An app's picture in the panel: its first item as macOS draws it while Show exact menu bar items is on (and one was
/// pictured), else its glyph from the bundle (MenuAppGlyph), dimmed for an app shown in the bar with no icon now.
struct OtherAppsGlyph: View {
    let model: OtherAppsPanelModel
    let app: OtherAppsPanel.App

    var body: some View {
        if let entry = model.entry(app) {
            if let picture = entry.items.lazy.compactMap({ model.apps.pictures.picture($0) }).first {
                MenuItemPictureView(picture: picture)
            } else {
                MenuAppIcon(app: entry.app)
            }
        } else {
            MenuAppIcon(app: MenuExtrasApp(pid: 0, name: app.name, bundleId: app.bundleId)).opacity(0.45)
        }
    }
}

/// An app's news on its cell or icon: its count on an accent disc, or an accent dot when it has no count; nothing without
/// news. Never red: the accent is the one signal.
struct OtherAppsNewsMark: View {
    @Environment(\.style) private var style
    let news: OtherAppsPanel.News

    var body: some View {
        if news.has {
            if news.count == nil {
                Circle().fill(style.color(\.accent)).frame(width: 7, height: 7)
            } else {
                Text(news.label).font(.system(size: 9, weight: .bold)).monospacedDigit().foregroundStyle(style.color(\.onAccent))
                    .padding(.horizontal, 4).frame(minWidth: 15, minHeight: 15)
                    .background(style.color(\.accent), in: .capsule)
                    .fixedSize()
            }
        }
    }
}

/// The grid's and the list's foot: the sort (T7), the keys, then the grid or list switch, which is the item's style.
struct OtherAppsFooter: View {
    @Environment(\.style) private var style
    let model: OtherAppsPanelModel
    /// The picked app, for the list's words on its keys.
    var picked: OtherAppsPanel.App? = nil
    @State private var sortAnchor = ScreenAnchor.Box()

    var body: some View {
        HStack(spacing: 8) {
            // A native menu: a SwiftUI Menu in the bar's non-activating panel may not open (BarMenu).
            Button {
                guard let view = sortAnchor.view else { return }
                BarMenu.show(OtherAppsSort.allCases.map { sort in
                    BarMenu.Row.pick(sort.title, checked: sort == model.entry.appSort) { model.sort(sort) }
                }, under: view)
            } label: {
                HStack(spacing: 3) {
                    Text(model.entry.appSort.title)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold))
                }
                .font(style.font(\.caption)).foregroundStyle(style.color(\.text2))
                .contentShape(.rect).background(ScreenAnchor(box: sortAnchor))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Sort: \(model.entry.appSort.title)")
            Spacer(minLength: 8)
            if model.style == .list {
                hint("Return", picked?.press == .open ? "open it" : "its menu")
                hint("Cmd+Return", picked?.inBar == true ? "move back" : "show in bar")
                hint("Cmd+Q", "quit")
            } else {
                hint("Return", "its menu")
                hint("→", "move")
            }
            HStack(spacing: 0) {
                switchButton(.grid, "square.grid.3x3.fill", "Grid")
                switchButton(.list, "list.bullet", "List")
            }
            .padding(2)
            .background(style.color(\.sunken), in: .rect(cornerRadius: style.radii.control))
        }
        .frame(height: 22)
    }

    private func switchButton(_ to: BarStyle, _ symbol: String, _ label: String) -> some View {
        let on = model.style == to
        return Button { model.show(to) } label: {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                .foregroundStyle(on ? style.color(\.text) : style.color(\.text3))
                .frame(width: 22, height: 18)
                .background(on ? style.color(\.raised) : .clear, in: .rect(cornerRadius: style.radii.chip))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func hint(_ key: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Kbd(text: key, small: true)
            Text(text).font(style.font(\.small)).foregroundStyle(style.color(\.text3)).lineLimit(1)
        }
        .fixedSize()
    }
}

/// The panel's keys while it is key (it takes them without activating Pilot), ahead of its search field: the arrows
/// move, Return opens the app's menu, ⌘Return shows it in the bar or moves it back, ⌘Q quits it, and Escape clears, then closes
/// (KeyPanel.escape). Typing, paste and Delete are the field's. ⌘Q is always used up here, whatever is picked, so it
/// never reaches Pilot's own Quit.
struct OtherAppsPanelKeys: NSViewRepresentable {
    let model: OtherAppsPanelModel

    func makeNSView(context: Context) -> Watch { Watch() }
    func updateNSView(_ view: Watch, context: Context) { view.model = model }

    final class Watch: NSView {
        weak var model: OtherAppsPanelModel?
        private var monitor: Any?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            (window as? KeyPanel)?.escape = nil
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            (window as? KeyPanel)?.escape = { [weak self] in self?.model?.escape() }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let used: Bool = MainActor.assumeIsolated {
                    guard let self, let model = self.model, event.window === self.window else { return false }
                    return Self.handle(event, model)
                }
                return used ? nil : event
            }
        }

        /// Whether the key was the panel's.
        static func handle(_ event: NSEvent, _ model: OtherAppsPanelModel) -> Bool {
            let flags = event.modifierFlags.intersection([.command, .option, .control])
            let key = Int64(event.keyCode)
            if flags == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "q":
                    if let app = model.selected { OtherAppsActions.perform(.quit, model, app) }
                    return true
                case "\r":
                    if let app = model.selected { OtherAppsActions.perform(app.move, model, app) }
                    return true
                default: return false
                }
            }
            guard flags.isEmpty else { return false }
            switch key {
            // Escape is BarPanel's own watch, which runs KeyPanel.escape: model.escape, set above.
            case KeyCode.escape: return false
            case KeyCode.returnKey, KeyCode.keypadEnter: if let app = model.selected { model.openMenu(app) }
            // Across in the grid and the row; in the list they move the field's caret.
            case KeyCode.leftArrow where model.style != .list: model.move(.left)
            case KeyCode.rightArrow where model.style != .list: model.move(.right)
            case KeyCode.downArrow: model.move(.down)
            case KeyCode.upArrow: model.move(.up)
            // Typing, Delete, paste and the field's own keys are the search field's.
            default: return false
            }
            return true
        }
    }
}

/// What an app offers from the panel (T4): its menu, Show in the bar or Move back to Other apps, Open app, Show in Finder,
/// Quit; macOS's own items only the first two. A quit asks the app to quit, never forces it.
@MainActor
enum OtherAppsActions {
    /// Shows an app's menu, from the panel or from its icon in the bar; a fake in tests, so no test puts one up.
    static var present: ([BarMenu.Row], NSView) -> Void = { BarMenu.show($0, under: $1) }

    static func show(_ model: OtherAppsPanelModel, _ app: OtherAppsPanel.App, under view: NSView?) {
        guard let view else { return }
        var rows: [BarMenu.Row] = [.header(app.name)]
        for action in app.actions {
            if action == .open || action == .quit { rows.append(.separator) }
            rows.append(.pick(action.title(app.name), hint: hint(action)) { perform(action, model, app) })
        }
        present(rows, view)
    }

    /// A right-click on an app's icon in the bar: the app's own menu (each item by name with several), then Move back to
    /// Other apps.
    static func show(inBar entry: MenuApps.Entry, store: BarItemsStore, under view: NSView, press: @escaping (MenuApps.Item) -> Void) {
        guard let bundle = entry.app.bundleId else { return }
        let name = entry.app.name, several = entry.items.count > 1
        let menus = entry.items.map { item in BarMenu.Row.pick(several ? item.label : OtherAppsPanel.Action.menu.title(name)) { press(item) } }
        present([.header(name)] + menus + [.separator, .pick(OtherAppsPanel.moveBack) { store.settings.keep(bundle, false) }], view)
    }

    static func hint(_ action: OtherAppsPanel.Action) -> String? {
        switch action {
        case .menu: "↩"
        case .keep, .unkeep: "⌘↩"
        case .quit: "⌘Q"
        case .open, .reveal: nil
        }
    }

    static func perform(_ action: OtherAppsPanel.Action, _ model: OtherAppsPanelModel, _ app: OtherAppsPanel.App) {
        guard app.actions.contains(action) else { return }
        switch action {
        case .menu: model.openMenu(app)
        case .keep: model.keep(app)
        case .unkeep: model.keep(app, false)
        case .open: if let bundle = app.bundleId { _ = AppsModule.open(bundle: bundle) }
        case .reveal:
            guard let bundle = app.bundleId, let url = AppsModule.url(forBundle: bundle) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .quit:
            guard let entry = model.entry(app) else { return }
            NSRunningApplication(processIdentifier: entry.app.pid)?.terminate()
        }
    }
}
