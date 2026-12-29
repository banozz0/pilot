import AppKit
import PilotCore
import SwiftUI

/// Whether Binds' Keyboard part is the drawn one (speed spec T30, a trial; `PILOT_DRAWN=1` in a dev build or a test run).
@MainActor enum DrawnBinds {
    static let isOn = (PilotStore.isDevBuild || isTestRun) && ProcessInfo.processInfo.environment["PILOT_DRAWN"] == "1"

    /// The drawn part stands in for `page` now: a typed search and the ask for a Hyper key stay today's page.
    static func stands(for page: AppPage, section: AppSection?, model: AppWindowModel, engine: Engine) -> Bool {
        isOn && page == .binds && (section == nil || section == .plainCombos)
            && model.query.trimmingCharacters(in: .whitespaces).isEmpty && engine.settings.layerKeyChosen
    }
}

/// What the drawn page asks the window's own sheets for: the bind editor, a preset's switch, Reset all, the Hyper key's confirm.
@MainActor @Observable
final class DrawnBindsAsks {
    var editing: BindEditing?
    var switchingTo: BindStore.Preset?
    var confirmingResetAll = false
    var refusal: String?
    var layerKeys: LayerKeyChange?
}

/// The drawn Binds page in the window's deck: the view that draws it, and the sheets both pages share.
struct DrawnBindsPage: View {
    @Environment(Engine.self) private var engine
    @Environment(\.style) private var style
    @Environment(\.pageShown) private var shown
    let model: AppWindowModel
    let more: PanelMore
    let startOnPlain: Bool
    @State private var asks = DrawnBindsAsks()

    var body: some View {
        DrawnBindsHost(engine: engine, model: model, more: more, asks: asks, style: style, shown: shown, startOnPlain: startOnPlain)
            .onChange(of: model.editBind, initial: true) { _, action in
                guard let action else { return }
                asks.editing = .init(action: action)
                model.editBind = nil
            }
            .bindsDialogs(editing: $asks.editing, switchingTo: $asks.switchingTo, confirmingResetAll: $asks.confirmingResetAll, refusal: $asks.refusal)
            .presetDialogs()
            .layerKeyConfirm($asks.layerKeys, settings: engine.settings, from: .settings)
            .background(Theme.windowFill(style.color(\.canvas)))
    }
}

private struct DrawnBindsHost: NSViewRepresentable {
    let engine: Engine
    let model: AppWindowModel
    let more: PanelMore
    let asks: DrawnBindsAsks
    let style: StyleTokens
    let shown: Bool
    let startOnPlain: Bool

    func makeNSView(context: Context) -> DrawnBindsView {
        DrawnBindsView(engine: engine, model: model, more: more, asks: asks, style: style, layer: startOnPlain ? .plain : .hyper)
    }
    func updateNSView(_ view: DrawnBindsView, context: Context) {
        view.style = style
        view.shown = shown
        if startOnPlain, !context.coordinator.plain { view.tab = .plain }
        context.coordinator.plain = startOnPlain
    }
    func makeCoordinator() -> Memory { Memory() }
    final class Memory { var plain = false }
}

/// Binds' Keyboard part, drawn: the tab bar, the page's bar, the keyboard with the picked key beside it (or under it), and
/// the blocks below. Each part is written as a sheet when something it reads changes, and painted by its own panel.
@MainActor
final class DrawnBindsView: NSView {
    private let engine: Engine
    private let model: AppWindowModel
    private let more: PanelMore
    private let asks: DrawnBindsAsks

    var style: StyleTokens { didSet { if style != oldValue { redo() } } }
    var tab: BindsKeyboard.Layer { didSet { if tab != oldValue { redo([.header, .keyboard, .inspector]) } } }
    var shown = true { didSet { if shown != oldValue { hear(); if !shown { listener.stop() } } } }
    private var picked: (layer: BindsKeyboard.Layer, code: Int64)? { didSet { redo([.keyboard, .inspector]) } }
    /// The module the board lights; nil for all six.
    private var module: Int? { didSet { redo([.keyboard]) } }
    private var clashes: [SymbolicHotKeys.Clash] = []
    private var board = KeyboardCaptions.current
    private let listener = LayerKeyListener()
    private var swap: (SwapKey, SwapKey) = (.capsLock, .leftControl) { didSet { redo([.below]) } }
    /// Why Lock now did not lock.
    private var lockFailure: String? { didSet { redo([.below]) } }

    enum Part: CaseIterable { case header, keyboard, inspector, below }
    private var stale = Set(Part.allCases)
    private var binds: HomeBinds?
    private var bindsLayer: BindsKeyboard.Layer?
    private var composedWidth: CGFloat = 0
    /// The first frame is on its way to the screen.
    private var framed = false

    private let header: DrawnPanel
    private let keyboard: DrawnPanel
    private let inspector: DrawnPanel
    private var blocks: [(place: AppSection?, view: NSView, height: CGFloat)] = []
    private let scroll = NSScrollView()
    private let page = Flipped()
    private var watchers: [any NSObjectProtocol] = []
    private var popover: NSPopover?
    private var hoverInfo: Task<Void, Never>?

    private final class Flipped: NSView { override var isFlipped: Bool { true } }

    init(engine: Engine, model: AppWindowModel, more: PanelMore, asks: DrawnBindsAsks, style: StyleTokens, layer: BindsKeyboard.Layer) {
        (self.engine, self.model, self.more, self.asks, self.style, self.tab) = (engine, model, more, asks, style, layer)
        let empty = DrawnSheet(style)
        header = DrawnPanel(empty)
        keyboard = DrawnPanel(empty)
        inspector = DrawnPanel(empty)
        super.init(frame: .zero)
        header.movesWindow = true
        header.name = "Tabs"
        keyboard.name = "Keyboard"
        inspector.name = "Picked key"
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = page
        page.addSubview(keyboard)
        page.addSubview(inspector)
        addSubview(scroll)
        addSubview(header)
        scroll.contentView.postsBoundsChangedNotifications = true
        watch(NotificationCenter.default, NSView.boundsDidChangeNotification, scroll.contentView) { $0.pin() }
        watch(DistributedNotificationCenter.default(), BindsKeyboardPage.inputSourceChanged, nil) { $0.board = KeyboardCaptions.reload(); $0.redo() }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] { watch(NotificationCenter.default, name, nil) { $0.hear() } }
        watch(NotificationCenter.default, NSScroller.preferredScrollerStyleDidChangeNotification, nil) { $0.redo() }
        readClashes()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not from a nib") }
    override var isFlipped: Bool { true }

    private func watch(_ center: NotificationCenter, _ name: Notification.Name, _ object: Any?, _ act: @escaping @MainActor (DrawnBindsView) -> Void) {
        watchers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { act(self) } }
        })
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hear()
        if window == nil { watchers.forEach { NotificationCenter.default.removeObserver($0); DistributedNotificationCenter.default().removeObserver($0) }; watchers = []; listener.stop() }
    }

    /// A Hyper press picks its key while the board shows in the window in front, with no editor open.
    private func hear() {
        guard shown, let window, window.isKeyWindow, asks.editing == nil else { return engine.pickKeys(nil) }
        engine.pickKeys { [weak self] key in
            guard let self else { return }
            tab = BindsKeyboard.Layer(hyper: key) ?? tab
            picked = (tab, key.keyCode)
            takeKeys()
        }
    }

    private func readClashes() {
        Task { [weak self] in
            guard let self else { return }
            let next = ShortcutConflicts.shared.clashes(binds: engine.binds.store.binds)
            if next != clashes { clashes = next; redo([.header, .inspector]) }
        }
    }

    // MARK: Composing

    private func redo(_ parts: Set<Part> = Set(Part.allCases)) {
        stale.formUnion(parts)
        needsLayout = true
    }

    /// `make`'s sheet, written again when anything it read changes.
    private func reading<T>(_ part: Part, _ make: () -> T) -> T {
        withObservationTracking(make) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if part == .keyboard { self.binds = nil; self.readClashes() }
                self.redo([part])
            }
        }
    }

    private var key: Int64? { (picked?.layer == tab ? picked?.code : nil) ?? BindsKeyboardPage.firstPick(binds?.bound ?? [:], board: board.full) }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        if bounds.width != composedWidth { composedWidth = bounds.width; stale = Set(Part.allCases) }
        if !stale.isEmpty { PageBench.part("compose") { compose() } }
        place()
    }

    private var kit: DrawnParts { DrawnParts(style: style, layerKeys: engine.settings.layerKeys) }
    private var side: CGFloat { InstrumentBindsPage.side(composedWidth, style) }
    /// The room a scroll bar that always shows takes from the column.
    private var bar: CGFloat { NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0 }
    private var arrangement: InstrumentBindsPage.Arrangement = .beside

    private func compose() {
        let width = composedWidth, inset = InstrumentBindsPage.inset(width)
        if binds == nil || bindsLayer != tab {
            binds = reading(.keyboard) { PageBench.part("binds data") { HomeBinds(engine: engine, layer: tab) } }
            bindsLayer = tab
            stale.formUnion([.keyboard, .inspector])
        }
        guard let binds else { return }
        let marks = InstrumentBoardFit.Marks(binds, boards: board)
        let (arranged, across) = InstrumentBindsPage.arrangement(width, marks: marks, boards: board, style: style)
        let boardWidth = across - bar
        if arranged != arrangement { arrangement = arranged; stale.formUnion([.inspector, .below]) }
        if stale.contains(.header) { header.sheet = reading(.header) { sheet { headerPart(width) } } }
        if stale.contains(.keyboard) { keyboard.sheet = reading(.keyboard) { sheet { keyboardPart(binds, marks: marks, width: boardWidth, inset: inset) } } }
        if stale.contains(.inspector) {
            let columns = arranged == .under && width - 2 * side - bar >= 600
            inspector.sheet = reading(.inspector) { sheet { inspectorPart(binds, width: arranged == .beside ? InstrumentBindsPage.inspector : width - 2 * side - bar, columns: columns) } }
        }
        // What is under the board waits for the first frame, unless a link lands on it.
        if stale.contains(.below), !framed, model.blockFocus == nil {
            stale = [.below]
            _ = AfterCommit.observe(repeats: false) { [weak self] in self?.framed = true; self?.needsLayout = true }
            return
        }
        if stale.contains(.below) { reading(.below) { composeBlocks(boardWidth + 2 * inset) } }
        stale = []
    }

    private func sheet(_ make: () -> Piece) -> DrawnSheet {
        let sheet = DrawnSheet(style), piece = make()
        piece.put(sheet, .zero)
        sheet.size = piece.size
        return sheet
    }

    /// Where the parts stand: the bar at the top, the board and the blocks in their column, the inspector beside or between.
    private func place() {
        let width = composedWidth, side = side
        put(header, CGRect(x: 0, y: 0, width: width, height: header.sheet.size.height))
        put(scroll, CGRect(x: 0, y: header.frame.maxY, width: width, height: max(0, bounds.height - header.frame.maxY)))
        let inset = InstrumentBindsPage.pinInset
        put(keyboard, CGRect(origin: CGPoint(x: side, y: inset), size: keyboard.sheet.size))
        var y = keyboard.frame.maxY
        if arrangement == .under {
            put(inspector, CGRect(origin: CGPoint(x: side, y: y + 16), size: inspector.sheet.size))
            y = inspector.frame.maxY + 16
        }
        for block in blocks {
            put(block.view, CGRect(x: side, y: y, width: keyboard.sheet.size.width, height: block.height))
            y += block.height
        }
        if arrangement == .beside { y = max(y, inset + inspector.sheet.size.height) }
        column = y - inset
        put(page, CGRect(x: 0, y: 0, width: width - bar, height: max(y + inset, scroll.frame.height)))
        pin()
        land()
    }
    private var column: CGFloat = 0
    private func put(_ view: NSView, _ frame: CGRect) { if view.frame != frame { view.frame = frame } }

    /// The inspector beside the board stays in sight as the page scrolls.
    private func pin() {
        furnish()
        guard arrangement == .beside else { return }
        let inset = InstrumentBindsPage.pinInset, size = inspector.sheet.size
        let down = InstrumentBindsPage.pin(columnTop: inset - scroll.contentView.bounds.minY, column: column, inspector: size.height, inset: inset).rounded()
        put(inspector, CGRect(origin: CGPoint(x: composedWidth - bar - side - size.width, y: inset + down), size: size))
    }

    /// The system's own controls in a block are made once it is in sight.
    private func furnish() {
        let seen = scroll.contentView.bounds
        for block in blocks where block.view.frame.intersects(seen) { (block.view as? DrawnPanel)?.furnish() }
    }

    /// A link or the search to a block scrolls the page to it.
    private func land() {
        guard let place = model.blockFocus else { return }
        if let block = blocks.first(where: { $0.place == place }) {
            let most = max(0, page.frame.height - scroll.contentView.bounds.height)
            scroll.contentView.scroll(to: CGPoint(x: 0, y: min(block.view.frame.minY, most)))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        Task { [model] in model.blockFocus = nil }
    }

    // MARK: Acts

    private func pick(_ code: Int64) { picked = (tab, code); takeKeys() }
    private func takeKeys() { if window?.firstResponder !== self { window?.makeFirstResponder(self) } }
    private func edit(_ editing: BindEditing) { asks.editing = editing }
    private func startKey(_ code: Int64) -> Key? { tab.sublayer.map { Key(keyCode: code, modifiers: $0.modifiers) } }
    private func open(_ code: Int64) {
        switch BindsKeyboard.Command(returnKey: true, picked: code, bound: binds?.bound ?? [:]) {
        case .rebind(let action): edit(.init(action: action))
        case .bind: edit(.init(action: nil, startKey: startKey(code)))
        case .clear, nil: break
        }
    }
    private func writing(_ change: () throws -> Void) {
        do { try change(); asks.refusal = nil } catch { asks.refusal = (error as? BindStore.BindError).map { BindsPage.refusal($0, actions: engine.bindActions) } }
    }
    private func clear(_ action: String) { writing { try engine.binds.set(action, to: nil) } }

    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        let code = event.keyCode
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return super.keyDown(with: event) }
        if code == 48, NSApp.isFullKeyboardAccessEnabled { return step(event.modifierFlags.contains(.shift) ? -1 : 1, event) }
        if let spot = focusedSpot, code == 49 || code == 36 { return spot.act() }
        guard [36, 76, 51, 117].contains(code),
              let command = BindsKeyboard.Command(returnKey: code == 36 || code == 76, picked: key, bound: binds?.bound ?? [:]) else { return super.keyDown(with: event) }
        switch command {
        case .rebind(let action): edit(.init(action: action))
        case .bind(let code): edit(.init(action: nil, startKey: startKey(code)))
        case .clear(let action): clear(action)
        }
    }

    /// Full keyboard access: Tab goes through everything that can be pressed, ringed; Space or Return presses it.
    private var focusAt: (panel: Int, spot: Int)?
    private var panels: [DrawnPanel] { [header, keyboard, inspector] + blocks.compactMap { $0.view as? DrawnPanel } }
    private var focusedSpot: DrawnSpot? {
        guard let focusAt, panels.indices.contains(focusAt.panel), panels[focusAt.panel].sheet.spots.indices.contains(focusAt.spot) else { return nil }
        return panels[focusAt.panel].sheet.spots[focusAt.spot]
    }
    private func step(_ by: Int, _ event: NSEvent) {
        let all = panels.enumerated().flatMap { p, panel in panel.sheet.spots.indices.map { (panel: p, spot: $0) } }
        let at = focusAt.flatMap { now in all.firstIndex { $0 == now } }
        let next = at.map { $0 + by } ?? (by > 0 ? 0 : all.count - 1)
        focusAt = all.indices.contains(next) ? all[next] : nil
        for (p, panel) in panels.enumerated() { panel.ringed = focusAt?.panel == p ? focusAt?.spot : nil }
        guard let focusAt else { return by > 0 ? window!.selectNextKeyView(self) : window!.selectPreviousKeyView(self) }
        let panel = panels[focusAt.panel]
        panel.scrollToVisible(panel.sheet.spots[focusAt.spot].rect.insetBy(dx: 0, dy: -20))
    }

    private func showInfo(_ text: String, _ rect: CGRect, in panel: DrawnPanel) {
        popover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: InfoCard(text: text).floating().styled(.window).pilotTheme())
        popover.show(relativeTo: rect, of: panel, preferredEdge: .maxY)
        self.popover = popover
    }

    // MARK: The bars

    private func headerPart(_ width: CGFloat) -> Piece {
        let tabs = tabBar(width), bar = pageBar(width), colors = style.colors
        return Piece(size: CGSize(width: width, height: tabs.size.height + bar.size.height + 1)) { sheet, at in
            tabs.put(sheet, at)
            bar.put(sheet, CGPoint(x: at.x, y: at.y + tabs.size.height))
            sheet.fill(CGRect(x: at.x, y: at.y + tabs.size.height + bar.size.height, width: width, height: 1), 0, colors.line)
        }
    }

    private func tabBar(_ width: CGFloat) -> Piece {
        let kit = kit, colors = style.colors, model = model, more = more
        let split = AppArea.tabs(count: more.tabs), open = AppPage.binds.area
        func tab(_ symbol: String, _ name: Piece, on: Bool, hint: String?, spot: DrawnSpot) -> Piece {
            let paint = on ? colors.text : colors.text3
            let icon = kit.icon(symbol, paint)
            let face = Piece.column([Piece(size: CGSize(width: icon.size.width, height: 18)) { sheet, at in
                icon.put(sheet, CGPoint(x: at.x, y: at.y + (18 - icon.size.height) / 2))
                if let hint {
                    let words = kit.text(hint, \.key, colors.text3)
                    words.put(sheet, CGPoint(x: at.x + icon.size.width + 3, y: at.y + (18 - words.size.height) / 2))
                }
            }, name], gap: 3, centred: true)
            return face.boxed(side: 9, rise: 6, width: 54) { sheet, box in
                guard on else { return }
                sheet.fill(box, self.style.radii.control + 1, colors.raised)
                sheet.ring(box, self.style.radii.control + 1, colors.line)
            }.pressed(spot)
        }
        var faces = split.tabs.map { area in
            tab(area.symbol, kit.text(area.title, \.caption, area == open ? colors.text : colors.text3), on: area == open, hint: area.keyHint,
                spot: DrawnSpot(label: area.title, tip: "\(area.title)  \(area.keyHint)", on: area == open, shrinks: true,
                                act: { model.go(AppPlace(area.pages[0])) }, pointed: { model.prefetch($0 ? area.pages[0] : nil) }))
        }
        if !split.more.isEmpty {
            let on = split.more.contains(open) || more.open, title = split.more.contains(open) ? open.title : "More"
            let paint = on ? colors.text : colors.text3
            faces.append(tab("square.grid.2x2", .row([kit.text(title, \.caption, paint), kit.symbol("chevron.down", size: 8, weight: .semibold, paint)], gap: 2), on: on, hint: nil,
                             spot: DrawnSpot(label: title == "More" ? "More" : "More, \(title) open", tip: "More areas", on: on, shrinks: true, act: { more.open.toggle() })))
        }
        let strip = Piece.row(faces, gap: PanelTabStrip.spacing)
        let left = PanelTabBar.lights, right = PanelTabBar.searchGap + PanelTabBar.search + 12 + 28 + 14
        return Piece(size: CGSize(width: width, height: PanelTabBar.height)) { sheet, at in
            sheet.fill(CGRect(origin: at, size: CGSize(width: width, height: PanelTabBar.height)), 0, colors.sidebar)
            strip.put(sheet, CGPoint(x: at.x + left + (width - left - right - strip.size.width) / 2, y: at.y + (PanelTabBar.height - strip.size.height) / 2))
            sheet.rule(at.x, at.y + PanelTabBar.height - 1, width)
        }
    }

    /// The title, the page's parts, the six layers, then Conflicts, the preset and New bind; on a narrow page the layers go
    /// on a line under it, as many a line as fit, with the parts on the narrowest.
    private func pageBar(_ width: CGFloat) -> Piece {
        let kit = kit, side = side, model = model
        let title = kit.text("Binds", \.pageTitle, style.colors.text, heading: true)
        let parts = kit.segments(AppPage.binds.tabs.map { tab in (tab.title, tab.value == nil, { model.go(AppPlace(.binds, tab.value)) }) })
        let layers = layerTabs()
        func line(_ leading: [Piece], _ controls: Piece) -> Piece {
            let row = Piece.row(leading), height = style.points(52)
            return Piece(size: CGSize(width: width, height: height)) { sheet, at in
                row.put(sheet, CGPoint(x: at.x + side, y: at.y + (height - row.size.height) / 2))
                controls.put(sheet, CGPoint(x: at.x + width - side - controls.size.width, y: at.y + (height - controls.size.height) / 2))
            }
        }
        func fits(_ leading: [Piece], _ controls: Piece) -> Bool { side * 2 + leading.reduce(32) { $0 + $1.size.width } + controls.size.width <= width }
        func under(_ pieces: [Piece]) -> Piece {
            let flow = Piece.flow(pieces, width: width - side * 2, gap: 2, line: 4)
            return Piece(size: CGSize(width: width, height: flow.size.height + 10)) { flow.put($0, CGPoint(x: $1.x + side, y: $1.y)) }
        }
        let whole = controls(compact: false)
        let one = [title, .space(20), parts, .space(18), Piece.row(layers, gap: 2)]
        if fits(one, whole) { return line(one, whole) }
        let two = [title, .space(20), parts]
        for controls in [whole, controls(compact: true)] where fits(two, controls) { return .column([line(two, controls), under(layers)]) }
        return .column([line([title], fits([title], whole) ? whole : controls(compact: true)), under([parts, .space(6)] + layers)])
    }

    private func layerTabs() -> [Piece] {
        let kit = kit, colors = style.colors
        var counts: [BindsKeyboard.Layer: Int] = [:]
        for key in engine.binds.store.binds.keys { for tab in BindsKeyboard.Layer.allCases where tab.tab.holds(key) { counts[tab, default: 0] += 1 } }
        return BindsKeyboard.Layer.allCases.map { which in
            let on = tab == which, title = InstrumentBindsPage.title(which), count = counts[which] ?? 0
            var parts: [Piece] = []
            if let sign = InstrumentBindsPage.signs[which] { parts.append(kit.symbol(sign, size: style.type.key.size, colors.text3)) }
            parts.append(kit.text(title, on ? \.strong : \.body, on ? colors.text : colors.text2))
            parts.append(kit.text("\(count)", \.key, on ? colors.accentText : colors.text3))
            return Piece.row(parts, gap: 7).boxed(side: 10, height: style.density.control) { sheet, box in
                if on { kit.raised(sheet, box, colors.raised, self.style.radii.control) }
            }
            .cut(to: style.density.control)
            .pressed(DrawnSpot(label: "\(title), \(count) binds", on: on) { [weak self] in self?.tab = which })
        }
    }

    private func controls(compact: Bool) -> Piece {
        let kit = kit, colors = style.colors, store = engine.binds.store, model = model
        var parts: [Piece] = []
        let count = clashes.count + store.refused.count
        if count > 0 {
            parts.append(kit.button(compact ? "" : "Conflicts", symbol: compact ? "exclamationmark.triangle" : nil, label: "Conflicts, \(count)",
                                    tip: "macOS shortcuts that clash with your binds without Hyper, and actions whose default key another holds",
                                    tail: { _ in [kit.text("\(count)", \.key, colors.text3)] }) { model.go(AppPlace(.conflicts)) })
        }
        let preset = kit.button("Preset · \(store.preset.title)", tail: { _ in [kit.symbol("chevron.up.chevron.down", size: self.style.type.key.size, colors.text3)] }) {}
        parts.append(Piece(size: preset.size) { [weak self] sheet, at in
            preset.put(sheet, at)
            let rect = CGRect(origin: at, size: preset.size)
            sheet.spots[sheet.spots.count - 1].act = { self?.presetMenu(rect) }
        })
        parts.append(kit.button("New bind", kind: .primary, symbol: "plus") { [weak self] in self?.edit(.init(action: nil)) })
        return .row(parts, gap: 8)
    }

    private func presetMenu(_ rect: CGRect) {
        let store = engine.binds.store, current = store.preset, menu = NSMenu(), presets = NSMenu(), asks = asks, model = model, engine = engine
        menu.autoenablesItems = false
        for preset in store.presets {
            let item = DrawnMenuItem(preset.title) { if preset != current { asks.switchingTo = preset } }
            item.state = preset == current ? .on : .off
            presets.addItem(item)
        }
        let pick = NSMenuItem(title: "Preset", action: nil, keyEquivalent: "")
        pick.submenu = presets
        menu.addItem(pick)
        menu.addItem(.separator())
        menu.addItem(DrawnMenuItem("New preset from scratch…") { PresetAsk.shared.start(.new(copying: false)) })
        menu.addItem(DrawnMenuItem("New copy of \(current.title)…") { PresetAsk.shared.start(.new(copying: true)) })
        if !current.isBuiltIn {
            menu.addItem(DrawnMenuItem("Rename \(current.title)…") { PresetAsk.shared.start(.rename(current)) })
            menu.addItem(DrawnMenuItem("Delete \(current.title)…") { PresetAsk.shared.start(.delete(current)) })
        }
        menu.addItem(.separator())
        menu.addItem(DrawnMenuItem("Import or export binds…") { model.go(AppPlace(.exportImport)) })
        menu.addItem(DrawnMenuItem("Save keyboard map…") { BindsMapSave.run(engine: engine) })
        menu.addItem(.separator())
        menu.addItem(DrawnMenuItem("Reset all to defaults…") { asks.confirmingResetAll = true })
        menu.popUp(positioning: nil, at: CGPoint(x: rect.minX, y: rect.maxY + 4), in: header)
    }

    // MARK: The keyboard

    private func keyboardPart(_ binds: HomeBinds, marks: InstrumentBoardFit.Marks, width: CGFloat, inset: CGFloat) -> Piece {
        let kit = kit, colors = style.colors, style = style
        let content = Piece.column([hyperKeys(width), boardPiece(binds, marks: marks, width: width), modules(binds, width)], gap: 12)
        return Piece(size: CGSize(width: width + inset * 2, height: content.size.height + 34)) { sheet, at in
            kit.card(sheet, CGRect(origin: at, size: CGSize(width: width + inset * 2, height: content.size.height + 34)), depth: style.depth.board, fill: colors.board, radius: style.radii.board)
            content.put(sheet, CGPoint(x: at.x + inset, y: at.y + 18))
        }
    }

    private var asking: Binding<LayerKeyChange?> { Binding(get: { [asks] in asks.layerKeys }, set: { [asks] in asks.layerKeys = $0 }) }

    private func hyperKeys(_ width: CGFloat) -> Piece {
        let kit = kit, colors = style.colors, settings = engine.settings, asking = asking, listener = listener
        let label = kit.text("Hyper key", \.strong, colors.text).cut(to: 26)
        let button = kit.button(listener.button, tip: LayerKeyListener.hint) { listener.toggle { LayerKeyConfirm.add($0, settings, asking: asking) } }
        let chips = LayerKey.listed(with: settings.layerKeys).map { key in
            kit.chip(key.label, on: settings.layerKeys.contains(key), tip: key.note) {
                if !LayerKey.isLocked(key, in: settings.layerKeys) { LayerKeyConfirm.ticked(key, settings, from: .settings, asking: asking).wrappedValue.toggle() }
            }
        }
        let flow = Piece.flow(chips, width: width - label.size.width - button.size.width - 24, gap: 6, line: 6)
        let height = max(flow.size.height, button.size.height)
        let row = Piece(size: CGSize(width: width, height: height)) { sheet, at in
            label.put(sheet, at)
            flow.put(sheet, CGPoint(x: at.x + label.size.width + 12, y: at.y))
            button.put(sheet, CGPoint(x: at.x + width - button.size.width, y: at.y))
        }
        guard let note = listener.note else { return row }
        return .column([row, kit.text(note, \.caption, colors.text2, width: width)], gap: 8)
    }

    private func boardPiece(_ binds: HomeBinds, marks: InstrumentBoardFit.Marks, width: CGFloat) -> Piece {
        let measure = InstrumentBoardFit.measure(style.type.keyName)
        let fit = InstrumentBoardFit.best(marks, boards: board, width: width, measure: measure, whole: true)
        let spacing = InstrumentBoardFit.Spacing(width: width), unit = InstrumentBoardFit.unit(fit.board, width: width)
        let key = key
        var keys = fit.board.spots.map { spot in
            let frame = InstrumentBoardFit.frame(spot, unit: unit, gap: spacing.gap)
            return (frame, spot.code != nil && spot.code == key,
                    keyPiece(spot, cell: frame.size, binds: binds, marks: marks, unit: unit, spacing: spacing, least: fit.scale, measure: measure, picked: spot.code != nil && spot.code == key))
        }
        // The picked key last: its halo lies over its neighbours.
        keys = keys.filter { !$0.1 } + keys.filter(\.1)
        return Piece(size: CGSize(width: width, height: InstrumentBoardFit.height(fit.board, gap: spacing.gap))) { sheet, at in
            for (frame, _, piece) in keys { piece.put(sheet, CGPoint(x: at.x + frame.minX, y: at.y + frame.midY - piece.size.height / 2)) }
        }
    }

    private func keyPiece(_ spot: BindsKeyboard.Spot, cell: CGSize, binds: HomeBinds, marks: InstrumentBoardFit.Marks, unit: CGFloat, spacing: InstrumentBoardFit.Spacing,
                          least: CGFloat, measure: @escaping (String) -> CGFloat, picked: Bool) -> Piece {
        let kit = kit, colors = style.colors, style = style, layerKeys = engine.settings.layerKeys
        let action = spot.code.flatMap { binds.bound[$0]?.first }, info = action.flatMap { binds.infos[$0] }
        let hyper = BindsKeyboard.isLayerKey(spot, layerKeys: layerKeys, layer: tab), held = !hyper && BindsKeyboard.isHeld(spot, layer: tab)
        let bound = !hyper && !held && spot.code != nil && info != nil
        let module = bound ? action.map(binds.module) : nil
        let shows = marks.shows(spot), name = hyper ? "Hyper" : shows.name
        let notch = spot.isoReturn ? unit * 0.25 : 0
        let room = InstrumentBoardFit.room(spot, frame: CGRect(origin: .zero, size: cell), unit: unit, spacing: spacing)
        func ink(_ role: KeyPath<StyleColors, Paint>) -> Paint {
            if hyper { return colors.onAccent }
            if held { return colors.onHyper }
            if module != nil { return role == \.text ? colors.onGroup : colors.onGroup2 }
            return colors[keyPath: role]
        }
        let fill = hyper ? colors.accent : held ? colors.hyper : module.map { colors.groups[$0 % colors.groups.count] } ?? colors.keyFree
        let ring = hyper ? nil : held ? colors.accentLine : bound ? style.depth.boardKey.ring : colors.keyRing
        let legend = kit.legend(BindsKeyboard.printed(spot), ink(bound ? \.text2 : \.text3))
        func picture(_ glyph: BoardKey.Glyph, _ side: CGFloat) -> Piece {
            switch glyph {
            case .image(let image): Piece(size: CGSize(width: side, height: side)) { $0.image(image, CGRect(origin: $1, size: CGSize(width: side, height: side))) }
            case .symbol(let symbol): kit.icon(symbol, ink(\.text2))
            }
        }
        // The name at the size its longest word fits its key, then at the board's, on two lines at most (one on the function row).
        func named(_ lines: Int) -> Piece? {
            guard let name, let words = InstrumentBoardFit.wordScale(name, room: room, measure: measure) else { return nil }
            var role = style.type.keyName, scale = words
            while scale > words * least + 0.001, (InstrumentBoardFit.lines(name, room: room / scale, measure: measure) ?? .max) > lines { scale -= InstrumentBoardFit.wordStep }
            role.size *= max(scale, words * least)
            let text = DrawnWords.of(name, role, width: lines == 1 ? .infinity : room, most: 0)
            return Piece(size: text.size) { $0.words(text, $1, ink(\.text)) }
        }
        // A name on two lines needs more than its cell: the key grows round its middle, as a button does.
        let full = spot.onFunctionRow || shows.centred ? nil : named(2)
        let size = CGSize(width: cell.width, height: max(cell.height, full.map { 12 + legend.size.height + $0.size.height } ?? 0))
        let shape = KeyShape(radius: style.radii.key, notch: spot.isoReturn ? .init(step: notch, upper: InstrumentBoardFit.key) : nil)
        let dimmed = self.module != nil && bound && module != self.module
        let face = Piece(size: size) { sheet, at in
            let box = CGRect(origin: at, size: size)
            if dimmed { sheet.fade(0.38, box) }
            let path = shape.path(in: box).cgPath
            if bound { for shadow in style.depth.boardKey.shadows { sheet.fill(shape.path(in: box.offsetBy(dx: 0, dy: shadow.y)).cgPath, shadow.color) } }
            sheet.fill(path, fill)
            if !picked, !hyper { sheet.hover(path, colors.line) }
            if spot.onFunctionRow {
                let right = shows.glyph.map { picture($0, InstrumentBoardKey.small) } ?? named(1)
                legend.put(sheet, CGPoint(x: at.x + 7, y: at.y + (size.height - legend.size.height) / 2))
                if let right, legend.size.width + right.size.width + 10 <= size.width - 14 {
                    right.put(sheet, CGPoint(x: box.maxX - 7 - right.size.width, y: at.y + (size.height - right.size.height) / 2))
                }
            } else {
                legend.put(sheet, CGPoint(x: at.x + spacing.leading, y: at.y + 6))
                if shows.centred, let glyph = shows.glyph {
                    let icon = picture(glyph, InstrumentBoardKey.large)
                    icon.put(sheet, CGPoint(x: at.x + (size.width - icon.size.width) / 2, y: at.y + 8 + (size.height - 8 - icon.size.height) / 2))
                } else {
                    if let glyph = shows.glyph {
                        let icon = picture(glyph, InstrumentBoardKey.small)
                        icon.put(sheet, CGPoint(x: box.maxX - spacing.trailing - icon.size.width, y: at.y + 5))
                    }
                    if let name = full { name.put(sheet, CGPoint(x: at.x + spacing.leading + notch, y: box.maxY - 6 - name.size.height)) }
                }
            }
            if let ring { sheet.line(shape.inset(by: 0.5).path(in: box).cgPath, ring, 1) }
            if picked {
                sheet.line(shape.inset(by: 0.75).path(in: box).cgPath, colors.accent, 1.5)
                sheet.line(KeyShape(radius: style.radii.key + 3, notch: shape.notch.map { .init(step: $0.step, upper: $0.upper + 3) }).path(in: box.insetBy(dx: -1.5, dy: -1.5)).cgPath, colors.accentSoft, 3)
            }
            if dimmed { sheet.unfade() }
        }
        guard let code = spot.code else {
            let label = hyper ? "Hyper: \(layerKeys.label)" : spot.legend
            return Piece(size: size) { sheet, at in sheet.quietly { face.put(sheet, at) }; sheet.say(label, CGRect(origin: at, size: size)) }
        }
        return face.pressed(DrawnSpot(label: info.map { "\(spot.legend): \($0.label)" } ?? "\(spot.legend): free", tip: info?.label, on: picked,
                                      act: { [weak self] in self?.pick(code) }, twice: { [weak self] in self?.open(code) }))
    }

    private func modules(_ binds: HomeBinds, _ width: CGFloat) -> Piece {
        let kit = kit, colors = style.colors
        var counts = Array(repeating: 0, count: BindsKeyboard.modules.count)
        for actions in binds.bound.values { for action in actions where binds.infos[action] != nil { counts[binds.module(action)] += 1 } }
        var chips = [kit.chip("All", count: counts.reduce(0, +), on: module == nil) { [weak self] in self?.module = nil }]
        chips += counts.indices.filter { counts[$0] > 0 }.map { i in
            kit.chip(BindsKeyboard.modules[i], count: counts[i], on: module == i, swatch: colors.groups[i % colors.groups.count]) { [weak self] in self?.module = self?.module == i ? nil : i }
        }
        let hint = Piece.row([kit.text("Hold", \.caption, colors.text3), kit.key(engine.settings.layerKeys.symbol, hyper: true), kit.text("for the overlay", \.caption, colors.text3)], gap: 6)
        let said = Piece(size: hint.size) { sheet, at in
            sheet.quietly { hint.put(sheet, at) }
            sheet.say("Hold Hyper for the overlay", CGRect(origin: at, size: hint.size))
        }
        let one = Piece.row(chips, gap: 6)
        if one.size.width + hint.size.width + 24 <= width {
            let height = max(one.size.height, hint.size.height)
            return Piece(size: CGSize(width: width, height: height)) { sheet, at in
                one.put(sheet, CGPoint(x: at.x, y: at.y + (height - one.size.height) / 2))
                said.put(sheet, CGPoint(x: at.x + width - said.size.width, y: at.y + (height - said.size.height) / 2))
            }
        }
        return .column([.flow(chips, width: width, gap: 6, line: 6), said], gap: 10)
    }

    // MARK: The inspector

    private func inspectorPart(_ binds: HomeBinds, width: CGFloat, columns: Bool) -> Piece {
        let kit = kit, colors = style.colors, style = style
        let half = columns ? (width - 1) / 2 : width
        let first = pickedKey(binds, half), rest = [freeKeys(binds, half), everyLayer(binds, half)].compactMap { $0 }
        func stack(_ pieces: [Piece]) -> Piece {
            let height = pieces.reduce(0) { $0 + $1.size.height } + CGFloat(max(0, pieces.count - 1))
            return Piece(size: CGSize(width: half, height: height)) { sheet, at in
                var y = at.y
                for (i, piece) in pieces.enumerated() {
                    if i > 0 { sheet.rule(at.x, y, half); y += 1 }
                    piece.put(sheet, CGPoint(x: at.x, y: y))
                    y += piece.size.height
                }
            }
        }
        let left = stack((columns ? [first] : [first] + rest.map { $0 }).compactMap { $0 }), right = columns ? stack(rest) : nil
        let size = CGSize(width: width, height: max(left.size.height, right?.size.height ?? 0))
        return Piece(size: size) { sheet, at in
            kit.card(sheet, CGRect(origin: at, size: size), depth: style.depth.card, fill: colors.panel, radius: style.radii.card)
            left.put(sheet, at)
            if let right {
                sheet.fill(CGRect(x: at.x + half, y: at.y, width: 1, height: size.height), 0, colors.line)
                right.put(sheet, CGPoint(x: at.x + half + 1, y: at.y))
            }
        }
    }

    private func pickedKey(_ binds: HomeBinds, _ width: CGFloat) -> Piece? {
        guard let key else { return nil }
        if let action = binds.bound[key]?.first, binds.infos[action] != nil { return boundKey(binds, key, action, width) }
        let kit = kit, colors = style.colors, name = board.full.caption(key)
        let content = Piece.column([
            .column([kit.text("Free key", \.pageTitle, colors.text),
                     kit.text(tab.sublayer.map { "Nothing on \($0.title)+\(name) yet." } ?? "No plain combo on \(name) yet.", \.caption, colors.text3, width: width - 40)], gap: 2),
            caps(key),
            kit.button("Bind something", kind: .primary, sign: "↵") { [weak self] in self?.edit(.init(action: nil, startKey: self?.startKey(key))) },
        ], gap: 14)
        return Piece(size: CGSize(width: width, height: content.size.height + 40)) { content.put($0, CGPoint(x: $1.x + 20, y: $1.y + 20)) }
    }

    private func boundKey(_ binds: HomeBinds, _ key: Int64, _ action: String, _ width: CGFloat) -> Piece {
        let kit = kit, colors = style.colors, store = engine.binds.store, room = width - 40
        let module = BindsKeyboard.modules[binds.module(action)], custom = store.isCustom(action)
        let picture: Piece = switch binds.glyph(action) {
        case .image(let image): Piece(size: CGSize(width: 40, height: 40)) { $0.image(image, CGRect(origin: $1, size: CGSize(width: 40, height: 40))) }
        case .symbol(let symbol): kit.symbol(symbol, size: style.type.title.size, colors.text2).boxed(width: 40, height: 40) { kit.raised($0, $1, colors.raised, self.style.radii.control) }
        }
        let head = Piece.row([picture, .column([
            kit.text(binds.infos[action]?.label ?? action, \.pageTitle, colors.text, width: room - 52, heading: true),
            kit.text("\(module) · \(custom ? "bound by you" : "\(store.preset.title) default")", \.caption, colors.text3, width: room - 52)], gap: 2)], gap: 12)
        let more = (binds.bound[key] ?? []).dropFirst().compactMap { binds.infos[$0]?.label }
        let clash = clashes.first { $0.action == action }?.hotkey.name, warning = BindsKeyboardPage.warning(for: action, store: store)
        var facts: [(String, String, KeyPath<StyleTypography, TypeRole>, Paint)] = [
            ("Route", action, \.mono, colors.text2), ("Used", "\(engine.today.count(of: action, now: .now)) today", \.caption, colors.text),
            ("Also in", "Launcher › \(module)", \.caption, colors.text)]
        if !more.isEmpty { facts.append(("And", more.joined(separator: ", "), \.caption, colors.text)) }
        facts.append(("Conflicts", clash.map { "macOS: \($0)" } ?? warning ?? "None", \.caption, clash != nil || warning != nil ? colors.accentText : colors.text2))
        let grid = self.facts(facts, room)
        var acts = [kit.button("Change key", sign: "↵") { [weak self] in self?.edit(.init(action: action)) },
                    kit.button("Unbind", kind: .ghost, sign: "⌫") { [weak self] in self?.clear(action) }]
        if custom {
            let reset = kit.button("", kind: .ghost, symbol: "arrow.counterclockwise", label: "Reset to default", tip: "Back to the \(store.preset.title) default") { [weak self] in
                self?.writing { try self?.engine.binds.reset(action) }
            }
            acts += [.space(max(0, room - acts[0].size.width - acts[1].size.width - reset.size.width - 24)), reset]
        }
        let buttons = Piece.row(acts, gap: 8), caps = caps(key, action)
        let refusal = asks.refusal.map { kit.text($0, \.caption, colors.accentText, width: room) }
        let top = 20 + head.size.height + 14 + caps.size.height + 18
        let height = top + 1 + 16 + grid.size.height + 16 + buttons.size.height + 18 + (refusal.map { $0.size.height + 14 } ?? 0)
        return Piece(size: CGSize(width: width, height: height)) { sheet, at in
            let x = at.x + 20
            head.put(sheet, CGPoint(x: x, y: at.y + 20))
            caps.put(sheet, CGPoint(x: x, y: at.y + 34 + head.size.height))
            sheet.rule(at.x, at.y + top, width)
            grid.put(sheet, CGPoint(x: x, y: at.y + top + 17))
            let y = at.y + top + 33 + grid.size.height
            buttons.put(sheet, CGPoint(x: x, y: y))
            refusal?.put(sheet, CGPoint(x: x, y: y + buttons.size.height + 18))
        }
    }

    /// A name and its value on one baseline, a line each.
    private func facts(_ facts: [(String, String, KeyPath<StyleTypography, TypeRole>, Paint)], _ width: CGFloat) -> Piece {
        let names = facts.map { DrawnWords.of($0.0, style.type.caption) }, column = names.map(\.size.width).max() ?? 0
        let values = facts.map { DrawnWords.of($0.1, style.type[keyPath: $0.2], width: width - column - 12) }
        let rises = zip(names, values).map { max($0.rise, $1.rise) }
        let heights = facts.indices.map { max(rises[$0] - names[$0].rise + names[$0].size.height, rises[$0] - values[$0].rise + values[$0].size.height) }
        let quiet = style.colors.text3
        return Piece(size: CGSize(width: width, height: heights.reduce(0, +) + 12 * CGFloat(facts.count - 1))) { sheet, at in
            var y = at.y
            for i in facts.indices {
                sheet.words(names[i], CGPoint(x: at.x, y: y + rises[i] - names[i].rise), quiet)
                sheet.words(values[i], CGPoint(x: at.x + column + 12, y: y + rises[i] - values[i].rise), facts[i].3)
                y += heights[i] + 12
            }
        }
    }

    private func caps(_ key: Int64, _ action: String? = nil) -> Piece {
        let kit = kit, colors = style.colors, style = style
        let parts = BindsKeyboardPage.capParts(key, action: action, layer: tab, store: engine.binds.store, board: board.full)
        func big(_ text: String, hyper: Bool = false) -> Piece {
            let ink = hyper ? colors.onAccent : colors.text
            return Piece.row((hyper ? [kit.symbol("capslock", size: style.type.key.size, ink)] : []) + [kit.text(text, \.mono, ink)], gap: 6)
                .boxed(side: 10, width: 30, height: 30) { sheet, box in
                    if hyper { sheet.fill(box, style.radii.key, colors.accent) } else { kit.card(sheet, box, depth: style.depth.boardKey, fill: colors.key, radius: style.radii.key) }
                }
        }
        let all = (tab == .plain ? [] : [big("Hyper", hyper: true)]) + parts.map { big($0) }
        var row: [Piece] = []
        for piece in all { if !row.isEmpty { row.append(kit.text("+", \.caption, colors.text3)) }; row.append(piece) }
        let keys = Piece.row(row, gap: 6), said = ((tab == .plain ? [] : ["Hyper"]) + parts).joined(separator: " plus ")
        return Piece(size: keys.size) { sheet, at in sheet.quietly { keys.put(sheet, at) }; sheet.say(said, CGRect(origin: at, size: keys.size)) }
    }

    private func freeKeys(_ binds: HomeBinds, _ width: CGFloat) -> Piece? {
        let kit = kit, colors = style.colors, style = style, key = key, room = width - 40
        let runs = BindsKeyboard.free(on: board.compact, bound: binds.bound), left = runs.reduce(0) { $0 + $1.codes.count }
        let chips = runs.map { run in
            let on = run.codes.contains { $0 == key }
            return kit.legend(run.label, on ? colors.accentText : colors.text2).boxed(side: 7, width: 26, height: 26) { sheet, box in
                sheet.ring(box, style.radii.chip + 1, on ? colors.accentLine : colors.line2)
            }
            .pressed(DrawnSpot(label: "\(run.label): free") { [weak self] in run.codes.first.map { self?.pick($0) } })
        }
        let content = Piece.column([
            kit.text("Free on \(InstrumentBindsPage.title(tab)) · \(left)", \.eyebrow, colors.text3, heading: true),
            .flow(chips, width: room, gap: 5, line: 5),
            kit.text("Double-click any key to open its bind. Press one while \(engine.settings.layerKeys.label) is held to pick it.", \.caption, colors.text3, width: room),
        ], gap: 10)
        return Piece(size: CGSize(width: width, height: content.size.height + 32)) { content.put($0, CGPoint(x: $1.x + 20, y: $1.y + 16)) }
    }

    private func everyLayer(_ binds: HomeBinds, _ width: CGFloat) -> Piece? {
        guard let key else { return nil }
        let kit = kit, colors = style.colors, style = style, room = width - 24
        let onKey = engine.binds.store.binds.filter { $0.key.keyCode == key }
        let head = kit.text("\(board.full.caption(key)) on every tab", \.eyebrow, colors.text3, heading: true)
        let rows = BindsKeyboard.Layer.allCases.map { other in
            let action = onKey.filter { other.tab.holds($0.key) }.map(\.value).sorted().first, on = other == tab
            let title = InstrumentBindsPage.title(other), what = action.map { binds.infos[$0]?.label ?? $0 } ?? "free"
            let name = kit.text(title, \.caption, colors.text3), value = kit.text(what, \.caption, action == nil ? colors.text3 : colors.text, width: room - 120)
            let height = max(name.size.height, value.size.height) + 10
            return Piece(size: CGSize(width: room, height: height)) { sheet, at in
                if on { kit.raised(sheet, CGRect(origin: at, size: CGSize(width: room, height: height)), colors.raised, style.radii.control) }
                name.put(sheet, CGPoint(x: at.x + 8, y: at.y + (height - name.size.height) / 2))
                value.put(sheet, CGPoint(x: at.x + 102, y: at.y + (height - value.size.height) / 2))
            }
            .pressed(DrawnSpot(label: "\(title), \(what)", on: on) { [weak self] in self?.tab = other; self?.pick(key) })
        }
        let list = Piece.column(rows, gap: 4)
        return Piece(size: CGSize(width: width, height: 16 + head.size.height + 10 + list.size.height + 14)) { sheet, at in
            head.put(sheet, CGPoint(x: at.x + 20, y: at.y + 16))
            list.put(sheet, CGPoint(x: at.x + 12, y: at.y + 26 + head.size.height))
        }
    }

    // MARK: Under the board

    private func composeBlocks(_ width: CGFloat) {
        let old = blocks
        var next: [(AppSection?, NSView, CGFloat)] = []
        func drawn(_ place: AppSection?, _ make: (DrawnPanel) -> Piece) {
            // The panel a place had draws it again, so what the pointer is on stays.
            let panel = old.first { $0.place == place }?.view as? DrawnPanel ?? DrawnPanel(DrawnSheet(style))
            panel.name = place?.title
            panel.unfurnish()
            panel.sheet = sheet { make(panel) }
            next.append((place, panel, panel.sheet.size.height))
        }
        func hosted(_ place: AppSection?, _ view: some View) {
            let host = NSHostingView(rootView: view.frame(width: width).fixedSize(horizontal: false, vertical: true)
                .styled(.window).pilotWindowStyles().pilotTheme().environment(engine))
            next.append((place, host, host.fittingSize.height))
        }
        drawn(.keySwaps) { swapKeys(width, $0) }
        drawn(.stepBack) { stepBack(width, $0) }
        let imports = BindImport.shared
        // A block in a state seen once in a while stays today's own view.
        if imports.pending != nil || imports.problem != nil || !engine.binds.store.switchedOff.isEmpty { hosted(.exportImport, VStack(spacing: 0) { ExportImportRows() }) }
        else { drawn(.exportImport) { exportImport(width, $0) } }
        drawn(.cleaning) { keyboardLock(width, $0) }
        if engine.settings.overlayMode == .pick { hosted(.overlay, VStack(alignment: .leading, spacing: 0) { OverlayPicksBlocks() }) }
        else { drawn(.overlay) { overlay(width, $0) } }
        for block in old where !next.contains(where: { $0.1 === block.view }) { block.view.removeFromSuperview() }
        for block in next where block.1.superview == nil { page.addSubview(block.1, positioned: .below, relativeTo: inspector) }
        blocks = next
    }

    /// A titled block of rows, each at least 43 pt with a rule over all but the first.
    private func block(_ title: String, _ symbol: String, note: String? = nil, width: CGFloat, rows: [Piece]) -> Piece {
        let kit = kit, colors = style.colors, style = style
        let side = style.density.padding, top = style.density.padding, header = style.points(44), least = style.points(40)
        let head = Piece.row([kit.icon(symbol, colors.text3), kit.text(title, \.title, colors.text, heading: true)], gap: 10)
        let noted = note.map { kit.text($0, \.caption, colors.text3, width: width - side * 2) }
        let heights = rows.map { max(least, $0.size.height) }
        let inner = InstrumentKitPage.blockPadding * 2 + (noted.map { $0.size.height + 10 } ?? 0) + heights.reduce(0, +)
        return Piece(size: CGSize(width: width, height: top + header + 1 + inner)) { sheet, at in
            kit.card(sheet, CGRect(x: at.x, y: at.y + top, width: width, height: header + 1 + inner), depth: style.depth.card, fill: colors.panel, radius: style.radii.card)
            head.put(sheet, CGPoint(x: at.x + 18, y: at.y + top + (header - head.size.height) / 2))
            sheet.rule(at.x, at.y + top + header, width)
            var y = at.y + top + header + 1 + InstrumentKitPage.blockPadding
            if let noted { noted.put(sheet, CGPoint(x: at.x + side, y: y)); y += noted.size.height + 10 }
            for (i, row) in rows.enumerated() {
                if i > 0 { sheet.rule(at.x + side, y, width - side * 2) }
                row.put(sheet, CGPoint(x: at.x + side, y: y + (heights[i] - row.size.height) / 2))
                y += heights[i]
            }
        }
    }

    /// A row's label and what stands at its right end; the right end goes on a line of its own where both do not fit.
    private func row(_ width: CGFloat, _ left: (CGFloat) -> [Piece], _ right: [Piece] = []) -> Piece {
        let end = Piece.row(right, gap: 10), room = width - (right.isEmpty ? 0 : end.size.width + 10)
        let narrow = room < 160
        let start = Piece.row(left(narrow ? width : room), gap: 10)
        if narrow { return .column([start, Piece(size: CGSize(width: width, height: end.size.height)) { end.put($0, CGPoint(x: $1.x + width - end.size.width, y: $1.y)) }], gap: 6).boxed(rise: 6) }
        let height = max(start.size.height, end.size.height)
        return Piece(size: CGSize(width: width, height: height)) { sheet, at in
            start.put(sheet, CGPoint(x: at.x, y: at.y + (height - start.size.height) / 2))
            end.put(sheet, CGPoint(x: at.x + width - end.size.width, y: at.y + (height - end.size.height) / 2))
        }
    }

    /// The window's plain words, 13 pt a step bigger, and its small ones (ink.ui(12)).
    private var words: TypeRole { TypeRole(face: .system(400), size: 13 * PilotStyle.scale) }
    private var small: TypeRole { TypeRole(face: .bundled(StyleTokens.geist(400)), size: 12 * PilotStyle.scale) }
    private func plain(_ text: String, _ role: TypeRole, _ paint: Paint, width: CGFloat = .infinity, opacity: CGFloat = 1) -> Piece {
        let words = DrawnWords.of(text, role, width: width)
        return Piece(size: words.size) { $0.words(words, $1, paint, opacity) }
    }
    private func titled(_ title: String, _ detail: String?, width: CGFloat, opacity: CGFloat = 1) -> Piece {
        let colors = style.colors
        return Piece.column([plain(title, words, colors.text, width: width, opacity: opacity)] + (detail.map { [plain($0, small, colors.text3, width: width, opacity: opacity)] } ?? []), gap: 1).boxed(rise: 4)
    }
    private func info(_ text: String, _ panel: DrawnPanel) -> Piece {
        let glyph = kit.symbol("info.circle", size: small.size, style.colors.text3)
        return Piece(size: glyph.size) { [weak self, weak panel] sheet, at in
            let rect = CGRect(origin: at, size: glyph.size)
            let show = { if let self, let panel { self.showInfo(text, rect, in: panel) } }
            glyph.pressed(DrawnSpot(label: text, act: show, pointed: { over in
                self?.hoverInfo?.cancel()
                self?.hoverInfo = Task {
                    try? await Task.sleep(for: .milliseconds(over ? 350 : 150))
                    if Task.isCancelled { return }
                    if over { show() } else { self?.popover?.close() }
                }
            })).put(sheet, at)
        }
    }

    private func swapKeys(_ width: CGFloat, _ panel: DrawnPanel) -> Piece {
        let kit = kit, colors = style.colors, settings = engine.settings, room = width - style.density.padding * 2
        let swaps = settings.keySwaps, layerKeys = settings.layerKeys, foreign = engine.foreignMapping, swap = swap
        let refusal = KeySwap(swap.0, swap.1).refusal(joining: swaps, layerKeys: layerKeys, foreign: foreign)
        func picker(_ label: String, _ key: SwapKey, _ pick: @escaping (SwapKey) -> Void) -> Piece {
            let size = DrawnPopUp.size(SwapKey.allCases.map(\.label))
            return Piece(size: size) { [weak panel] sheet, at in panel?.fit(CGRect(origin: at, size: size)) { DrawnPopUp(label, SwapKey.allCases.map(\.label), at: SwapKey.allCases.firstIndex(of: key) ?? 0) { pick(SwapKey.allCases[$0]) } } }
        }
        var rows = [row(room, { _ in [picker("First key", swap.0) { [weak self] in self?.swap.0 = $0 }, plainSymbol("arrow.left.arrow.right"), picker("Second key", swap.1) { [weak self] in self?.swap.1 = $0 },
                                      info("Only these keys can be swapped. A Hyper key cannot: pick another Hyper key on the Pilot page first.", panel)] },
                        [kit.button("Swap", kind: .primary, enabled: refusal == nil) { settings.keySwaps.append(KeySwap(swap.0, swap.1)) }])]
        if let refusal { rows.append(row(room, { [plain(refusal, small, colors.problem, width: $0 - 4).boxed(side: 2)] })) }
        rows += swaps.map { swap in
            let problem = swap.problem(layerKeys: layerKeys, foreign: foreign)
            return row(room, { [titled(swap.label, problem ?? "Each key types the other while Pilot runs", width: $0, opacity: problem == nil ? 1 : 0.6)] },
                       [kit.button("Remove") { settings.keySwaps.removeAll { $0 == swap } }])
        }
        return block("Swap keys", "arrow.left.arrow.right", note: "\(KeySwapsBlock.intro) \(KeySwapsBlock.introInfo)", width: width, rows: rows)
    }
    private func plainSymbol(_ name: String) -> Piece { kit.symbol(name, size: words.size, style.colors.text3) }

    private func stepBack(_ width: CGFloat, _ panel: DrawnPanel) -> Piece {
        let kit = kit, colors = style.colors, settings = engine.settings, room = width - style.density.padding * 2, skip = AppSkipRow.stepBack(settings)
        let title = plain(skip.title, words, colors.text), mark = info(skip.info, panel)
        let add = kit.small("Add app", symbol: "plus") {
            let open = NSOpenPanel()
            open.allowedContentTypes = [.application]
            open.directoryURL = URL(fileURLWithPath: "/Applications")
            open.prompt = skip.prompt
            guard open.runModal() == .OK, let id = open.url.flatMap(Bundle.init(url:))?.bundleIdentifier else { return }
            settings.stepBackApps.append(id)
        }
        let chips = settings.stepBackApps.map { id in kit.small(AppsModule.displayName(id), act: {}, remove: { settings.stepBackApps.removeAll { $0 == id } }) }
        let list = Piece.flow(chips, width: max(80, room - title.size.width - mark.size.width - add.size.width - 30), gap: 6, line: 6)
        return block(AppSection.stepBack.title, "display.2",
                     note: "While you control another computer with one of these apps, every key goes to that computer. Your shortcuts work again as soon as you switch to another app.",
                     width: width, rows: [row(room, { _ in [title, mark, list] }, [add])])
    }

    private func exportImport(_ width: CGFloat, _ panel: DrawnPanel) -> Piece {
        let kit = kit, engine = engine, room = width - style.density.padding * 2, imports = BindImport.shared
        func told(_ title: String, _ detail: String, _ why: String, _ buttons: [Piece]) -> Piece { row(room, { [titled(title, detail, width: $0 - 30), info(why, panel)] }, buttons) }
        return block("Export and import", "arrow.up.arrow.down", width: width, rows: [
            told("Export binds", "Every bind in one file, the same JSON as binds.json", "Copy link puts every bind in a pilot://import link to paste on another Mac; Export… saves them as a file.",
                 [kit.button("Copy link") { ExportImportRows.copyLink(engine) }, kit.button("Export…") { ExportImportRows.export(engine) }]),
            told("Import binds", "From a file; a pilot://import link opens here too", "Reads an exported file and shows what it changes first; nothing changes until you press Apply.",
                 [kit.button("Import…") { ExportImportRows.pick() }]),
            told("Keyboard map", "Every layer and the mouse as one picture, to print or keep beside you",
                 "Saves a PNG of the active preset: a keyboard for each layer that has binds, every bound key with what it does, and the mouse's buttons.",
                 [kit.button("Save map…") { BindsMapSave.run(engine: engine) { imports.problem = $0 } }]),
        ])
    }

    private func keyboardLock(_ width: CGFloat, _ panel: DrawnPanel) -> Piece {
        let kit = kit, engine = engine, room = width - style.density.padding * 2, id = KeyboardLockController.actionID
        var right: [Piece] = []
        if let key = engine.binds.store.trigger(for: id)?.label { right.append(kit.keys(key)) } else {
            if let refused = engine.binds.store.refusal(for: id) { right.append(plain(BindKey.taken(refused, engine: engine), small, style.colors.text3)) }
            right.append(kit.small("Set key", symbol: "plus", tip: "Opens Binds' editor on it", label: "Set a key", act: { [weak self] in self?.edit(.init(action: id)) }))
        }
        right.append(kit.button("Lock now", kind: .primary) { [weak self] in Task { self?.lockFailure = await engine.runFromPage(id) } })
        return block(AppSection.cleaning.title, "lock", width: width, rows: [
            row(room, { [titled("Lock the keyboard", lockFailure ?? "Every key stops until you unlock. Your mouse and trackpad keep working.", width: $0)] }, right),
            row(room, { [titled("Unlock it yourself", "Hold Esc for 3 seconds, or click Unlock on the screen.", width: $0)] }),
            row(room, { [titled("It unlocks by itself", "After 2 minutes your keys work again, so you're never locked out.", width: $0)] }),
        ])
    }

    private func overlay(_ width: CGFloat, _ panel: DrawnPanel) -> Piece {
        let kit = kit, colors = style.colors, settings = engine.settings, room = width - style.density.padding * 2, shown = engine.overlayShown()
        let total = OverlayPage.choices(store: engine.binds.store, actions: engine.bindActions, shown: shown).reduce(0) { $0 + $1.choices.count }
        return block("The overlay shows", "rectangle.grid.2x2", note: "\(OverlayPicksBlocks.intro(delay: settings.overlayDelay)) \(OverlayPicksBlocks.introInfo)", width: width, rows: [
            row(room, { _ in [kit.segments(OverlayPage.Mode.allCases.map { mode in (mode.title, settings.overlayMode == mode, { settings.overlayMode = mode }) }),
                              info("Every bind, each page's 12 most pressed, or only the binds you switch on below.", panel)] },
                [plain("\(shown.count) of \(total) binds", small, colors.text3)]),
            row(room, { [plain(OverlayPicksBlocks.modeLine(settings.overlayMode), small, colors.text3, width: $0 - 30),
                         info("Show all goes back to Every bind, the default; Show none starts an empty pick to switch binds on in.", panel)] },
                [kit.button("Show all", tip: "Every bind, as the overlay shows until you pick: the default") { settings.overlayMode = .every },
                 kit.button("Show none", tip: "Start an empty pick, then switch on the binds you want") { settings.pickOverlay([]) }]),
        ])
    }
}

/// A menu row that runs what it is given.
private final class DrawnMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void
    init(_ title: String, _ run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(act), keyEquivalent: "")
        target = self
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError("not from a nib") }
    @objc private func act() { let run = run; MainActor.assumeIsolated { run() } }
}

/// The system's own pop-up button, as SwiftUI's Picker shows one.
private final class DrawnPopUp: NSPopUpButton {
    private var pick: ((Int) -> Void)?
    convenience init(_ label: String, _ titles: [String], at index: Int, pick: @escaping (Int) -> Void) {
        self.init(frame: .zero, pullsDown: false)
        addItems(withTitles: titles)
        selectItem(at: index)
        self.pick = pick
        target = self
        action = #selector(picked)
        setAccessibilityLabel(label)
    }
    @objc private func picked() { pick?(indexOfSelectedItem) }

    private static var sizes: [[String]: CGSize] = [:]
    static func size(_ titles: [String]) -> CGSize {
        if let known = sizes[titles] { return known }
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.addItems(withTitles: titles)
        let size = button.intrinsicContentSize
        sizes[titles] = size
        return size
    }
}

/// PageBench's check of the drawn page, in this file for what is private to it.
extension DrawnBindsView {
    var told: String { "picked key \(key.map { board.full.caption($0) } ?? "none"), inspector says \(inspector.sheet.said.prefix(2).map(\.text))" }

    /// Clicks, keys and VoiceOver's own press, each answered before the next. An editor asked for is taken back in the same
    /// turn, so none opens.
    func tryOut(_ root: NSView) -> [String] {
        var said: [String] = []
        func click(_ panel: DrawnPanel, _ spot: DrawnSpot, count: Int = 1) {
            panel.scrollToVisible(spot.rect)
            let at = panel.convert(CGPoint(x: spot.rect.midX, y: spot.rect.midY), to: nil)
            func event(_ type: NSEvent.EventType) -> NSEvent { NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: count, pressure: 1)! }
            guard let hit = root.hitTest(root.superview?.convert(at, from: nil) ?? at) else { said.append("nothing under \(spot.label)"); return }
            if hit !== panel { said.append("\(type(of: hit)) lies over \(spot.label)") }
            hit.mouseMoved(with: event(.mouseMoved)); hit.mouseDown(with: event(.leftMouseDown)); hit.mouseUp(with: event(.leftMouseUp))
        }
        func press(_ code: UInt16) { keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code)!) }
        func asked() -> String { defer { asks.editing = nil }; return asks.editing.map { "editor asked for \($0.action ?? "a new bind")" } ?? "no editor asked for" }
        func spot(_ start: String, in panel: DrawnPanel) -> DrawnSpot? { panel.sheet.spots.first { $0.label.hasPrefix(start) } }

        if let free = keyboard.sheet.spots.first(where: { $0.label.hasSuffix(": free") }) {
            click(keyboard, free)
            layoutSubtreeIfNeeded()
            said.append("click on \(free.label): \(told)")
        }
        if let bound = keyboard.sheet.spots.first(where: { $0.label.contains(": ") && !$0.label.hasSuffix(": free") }) {
            click(keyboard, bound)
            layoutSubtreeIfNeeded()
            said.append("click on \(bound.label): \(told)")
            press(36)
            said.append("Return: \(asked())")
            click(keyboard, bound, count: 2)
            said.append("double click: \(asked())")
        }
        for (name, panel) in [("bar", header), ("keyboard", keyboard), ("picked key", inspector)] + blocks.compactMap({ block in (block.view as? DrawnPanel).map { (block.place?.title ?? "block", $0) } }) {
            let all = (panel.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
            let buttons = all.filter { $0.accessibilityRole() == .button }
            let nameless = all.filter { ($0.accessibilityLabel() ?? "").isEmpty && (($0.accessibilityValue() as? String) ?? "").isEmpty }.count
            said.append("VoiceOver, \(name): \(buttons.count) buttons of \(panel.sheet.spots.count), \(all.count - buttons.count) texts, \(nameless) without a name")
        }
        if let free = keyboard.sheet.spots.last(where: { $0.label.hasSuffix(": free") }),
           let element = (keyboard.accessibilityChildren() ?? []).compactMap({ $0 as? NSAccessibilityElement }).first(where: { $0.accessibilityLabel() == free.label }) {
            let done = element.accessibilityPerformPress()
            layoutSubtreeIfNeeded()
            said.append("VoiceOver press on \(free.label): \(done), \(told)")
        }
        if let shift = spot("Shift,", in: header) { click(header, shift) } else { said.append("no Shift tab") }
        return said
    }
}
