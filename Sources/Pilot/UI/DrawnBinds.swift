import AppKit
import PilotCore
import SwiftUI

/// What the drawn page shows, and what it asks the window's own sheets for: the bind editor, a preset's switch, Reset all,
/// the Hyper key's confirm. Kept over a search, which lists instead.
@MainActor @Observable
final class DrawnBindsState {
    var tab: BindsKeyboard.Layer
    var picked: (layer: BindsKeyboard.Layer, code: Int64)?
    /// The module the board lights; nil for all six.
    var module: Int?
    var swap: (first: SwapKey, second: SwapKey) = (.capsLock, .leftControl)
    /// Why Lock now did not lock.
    var lockFailure: String?

    var editing: BindEditing?
    var switchingTo: BindStore.Preset?
    var confirmingResetAll = false
    var refusal: String?
    var layerKeys: LayerKeyChange?

    init(_ tab: BindsKeyboard.Layer) { self.tab = tab }
}

/// Binds' Keyboard part: the drawn page, or the window's search as a list, and its sheets.
struct DrawnBindsPage: View {
    @Environment(Engine.self) private var engine
    let search: String
    let startOnPlain: Bool
    let model: AppWindowModel
    @State private var state: DrawnBindsState

    /// `state`: what it opens on (a render's).
    init(search: String, startOnPlain: Bool = false, model: AppWindowModel, state: DrawnBindsState? = nil) {
        (self.search, self.startOnPlain, self.model) = (search, startOnPlain, model)
        _state = State(initialValue: state ?? DrawnBindsState(startOnPlain ? .plain : .hyper))
    }

    var body: some View {
        Group {
            if search.trimmingCharacters(in: .whitespaces).isEmpty { DrawnBindsHost(model: model, state: state) }
            else { InstrumentBindsList(seed: search, picked: nil) { model.go($0) } }
        }
        .onChange(of: startOnPlain) { if startOnPlain { state.tab = .plain } }
        // An editor asked for while the page asks for a Hyper key opens once one is chosen.
        .onChange(of: engine.settings.layerKeyChosen ? model.editBind : nil, initial: true) { _, action in
            guard let action else { return }
            state.editing = .init(action: action)
            model.editBind = nil
        }
        .bindsDialogs(editing: $state.editing, switchingTo: $state.switchingTo, confirmingResetAll: $state.confirmingResetAll, refusal: $state.refusal)
        .presetDialogs()
        .layerKeyConfirm($state.layerKeys, settings: engine.settings, from: .settings)
    }
}

private struct DrawnBindsHost: NSViewRepresentable {
    @Environment(Engine.self) private var engine
    @Environment(\.style) private var style
    @Environment(\.pageShown) private var shown
    @Environment(\.blockLanding) private var landing
    let model: AppWindowModel
    let state: DrawnBindsState

    func makeNSView(context: Context) -> DrawnBindsView { DrawnBindsView(engine: engine, model: model, state: state, style: style) }
    func updateNSView(_ view: DrawnBindsView, context: Context) { (view.style, view.shown, view.landing) = (style, shown, landing) }
}

/// Binds' Keyboard part, drawn: the keyboard with the picked key beside it (or under it), and the blocks below.
final class DrawnBindsView: DrawnPageView {
    private let state: DrawnBindsState
    private let keyboard = DrawnPanel("Keyboard"), inspector = DrawnPanel("Picked key")
    private let listener = LayerKeyListener()
    private let attended = DrawnReads()
    private var board = KeyboardCaptions.current

    /// The tab's binds, read again once one changes.
    private var binds: HomeBinds?
    private var bindsTab: BindsKeyboard.Layer?
    private let bindsRead = DrawnReads()
    /// How the names fit the width, and what stands where for it.
    private var fitted: (marks: InstrumentBoardFit.Marks, arrangement: InstrumentBindsPage.Arrangement, width: CGFloat)?

    /// macOS's shortcuts on the binds' keys, as last read: a visit starts from the visit before's.
    @Observable final class Clashes { var all: [SymbolicHotKeys.Clash] = [] }
    private static let clashes = Clashes()

    init(engine: Engine, model: AppWindowModel, state: DrawnBindsState, style: StyleTokens) {
        self.state = state
        super.init(engine: engine, model: model, style: style)
        add(keyboard, inspector, to: page)
        watch(DistributedNotificationCenter.default(), InstrumentBindsPage.inputSourceChanged) { [weak self] in self?.board = KeyboardCaptions.reload(); self?.redoAll() }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] { watch(.default, name) { [weak self] in self?.attend() } }
        readClashes()
    }

    /// A Hyper press picks its key while the board shows in the window in front, with no editor open.
    override func attend() {
        if !shown || window == nil { listener.stop() }
        let ready = attended.during({ engine.settings.layerKeyChosen && state.editing == nil }, changed: { [weak self] in self?.attend() })
        guard ready, shown, let window, window.isKeyWindow else { return engine.pickKeys(nil) }
        engine.pickKeys { [weak self] key in
            guard let self else { return }
            state.tab = BindsKeyboard.Layer(hyper: key) ?? state.tab
            pick(key.keyCode)
        }
    }

    private func readClashes() {
        AfterCommit.observe(repeats: false) { [engine] in
            let all = ShortcutConflicts.shared.clashes(binds: engine.binds.store.binds)
            if all != Self.clashes.all { Self.clashes.all = all }
        }
    }

    // MARK: Writing and standing

    private var key: Int64? { (state.picked?.layer == state.tab ? state.picked?.code : nil) ?? InstrumentBindsPage.firstPick(binds?.bound ?? [:], board: board.full) }
    private var side: CGFloat { InstrumentBindsPage.side(width, style) }

    override func forget() { super.forget(); fitted = nil }

    override func writeParts() {
        let inset = InstrumentBindsPage.inset(width)
        if binds == nil || bindsTab != state.tab {
            let tab = state.tab
            bindsTab = tab
            binds = bindsRead.during({ PageBench.part("binds data") { HomeBinds(engine: engine, layer: tab) } }, changed: { [weak self] in
                self?.binds = nil
                self?.readClashes()
                self?.again()
            })
            fitted = nil
        }
        guard let binds else { return }
        if fitted == nil {
            let marks = InstrumentBoardFit.Marks(binds, boards: board)
            let (arrangement, across) = InstrumentBindsPage.arrangement(width, marks: marks, boards: board, style: style)
            fitted = (marks, arrangement, across - track)
            // The blocks are as wide as the keyboard: another tab leaves them as they are.
            if keyboard.sheet.size.width == across - track + inset * 2 { (keyboard.stale, inspector.stale) = (true, true) } else { panels.forEach { $0.stale = true } }
        }
        guard let (marks, arrangement, wide) = fitted else { return }
        write(keyboard) {
            kit.surface(.column([hyperKeys(wide), boardPiece(binds, marks: marks, width: wide), modules(binds, wide)], gap: 12).inset(inset, top: 18, bottom: 16),
                        depth: style.depth.board, fill: style.colors.board, radius: style.radii.board)
        }
        write(inspector) {
            let under = width - 2 * side - track
            return inspectorPart(binds, width: arrangement == .beside ? InstrumentBindsPage.inspector : under, columns: arrangement == .under && under >= 600)
        }
    }

    /// The board and the blocks in their column, the picked key beside them or between them.
    override func stand() -> CGFloat {
        let inset = InstrumentBindsPage.pinInset
        put(keyboard, CGRect(origin: CGPoint(x: side, y: inset), size: keyboard.sheet.size))
        var y = keyboard.frame.maxY
        if fitted?.arrangement == .under {
            put(inspector, CGRect(origin: CGPoint(x: side, y: y + 16), size: inspector.sheet.size))
            y = inspector.frame.maxY + 16
        }
        y = standBlocks(x: side, y: y, width: keyboard.frame.width)
        return (fitted?.arrangement == .beside ? max(y, inset + inspector.sheet.size.height) : y) + inset
    }

    /// The picked key beside the board stays in sight as the page scrolls, within the column.
    override func scrolled() {
        guard fitted?.arrangement == .beside else { return }
        let inset = InstrumentBindsPage.pinInset, size = inspector.sheet.size
        let foot = (page.subviews.filter { $0 !== inspector }.map(\.frame.maxY).max() ?? 0) - inset
        let down = InstrumentBindsPage.pin(columnTop: inset - scroll.contentView.bounds.minY, column: max(foot, size.height), inspector: size.height, inset: inset).rounded()
        put(inspector, CGRect(origin: CGPoint(x: width - track - side - size.width, y: inset + down), size: size))
    }

    // MARK: Acts

    /// Picks key `code`: Return opens its bind next, whatever Tab was on.
    private func pick(_ code: Int64) { state.picked = (state.tab, code); takeKeys(); unring(keeping: true) }
    private func startKey(_ code: Int64) -> Key? { state.tab.sublayer.map { Key(keyCode: code, modifiers: $0.modifiers) } }
    /// What Return or Delete on key `code` asks for; false when there is nothing to do.
    @discardableResult private func run(returnKey: Bool, on code: Int64?) -> Bool {
        switch BindsKeyboard.Command(returnKey: returnKey, picked: code, bound: binds?.bound ?? [:]) {
        case .rebind(let action): state.editing = .init(action: action, on: code.flatMap { trigger($0, of: action) })
        case .bind(let code) where !state.tab.takes(code): return false
        case .bind(let code): state.editing = .init(action: nil, startKey: startKey(code))
        case .clear(let action): code.flatMap { trigger($0, of: action) }.map { clear($0, of: action) }
        case nil: return false
        }
        return true
    }
    private func writing(_ change: () throws -> Void) {
        do { try change(); state.refusal = nil } catch { state.refusal = (error as? BindStore.BindError).map { BindsPage.refusal($0, actions: engine.bindActions) } }
    }
    /// The key of `action` on key `code` under the tab shown, one of its several (W16).
    private func trigger(_ code: Int64, of action: String) -> Key? { engine.binds.store.triggers(for: action).first { $0.keyCode == code && state.tab.tab.holds($0) } }
    /// One key off `action`; its others stay.
    private func clear(_ key: Key, of action: String) { engine.binds.remove(key, of: action); state.refusal = nil }

    /// Return opens the picked key's bind, Delete clears it.
    override func take(_ event: NSEvent) -> Bool {
        // Held: the press it began with has done its work.
        if event.isARepeat, [36, 76, 51, 117].contains(event.keyCode) { return true }
        return switch event.keyCode {
        case 36, 76: run(returnKey: true, on: key)
        case 51, 117: run(returnKey: false, on: key)
        default: false
        }
    }

    // MARK: The page's bar

    override var part: String { AppPage.binds.rawValue }

    /// The title, the page's parts, the six layers, then Conflicts, the preset and New bind; on a narrow page the layers go
    /// on a line under it, as many a line as fit, with the parts on the narrowest.
    override func bar() -> Piece {
        let kit = kit, side = side, model = model, width = width
        let title = kit.text("Binds", \.pageTitle, style.colors.text, heading: true)
        let parts = kit.segments(AppPage.binds.tabs.map { tab in (tab.title, tab.value == nil, { model.go(AppPlace(.binds, tab.value)) }) })
        let layers = layerTabs()
        func line(_ leading: [Piece], _ controls: Piece) -> Piece { kit.bar(leading, controls, side: side, width: width) }
        func fits(_ leading: [Piece], _ controls: Piece) -> Bool { side * 2 + leading.reduce(32) { $0 + $1.size.width } + controls.size.width <= width }
        func under(_ pieces: [Piece]) -> Piece { Piece.flow(pieces, width: width - side * 2, gap: 2, line: 4).inset(side, bottom: 10) }
        let whole = controls(compact: false)
        let one = [title, .space(20), parts, .space(18), Piece.row(layers, gap: 2)]
        if fits(one, whole) { return line(one, whole) }
        let two = [title, .space(20), parts]
        for controls in [whole, controls(compact: true)] where fits(two, controls) { return .column([line(two, controls), under(layers)]) }
        return .column([line([title], fits([title], whole) ? whole : controls(compact: true)), under([parts, .space(6)] + layers)])
    }

    private func layerTabs() -> [Piece] {
        let kit = kit, colors = style.colors
        let counts = InstrumentBindsPage.tabCounts(engine.binds.store)
        return BindsKeyboard.Layer.allCases.map { which in
            let on = state.tab == which, title = InstrumentBindsPage.title(which), count = counts[which] ?? 0
            var parts: [Piece] = []
            if let sign = InstrumentBindsPage.signs[which] { parts.append(kit.symbol(sign, size: style.type.key.size, colors.text3)) }
            parts.append(kit.text(title, on ? \.strong : \.body, on ? colors.text : colors.text2))
            parts.append(kit.text("\(count)", \.key, on ? colors.accentText : colors.text3))
            return Piece.row(parts, gap: 7).boxed(side: 10, height: style.density.control) { sheet, box in
                if on { kit.raised(sheet, box, colors.raised, self.style.radii.control) }
            }
            .cut(to: style.density.control)
            .pressed(DrawnSpot(label: "\(title), \(count) binds", on: on) { [weak self] in self?.state.tab = which })
        }
    }

    private func controls(compact: Bool) -> Piece {
        let kit = kit, colors = style.colors, store = engine.binds.store, model = model
        var parts: [Piece] = []
        let count = Self.clashes.all.count + store.refused.count
        if count > 0 {
            parts.append(kit.button(compact ? "" : "Conflicts", symbol: compact ? "exclamationmark.triangle" : nil, label: "Conflicts, \(count)",
                                    tip: "macOS shortcuts that clash with your binds without Hyper, and actions whose default key is already taken",
                                    tail: [kit.text("\(count)", \.key, colors.text3)]) { model.go(AppPlace(.conflicts)) })
        }
        parts.append(kit.button("Preset · \(store.preset.title)", tail: [kit.symbol("chevron.up.chevron.down", size: style.type.key.size, colors.text3)],
                                opens: { [weak self] in self?.presetMenu($0, $1) }, act: {}))
        parts.append(kit.button("New bind", kind: .primary, symbol: "plus") { [weak self] in self?.state.editing = .init(action: nil) })
        return .row(parts, gap: 8)
    }

    private func presetMenu(_ panel: DrawnPanel, _ rect: CGRect) {
        let store = engine.binds.store, current = store.preset, menu = NSMenu(), presets = NSMenu(), state = state, model = model, engine = engine
        menu.autoenablesItems = false
        for preset in store.presets {
            let item = DrawnMenuItem(preset.title) { if preset != current { state.switchingTo = preset } }
            item.state = preset == current ? .on : .off
            presets.addItem(item)
        }
        let pick = NSMenuItem(title: "Preset", action: nil, keyEquivalent: "")
        pick.submenu = presets
        menu.addItem(pick)
        menu.addItem(.separator())
        for row in PresetMenuItems.rows(current) { menu.addItem(DrawnMenuItem(row.title, deletes: row.deletes) { PresetAsk.shared.start(row.ask) }) }
        menu.addItem(.separator())
        menu.addItem(DrawnMenuItem("Import or export binds…") { model.go(AppPlace(.exportImport)) })
        menu.addItem(DrawnMenuItem("Save keyboard map…") { BindsMapSave.run(engine: engine) })
        menu.addItem(.separator())
        menu.addItem(DrawnMenuItem("Reset all to defaults…", deletes: true) { state.confirmingResetAll = true })
        menu.popUp(positioning: nil, at: CGPoint(x: rect.minX, y: rect.maxY + 4), in: panel)
    }

    // MARK: The keyboard

    private func hyperKeys(_ width: CGFloat) -> Piece {
        let kit = kit, colors = style.colors, settings = engine.settings, asking = Bindable(state).layerKeys, listener = listener
        let label = kit.text("Hyper key", \.strong, colors.text).cut(to: 26)
        let button = kit.button(listener.button, tip: LayerKeyListener.hint) { listener.toggle { LayerKeyConfirm.add($0, settings, asking: asking) } }
        let chips = LayerKey.listed(with: settings.layerKeys).map { key in
            kit.chip(key.label, on: settings.layerKeys.contains(key), tip: key.note) {
                if !LayerKey.isLocked(key, in: settings.layerKeys) { LayerKeyConfirm.ticked(key, settings, from: .settings, asking: asking).wrappedValue.toggle() }
            }
        }
        let tap = Piece.row([kit.text("A quick tap sends Escape", \.strong, colors.text), kit.info("Tap a Hyper key by itself and it sends Escape; held with another key, it is Hyper."),
                             kit.toggle("A quick tap sends Escape", on: settings.quickTapEscape) { settings.quickTapEscape.toggle() }], gap: 8).cut(to: 26)
        // On the keys' own line where it leaves them one, else under them.
        let room = width - label.size.width - button.size.width - 24, whole = Piece.row(chips, gap: 6).size.width
        let beside = whole + tap.size.width + 24 <= room
        let flow = Piece.flow(chips, width: beside ? room - tap.size.width - 24 : room, gap: 6, line: 6)
        let height = max(flow.size.height, button.size.height)
        let keys = Piece(size: CGSize(width: width, height: height)) { sheet, at in
            label.put(sheet, at)
            flow.put(sheet, CGPoint(x: at.x + label.size.width + 12, y: at.y))
            if beside { tap.put(sheet, CGPoint(x: at.x + width - button.size.width - 20 - tap.size.width, y: at.y)) }
            button.put(sheet, CGPoint(x: at.x + width - button.size.width, y: at.y))
        }
        let row = beside ? keys : Piece.column([keys, tap], gap: 8)
        guard let note = listener.note else { return row }
        return .column([row, kit.text(note, \.caption, colors.text2, width: width)], gap: 8)
    }

    private func boardPiece(_ binds: HomeBinds, marks: InstrumentBoardFit.Marks, width: CGFloat) -> Piece {
        let measure = InstrumentBoardFit.measure(style.type.keyName)
        let fit = InstrumentBoardFit.best(marks, boards: board, width: width, measure: measure, whole: true)
        let spacing = InstrumentBoardFit.Spacing(width: width), unit = InstrumentBoardFit.unit(fit.board, width: width)
        let key = key
        let keys = fit.board.spots.map { spot in
            let frame = InstrumentBoardFit.frame(spot, unit: unit, gap: spacing.gap)
            return (frame, spot.code != nil && spot.code == key,
                    keyPiece(spot, cell: frame.size, binds: binds, marks: marks, unit: unit, spacing: spacing, least: fit.scale, measure: measure, picked: spot.code != nil && spot.code == key))
        }
        // The picked key last: its halo lies over its neighbours. Tab still takes the keys in the board's order.
        let painted = keys.indices.filter { !keys[$0].1 } + keys.indices.filter { keys[$0].1 }
        return Piece(size: CGSize(width: width, height: InstrumentBoardFit.height(fit.board, gap: spacing.gap))) { sheet, at in
            let first = sheet.spots.count
            var spots = Array(repeating: [DrawnSpot](), count: keys.count)
            for i in painted {
                let (frame, _, piece) = keys[i], from = sheet.spots.count
                piece.put(sheet, CGPoint(x: at.x + frame.minX, y: at.y + frame.midY - piece.size.height / 2))
                spots[i] = Array(sheet.spots[from...])
            }
            sheet.spots.replaceSubrange(first..., with: spots.joined())
        }
    }

    private func keyPiece(_ spot: BindsKeyboard.Spot, cell: CGSize, binds: HomeBinds, marks: InstrumentBoardFit.Marks, unit: CGFloat, spacing: InstrumentBoardFit.Spacing,
                          least: CGFloat, measure: @escaping (String) -> CGFloat, picked: Bool) -> Piece {
        let kit = kit, colors = style.colors, style = style, layerKeys = engine.settings.layerKeys
        let action = spot.code.flatMap { binds.bound[$0]?.first }, info = action.flatMap { binds.infos[$0] }
        let kind = InstrumentBoardKey.Kind.of(spot, bound: info != nil, layer: state.tab, layerKeys: layerKeys), hyper = kind == .hyper
        let bound = kind == .bound, module = bound ? action.map(binds.module) : nil
        let shows = marks.shows(spot), name = hyper ? "Hyper" : shows.name
        let notch = spot.isoReturn ? unit * 0.25 : 0
        let room = InstrumentBoardFit.room(spot, frame: CGRect(origin: .zero, size: cell), unit: unit, spacing: spacing)
        func ink(_ role: KeyPath<StyleColors, Paint>) -> Paint { colors[keyPath: kind.ink(role, group: module)] }
        let fill = kind.fill(colors, group: module), ring = kind.ring(style)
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
            let text = DrawnWords.of(name, role, width: lines == 1 ? .infinity : room)
            return Piece(size: text.size) { $0.words(text, $1, ink(\.text)) }
        }
        // A name on two lines needs more than its cell: the key grows round its middle, as a button does.
        let full = spot.onFunctionRow || shows.centred ? nil : named(2)
        let size = CGSize(width: cell.width, height: max(cell.height, full.map { 12 + legend.size.height + $0.size.height } ?? 0))
        let shape = KeyShape(radius: style.radii.key, notch: spot.isoReturn ? .init(step: notch, upper: InstrumentBoardFit.key) : nil)
        let dimmed = state.module != nil && bound && module != state.module
        let face = Piece(size: size) { sheet, at in
            let box = CGRect(origin: at, size: size)
            sheet.faded(dimmed ? 0.38 : 1, box.insetBy(dx: -4, dy: -4)) {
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
                            // A word on a narrow key (the right ctrl) has no room beside it: the name alone says it.
                            if full == nil || spacing.leading + legend.size.width + icon.size.width + spacing.trailing <= size.width {
                                icon.put(sheet, CGPoint(x: box.maxX - spacing.trailing - icon.size.width, y: at.y + 5))
                            }
                        }
                        if let name = full { name.put(sheet, CGPoint(x: at.x + spacing.leading + notch, y: box.maxY - 6 - name.size.height)) }
                    }
                }
                if let ring { sheet.line(shape.inset(by: 0.5).path(in: box).cgPath, ring, 1) }
                if picked {
                    sheet.line(shape.inset(by: 0.75).path(in: box).cgPath, colors.accent, 1.5)
                    sheet.line(KeyShape(radius: style.radii.key + 3, notch: shape.notch.map { .init(step: $0.step, upper: $0.upper + 3) }).path(in: box.insetBy(dx: -1.5, dy: -1.5)).cgPath, colors.accentSoft, 3)
                }
            }
        }
        guard let code = spot.code, kind.picks(spot) else {
            return face.said(hyper ? "Hyper: \(layerKeys.label)" : spot.legend)
        }
        return face.pressed(DrawnSpot(id: "key \(code)", label: info.map { "\(spot.legend): \($0.label)" } ?? "\(spot.legend): free", tip: info?.label, on: picked,
                                      act: { [weak self] in self?.pick(code) }, twice: { [weak self] in self?.run(returnKey: true, on: code) }))
    }

    private func modules(_ binds: HomeBinds, _ width: CGFloat) -> Piece {
        let kit = kit, colors = style.colors
        var counts = Array(repeating: 0, count: BindsKeyboard.modules.count)
        for actions in binds.bound.values { for action in actions where binds.infos[action] != nil { counts[binds.module(action)] += 1 } }
        var chips = [kit.chip("All", count: counts.reduce(0, +), on: state.module == nil) { [state] in state.module = nil }]
        chips += counts.indices.filter { counts[$0] > 0 }.map { i in
            kit.chip(BindsKeyboard.modules[i], count: counts[i], on: state.module == i, swatch: colors.groups[i % colors.groups.count]) { [state] in state.module = state.module == i ? nil : i }
        }
        let hint = Piece.row([kit.text("Hold", \.caption, colors.text3), kit.key(engine.settings.layerKeys.symbol, hyper: true), kit.text("for the overlay", \.caption, colors.text3)], gap: 6)
            .said("Hold Hyper for the overlay")
        let one = Piece.row(chips, gap: 6)
        return one.size.width + hint.size.width + 24 <= width ? .ends(one, hint, width: width) : .column([.flow(chips, width: width, gap: 6, line: 6), hint], gap: 10)
    }

    // MARK: The inspector

    private func inspectorPart(_ binds: HomeBinds, width: CGFloat, columns: Bool) -> Piece {
        let kit = kit, colors = style.colors, half = columns ? (width - 1) / 2 : width
        let first = pickedKey(binds, half), rest = [freeKeys(binds, half)] + (everyLayer(binds, half).map { [$0] } ?? [])
        guard columns else { return kit.surface(kit.ruled(first + rest, width: width), depth: style.depth.card, fill: colors.panel, radius: style.radii.card) }
        let left = kit.ruled(first, width: half), right = kit.ruled(rest, width: half), height = max(left.size.height, right.size.height)
        return kit.surface(Piece(size: CGSize(width: width, height: height)) { sheet, at in
            left.put(sheet, at)
            sheet.fill(CGRect(x: at.x + half, y: at.y, width: 1, height: height), 0, colors.line)
            right.put(sheet, CGPoint(x: at.x + half + 1, y: at.y))
        }, depth: style.depth.card, fill: colors.panel, radius: style.radii.card)
    }

    /// The picked key's own part, in the sections a rule stands between.
    private func pickedKey(_ binds: HomeBinds, _ width: CGFloat) -> [Piece] {
        guard let key else { return [] }
        if let action = binds.bound[key]?.first, binds.infos[action] != nil { return boundKey(binds, key, action, width) }
        let kit = kit, colors = style.colors, name = board.full.caption(key), bindable = state.tab.takes(key)
        let says = !bindable ? "\(name) only works with Hyper and no other key held." : state.tab.sublayer.map { "Nothing on \($0.title)+\(name) yet." } ?? "No plain combo on \(name) yet."
        var parts: [Piece] = [.column([kit.text("Free key", \.pageTitle, colors.text), kit.text(says, \.caption, colors.text3, width: width - 40)], gap: 2)]
        if bindable {
            parts.append(caps(startKey(key) ?? Key(keyCode: key, modifiers: [], hyper: false)))
            parts.append(kit.button("Bind something", kind: .primary, sign: "↵") { [weak self] in self?.state.editing = .init(action: nil, startKey: self?.startKey(key)) })
        }
        return [Piece.column(parts, gap: 14).inset(20, top: 20, bottom: 20, width: width)]
    }

    private func boundKey(_ binds: HomeBinds, _ key: Int64, _ action: String, _ width: CGFloat) -> [Piece] {
        let kit = kit, colors = style.colors, store = engine.binds.store, room = width - 40
        let module = BindsKeyboard.modules[binds.module(action)], custom = store.isChanged(action)
        let reset = kit.button("", id: "reset \(action)", kind: .ghost, symbol: "arrow.counterclockwise", label: "Reset to default", tip: BindsPage.resetTip(store: store, action: action)) { [weak self] in
            self?.writing { try self?.engine.binds.reset(action) }
        }
        let words = room - 52 - (custom ? reset.size.width + 8 : 0), picture: Piece = switch binds.glyph(action) {
        case .image(let image): Piece(size: CGSize(width: 40, height: 40)) { $0.image(image, CGRect(origin: $1, size: CGSize(width: 40, height: 40))) }
        case .symbol(let symbol): kit.symbol(symbol, size: style.type.title.size, colors.text2).boxed(width: 40, height: 40) { kit.raised($0, $1, colors.raised, self.style.radii.control) }
        }
        let head = Piece.row([picture, .column([
            kit.text(binds.infos[action]?.label ?? action, \.pageTitle, colors.text, width: words, heading: true),
            kit.text("\(module) · \(custom ? "bound by you" : "\(store.preset.title) default")", \.caption, colors.text3, width: words)], gap: 2)], gap: 12)
        let picked = trigger(key, of: action)
        let more = (binds.bound[key] ?? []).dropFirst().compactMap { binds.infos[$0]?.label }
        let clash = Self.clashes.all.first { $0.action == action }?.hotkey.name, warning = picked.flatMap { InstrumentBindsPage.warning(for: $0, layerKeys: engine.settings.layerKeys) }
        let taken = store.takenKeys(for: action).first.map { BindKey.taken($0, engine: engine) }
        var facts: [(String, String, KeyPath<StyleTypography, TypeRole>, Paint)] = [
            ("Route", action, \.mono, colors.text2), ("Used", "\(engine.today.count(of: action, now: .now)) today", \.caption, colors.text),
            ("Also in", "Launcher › \(module)", \.caption, colors.text)]
        if !more.isEmpty { facts.append(("And", more.joined(separator: ", "), \.caption, colors.text)) }
        facts.append(("Conflicts", clash.map { "macOS: \($0)" } ?? warning ?? taken ?? "None", \.caption, clash != nil || warning != nil || taken != nil ? colors.accentText : colors.text2))
        let grid = self.facts(facts, room)
        let refusal = state.refusal.map { [kit.text($0, \.caption, colors.accentText, width: room)] } ?? []
        return [Piece.column([custom ? .ends(head, reset, width: room) : head, keyLines(action, picked: picked, room)], gap: 9).inset(20, top: 20, bottom: 18, width: width),
                Piece.column([grid] + refusal, gap: 18).inset(20, top: 16, bottom: refusal.isEmpty ? 18 : 14, width: width)]
    }

    /// A line for every key and mouse button `action` has, what can be done with a key on its own line (version B, W16): the
    /// picked one raised with Change key and Unbind, any other Unbind alone, a click on its keys picking it or, for a mouse
    /// button, opening its editor. Add key under them.
    private func keyLines(_ action: String, picked: Key?, _ room: CGFloat) -> Piece {
        let kit = kit, colors = style.colors, radius = style.radii.control, store = engine.binds.store, control = style.density.control
        let change = kit.button("Change key", id: "change \(action)", sign: "↵") { [weak self] in self?.state.editing = .init(action: action, on: picked) }
        let unbind = kit.button("Unbind", id: "unbind \(action)", kind: .ghost, sign: "⌫") { [weak self] in picked.map { self?.clear($0, of: action) } }
        func line(_ caps: Piece, _ acts: Piece) -> Piece {
            let inner = caps.size.width + 12 + acts.size.width <= room ? Piece.ends(caps, acts, width: room) : .column([caps, .ends(.space(0), acts, width: room)], gap: 6)
            return inner.boxed(rise: 4, height: control + 9)
        }
        func quiet(_ label: String, _ act: @escaping () -> Void) -> Piece {
            let word = kit.text("Unbind", \.strong, colors.text3).boxed(side: 8, height: control).cut(to: control)
                .pressed(DrawnSpot(id: "unbind \(action) \(label)", label: "Unbind \(label)", shrinks: true, act: act))
            return .row([word, .space(unbind.size.width - word.size.width)])
        }
        var lines = store.triggers(for: action).map { key in
            guard key == picked else {
                let caps = caps(key).pressed(DrawnSpot(id: "key \(action) \(key.label)", label: key.label, tip: "Pick this key") { [weak self] in self?.show(key, of: action) })
                return line(caps, quiet(key.label) { [weak self] in self?.clear(key, of: action) })
            }
            let whole = line(caps(key), .row([change, unbind], gap: 8))
            return Piece(size: whole.size) { sheet, at in
                let box = CGRect(x: at.x - 8, y: at.y, width: room + 16, height: whole.size.height)
                sheet.fill(box, radius, colors.accentSoft)
                sheet.ring(box, radius, colors.accentLine)
                whole.put(sheet, at)
            }
        }
        lines += store.mouseKeys(for: action).map { mouse in
            let caps = big(mouse.label.split(separator: "+").map(String.init), said: mouse.label)
                .pressed(DrawnSpot(id: "mouse \(action) \(mouse.label)", label: mouse.label, tip: "Change what this button does") { [weak self] in
                    self?.state.editing = .init(action: action, on: mouse.trigger)
                })
            return line(caps, quiet(mouse.label) { [weak self] in self?.engine.binds.setMouse(mouse.trigger, to: nil) })
        }
        let add = kit.button("Add key", id: "add \(action)", symbol: "plus") { [weak self] in self?.state.editing = .init(action: action, adding: true) }
        return .column(lines + [add.boxed(height: control + 9)], gap: 5)
    }

    /// Picks `key` of `action` under its own tab; one no tab shows, or a second plain combo on one key, opens its editor.
    private func show(_ key: Key, of action: String) {
        guard let tab = BindsKeyboard.Layer.allCases.first(where: { $0.tab.holds(key) }),
              engine.binds.store.triggers(for: action).first(where: { $0.keyCode == key.keyCode && tab.tab.holds($0) }) == key
        else { return state.editing = .init(action: action, on: key) }
        state.tab = tab
        pick(key.keyCode)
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

    /// A key as big caps, its own name as the board prints it.
    private func caps(_ key: Key) -> Piece {
        let parts = (key.hyper ? ["Hyper"] : []) + key.modifiers.labels + [board.full.caption(key.keyCode)]
        return big(parts, said: parts.joined(separator: " plus "))
    }

    private func big(_ parts: [String], said: String) -> Piece {
        let kit = kit, colors = style.colors, style = style
        func big(_ text: String) -> Piece {
            let hyper = text == "Hyper", ink = hyper ? colors.onAccent : colors.text
            let symbol = hyper ? "capslock" : text.hasPrefix("Mouse ") ? "computermouse" : nil
            return Piece.row((symbol.map { [kit.symbol($0, size: style.type.key.size, ink)] } ?? []) + [kit.text(text, \.mono, ink)], gap: 6)
                .boxed(side: 10, width: 30, height: 30) { sheet, box in
                    if hyper { sheet.fill(box, style.radii.key, colors.accent) } else { kit.card(sheet, box, depth: style.depth.boardKey, fill: colors.key, radius: style.radii.key) }
                }
        }
        var row: [Piece] = []
        for piece in parts.map(big) { if !row.isEmpty { row.append(kit.text("+", \.caption, colors.text3)) }; row.append(piece) }
        return Piece.row(row, gap: 6).said(said)
    }

    private func freeKeys(_ binds: HomeBinds, _ width: CGFloat) -> Piece {
        let kit = kit, colors = style.colors, style = style, key = key, room = width - 40
        let runs = BindsKeyboard.free(on: board.compact, bound: binds.bound), left = runs.reduce(0) { $0 + $1.codes.count }
        let chips = runs.map { run in
            let on = run.codes.contains { $0 == key }
            return kit.legend(run.label, on ? colors.accentText : colors.text2).boxed(side: 7, width: 26, height: 26) { sheet, box in
                sheet.ring(box, style.radii.chip + 1, on ? colors.accentLine : colors.line2)
            }
            .pressed(DrawnSpot(label: "\(run.label): free") { [weak self] in run.codes.first.map { self?.pick($0) } })
        }
        return Piece.column([
            kit.text("Free on \(InstrumentBindsPage.title(state.tab)) · \(left)", \.eyebrow, colors.text3, heading: true),
            .flow(chips, width: room, gap: 5, line: 5),
            kit.text("Double-click a key to open its bind. To pick a key, hold \(engine.settings.layerKeys.label) and press it.", \.caption, colors.text3, width: room),
        ], gap: 10).inset(20, top: 16, bottom: 16, width: width)
    }

    private func everyLayer(_ binds: HomeBinds, _ width: CGFloat) -> Piece? {
        guard let key else { return nil }
        let kit = kit, colors = style.colors, style = style, room = width - 24
        let onKey = engine.binds.store.binds.filter { $0.key.keyCode == key }
        let head = kit.text("\(board.full.caption(key)) on every tab", \.eyebrow, colors.text3, heading: true)
        let rows = BindsKeyboard.Layer.allCases.filter { $0.takes(key) }.map { other in
            let action = onKey.filter { other.tab.holds($0.key) }.map(\.value).sorted().first, on = other == state.tab
            let title = InstrumentBindsPage.title(other), what = action.map { binds.infos[$0]?.label ?? $0 } ?? "free"
            let name = kit.text(title, \.caption, colors.text3), value = kit.text(what, \.caption, action == nil ? colors.text3 : colors.text, width: room - 120)
            let height = max(name.size.height, value.size.height) + 10
            return Piece(size: CGSize(width: room, height: height)) { sheet, at in
                if on { kit.raised(sheet, CGRect(origin: at, size: CGSize(width: room, height: height)), colors.raised, style.radii.control) }
                name.put(sheet, CGPoint(x: at.x + 8, y: at.y + (height - name.size.height) / 2))
                value.put(sheet, CGPoint(x: at.x + 102, y: at.y + (height - value.size.height) / 2))
            }
            .pressed(DrawnSpot(label: "\(title), \(what)", on: on) { [weak self] in self?.state.tab = other; self?.pick(key) })
        }
        return Piece.column([head.inset(8, bottom: 10), .column(rows, gap: 4)]).inset(12, top: 16, bottom: 14, width: width)
    }

    override func frame(of place: AppSection) -> CGRect? { place == .hyperKey ? CGRect(origin: .zero, size: keyboard.frame.size) : nil }

    // MARK: Under the board

    override var blocks: [DrawnBlock] {
        let width = keyboard.sheet.size.width, imports = BindImport.shared
        // A block in a state seen once in a while stays today's own view.
        let importing = imports.pending != nil || imports.problem != nil || !engine.binds.store.switchedOff.isEmpty
        return [
            .drawn(.keySwaps) { [self] in swapKeys(width) },
            .drawn(.stepBack) { [self] in stepBack(width) },
            importing ? .hosted(.exportImport, width, VStack(spacing: 0) { ExportImportRows() }) : .drawn(.exportImport) { [self] in exportImport(width) },
            .drawn(.cleaning) { [self] in keyboardLock(width) },
            engine.settings.overlayMode == .pick ? .hosted(.overlay, width, VStack(alignment: .leading, spacing: 0) { OverlayPicksBlocks() })
                : .drawn(.overlay) { [self] in overlay(width) },
        ]
    }

    private func swapKeys(_ width: CGFloat) -> Piece {
        let kit = kit, colors = style.colors, settings = engine.settings, room = width - style.density.padding * 2
        let swaps = settings.keySwaps, layerKeys = settings.layerKeys, foreign = engine.foreignMapping, state = state, swap = state.swap
        let refusal = KeySwap(swap.first, swap.second).refusal(joining: swaps, layerKeys: layerKeys, foreign: foreign)
        func picker(_ label: String, _ key: SwapKey, _ pick: @escaping (SwapKey) -> Void) -> Piece {
            kit.popUp(label, SwapKey.allCases.map(\.label), at: SwapKey.allCases.firstIndex(of: key) ?? 0) { pick(SwapKey.allCases[$0]) }
        }
        var rows = [kit.row(room, { _ in [picker("First key", swap.first) { state.swap.first = $0 }, kit.symbol("arrow.left.arrow.right", size: kit.words.size, colors.text3),
                                          picker("Second key", swap.second) { state.swap.second = $0 },
                                          kit.info("You can only swap these keys, and not your Hyper key. To swap that one, pick another Hyper key above the keyboard first.")] },
                            [kit.button("Swap", kind: .primary, enabled: refusal == nil) { settings.keySwaps.append(KeySwap(swap.first, swap.second)) }])]
        if let refusal { rows.append(kit.row(room, { [kit.plain(refusal, kit.small, colors.problem, width: $0 - 4).boxed(side: 2)] })) }
        rows += swaps.map { swap in
            let problem = swap.problem(layerKeys: layerKeys, foreign: foreign)
            return kit.row(room, { [kit.titled(swap.label, problem ?? "Each key types the other while Pilot runs", width: $0, opacity: problem == nil ? 1 : 0.6)] },
                       [kit.button("Remove") { settings.keySwaps.removeAll { $0 == swap } }])
        }
        return kit.block("Swap keys", "arrow.left.arrow.right", note: "\(KeySwapsBlock.intro) \(KeySwapsBlock.introInfo)", width: width, rows: rows)
    }

    private func stepBack(_ width: CGFloat) -> Piece {
        let kit = kit, colors = style.colors, room = width - style.density.padding * 2, skip = AppSkipRow.stepBack(engine.settings)
        let title = kit.plain(skip.title, kit.words, colors.text), mark = kit.info(skip.info)
        let add = kit.small("Add app", symbol: "plus") {
            if let id = skip.choose() { skip.write(skip.read() + [id]) }
        }
        let chips = skip.read().map { id in kit.small(AppsModule.displayName(id), act: {}, remove: { skip.write(skip.read().filter { $0 != id }) }) }
        let list = Piece.flow(chips, width: max(80, room - title.size.width - mark.size.width - add.size.width - 30), gap: 6, line: 6)
        return kit.block(AppSection.stepBack.title, "display.2",
                     note: "While you control another computer with one of these apps, every key goes to that computer. Your shortcuts work again as soon as you switch to another app.",
                     width: width, rows: [kit.row(room, { _ in [title, mark, list] }, [add])])
    }

    private func exportImport(_ width: CGFloat) -> Piece {
        let kit = kit, engine = engine, room = width - style.density.padding * 2, imports = BindImport.shared
        func told(_ title: String, _ detail: String, _ why: String, _ buttons: [Piece]) -> Piece { kit.row(room, { [kit.titled(title, detail, width: $0 - 30), kit.info(why)] }, buttons) }
        return kit.block("Export and import", "arrow.up.arrow.down", width: width, rows: [
            told("Export binds", "Saves all your binds in one file, the same JSON as binds.json", "Copy link makes a pilot://import link with all your binds, to paste on another Mac. Export… saves them as a file.",
                 [kit.button("Copy link") { ExportImportRows.copyLink(engine) }, kit.button("Export…") { ExportImportRows.export(engine) }]),
            told("Import binds", "From a binds file or a saved setup. A pilot://import link opens here too", "Reads an exported file and shows you what it would change. Nothing changes until you press Apply.",
                 [kit.button("Import…") { ExportImportRows.pick() }]),
            told("Keyboard map", "One picture of every layer and the mouse, to print or keep next to you",
                 "Saves a PNG of your active preset. It shows a keyboard for each layer that has binds, what every bound key does, and the buttons of your mouse.",
                 [kit.button("Save map…") { BindsMapSave.run(engine: engine) { imports.problem = $0 } }]),
        ])
    }

    private func keyboardLock(_ width: CGFloat) -> Piece {
        let kit = kit, engine = engine, room = width - style.density.padding * 2, id = KeyboardLockController.actionID
        var right: [Piece] = []
        if let key = engine.binds.store.trigger(for: id)?.label { right.append(kit.keys(key)) } else {
            if let refused = engine.binds.store.refusal(for: id) { right.append(kit.plain(BindKey.taken(refused, engine: engine), kit.small, style.colors.text3)) }
            right.append(kit.small("Set key", symbol: "plus", tip: "Pick a key for it", label: "Set a key", act: { [state] in state.editing = .init(action: id) }))
        }
        right.append(kit.button("Lock now", kind: .primary) { [state] in Task { state.lockFailure = await engine.runFromPage(id) } })
        return kit.block(AppSection.cleaning.title, "lock", width: width, rows: [
            kit.row(room, { [kit.titled("Lock the keyboard", state.lockFailure ?? "Every key stops until you unlock. Your mouse and trackpad keep working.", width: $0)] }, right),
            kit.row(room, { [kit.titled("Unlock it yourself", "Hold Esc for 3 seconds, or click Unlock on the screen.", width: $0)] }),
            kit.row(room, { [kit.titled("It unlocks by itself", "After 2 minutes your keys work again, so you're never locked out.", width: $0)] }),
        ])
    }

    private func overlay(_ width: CGFloat) -> Piece {
        let kit = kit, colors = style.colors, settings = engine.settings, room = width - style.density.padding * 2, shown = engine.overlayShown()
        let total = OverlayPage.choices(store: engine.binds.store, actions: engine.bindActions, shown: shown).reduce(0) { $0 + $1.choices.count }
        return kit.block("The overlay shows", "rectangle.grid.2x2", note: "\(OverlayPicksBlocks.intro(delay: settings.overlayDelay)) \(OverlayPicksBlocks.introInfo)", width: width, rows: [
            kit.row(room, { _ in [kit.plain(OverlayHoldRow.title, kit.words, colors.text), kit.info(OverlayHoldRow.info)] }, [
                kit.plain("after", kit.small, colors.text3),
                kit.popUp("Hold before the overlay shows", OverlayHoldRow.words, at: OverlayHoldRow.delays.firstIndex(of: settings.overlayDelay) ?? 0) { settings.overlayDelay = OverlayHoldRow.delays[$0] },
                kit.toggle(OverlayHoldRow.title, on: settings.overlayEnabled) { settings.overlayEnabled.toggle() },
            ]),
            kit.row(room, { _ in [kit.segments(OverlayPage.Mode.allCases.map { mode in (mode.title, settings.overlayMode == mode, { settings.overlayMode = mode }) }),
                              kit.info("The overlay can show every bind, the 12 you press most on each page, or only the binds you switch on below.")] },
                [kit.plain("\(shown.count) of \(total) binds", kit.small, colors.text3)]),
            kit.row(room, { [kit.plain(OverlayPicksBlocks.modeLine(settings.overlayMode), kit.small, colors.text3, width: $0 - 30),
                         kit.info("Show all goes back to Every bind, which is the default. Show none switches every bind off, so you can switch on only the ones you want.")] },
                [kit.button("Show all", tip: "Shows every bind, which is the default") { settings.overlayMode = .every },
                 kit.button("Show none", tip: "Switches every bind off, so you can switch on the ones you want") { settings.pickOverlay([]) }]),
        ])
    }
}

/// PageBench's check of the drawn page, in this file for what is private to it.
extension DrawnBindsView {
    var told: String { "tab \(state.tab), picked key \(key.map { board.full.caption($0) } ?? "none"), inspector says \(inspector.sheet.said.prefix(2).map(\.text))" }

    /// Clicks, keys and VoiceOver's own press, each answered before the next. An editor asked for is taken back in the same
    /// turn, so none opens.
    func tryOut(_ root: NSView) async -> [String] {
        var said: [String] = []
        func click(_ panel: DrawnPanel, _ spot: DrawnSpot, count: Int = 1) {
            panel.scrollToVisible(spot.rect)
            let at = panel.convert(CGPoint(x: spot.rect.midX, y: spot.rect.midY), to: nil)
            func event(_ type: NSEvent.EventType) -> NSEvent { NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: count, pressure: 1)! }
            guard let hit = root.hitTest(root.superview?.convert(at, from: nil) ?? at) else { said.append("nothing under \(spot.label)"); return }
            if hit !== panel { said.append("\(type(of: hit)) lies over \(spot.label)") }
            hit.mouseMoved(with: event(.mouseMoved)); hit.mouseDown(with: event(.leftMouseDown)); hit.mouseUp(with: event(.leftMouseUp))
        }
        func settle() async { try? await Task.sleep(for: .milliseconds(120)) }
        func press(_ code: UInt16) { keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code)!) }
        func asked() -> String { defer { state.editing = nil }; return state.editing.map { "editor asked for \($0.action ?? "a new bind")" } ?? "no editor asked for" }
        func spot(_ start: String, in panel: DrawnPanel) -> DrawnSpot? { panel.sheet.spots.first { $0.label.hasPrefix(start) } }

        if let free = keyboard.sheet.spots.first(where: { $0.label.hasSuffix(": free") }) {
            click(keyboard, free)
            await settle()
            said.append("click on \(free.label): \(told)")
        }
        if let bound = keyboard.sheet.spots.first(where: { $0.label.contains(": ") && !$0.label.hasSuffix(": free") }) {
            click(keyboard, bound)
            await settle()
            said.append("click on \(bound.label): \(told)")
            press(36)
            said.append("Return: \(asked())")
            click(keyboard, bound, count: 2)
            said.append("double click: \(asked())")
        }
        for panel in panels {
            let all = (panel.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
            let buttons = all.filter { $0.accessibilityRole() == .button }
            let nameless = all.filter { ($0.accessibilityLabel() ?? "").isEmpty && (($0.accessibilityValue() as? String) ?? "").isEmpty }.count
            said.append("VoiceOver, \(panel.name ?? "no name"): \(buttons.count) buttons of \(panel.sheet.spots.count), \(all.count - buttons.count) texts, \(nameless) without a name")
        }
        if let free = keyboard.sheet.spots.last(where: { $0.label.hasSuffix(": free") }),
           let element = (keyboard.accessibilityChildren() ?? []).compactMap({ $0 as? NSAccessibilityElement }).first(where: { $0.accessibilityLabel() == free.label }) {
            let done = element.accessibilityPerformPress()
            await settle()
            said.append("VoiceOver press on \(free.label): \(done), \(told)")
        }
        if let shift = spot("Shift,", in: panels[0]) { click(panels[0], shift) } else { said.append("no Shift tab") }
        return said
    }
}
