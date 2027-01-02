import AppKit
import PilotCore
import SwiftUI

/// The Menu bar page, drawn (Sven's pick, the bar with every item under it): the bar live on the wallpaper, the picked
/// item's settings right under it, then a card of every item with what is on it lit, and its look.
final class MenuBarPageView: DrawnPageView {
    let state: MenuBarPageState
    private let stage: MenuBarStage
    private let notice = DrawnPanel("Only in the top bar"), deck = DrawnPanel("Bar"), items = DrawnPanel("Items"), look = DrawnPanel("Look")
    private let tiles = MenuBarTiles()
    private var faces: PassiveHost?
    private var ghost: DockGhost?
    private var popover: NSPopover?
    private var measures = false
    private var held: Set<BarKind> = []
    private(set) var rows: [String: CGRect] = [:]
    private var problem: String? { didSet { if problem != oldValue { redo(look) } } }
    /// The setting a search opened.
    var ringed: String? { didSet { if ringed != oldValue { ring() } } }
    private var ringLands = false

    init(engine: Engine, model: AppWindowModel, state: MenuBarPageState, style: StyleTokens, still: NSImage?) {
        self.state = state
        stage = MenuBarStage(state: state)
        super.init(engine: engine, model: model, style: style)
        stage.desk.still = still
        if let still { DockDesk.shared.still = still }
        add(notice, deck, to: page)
        page.addSubview(stage)
        add(stage.panel, to: stage.panel.superview)
        add(items, look, to: page)
        stage.frames.measured = { [weak self] in self?.remeasure() }
        stage.grew = { [weak self] in self?.again() }
        state.asksNotifications = { [weak self] in
            guard let self, let pick = self.state.picked, let frame = self.stage.frame(of: pick) else { return }
            self.pop(self.stage.panel, frame) { MenuBarNotifications(done: $0) }
        }
    }

    override var part: String { AppPage.menuBar.rawValue }
    override var hasBar: Bool { false }

    /// The strips laid their items out: their spots follow on the next turn, once for all of them.
    private func remeasure() {
        guard !measures else { return }
        measures = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.measures = false
                self.stage.needsLayout = true
                self.redo(self.stage.panel)
            }
        }
    }

    // MARK: Shown

    /// The items read as the bars do, only while the page shows: in the settings window what the main app reads.
    override func attend() {
        let on = shown && window != nil
        if SettingsRole.isOn { SettingsMirror.shared.follow(.reading, on) } else { engine.barSources.readings.hold(on ? state.kinds : [], replacing: &held) }
        if !on { letGo() }
    }

    // MARK: Writing and standing

    private var inner: CGFloat { max(320, middle.width) }
    private var wide: Bool { inner >= 1000 }
    private static let between: CGFloat = 18, head: CGFloat = 49
    private var colors: StyleColors { style.colors }
    private var off: Bool { state.store.loadError != nil }

    override func writeParts() {
        write(notice, noticeRow)
        stage.radius = style.radii.card - 1
        if stage.frame.width != inner - 2 { stage.frame.size.width = inner - 2 }
        stage.layoutSubtreeIfNeeded()
        let before = stage.height
        // The picked item is read here, so a pick writes the card under it anew.
        write(stage.panel, pieces)
        stage.settle(style)
        if stage.height != before || deck.sheet.size.height != Self.head + stage.height { deck.stale = true }
        write(deck, deckCard)
        write(items, itemsCard)
        write(look, lookCard)
        if !SettingsRole.isOn, shown, window != nil { engine.barSources.readings.hold(state.kinds, replacing: &held) }
    }

    override func stand() -> CGFloat {
        let x = middle.x, gap = Self.between
        var y = style.density.padding
        for panel in [notice, deck, items, look] {
            put(panel, CGRect(x: x, y: y, width: inner, height: panel.sheet.size.height))
            if panel.sheet.size.height > 0 { y = panel.frame.maxY + (panel === notice ? 12 : gap) }
        }
        put(stage, CGRect(x: x + 1, y: deck.frame.minY + Self.head - MenuBarStage.over, width: inner - 2, height: stage.height + MenuBarStage.over - 1))
        if faces == nil {
            let host = PassiveHost(rootView: AnyView(MenuBarFaces(state: state, tiles: tiles).environment(\.barPreview, true).environment(\.inTopBar, true).environment(\.takesKeyboard, false)
                .styled(.window).pilotTheme().environment(engine)))
            host.sizingOptions = []
            page.addSubview(host, positioned: .above, relativeTo: items)
            faces = host
        }
        if let faces { put(faces, items.frame) }
        if ringLands, let ringed {
            ringLands = false
            if let row = rows[ringed] { page.scrollToVisible(row.offsetBy(dx: look.frame.minX, dy: look.frame.minY).insetBy(dx: 0, dy: -30)) }
            else if let item = state.sought { page.scrollToVisible((tiles.frame(item) ?? .zero).offsetBy(dx: items.frame.minX, dy: items.frame.minY).insetBy(dx: 0, dy: -60)) }
            else if state.picked != nil { page.scrollToVisible(deck.frame) }
        }
        return y + style.density.page - gap
    }

    override func frame(of place: AppSection) -> CGRect? {
        switch place {
        case .menuBarItems: return items.frame
        case .notifications:
            // Its popup opens at the row that says where they show.
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated { if let self, self.popover == nil { self.pop(self.look, self.rows["notifications"] ?? .zero) { MenuBarNotifications(done: $0) } } }
            }
            return look.frame
        default: return nil
        }
    }

    /// A search for an item's own setting picks the item; the rest ring in Look.
    private func ring() {
        ringLands = ringed != nil
        let item: BarKind? = switch ringed {
        case let key? where key.hasPrefix("bar.clock"): .clock
        case let key? where key.hasPrefix(MenuBarPageState.itemKey): BarKind(rawValue: String(key.dropFirst(MenuBarPageState.itemKey.count)))
        case "bar.readingsLook": [.cpu, .memory, .network, .graphics, .storage, .heat].first { state.pick(.kind($0)) != nil }
        default: nil
        }
        state.sought = item.map { .kind($0) }
        if let item = state.sought, let pick = state.pick(item) { (state.picked, state.sought) = (pick, nil) }
        redo(look)
    }

    // MARK: What needs saying

    private func noticeRow() -> Piece {
        let kit = kit, colors = colors, store = state.store, width = inner
        var lines: [Piece] = []
        for problem in [store.loadError, engine.topBar.problem].compactMap({ $0 }) { lines.append(kit.text(problem, \.caption, colors.problem, width: width)) }
        let kinds = store.settings.onlyInTopBar
        if store.loadError == nil, let line = BarSettings.onlyInTopBarLine(kinds, topBarOn: engine.topBar.isOn) {
            let button = kit.button("Show in the menu bar") { store.settings.showInMenuBar(kinds) }
            let symbol = kit.symbol(kinds.first?.symbol ?? "menubar.rectangle", size: 14, colors.text3)
            lines.append(.ends(.row([symbol, kit.text(line, \.body, colors.text, width: width - button.size.width - 50)], gap: 10), button, width: width, height: 34))
        }
        return .column(lines, gap: 8)
    }

    // MARK: The bar's card

    private func deckCard() -> Piece {
        let kit = kit, colors = colors, state = state, width = inner, pad = DrawnParts.side, tall = Self.head + stage.height, depth = style.depth.card, radius = style.radii.card
        let bars = kit.segments(BarPlacement.allCases.map { each in (each.title, state.placement == each, { state.placement = each }) })
        let info = kit.info("Which bar you set up here. Both shows the two at once, and an item you add goes on both.")
        let more = kit.button("", id: "More", symbol: "ellipsis", label: "More", tip: "Restore defaults or clear the bar", enabled: !off, opens: { [weak self] in self?.more($0, $1) }, act: {})
        let hint = kit.text("Press an item to change it, drag it to move it.", \.caption, colors.text3, width: max(0, width - pad * 2 - bars.size.width - more.size.width - 60))
        let line = Piece.ends(.row([bars, info, .space(4), hint], gap: 8), more, width: width - pad * 2, height: Self.head)
        let hole = CGRect(x: 1, y: Self.head, width: width - 2, height: stage.height - 1)
        return Piece(size: CGSize(width: width, height: tall)) { sheet, at in
            let box = CGRect(origin: at, size: CGSize(width: width, height: tall))
            kit.card(sheet, box, depth: depth, fill: colors.panel, radius: radius, hole: CGPath(rect: hole.offsetBy(dx: at.x, dy: at.y), transform: nil))
            line.put(sheet, CGPoint(x: at.x + pad, y: at.y))
        }
    }

    private func more(_ panel: DrawnPanel, _ rect: CGRect) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for reset in [BarReset.restore, .clear] {
            let item = DrawnMenuItem("\(reset.button)…", deletes: reset == .clear) { [weak self] in
                guard let self else { return }
                pop(panel, rect) { done in
                    MenuBarResetBox(reset: reset, placement: self.state.placement) { yes in
                        done()
                        if yes { self.state.reset(reset) }
                    }
                }
            }
            if reset == .clear { item.isEnabled = !state.settings.isClear(in: state.placement, extensions: state.extensionBar.items.map(\.id)) }
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: CGPoint(x: rect.minX, y: rect.maxY + 4), in: panel)
    }

    // MARK: On the bar

    private typealias Pick = MenuBarPageState.Pick

    /// What is over the strips: a spot for each item where it was last laid out, the ring round the picked one, and its −.
    private func pieces() -> Piece {
        let state = state, stage = stage, colors = colors, strips = state.strips, picked = state.picked, off = off
        let size = CGSize(width: max(inner - 2, stage.frames.width), height: MenuBarStage.over + MenuBarStrips.height(state))
        let open = picked.flatMap { $0.item.drawnKind == .group ? $0.item : state.group(of: $0) }
        var found: [(pick: Pick, frame: CGRect, group: BarSlot?)] = []
        func add(_ slot: BarSlot, _ bar: MenuBarPageState.Bar, _ frame: CGRect?) {
            guard let frame, frame.width > 4 else { return }
            found.append((Pick(item: slot.item, bar: bar), frame, slot.isGroup ? slot : nil))
            guard slot.isGroup, open == slot.item, picked?.bar == bar else { return }
            for entry in slot.entries { if let inside = stage.frames.inside[Pick(item: entry.item, bar: bar)] { found.append((Pick(item: entry.item, bar: bar), inside, nil)) } }
        }
        for side in TopBarSide.allCases { for (i, slot) in (strips.top?[side] ?? []).enumerated() { add(slot, .top, stage.frames.slot(side, i)) } }
        if let menu = strips.menu {
            for item in state.menuExtensions {
                let pick = Pick(item: .extension(item.id), bar: .menu)
                if let frame = stage.frames.inside[pick], frame.minX >= stage.frames.menuRow.minX - 1 { found.append((pick, frame, nil)) }
            }
            for (slot, place) in zip(menu, stage.frames.slots(menu)) where place.maxX > place.minX {
                add(slot, .menu, CGRect(x: place.minX, y: MenuBarStrips.menuTop(state), width: place.maxX - place.minX, height: 28))
            }
        }
        return Piece(size: size) { [weak self] sheet, at in
            guard let self else { return }
            for (pick, frame, group) in found {
                let box = frame.insetBy(dx: group == nil ? -2 : -3, dy: group == nil ? 2 : 1).offsetBy(dx: at.x, dy: at.y), radius: CGFloat = group == nil ? 7 : 8
                var spot = self.spot(pick, group, on: pick == picked)
                (spot.rect, spot.enabled) = (box, !off)
                sheet.press(spot) {
                    if pick == picked, state.carried == nil { sheet.ring(box, radius, colors.accent, 2) } else { sheet.hover(DrawnSheet.round(box, radius), Paint(0xFFFFFF, 0.14)) }
                }
            }
            for (pick, frame, _) in found where (pick == picked || pick == state.pointed) && !state.pinned(pick.item) && state.carried == nil {
                let mark = CGRect(x: min(frame.maxX - 5, size.width - 17) + at.x, y: max(frame.minY - 6, 1) + at.y, width: 16, height: 16), name = state.name(pick.item)
                sheet.press(DrawnSpot(id: "off \(pick)", label: "Take \(name) off the bar", tip: "Take \(name) off the bar", act: { [weak self] in self?.takeOff(pick.item) },
                                      pointed: { state.pointed = $0 ? pick : nil }, rect: mark.insetBy(dx: -3, dy: -3))) {
                    let circle = CGPath(ellipseIn: mark, transform: nil)
                    sheet.fill(circle, colors.panel)
                    sheet.line(circle, colors.line3, 1)
                    sheet.fill(CGRect(x: mark.midX - 3.5, y: mark.midY - 0.75, width: 7, height: 1.5), 0.75, colors.text)
                }
            }
        }
    }

    private func spot(_ pick: Pick, _ group: BarSlot?, on: Bool) -> DrawnSpot {
        let state = state, name = state.name(pick.item), inside = state.group(of: pick) != nil && group == nil
        let steps = state.moves(pick) && !inside, goes = !state.pinned(pick.item)
        let rows = state.groupRows(pick)
        let names = group?.entries.map { engine.barSources.itemName($0) }.joined(separator: ", ")
        var actions: [(name: String, act: () -> Void)] = steps ? [("Move left", { state.step(pick, by: -1) }), ("Move right", { state.step(pick, by: 1) })] : []
        actions += rows.map { ($0.title, $0.run) }
        if goes { actions.append(("Take off the bar", { [weak self] in self?.takeOff(pick.item) })) }
        return DrawnSpot(id: "\(pick)", label: names.map { $0.isEmpty ? "\(name), empty" : "\(name): \($0)" } ?? name, tip: name, on: on,
                         act: { [weak self] in self?.takeKeys(); state.picked = on ? nil : pick },
                         pointed: { over in if over { state.pointed = pick } else if state.pointed == pick { state.pointed = nil } },
                         drag: goes && state.moves(pick) ? drag(pick.item, from: pick) : nil, actions: actions,
                         menu: { [weak self] in
                             var items: [NSMenuItem] = rows.map { row in DrawnMenuItem(row.title) { row.run() } }
                             if goes {
                                 if !items.isEmpty { items.append(.separator()) }
                                 items.append(DrawnMenuItem("Take off the bar") { self?.takeOff(pick.item) })
                             }
                             return items
                         })
    }

    private func takeOff(_ item: BarTrayItem) {
        let name = state.name(item)
        state.takeOff(item)
        say("\(name) taken off")
    }

    override func take(_ event: NSEvent) -> Bool {
        guard let pick = state.picked, !off else { return false }
        // No key changes the bar while a piece of it is in hand.
        if state.carried != nil, [123, 124, 51, 117].contains(event.keyCode) { return true }
        switch event.keyCode {
        case 123, 124:
            guard state.moves(pick), pick.item.drawnKind == .group || state.group(of: pick) == nil else { NSSound.beep(); return true }
            state.step(pick, by: event.keyCode == 123 ? -1 : 1)
            AfterCommit.observe(repeats: false) { [weak self] in if let self, let frame = self.stage.frame(of: pick) { self.stage.reveal(frame) } }
        case 51, 117:
            guard !event.isARepeat, !state.pinned(pick.item) else { NSSound.beep(); return true }
            takeOff(pick.item)
        case 53: state.picked = nil
        default: return false
        }
        return true
    }

    private func say(_ words: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Items

    private static let order: [BarGroup] = [.spacesAndWindows, .power, .controls, .readings, .timeAndFocus, .drops, .extensions, .layout]

    private static let first: [BarKind] = [.power, .battery, .cpu, .memory, .heat, .storage]

    private func groups() -> [(group: BarGroup, items: [BarTrayItem])] {
        Self.order.map { group in
            // The ones most bars have come first.
            let kinds = (Self.first + BarKind.allCases.filter { !Self.first.contains($0) }).filter { $0.group == group && $0 != .extensions && ($0 != .pill || PillFeature.released) }
            return (group, kinds.map(BarTrayItem.kind) + (group == .extensions ? state.extensionBar.items.map { .extension($0.id) } : []))
        }
        .filter { !$0.items.isEmpty }
    }

    /// Every item in its group, as many groups in a row as fit, each row's tiles as wide as the row lets them.
    private func itemsCard() -> Piece {
        // A group with a long name takes the room for it from the others in its row.
        func widths(_ line: [(group: BarGroup, items: [BarTrayItem])], _ each: CGFloat) -> [CGFloat] {
            let longest = line.map { $0.items.map { DrawnWords.of(state.name($0), style.type.caption).size.width }.max() ?? 0 }.map { ($0 - 8).rounded(.up) }
            let short = zip(line, longest).filter { $1 > each }, rest = zip(line, longest).filter { $1 <= each }.reduce(0) { $0 + $1.0.items.count }
            let owed = short.reduce(0) { $0 + ($1.1 - each) * CGFloat($1.0.items.count) }
            guard line.count > 1, owed > 0, rest > 0 else { return line.map { _ in each } }
            // As much of it as they can give.
            let given = min(1, max(0, (each - 84) * CGFloat(rest) / owed)), less = ((each - owed * given / CGFloat(rest)) * 2).rounded(.down) / 2
            return longest.map { $0 > each ? ((each + ($0 - each) * given) * 2).rounded(.down) / 2 : less }
        }

        let kit = kit, colors = colors, width = inner, pad = DrawnParts.side, room = width - pad * 2, gap: CGFloat = 7, apart: CGFloat = 26, least: CGFloat = 84
        var lines: [[(group: BarGroup, items: [BarTrayItem])]] = []
        func needs(_ line: [(group: BarGroup, items: [BarTrayItem])]) -> CGFloat {
            line.reduce(apart * CGFloat(line.count - 1)) { $0 + CGFloat($1.items.count) * (least + gap) - gap }
        }
        for group in groups() {
            if let last = lines.last, needs(last + [group]) <= room { lines[lines.count - 1].append(group) } else { lines.append([group]) }
        }
        var made: [MenuBarTiles.Tile] = []
        let blocks = lines.map { line -> Piece in
            let count = CGFloat(line.reduce(0) { $0 + $1.items.count }), air = apart * CGFloat(line.count - 1) + gap * (count - CGFloat(line.count))
            // A group too wide for a row of its own goes on under it.
            let across = needs(line) > room ? ((room + gap) / (least + gap)).rounded(.down) : 0
            let each = (min(150, across > 0 ? (room - gap * (across - 1)) / across : (room - air) / count) * 2).rounded(.down) / 2
            let wide = widths(line, each)
            return .row(zip(line, wide).map { part, each in
                let (group, items) = part
                return .column([kit.text(group.title, \.eyebrow, colors.text3, heading: true),
                         .flow(items.map { item in tile(item, each) { made.append($0) } }, width: across > 0 ? room : CGFloat(items.count) * (each + gap), gap: gap, line: gap)], gap: 8)
            }, gap: apart)
        }
        let body = Piece.column(blocks, gap: 16), tall = kit.head + 6 + body.size.height + pad
        let note = kit.text("+ puts it on the bar, − takes it off.", \.caption, colors.text3, width: max(0, room - 120))
        let noted = pad + 30 + kit.text("Items", \.title, colors.text).size.width + 10
        return kit.headed(CGSize(width: width, height: tall), "checklist", "Items") { [weak self] sheet in
            made = []
            note.put(sheet, CGPoint(x: noted, y: (kit.head - note.size.height) / 2))
            body.put(sheet, CGPoint(x: pad, y: kit.head + 6))
            self?.tiles.show(made)
        }
    }

    private static let tall: CGFloat = 66

    private func tile(_ item: BarTrayItem, _ width: CGFloat, _ made: @escaping (MenuBarTiles.Tile) -> Void) -> Piece {
        let kit = kit, colors = colors, state = state, kind = item.drawnKind, name = state.name(item), many = kind == .divider || kind == .group
        let on = kind?.pinned == true || (many ? state.placement != .menuBar && state.settings.onStrip(kind!, placement: state.placement) : state.settings.onStrip(item, placement: state.placement))
        // An item of the top bar alone has no place on the menu bar; the bell has none while it is in the dock.
        let docked = kind == .notifications && state.bellInDock, only = kind?.topBarOnly == true && state.placement != .topBar
        let locked = kind?.pinned == true || docked || only && !on
        let tag = docked ? "in the dock" : kind?.topBarOnly == true && state.placement != .topBar ? "top bar only" : nil
        let lit = on && !docked && !many, role = style.type.caption
        let words = DrawnWords.of(name, role).size.width > width + 8 ? Self.short(name, role, width + 8) : name
        let title = kit.text(words, \.caption, lit ? colors.text : colors.text3), small = tag.map { kit.plain($0, TypeRole(face: role.face, size: 10), colors.text3, width: width - 6) }
        let sign: String? = locked ? nil : on && !many ? "minus.circle" : "plus.circle", adds = sign == "plus.circle"
        let put: () -> Void = { [weak self] in
            self?.takeKeys()
            state.add(kind == .divider ? state.settings.dividerToAdd(state.placement) : kind == .group ? state.settings.groupToAdd(state.placement) : item)
            self?.say("\(name) added")
        }
        let press: () -> Void = { [weak self] in
            guard let self else { return }
            if docked { return pop(items, tiles.frame(item) ?? .zero) { MenuBarNotifications(done: $0) } }
            guard on, !many else { if !locked { put() }; return }
            takeKeys()
            state.picked = state.pick(item)
            if let frame = state.picked.flatMap({ self.stage.frame(of: $0) }) { stage.reveal(frame); page.scrollToVisible(deck.frame) }
        }
        let faint: CGFloat = lit ? 1 : 0.42, mark = sign.map { kit.symbol($0, size: 11, colors.text2) }, free = !off, size = CGSize(width: width, height: Self.tall + 5 + title.size.height)
        return Piece(size: size) { [weak self] sheet, at in
            let box = CGRect(x: at.x, y: at.y, width: width, height: Self.tall)
            made(.init(item: item, rect: CGRect(x: box.minX + 3, y: box.midY - (small == nil ? 13 : 17), width: width - 6, height: 26), opacity: faint))
            var spot = DrawnSpot(id: "tile \(name)", label: [name, tag ?? (on ? "on the bar" : "not on the bar")].joined(separator: ", "), tip: words == name ? nil : name, on: lit, enabled: free && !(locked && !on && !docked),
                                 act: press, drag: locked && !on || docked || kind?.pinned == true ? nil : self?.drag(many ? (kind == .divider ? state.settings.dividerToAdd(state.placement) : state.settings.groupToAdd(state.placement)) : item, from: nil))
            spot.rect = CGRect(origin: at, size: size)
            sheet.press(spot) {
                if lit { sheet.fill(box, 8, colors.raised) } else { sheet.hover(DrawnSheet.round(box, 8), colors.raised) }
                if item == state.sought { sheet.ring(box, 8, colors.accent, 2) } else { sheet.ring(box, 8, lit ? colors.line2 : colors.line) }
                title.put(sheet, CGPoint(x: box.midX - title.size.width / 2, y: box.maxY + 5))
                small?.put(sheet, CGPoint(x: box.midX - small!.size.width / 2, y: box.maxY - 5 - small!.size.height))
            }
            guard let mark else { return }
            let corner = CGRect(x: box.maxX - 23, y: box.minY + 1, width: 22, height: 22)
            sheet.press(DrawnSpot(id: "sign \(name)", label: adds ? "Add \(name)" : "Take \(name) off the bar", enabled: free, act: adds ? put : { self?.takeOff(item) }, rect: corner)) {
                sheet.hover(DrawnSheet.round(corner.insetBy(dx: 2, dy: 2), 5), colors.line2)
                mark.put(sheet, CGPoint(x: corner.midX - mark.size.width / 2, y: corner.midY - mark.size.height / 2))
            }
        }
    }

    private static func short(_ name: String, _ role: TypeRole, _ width: CGFloat) -> String {
        var name = name
        while !name.isEmpty, DrawnWords.of(name + "…", role).size.width > width { name.removeLast() }
        return name.trimmingCharacters(in: .whitespaces) + "…"
    }

    // MARK: Its look

    private func attempt(_ change: () throws -> Void) {
        do { try change(); problem = nil } catch { problem = String(describing: error) }
    }

    private func lookCard() -> Piece {
        let kit = kit, colors = colors, store = state.store, settings = store.settings, width = inner, wide = wide, topBar = engine.topBar
        // A theme owns the layout: it waits while Look's Apply or Restore runs.
        let free = !off && !Look.shared.themePressing
        let bar = TopBarWindows.tokens(.shared), pictures = MenuBarPictures(kit: kit, state: state, bar: bar)
        func name(_ title: String, _ info: String) -> Piece { .row([kit.text(title, \.strong, colors.text), kit.info(info)], gap: 6) }
        func pane(_ wide: CGFloat, _ title: Piece, _ count: Int, tail: Piece? = nil, _ tiles: (CGFloat) -> [Piece]) -> Piece {
            let room = wide - 36, each = ((room - 12 * CGFloat(count - 1)) / CGFloat(count)).rounded(.down)
            return Piece.column([.ends(title, tail ?? .space(0), width: room, height: 22), .row(tiles(each), gap: 12)], gap: 9).inset(18, top: 13, bottom: 16, width: wide)
        }
        let sizes: Piece? = settings.preset == nil ? nil : kit.small("Sizes…", tip: "Adjust the sizes of this preset", label: "Adjust sizes", act: { [weak self] in
            guard let self else { return }
            pop(look, rows["bar.placement"] ?? .zero) { _ in MenuBarSizes(store: store) }
        })
        let eighth = (width / 8).rounded(.down), across = wide ? [eighth * 3, eighth * 2, width - eighth * 5] : [width, (width * 0.4).rounded(), width - (width * 0.4).rounded()]
        let preset = pane(across[0], name("Preset", "The shape of the top bar. Full strip is one strip as wide as the screen. Three islands puts one island on the left, one in the middle and one on the right. Pills gives each item or group its own pill. Each preset keeps its own items, order and groups. The first time you open one, it starts with the bar you have now."), 3) { each in
            BarPreset.allCases.map { way in pictures.preset(way, on: settings.shape == way, free: free, width: each) { [weak self] in self?.attempt { try store.choosePreset(way.name) } } }
        }
        let placement = pane(across[1], name("Placement", "Attached puts the bar against the top edge of the screen. Full strip then fills the whole width, and islands and pills are square on top and round below. Floating leaves a gap above the bar and makes every corner round."), 2, tail: sizes) { each in
            [true, false].map { way in pictures.corner(way ? "Attached" : "Floating", "Placement", attached: way, store.background, on: store.barAttached == way, free: free, width: each) { [weak self] in self?.attempt { try store.setAttached(way) } } }
        }
        let background = pane(across[2], name("Background", "Solid gives the bar one colour. Glass lets your desktop show through with a tint of the bar's colour, even if you don't use glass in Themes. Transparency in Themes sets how strong the tint is. Clear shows your wallpaper without a tint, like the macOS menu bar. The bar's menus and notification cards match it, and they use glass when the bar is Clear."), 3) { each in
            TopBarBackground.allCases.map { way in pictures.corner(way.title, "Background", attached: store.barAttached, way, on: store.background == way, free: !off, width: each) { store.background = way } }
        }

        // The row under the pictures: each cell as wide as it needs and a share of what is left.
        var cells: [(key: String, left: Piece, right: Piece)] = []
        let theme = TopBarColour.ground(.theme, style: bar), custom = store.colour != .theme
        let segments = kit.segments([false, true].map { to in (to ? "Custom" : "Theme", custom == to, { if let new = ColourChoicePicker.selecting(to, choice: store.colour, theme: theme) { store.colour = new } }) })
        let well = Piece(size: CGSize(width: 44, height: 24)) { [engine] sheet, at in
            sheet.fittings.append((CGRect(x: at.x, y: at.y, width: 44, height: 24), {
                NSHostingView(rootView: AnyView(BarColourWell(store: store).styled(.window).pilotWindowStyles().pilotTheme().environment(engine)))
            }))
        }
        cells.append(("bar.colour", name("Colour", "The bar uses your theme's colour until you pick your own. If the text would be hard to read on the colour you pick, it turns white or dark."), .row((custom ? [well] : []) + [segments], gap: 10)))
        cells.append(("bar.itemColours", name("Item colours", "Items change colour when something needs your attention. CPU, GPU and memory turn amber at 70 % and red at 90 %, the disk at 85 % and 95 %, the temperature at 80 °C and 95 °C, and the battery when 20 % and 10 % are left. Items from other apps keep their own colours, and Claude's stays orange. Everything else uses your theme's colour. When this is off, the whole bar is one colour."),
                                           kit.toggle("Item colours", on: store.itemColours, enabled: !off) { store.itemColours.toggle() }))
        for connected in MenuBarPage.screenRows(topBar.connected) {
            let screen = connected.screen, label = state.nicknames.label(systemName: screen.name, displayUUID: connected.displayUUID), on = !topBar.leftOut.contains(screen.name)
            let shape = NSScreen.screens.first { $0.localizedName == screen.name }?.frame.size ?? CGSize(width: 16, height: 9)
            cells.append(("topBar.screens", .row([pictures.screen(shape, on: on), kit.text(label, \.body, colors.text, width: 180)], gap: 10),
                                                  kit.toggle("Top bar on \(label)", on: on, enabled: !off, tip: "The top bar shows on every screen you switch on here") { if on { topBar.leftOut.insert(screen.name) } else { topBar.leftOut.remove(screen.name) } }))
        }
        let bell = NotificationSettings.shared, place = !bell.enabled ? "As macOS shows them" : bell.placement == .dock ? "In Pilot's dock" : bell.placement == .topBar ? "In the top bar" : "Floating"
        cells.append(("notifications", .column([kit.text("Notifications", \.strong, colors.text), kit.text(place, \.caption, colors.text3)], gap: 1),
                                             kit.button("Change…", label: "Change notifications", opens: { [weak self] panel, rect in self?.pop(panel, rect) { MenuBarNotifications(done: $0) } }, act: {})))
        var lines: [[(key: String, left: Piece, right: Piece)]] = [[]]
        func needs(_ cell: (key: String, left: Piece, right: Piece)) -> CGFloat { cell.left.size.width + cell.right.size.width + 14 + 36 }
        for cell in cells {
            if lines[lines.count - 1].reduce(needs(cell), { $0 + needs($1) }) > width { lines.append([]) }
            lines[lines.count - 1].append(cell)
        }

        let upper = wide ? max(preset.size.height, placement.size.height, background.size.height) : preset.size.height
        let lower = wide ? 0 : max(placement.size.height, background.size.height), row: CGFloat = 56
        let words = problem.map { kit.text($0, \.caption, colors.problem, width: width - 36) }
        let tall = upper + lower + row * CGFloat(lines.count) + (words.map { $0.size.height + 12 } ?? 0), depth = style.depth.card, radius = style.radii.card, ringed = ringed
        return Piece(size: CGSize(width: width, height: tall)) { [weak self] sheet, at in
            kit.card(sheet, CGRect(x: at.x, y: at.y, width: width, height: tall), depth: depth, fill: colors.panel, radius: radius)
            @MainActor func stands(_ key: String, _ box: CGRect, _ piece: Piece?) {
                self?.rows[key] = box
                if key == ringed { sheet.ring(box.insetBy(dx: 5, dy: 5), radius - 3, colors.accent, 2) }
                piece?.put(sheet, box.origin)
            }
            @MainActor func upright(_ x: CGFloat, _ y: CGFloat, _ height: CGFloat) { sheet.fill(CGRect(x: x, y: y, width: 1, height: height), 0, colors.line) }
            stands("bar.preset", CGRect(x: 0, y: 0, width: across[0], height: upper), preset)
            var y = wide ? 0 : upper
            if wide { upright(across[0], 0, upper) } else { sheet.rule(0, y, width) }
            let start = wide ? across[0] : 0, height = wide ? upper : lower
            stands("bar.placement", CGRect(x: start, y: y, width: across[1], height: height), placement)
            upright(start + across[1], y, height)
            stands("bar.background", CGRect(x: start + across[1], y: y, width: across[2], height: height), background)
            y += height
            if let words { words.put(sheet, CGPoint(x: 18, y: y)); y += words.size.height + 12 }
            for line in lines {
                sheet.rule(0, y, width)
                let spare = (width - line.reduce(0) { $0 + needs($1) }) / CGFloat(line.count)
                var x: CGFloat = 0
                for (i, cell) in line.enumerated() {
                    let wide = i == line.count - 1 ? width - x : (needs(cell) + spare).rounded()
                    if i > 0 { upright(x, y, row) }
                    stands(cell.key, CGRect(x: x, y: y, width: wide, height: row), nil)
                    Piece.ends(cell.left, cell.right, width: wide - 36, height: row).put(sheet, CGPoint(x: x + 18, y: y))
                    x += wide
                }
                y += row
            }
        }
    }

    // MARK: Popups

    private func pop(_ panel: DrawnPanel, _ rect: CGRect, _ view: (_ done: @escaping () -> Void) -> some View) {
        popover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: view { [weak self] in self?.popover?.close(); self?.popover = nil }
            .floating().styled(.window).pilotWindowStyles().pilotTheme().environment(engine))
        popover.show(relativeTo: rect, of: panel, preferredEdge: .maxY)
        self.popover = popover
    }

    // MARK: Dragging

    /// `from` where it stands on a bar; nil for one from the Items card. Let go outside the bars, one from a bar comes off.
    private func drag(_ item: BarTrayItem, from: Pick?) -> DrawnDrag {
        let state = state
        return DrawnDrag(began: { [weak self] at in
            guard let self else { return }
            takeKeys()
            state.picked = nil
            state.carry(item)
            lift(item, from, at)
        }, moved: { [weak self] at in
            guard let self else { return }
            ghost?.follow(convert(at, from: nil))
            nudge(at)
            let drop = stage.drop(item, at: at)
            state.carry(item, drop)
            ghost?.alphaValue = drop == nil ? 0.6 : 1
        }, ended: { [weak self] at in
            guard let self else { return }
            let drop = stage.drop(item, at: at), over = stage.bounds.contains(stage.convert(at, from: nil))
            letGo()
            if let drop { state.drop(item, on: drop.target) } else if from != nil, !over { takeOff(item) }
        }, cancelled: { [weak self] in self?.letGo() })
    }

    /// A drag at the page's top or foot scrolls it, so a tile below the fold still reaches the bar; at the bar's ends, the bar.
    private func nudge(_ at: CGPoint) {
        let inside = stage.convert(at, from: nil)
        if inside.y > 0, inside.y < 80 { stage.nudge(inside.x) }
        let y = convert(at, from: nil).y, clip = scroll.contentView, step: CGFloat = y < 40 ? -14 : y > bounds.height - 40 ? 14 : 0
        let to = min(max(clip.bounds.minY + step, 0), max(0, page.frame.height - clip.bounds.height))
        guard step != 0, to != clip.bounds.minY else { return }
        clip.scroll(to: CGPoint(x: 0, y: to))
        scroll.reflectScrolledClipView(clip)
    }

    private func lift(_ item: BarTrayItem, _ from: Pick?, _ at: CGPoint) {
        ghost?.removeFromSuperview()
        let kind = item.drawnKind ?? .extensions
        var named: (icon: String, title: String)?
        if case .extension(let id) = item { named = (state.extensionBar.items.first { $0.id == id }?.icon ?? "🧩", state.name(item)) }
        let slot = from == nil || kind == .group || kind == .extensions ? nil : state.settings.entry(for: item).map(BarSlot.item)
        let ghost = DockGhost(rootView: AnyView(BarDragChip(kind: kind, slot: slot, screen: state.screen, sources: engine.barSources, store: state.store, extensionItem: named)
            .environment(\.barPreview, true).styled(.window).pilotTheme().environment(engine)))
        ghost.frame.size = ghost.fittingSize
        addSubview(ghost)
        ghost.follow(convert(at, from: nil))
        self.ghost = ghost
    }

    private func letGo() {
        ghost?.removeFromSuperview()
        ghost = nil
        state.carry(nil)
    }
}

/// The top bar's own colour's well.
private struct BarColourWell: View {
    let store: BarItemsStore
    var body: some View {
        if case .custom(let rgb) = store.colour { CursorWell(name: "Bar colour", rgb: rgb) { store.colour = .custom($0) } }
    }
}

/// Where the Items card's tiles stand, for the faces over them.
@MainActor @Observable
final class MenuBarTiles {
    struct Tile: Equatable {
        var item: BarTrayItem
        var rect: CGRect
        var opacity: CGFloat
    }
    private(set) var tiles: [Tile] = []
    func show(_ tiles: [Tile]) { if tiles != self.tiles { self.tiles = tiles } }
    func frame(_ item: BarTrayItem) -> CGRect? { tiles.first { $0.item == item }?.rect }
}

/// Each item as the bar draws it, over its tile; one that draws nothing now, or is too wide for the tile, is its symbol.
private struct MenuBarFaces: View {
    @Environment(\.style) private var style
    let state: MenuBarPageState
    let tiles: MenuBarTiles

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(tiles.tiles, id: \.item) { tile in
                face(tile.item).foregroundStyle(style.color(\.text)).opacity(tile.opacity)
                    .frame(width: tile.rect.width, height: tile.rect.height).clipped().offset(x: tile.rect.minX, y: tile.rect.minY)
            }
        }
    }

    @ViewBuilder private func face(_ item: BarTrayItem) -> some View {
        if case .extension(let id) = item {
            if let found = state.extensionBar.items.first(where: { $0.id == id }) {
                ViewThatFits(in: .horizontal) { ExtensionStripFace(item: found).fixedSize(); Text(found.icon ?? "🧩") }
                    // A dark note is lost on a dark tile.
                    .padding(.horizontal, 4).background { if found.icon == "🎵", style.dark { RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.85)) } }
            }
        } else if let kind = item.drawnKind {
            let entry = state.settings.entry(kind)
            if state.draws(entry) {
                ViewThatFits(in: .horizontal) {
                    MenuBarFace(entry: entry, state: state).fixedSize()
                    if kind == .clock { MenuBarFace(entry: state.entry(.clock, .time), state: state).fixedSize() }
                    if kind == .workspaces { workspaces.fixedSize() }
                    symbol(kind)
                }
            } else { symbol(kind) }
        }
    }

    /// Three workspaces with the focused one among them, where the bar's own row is wider than the tile.
    private var workspaces: some View {
        let all = state.workspaces, at = all.firstIndex(where: \.isFocused) ?? 0, start = max(0, min(at - 1, all.count - 3))
        return HStack(spacing: InstrumentBar.chipGap) {
            ForEach(all[start..<min(all.count, start + 3)], id: \.name) { InstrumentWorkspaceChip(label: $0.name, current: $0.isFocused, focused: $0.isFocused, occupied: true) }
        }
    }

    private func symbol(_ kind: BarKind) -> some View { Image(systemName: kind.symbol).font(.system(size: 14)).foregroundStyle(style.color(\.text2)) }
}

/// The page's pictures: a small top bar for each choice of Look, painted into the sheet.
@MainActor
struct MenuBarPictures {
    let kit: DrawnParts
    let state: MenuBarPageState
    /// The top bar's own style.
    let bar: StyleTokens
    private static let height: CGFloat = 122
    private var colors: StyleColors { kit.colors }

    /// The wallpaper with `draw` over it, its name under it, ringed while it is the one set.
    private func tile(_ title: String, _ label: String, on: Bool, free: Bool, width: CGFloat, act: @escaping () -> Void, _ draw: @escaping (DrawnSheet, CGRect) -> Void) -> Piece {
        let name = kit.text(title, on ? \.strong : \.body, on ? colors.text : colors.text2, width: width), size = CGSize(width: width, height: Self.height + 8 + name.size.height)
        return Piece(size: size) { sheet, at in
            let box = CGRect(x: at.x, y: at.y, width: width, height: Self.height)
            sheet.faded(free ? 1 : 0.5, CGRect(origin: at, size: size)) {
                sheet.clipped(box, 8) {
                    sheet.fill(box, 0, colors.sunken)
                    if let desk = DockDesk.shared.small {
                        // From the screen's top, where the bar is.
                        let scale = max(box.width / desk.size.width, box.height / desk.size.height)
                        sheet.image(desk, CGRect(x: box.midX - desk.size.width * scale / 2, y: box.minY, width: desk.size.width * scale, height: desk.size.height * scale))
                    }
                    draw(sheet, box)
                }
                sheet.ring(box, 8, on ? colors.accent : colors.imageOutline, on ? 2 : 1)
                if !on { sheet.hover(DrawnSheet.round(box, 8), Paint(0xFFFFFF, 0.08)) }
                name.put(sheet, CGPoint(x: box.midX - name.size.width / 2, y: box.maxY + 8))
            }
        }
        .pressed(DrawnSpot(id: "\(label) \(title)", label: "\(label): \(title)", on: on, enabled: free, act: act))
    }

    private func ink(_ background: TopBarBackground) -> StyleColors {
        TopBarColour.ink(state.store.colour, style: bar, background: background, wallpaper: state.ground, look: .shared).0.colors
    }
    /// A ground as the bar paints it.
    private func ground(_ sheet: DrawnSheet, _ path: CGPath, _ background: TopBarBackground) {
        switch background.shown(transparency: Look.shared.transparency) {
        case .solid:
            sheet.fill(path, Paint(TopBarColour.ground(state.store.colour, style: bar)))
            sheet.line(path, colors.line3, 1)
        case .glass:
            sheet.fill(path, Paint(TopBarColour.ground(state.store.colour, style: bar), 0.38))
            sheet.fill(path, Paint(0xFFFFFF, 0.16))
            sheet.line(path, Paint(0xFFFFFF, 0.3), 1)
        case .clear: break
        }
    }

    func preset(_ way: BarPreset, on: Bool, free: Bool, width: CGFloat, act: @escaping () -> Void) -> Piece {
        let background = state.store.background, ink = ink(background)
        let clock = kit.plain("15:53", TypeRole(face: kit.style.type.key.face, size: 8), ink.text)
        return tile(way.title, "Preset", on: on, free: free, width: width, act: act) { sheet, box in
            let tall: CGFloat = 15, inset: CGFloat = way == .floatingStrip ? 0 : 7, top = box.minY + inset, middle = top + tall / 2
            @MainActor func dots(_ x: CGFloat, _ count: Int, _ apart: CGFloat) { for i in 0..<count { sheet.fill(CGRect(x: x + CGFloat(i) * apart, y: middle - 1.75, width: 3.5, height: 3.5), 1, i == 0 ? ink.accent : ink.text) } }
            @MainActor func island(_ x: CGFloat, _ width: CGFloat, _ radius: CGFloat) { ground(sheet, DrawnSheet.round(CGRect(x: x, y: top, width: width, height: tall), radius), background) }
            let right = box.maxX - inset
            switch way {
            case .floatingStrip:
                sheet.clipped(box) { island(box.minX - 2, box.width + 4, 0) }
                dots(box.minX + 7, 5, 6); dots(right - 35, 5, 6)
            case .threeIslands:
                island(box.minX + inset, 40, 4); island(box.midX - 20, 40, 4); island(right - 40, 40, 4)
                dots(box.minX + inset + 6, 5, 6); dots(right - 34, 5, 6)
            case .pills:
                for i in 0..<3 { island(box.minX + inset + CGFloat(i) * 15, 12, 6); island(right - 12 - CGFloat(i) * 15, 12, 6) }
                island(box.midX - 18, 36, 7)
                for i in 0..<3 { dots(box.minX + inset + 4.25 + CGFloat(i) * 15, 1, 0); dots(right - 7.75 - CGFloat(i) * 15, 1, 0) }
            }
            clock.put(sheet, CGPoint(x: box.midX - clock.size.width / 2, y: middle - clock.size.height / 2))
        }
    }

    /// The bar's left end at its own size.
    func corner(_ title: String, _ label: String, attached: Bool, _ background: TopBarBackground, on: Bool, free: Bool, width: CGFloat, act: @escaping () -> Void) -> Piece {
        let ink = ink(background), mark = kit.mark(16, ink.text, ink.accent)
        let numbers = ["1", "2", "3"].map { kit.plain($0, TypeRole(face: kit.style.type.key.face, size: 12), $0 == "2" ? ink.onAccent : ink.text) }
        return tile(title, label, on: on, free: free, width: width, act: act) { sheet, box in
            let inset: CGFloat = attached ? 0 : 10, pill = CGRect(x: box.minX + (attached ? -12 : inset), y: box.minY + (attached ? -12 : inset), width: box.width + 40, height: 36 + (attached ? 12 : 0))
            ground(sheet, DrawnSheet.round(pill, attached ? 0 : 9), background)
            let middle = pill.maxY - 18
            var x = box.minX + inset + 13
            mark.put(sheet, CGPoint(x: x, y: middle - 8))
            x += 34
            for (i, number) in numbers.enumerated() {
                if i == 1 { sheet.fill(CGRect(x: x - 8, y: middle - 10, width: number.size.width + 16, height: 20), 5, ink.accent) }
                number.put(sheet, CGPoint(x: x, y: middle - number.size.height / 2))
                x += number.size.width + 20
            }
        }
    }

    /// A screen, with the bar along its top while it shows there.
    func screen(_ shape: CGSize, on: Bool) -> Piece {
        let size = CGSize(width: min(50, (22 * shape.width / max(shape.height, 1)).rounded()), height: 22)
        return Piece(size: size) { sheet, at in
            let box = CGRect(origin: at, size: size)
            sheet.clipped(box, 3) {
                sheet.fill(box, 0, colors.sunken)
                if let desk = DockDesk.shared.small { sheet.image(desk, box) }
                if on { sheet.fill(CGRect(x: box.minX, y: box.minY, width: box.width, height: 4), 0, Paint(TopBarColour.ground(state.store.colour, style: bar))) }
            }
            sheet.ring(box, 3, colors.imageOutline)
        }
    }
}
