import AppKit
import PilotCore
import SwiftUI

/// The Dock page, drawn (Sven's pick, everything in reach): the dock live on the wallpaper, what is picked in it right
/// under it, the tray of everything it can hold below that, and its look beside the tray.
final class DockPageView: DrawnPageView {
    let state: DockPageState
    private let stage: DockStage
    private let head = DrawnPanel("Dock"), docks = DrawnPanel("Docks"), deck = DrawnPanel("Under the dock"), tray = DrawnPanel("Tray"), look = DrawnPanel("Look")
    /// The picked widget's own settings, made once one is picked.
    private var form: NSHostingView<AnyView>?
    private var formOf: DockSlot?
    private var formHeight: CGFloat = 0
    private var ghost: DockGhost?
    private var measures = false
    /// Where each setting's row stands in the Look card, for a search that opens one.
    private var rows: [String: CGRect] = [:]
    var ringed: String? { didSet { if ringed != oldValue { redo(look); redo(head); ringLands = ringed != nil } } }
    private var ringLands = false
    private var popover: NSPopover?

    private var dock: DockController { engine.dock }

    init(engine: Engine, model: AppWindowModel, state: DockPageState, style: StyleTokens, still: NSImage?) {
        self.state = state
        stage = DockStage(state: state)
        super.init(engine: engine, model: model, style: style)
        stage.desk.still = still
        if let still { DockDesk.shared.still = still }
        add(head, docks, deck, to: page)
        page.addSubview(stage)
        add(stage.over, to: stage)
        add(tray, look, to: page)
        stage.measured = { [weak self] in self?.remeasure() }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            watch(NSWorkspace.shared.notificationCenter, name) { [weak self] in if self?.shown == true { self?.state.read() } }
        }
    }

    override var part: String { AppPage.dock.rawValue }
    override var hasBar: Bool { false }

    /// The strip laid its pieces out: their spots follow on the next turn, once for all of them.
    private func remeasure() {
        guard !measures else { return }
        measures = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.measures = false
                self.redo(self.stage.over)
            }
        }
    }

    // MARK: Shown

    override func attend() {
        let on = shown && window != nil
        DockShownFaces.shared.follow(on, engine)
        guard on else { return letGo() }
        state.read()
        if !state.prefs.loaded { Task { [state] in await state.prefs.load() } }
    }

    // MARK: Writing and standing

    private var side: CGFloat { style.density.page }
    private var inner: CGFloat { max(320, middle.width) }
    private var wide: Bool { inner >= 1000 }
    private static let between: CGFloat = 18, lookWidth: CGFloat = 540
    private var trayWidth: CGFloat { wide ? inner - Self.between - Self.lookWidth : inner }
    private var lookWidth: CGFloat { wide ? Self.lookWidth : inner }

    override func writeParts() {
        write(head, switchCard)
        write(docks, docksRow)
        write(stage.over, pieces)
        measureForm()
        write(deck, underDock)
        write(tray, trayCard)
        write(look, lookCard)
        // Side by side, both cards end where the taller does.
        let tall = wide ? max(trayNeeds, lookNeeds) : 0
        guard tall != cardHeight else { return }
        cardHeight = tall
        for (panel, needs, card) in [(tray, trayNeeds, trayCard), (look, lookNeeds, lookCard)] as [(DrawnPanel, CGFloat, () -> Piece)]
        where panel.sheet.size.height != max(needs, tall) {
            panel.stale = true
            write(panel, card)
        }
    }
    private var cardHeight: CGFloat = 0, trayNeeds: CGFloat = 0, lookNeeds: CGFloat = 0

    override func stand() -> CGFloat {
        let x = middle.x, gap = Self.between
        var y = style.density.padding
        func stands(_ panel: DrawnPanel, _ x: CGFloat, _ width: CGFloat) {
            put(panel, CGRect(x: x, y: y, width: width, height: panel.sheet.size.height))
        }
        stands(head, x, inner)
        y = head.frame.maxY + gap
        // The docks' chips stand over the dock once there are several; one dock's row is the page's last.
        let several = !state.settings.sets.isEmpty
        if several {
            stands(docks, x, inner)
            y = docks.frame.maxY + 10
        }
        put(deck, CGRect(x: x, y: y, width: inner, height: deck.sheet.size.height))
        if let form { put(form, CGRect(x: x + style.density.padding, y: deck.frame.maxY - formHeight, width: form.frame.width, height: form.frame.height)) }
        put(stage, CGRect(x: x + 1, y: y + 1, width: inner - 2, height: DockStage.height - 1))
        stage.layer?.cornerRadius = style.radii.card - 1
        y = deck.frame.maxY + gap
        stands(tray, x, trayWidth)
        if wide {
            stands(look, x + trayWidth + gap, lookWidth)
            y = max(tray.frame.maxY, look.frame.maxY) + gap
        } else {
            y = tray.frame.maxY + gap
            stands(look, x, lookWidth)
            y = look.frame.maxY + gap
        }
        if !several {
            stands(docks, x, inner)
            y = docks.frame.maxY + gap
        }
        if ringLands, let ringed {
            ringLands = false
            if ringed == "dock.on" { toTop() } else if let row = rows[ringed] { page.scrollToVisible(row.offsetBy(dx: look.frame.minX, dy: look.frame.minY).insetBy(dx: 0, dy: -30)) }
        }
        if opened != state.focus.opened {
            opened = state.focus.opened
            toTop()
        }
        return y + side - gap
    }
    /// The widget opens (DockPageFocus.opened) the page has scrolled up for.
    private lazy var opened = state.focus.opened

    /// The switch and the dock in sight, once everything stands: place() scrolls back to the block landed on last.
    private func toTop() {
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated { self.map { _ = $0.page.scrollToVisible(CGRect(x: 0, y: 0, width: 1, height: 1)) } }
        }
    }

    override func frame(of place: AppSection) -> CGRect? {
        switch place {
        case .dockLook: look.frame
        // A widget searched for that is in the dock is picked there, its settings under it.
        case .dockTray: wide || state.focus.editing.map { state.picked == .widget($0) } == true ? .zero : tray.frame
        case .dockSets: docks.frame
        default: nil
        }
    }

    /// The picked widget's settings, made as it is picked and measured before the card they stand on is written.
    private func measureForm() {
        let slot: DockSlot? = if case .widget(let slot)? = state.picked, state.hasForm(slot) { slot } else { nil }
        if slot != formOf {
            form?.removeFromSuperview()
            (form, formOf) = (nil, slot)
        }
        if let slot, form == nil {
            let host = NSHostingView(rootView: AnyView(DockWidgetSettings(slot: slot, dock: dock, prefs: state.prefs) { [weak self] in
                RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { self?.again() } }
            }
            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            .styled(.window).pilotWindowStyles().pilotTheme().environment(engine)))
            page.addSubview(host, positioned: .above, relativeTo: deck)
            form = host
        }
        var height: CGFloat = 0
        if let form {
            form.frame.size.width = inner - style.density.padding * 2
            form.frame.size.height = form.fittingSize.height
            height = form.frame.height + 8
        }
        if height != formHeight { (formHeight, deck.stale) = (height, true) }
        // Another piece is being dragged out: the card says so, over no widget's settings; its height stays.
        form?.isHidden = state.leaving
    }

    // MARK: The switch

    private func switchCard() -> Piece {
        let kit = kit, colors = colors, dock = dock, width = inner, pad = style.density.padding, on = dock.isOn
        let button = kit.button(on ? "Switch off" : "Switch on", kind: on ? .raised : .primary, label: on ? "Switch the dock off" : "Switch the dock on",
                                enabled: !dock.busy) { dock.set(!dock.isOn) }
        let name = kit.plain(dock.busy ? "Switching…" : "Dock is \(on ? "on" : "off")", TypeRole(face: .bundled(StyleTokens.geist(600)), size: 14.5), colors.text)
        let room = width - pad * 2 - button.size.width - name.size.width - 90
        let note = kit.text("The macOS Dock hides while it is on.", \.caption, colors.text3, width: room)
        let info = kit.info("Pilot's own dock along the bottom of every screen, with your Dock's apps, the apps that are running and your widgets. While it's on, the macOS Dock is set to auto-hide. Turning this off or quitting Pilot puts your Dock back the way it was.")
        let words = Piece.row([name, .row([note, info], gap: 6)], gap: 13)
        let row = Piece.ends(.row([kit.symbol("dock.rectangle", size: 20, on ? colors.accentText : colors.text3), words], gap: 14), button, width: width - pad * 2, height: 62)
        let parts = [row] + (dock.problem.map { [kit.text($0, \.caption, colors.problem, width: width - pad * 2), .space(0, 12)] } ?? [])
        let ringed = ringed == "dock.on", radii = style.radii, depth = style.depth.card
        return Piece.column(parts).boxed(side: pad) { sheet, box in
            kit.card(sheet, box, depth: depth, fill: colors.panel, radius: radii.card)
            if ringed { sheet.ring(box, radii.card, colors.accent, 2) }
        }
    }
    private var colors: StyleColors { style.colors }

    // MARK: The dock

    /// What is over the strip: a spot for each piece, where it was last laid out, and the ring round the one picked.
    private func pieces() -> Piece {
        let size = CGSize(width: inner - 2, height: DockStage.height - 1), state = state, stage = stage, colors = colors
        let apps = state.apps, shown = state.drawn.shown, picked = state.picked
        let placed: [(DockItem, CGRect?)] = shown.widgets(on: .left).map { (.widget($0), stage.drag.frames[$0]) } + apps.map { (.app($0.key), stage.drag.icons[$0.dragID]) }
            + shown.widgets(on: .right).map { (.widget($0), stage.drag.frames[$0]) }
        let spots = placed.compactMap { item, frame in
            frame.map { $0.intersection(CGRect(origin: .zero, size: size)) }.flatMap { $0.width > 4 ? (item: item, frame: $0, spot: spot(item, on: item == picked)) : nil }
        }
        return Piece(size: size) { sheet, at in
            for (item, frame, spot) in spots {
                let box = frame.insetBy(dx: -4, dy: -3).offsetBy(dx: at.x, dy: at.y)
                var spot = spot
                spot.rect = box
                sheet.press(spot) {
                    if item == picked, state.trial == nil { sheet.ring(box, 9, colors.accent, 2) } else { sheet.hover(DrawnSheet.round(box, 9), Paint(0xFFFFFF, 0.12)) }
                }
            }
        }
    }

    private func spot(_ item: DockItem, on: Bool) -> DrawnSpot {
        let state = state, name = state.name(item), moves = state.moves(item)
        return DrawnSpot(id: "\(item)", label: name, tip: name, on: on,
                         act: { [weak self] in self?.takeKeys(); state.picked = on ? nil : item },
                         drag: moves ? drag(.item(item)) : nil,
                         actions: moves ? [("Move left", { state.step(item, by: -1) }), ("Move right", { state.step(item, by: 1) }), ("Take out", { state.takeOut(item) })] : [])
    }

    override func take(_ event: NSEvent) -> Bool {
        guard let item = state.picked else { return false }
        // No key changes the dock while a piece of it is in hand.
        if state.trial != nil, [123, 124, 51, 117].contains(event.keyCode) { return true }
        switch event.keyCode {
        case 123: move(item, by: -1)
        case 124: move(item, by: 1)
        case 51, 117:
            guard !event.isARepeat, state.moves(item) else { NSSound.beep(); return true }
            let name = state.name(item)
            state.takeOut(item)
            say("\(name) taken out")
        case 53: state.picked = nil
        default: return false
        }
        return true
    }

    private func move(_ item: DockItem, by: Int) {
        guard state.moves(item) else { return NSSound.beep() }
        state.step(item, by: by)
        AfterCommit.observe(repeats: false) { [weak self] in
            guard let self, let frame = self.frame(item) else { return }
            self.stage.reveal(frame)
        }
    }
    private func frame(_ item: DockItem) -> CGRect? {
        switch item {
        case .app(let key): stage.drag.icons[key]
        case .widget(let slot): stage.drag.frames[slot]
        }
    }
    private func say(_ words: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Under the dock

    /// The stage's card: room for the dock, the workspaces a dock shows on once there are several, then how to move a
    /// piece, or what the picked one offers. A widget's settings stand under it (standForm).
    private func underDock() -> Piece {
        let kit = kit, colors = colors, width = inner, pad = style.density.padding, settings = state.settings
        var parts: [Piece] = []
        _ = state.focus.opened // a right click on the widget picked already: stand() scrolls up to it
        if !settings.sets.isEmpty { parts.append(showsOn(width - pad * 2).boxed(side: pad, rise: 12)) }
        parts.append((state.picked.map { pickedRow($0, width - pad * 2) } ?? hint(width - pad * 2)).boxed(side: pad))
        let body = Piece.column(parts.flatMap { [Self.rule(width), $0] }), radius = style.radii.card, depth = style.depth.card
        let size = CGSize(width: width, height: DockStage.height + body.size.height + formHeight)
        return Piece(size: size) { sheet, at in
            kit.card(sheet, CGRect(origin: at, size: size), depth: depth, fill: colors.panel, radius: radius)
            body.put(sheet, CGPoint(x: at.x, y: at.y + DockStage.height))
        }
    }
    private static func rule(_ width: CGFloat) -> Piece { Piece(size: CGSize(width: width, height: 1)) { $0.edge($1.x, $1.y, width) } }

    private func hint(_ width: CGFloat) -> Piece {
        let kit = kit, colors = colors
        if state.leaving { return .ends(kit.text("Let go to take it out.", \.body, colors.text), .space(0), width: width, height: 54) }
        let keys = Piece.row([kit.text("Pick one, then", \.caption, colors.text3), kit.key("←"), kit.key("→"), kit.key("⌫")], gap: 6)
        return .ends(kit.text("Drag to move. Drag up and out to take out.", \.body, colors.text2), keys, width: width, height: 54)
    }

    private func pickedRow(_ item: DockItem, _ width: CGFloat) -> Piece {
        if state.leaving { return hint(width) }
        let kit = kit, colors = colors, state = state, name = state.name(item), moves = state.moves(item)
        var left: [Piece] = [], right: [Piece] = []
        switch item {
        case .widget(let slot):
            left = [glyph(slot, 16), kit.text(name, \.title, colors.text, heading: true),
                    kit.segments([TopBarSide.left, .right].map { side in
                        (side == .left ? "Left" : "Right", state.editing.shown.side(slot) == side, { state.side(slot, side) })
                    })]
            left.append(kit.text("Reads \(slot.reads)", \.caption, colors.text3, width: max(80, width - Piece.row(left, gap: 12).size.width - 130)))
        case .app(let key):
            let app = state.editing.apps.first { $0.key == key }
            if let app, !app.divider { left.append(Self.icon(app, .off, 22)) } else { left.append(kit.symbol("minus", size: 14, colors.text3)) }
            left.append(kit.text(name, \.title, colors.text, heading: true))
            if moves {
                left += [kit.button("", symbol: "chevron.left", label: "Move \(name) left") { [weak self] in self?.move(item, by: -1) },
                         kit.button("", symbol: "chevron.right", label: "Move \(name) right") { [weak self] in self?.move(item, by: 1) }]
            } else { left.append(kit.text("Finder always comes first.", \.caption, colors.text3)) }
            if let app, let kind = state.appWidget(app) {
                let now = state.settings.widgetSize(app)
                left += [kit.text("Widget in its place", \.caption, colors.text3),
                         kit.segments(DockAppWidgetSize.allCases.map { size in (size.title, size == now, { state.setAppWidget(size, kind, for: app) }) })]
            }
        }
        if moves { right = [kit.button("Take out", label: "Take \(name) out") { state.takeOut(item) }] }
        return .ends(.row(left, gap: 12), .row(right), width: width, height: 54)
    }

    private static func icon(_ app: DockApp, _ tint: DockIconTint, _ side: CGFloat) -> Piece {
        let image = DockAppIcon.image(app, tint: tint, points: 48)
        return Piece(size: CGSize(width: side, height: side)) { $0.image(image, CGRect(origin: $1, size: CGSize(width: side, height: side))) }
    }
    private func glyph(_ slot: DockSlot, _ size: CGFloat) -> Piece {
        if let widget = slot.widget { return kit.symbol(widget.symbol, size: size, colors.text2) }
        let icon = slot.extensionID.flatMap { id in state.offered.first { $0.id == id }?.icon } ?? ""
        return icon.isEmpty ? kit.symbol("puzzlepiece.extension", size: size, colors.text2) : kit.plain(icon, TypeRole(face: .system(400), size: size), colors.text)
    }

    // MARK: The tray

    private func trayCard() -> Piece {
        let kit = kit, colors = colors, state = state, width = trayWidth, pad = DrawnParts.side, room = width - pad * 2, gap: CGFloat = 9
        let tint = state.settings.tint, across = CGFloat(max(1, min(4, Int((room + gap) / 200)))), tile = ((room - gap * (across - 1)) / across).rounded(.down)
        let each = max(84, min(118, (room - 20) / CGFloat(state.taken.count + 2) - 8))
        var cells = state.taken.map { pin -> Piece in
            let app = DockApp(bundleID: pin.bundleID, url: pin.url, name: pin.name, pinned: true, pid: nil, windows: 0, front: false)
            return cell(Self.icon(app, tint, 44), pin.name, .pin(pin), each)
        }
        if !cells.isEmpty {
            cells.append(Piece(size: CGSize(width: 1, height: 68)) { $0.fill(CGRect(x: $1.x, y: $1.y, width: 1, height: 68), 0, colors.line) })
        }
        cells.append(cell(dashed { sheet, box in sheet.fill(CGRect(x: box.midX - 0.75, y: box.minY + 10, width: 1.5, height: box.height - 20), 0.75, colors.text2) }, "Divider", .divider, each))
        let plus = kit.symbol("plus", size: 15, weight: .medium, colors.text2)
        let add = Piece.column([dashed { sheet, box in plus.put(sheet, CGPoint(x: box.midX - plus.size.width / 2, y: box.midY - plus.size.height / 2)) },
                                kit.text("Add an app…", \.caption, colors.text2)], gap: 7, centred: true)
        cells.append(add.boxed(width: each).pressed(DrawnSpot(label: "Add an app…", shrinks: true, opens: { [weak self] in self?.pickApp($0, $1) })))

        let pictures = DockPictures(kit: kit, settings: state.settings, apps: []), options = state.settings.options
        var parts: [Piece] = [.flow(cells, width: room, gap: 8, line: 12)]
        let widgets = state.spare.map { widget in
            widgetTile(pictures.face(DockShownFaces.idle(widget, options), symbol: widget.symbol), widget.title, .widget(.widget(widget)), tip: "Reads \(DockSlot.widget(widget).reads)", width: tile)
        }
        parts.append(widgets.isEmpty ? kit.text("Every widget is in the dock.", \.caption, colors.text3, width: room) : .flow(widgets, width: room, gap: gap, line: gap))
        let heading = kit.text("From your extensions", \.caption, colors.text2, heading: true), spare = state.spareExtensions
        if spare.isEmpty {
            let words = state.offered.isEmpty ? "None of your extensions has a widget. Get one that does from the catalogue: Git, Tailscale and Ghostex each have one."
                : "All of your extensions' widgets are in the dock."
            // Said once the extensions are read, so a line never comes and goes.
            if state.prefs.loaded { parts.append(.column([heading, kit.text(words, \.caption, colors.text3, width: room)], gap: 6)) }
        } else {
            parts.append(.column([heading, .flow(spare.map { extensionTile($0, width: tile) }, width: room, gap: gap, line: gap)], gap: 9))
        }
        let body = Piece.column(parts, gap: 16)
        trayNeeds = kit.head + 16 + body.size.height + pad
        return kit.headed(CGSize(width: width, height: max(trayNeeds, cardHeight)), "square.and.arrow.up", "Drag up into the dock") { sheet in
            body.put(sheet, CGPoint(x: pad, y: kit.head + 16))
        }
    }

    /// A spot of the tray: a press adds it at the end, a drag where it is dropped.
    private func traySpot(_ name: String, _ carried: DockCarried, tip: String? = nil) -> DrawnSpot {
        let state = state
        return DrawnSpot(id: "tray \(name)", label: "Add \(name)", tip: tip, shrinks: true, act: { [weak self] in
            self?.takeKeys()
            state.add(carried)
            self?.say("\(name) added")
        }, drag: drag(carried))
    }

    private func cell(_ face: Piece, _ name: String, _ carried: DockCarried, _ width: CGFloat) -> Piece {
        let words = DrawnWords.of(name, style.type.caption).size.width > width ? Self.short(name, style.type.caption, width) : name
        return Piece.column([face, kit.text(words, \.caption, colors.text2)], gap: 7, centred: true).boxed(width: width).pressed(traySpot(name, carried, tip: words == name ? nil : name))
    }
    private static func short(_ name: String, _ role: TypeRole, _ width: CGFloat) -> String {
        var name = name
        while !name.isEmpty, DrawnWords.of(name + "…", role).size.width > width { name.removeLast() }
        return name.trimmingCharacters(in: .whitespaces) + "…"
    }

    private func dashed(_ inside: @escaping (DrawnSheet, CGRect) -> Void) -> Piece {
        let colors = colors
        return Piece(size: CGSize(width: 44, height: 44)) { sheet, at in
            let box = CGRect(x: at.x, y: at.y, width: 44, height: 44)
            sheet.hover(DrawnSheet.round(box, 10), colors.raised)
            sheet.line(DrawnSheet.round(box.insetBy(dx: 0.5, dy: 0.5), 9.5).copy(dashingWithPhase: 0, lengths: [4, 3]), colors.line3, 1)
            inside(sheet, box)
        }
    }

    private func widgetTile(_ face: Piece, _ name: String, _ carried: DockCarried, tip: String, width: CGFloat) -> Piece {
        let title = kit.text(name, \.body, colors.text2, width: width - 20), colors = colors, height = 48 + title.size.height + 12
        return Piece(size: CGSize(width: width, height: height)) { sheet, at in
            let box = CGRect(x: at.x, y: at.y, width: width, height: height)
            sheet.hover(DrawnSheet.round(box, 9), colors.raised)
            sheet.ring(box, 9, colors.line)
            // The tile's name is said once, by its press.
            sheet.clipped(box.insetBy(dx: 8, dy: 0)) { face.put(sheet, CGPoint(x: box.minX + 13, y: box.minY + 10 + (32 - face.size.height) / 2)) }
            title.put(sheet, CGPoint(x: box.minX + 13, y: box.maxY - 12 - title.size.height))
        }
        .pressed(traySpot(name, carried, tip: tip))
    }

    private func extensionTile(_ ext: Extension, width: CGFloat) -> Piece {
        let slot = DockSlot.extensionItem(ext.id), colors = colors
        let row = Piece.row([glyph(slot, 15), kit.text(ext.title, \.body, colors.text2, width: width - 52)], gap: 9), height = max(42, row.size.height + 16)
        return Piece(size: CGSize(width: width, height: height)) { sheet, at in
            let box = CGRect(x: at.x, y: at.y, width: width, height: height)
            sheet.hover(DrawnSheet.round(box, 9), colors.raised)
            sheet.ring(box, 9, colors.line)
            row.put(sheet, CGPoint(x: box.minX + 13, y: box.midY - row.size.height / 2))
        }
        .pressed(traySpot(ext.title, .widget(slot), tip: "Reads \(slot.reads)"))
    }

    // MARK: Its look

    private func lookCard() -> Piece {
        let kit = kit, colors = colors, dock = dock, settings = dock.settings, width = lookWidth, pad = DrawnParts.side, room = width - pad * 2
        let pictures = DockPictures(kit: kit, settings: settings, apps: Array(state.editing.apps.filter { !$0.divider }.prefix(5)))
        let label: CGFloat = 116, gap: CGFloat = 12
        func row(_ name: String, _ info: String?, _ count: Int, _ tiles: (CGFloat) -> [Piece]) -> Piece {
            let each = ((room - label - gap * CGFloat(count - 1)) / CGFloat(count)).rounded(.down)
            let title = Piece.row([kit.text(name, \.body, colors.text)] + (info.map { [kit.info($0)] } ?? []), gap: 6), strip = Piece.row(tiles(each), gap: gap)
            return Piece(size: CGSize(width: room, height: strip.size.height)) { sheet, at in
                title.put(sheet, CGPoint(x: at.x, y: at.y + (DockPictures.height - title.size.height) / 2))
                strip.put(sheet, CGPoint(x: at.x + label, y: at.y))
            }
        }
        var parts: [(key: String, piece: Piece)] = [
            ("dock.style", row("Style", "What the dock stands on. Solid is your theme's colour. Glass lets the wallpaper through, and turns solid at 0 % Transparency. Clear leaves the icons and widgets straight on the wallpaper.", 3) { each in
                TopBarBackground.allCases.map { way in pictures.tile(way.title, .init(style: way), on: settings.style == way, label: "Style", width: each) { dock.settings.style = way } }
            }),
            ("dock.size", row("Size", nil, 3) { each in
                DockSize.allCases.map { way in pictures.tile(way.rawValue.capitalized, .init(size: way), on: settings.size == way, label: "Size", width: each) { dock.settings.size = way } }
            }),
            ("dock.magnify", row("Magnify", "How much the icon under the pointer grows, as in the macOS Dock.", 4) { each in
                DockMagnification.allCases.map { way in pictures.tile(way.title, .init(magnify: way, inset: nil), on: settings.magnify == way, label: "Magnify", width: each) { dock.settings.magnify = way } }
            }),
            ("dock.placement", row("Placement", "Attached sits the dock on the bottom edge of the screen, and windows end where it starts. Floating leaves a gap under it, with every corner round.", 2) { each in
                DockPlacement.allCases.map { way in pictures.tile(way.title, .init(placement: way, inset: way == .attached ? 32 : nil), on: settings.placement == way, label: "Placement", width: each) { dock.settings.placement = way } }
            }),
            ("dock.tint", row("Icon colours", "Theme draws every icon in your theme's colours, and draws them again when you change theme. Each app keeps its own colours while this is off.", 2) { each in
                DockIconTint.allCases.map { way in pictures.tile(way.title, .init(tint: way), on: settings.tint == way, label: "Icon colours", width: each) { dock.settings.tint = way } }
            }),
        ]
        let sound = Piece.ends(.row([kit.text("Visualizer", \.body, colors.text), kit.info("Bars in your theme's colour along the bottom of the screen, from the dock to both edges, moving with what your Mac plays. Turning it on asks macOS for System Audio Recording: Pilot turns the sound into bars on this Mac and keeps none of it. It listens only while music plays.")], gap: 6),
                               kit.toggle("Visualizer", on: settings.visualizer) { Task { await dock.setVisualizer(!settings.visualizer) } }, width: room, height: 30)
        let problem = settings.visualizer ? DockShownFaces.shared.visualizerProblem : nil
        parts.append(("dock.visualizer", .column([sound] + (problem.map { [kit.text($0, \.caption, colors.problem, width: room)] } ?? []), gap: 4)))
        let ringed = ringed, over: CGFloat = 13, under: CGFloat = 12, radii = style.radii
        lookNeeds = kit.head + parts.reduce(0) { $0 + over + $1.piece.size.height + under }
        return kit.headed(CGSize(width: width, height: max(lookNeeds, cardHeight)), "slider.horizontal.3", AppSection.dockLook.title) { [weak self] sheet in
            var y = kit.head
            for (i, (key, piece)) in parts.enumerated() {
                if i > 0 { sheet.rule(0, y, width) }
                let box = CGRect(x: pad, y: y + over, width: room, height: piece.size.height)
                self?.rows[key] = box
                if key == ringed { sheet.ring(CGRect(x: 5, y: y + 5, width: width - 10, height: box.height + over + under - 9), radii.control + 2, colors.accent, 2) }
                piece.put(sheet, box.origin)
                y = box.maxY + under
            }
        }
    }

    // MARK: Several docks

    private func docksRow() -> Piece {
        let kit = kit, colors = colors, state = state, settings = state.settings, width = inner, pad = style.density.padding
        let new = { [weak self] (title: String) in
            kit.button(title, symbol: title.hasSuffix("…") ? nil : "plus", opens: { panel, rect in
                self?.pop(panel, rect, DockNameBox(title: "New dock", prompt: "New dock's name", name: "", choices: [
                    .init(title: "New from this dock") { name in self?.make(name, from: state.editing.apps) },
                    .init(title: "New empty") { name in self?.make(name, from: nil) },
                ]) { self?.popover?.close() })
            }, act: {})
        }
        guard !settings.sets.isEmpty else {
            let depth = style.depth.card, radius = style.radii.card
            return Piece.ends(.row([kit.icon("square.on.square", colors.text3), kit.text("One dock on every workspace", \.body, colors.text),
                                    kit.info("Each dock keeps its own apps, dividers and widgets. With more than one, you can give each its own workspaces.")], gap: 9),
                              new("New dock…"), width: width - pad * 2, height: 50)
                .boxed(side: pad) { kit.card($0, $1, depth: depth, fill: colors.panel, radius: radius) }
        }
        let set = state.set, onScreen = settings.shown?.id
        let adds = new("New dock")
        var chips = settings.everyDock.map { dock -> Piece in
            let on = dock?.id == set?.id, name = dock?.name ?? DockSet.all, shows = dock?.id == onScreen
            let numbers = settings.workspaces(of: dock?.id), rest = settings.active == dock?.id ? "all other workspaces" : nil
            let tail = shows ? "on screen now" : numbers.isEmpty ? rest : "workspace \(numbers.joined(separator: ", "))"
            return chip(name, tail, adds.size.height, on: on, tick: shows) { state.dock = DockSet.key(dock?.id) }
        }
        chips.append(adds)
        var right: [Piece] = []
        if onScreen != set?.id { right.append(kit.button("Show", label: "Show \(set?.name ?? DockSet.all) on screen") { [weak self] in self?.dock.pick(set?.id) }) }
        if let set {
            right.append(kit.button("Rename", label: "Rename \(set.name)", opens: { [weak self] panel, rect in
                self?.pop(panel, rect, DockNameBox(title: "Rename \(set.name)", prompt: "Name", name: set.name, choices: [
                    .init(title: "Save") { name in state.docks { try $0.renameSet(set.id, to: name) } },
                ]) { self?.popover?.close() })
            }, act: {}))
            right.append(kit.button("Delete", label: "Delete \(set.name)", opens: { [weak self] panel, rect in
                self?.pop(panel, rect, DockDeleteBox(name: set.name) { delete in
                    self?.popover?.close()
                    if delete, state.docks({ try $0.deleteSet(set.id) }) == nil { state.dock = nil }
                })
            }, act: {}))
        }
        let end = Piece.row(right, gap: 8)
        return .ends(.flow(chips, width: width - end.size.width - 16, gap: 8, line: 8), end, width: width)
    }

    private func make(_ name: String, from apps: [DockApp]?) -> String? {
        let before = Set(state.settings.sets.map(\.id)), viewed = DockSettings.Here(id: state.set?.id)
        let problem = state.docks { try $0.makeSet(name, from: apps, of: viewed) }
        if problem == nil, let new = state.settings.sets.first(where: { !before.contains($0.id) }) { state.dock = new.id }
        return problem
    }

    private func chip(_ name: String, _ tail: String?, _ height: CGFloat, on: Bool, tick: Bool, act: @escaping () -> Void) -> Piece {
        let ink = on ? colors.onInverse : colors.text2, colors = colors
        var parts: [Piece] = tick ? [kit.symbol("checkmark", size: 10, weight: .semibold, ink)] : []
        parts.append(kit.text(name, \.strong, ink))
        if let tail { parts.append(kit.text(tail, \.caption, ink, opacity: 0.7)) }
        return Piece.row(parts, gap: 6).boxed(side: 12, height: height) { sheet, box in
            let path = CGPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), cornerWidth: (height - 1) / 2, cornerHeight: (height - 1) / 2, transform: nil)
            if on { sheet.fill(path, colors.inverse) } else { sheet.line(path, colors.line2, 1) }
        }
        .pressed(DrawnSpot(id: "dock \(name)", label: [name, tail].compactMap { $0 }.joined(separator: ", "), on: on, act: act))
    }

    /// The workspaces the dock shows on: all of them, which one dock has at a time, or its numbers. One another dock has is
    /// dim and says whose it is; a press moves it here.
    private func showsOn(_ width: CGFloat) -> Piece {
        let kit = kit, colors = colors, state = state, settings = state.settings, set = state.set, id = set?.id, name = set?.name ?? DockSet.all
        let everywhere = settings.active == id
        var chips = [kit.text("Shows on", \.body, colors.text2).boxed(height: 26),
                     kit.chip("All workspaces", on: everywhere, tip: everywhere ? "\(name) shows on every workspace that has no other dock." + (set == nil ? " To pick workspaces for it, put another dock on all workspaces first." : "") : "Show \(name) on every workspace that has no other dock") {
                         _ = state.docks { $0.active = everywhere ? nil : id }
                     }]
        var notes: [String] = []
        if !engine.settings.tiling { notes.append("Turn on Tiling in Windows › Tiling to use workspaces") }
        if !everywhere {
            for workspace in engine.workspaceList.names {
                let title = engine.presets.contents.title(for: workspace)
                // The numbers the dock on all workspaces keeps are free.
                let owner = settings.tied(workspace).flatMap { $0.id == settings.active ? nil : $0 }, on = owner.map { $0.id == id } ?? false
                let taken = on ? nil : owner.map { settings.showing($0.id).shownName }
                let face = kit.chip(workspace, on: on, tip: on ? "\(name) shows on \(title)" : taken.map { "\($0) shows on \(title) now. Click to show \(name) there instead." } ?? "Show \(name) on \(title)") {
                    _ = state.docks { $0.byWorkspace[workspace] = on ? nil : DockSet.key(id) }
                }
                chips.append(Piece(size: face.size) { sheet, at in
                    sheet.faded(taken == nil ? 1 : 0.4, CGRect(origin: at, size: face.size)) { face.put(sheet, at) }
                    // The chip says its number alone.
                    sheet.spots[sheet.spots.count - 1].label = taken.map { "\(title), on \($0) now" } ?? title
                })
                if let taken { notes.append("\(workspace) shows \(taken)") }
            }
        }
        if set != nil, set?.widgets == nil { notes.append("\(name) has the same widgets as All until you change one") }
        var end = Piece.space(0)
        if let set, set.widgets != nil {
            end = kit.button("Use All's widgets", tip: "Give \(name) the same widgets as All again") { _ = state.docks { $0.on(set.id) { $0.shareWidgets() } } }
        }
        let row = Piece.ends(.flow(chips, width: width - end.size.width - 12, gap: 6, line: 6), end, width: width)
        return notes.isEmpty ? row : .column([row, kit.text(notes.joined(separator: " · "), \.caption, colors.text3, width: width)], gap: 8)
    }

    // MARK: Popups

    private func pop(_ panel: DrawnPanel, _ rect: CGRect, _ view: some View) {
        popover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: view.floating().styled(.window).pilotWindowStyles().pilotTheme().environment(engine))
        popover.show(relativeTo: rect, of: panel, preferredEdge: .maxY)
        self.popover = popover
    }

    private func pickApp(_ panel: DrawnPanel, _ rect: CGRect) {
        let state = state
        pop(panel, rect, DockAppList(held: Set(state.editing.apps.compactMap(\.bundleID))) { [weak self] app in
            self?.popover?.close()
            guard let url = AppsModule.url(forBundle: app.bundle) else { return }
            state.add(.pin(DockPin(bundleID: app.bundle, url: url, name: app.name)))
            self?.takeKeys()
        })
    }

    // MARK: Dragging

    private func drag(_ carried: DockCarried) -> DrawnDrag {
        var ground = DockGround(), last: DockDrop?
        return DrawnDrag(began: { [weak self] at in
            guard let self else { return }
            takeKeys()
            ground = stage.ground
            last = nil
            lift(carried, at)
        }, moved: { [weak self] at in
            guard let self else { return }
            ghost?.follow(convert(at, from: nil))
            nudge(at)
            let drop = ground.drop(carried, at: stage.convert(at, from: nil))
            guard drop != last else { return }
            last = drop
            state.hover(carried, drop)
            ghost?.alphaValue = drop == .out ? 0.6 : 1
        }, ended: { [weak self] at in
            guard let self else { return }
            state.drop(carried, ground.drop(carried, at: stage.convert(at, from: nil)))
            letGo()
        }, cancelled: { [weak self] in
            self?.state.cancel()
            self?.letGo()
        })
    }

    /// A drag at the page's top or foot scrolls it, so a tray below the fold still reaches the dock.
    private func nudge(_ at: CGPoint) {
        let y = convert(at, from: nil).y, clip = scroll.contentView, step: CGFloat = y < 40 ? -14 : y > bounds.height - 40 ? 14 : 0
        guard step != 0 else { return }
        let to = min(max(clip.bounds.minY + step, 0), max(0, page.frame.height - clip.bounds.height))
        guard to != clip.bounds.minY else { return }
        clip.scroll(to: CGPoint(x: 0, y: to))
        scroll.reflectScrolledClipView(clip)
    }

    private func lift(_ carried: DockCarried, _ at: CGPoint) {
        letGo()
        let settings = state.settings, side = CGFloat(settings.size.icon)
        func icon(_ app: DockApp) -> AnyView {
            AnyView(Image(nsImage: DockAppIcon.image(app, tint: settings.tint, points: side)).resizable().frame(width: side, height: side))
        }
        func widget(_ slot: DockSlot) -> AnyView {
            AnyView(DockWidgetBodyView(title: state.title(slot), symbol: slot.widget?.symbol ?? "puzzlepiece.extension", shown: state.face(slot))
                .padding(.horizontal, 12).frame(height: side + 8).background(.ultraThinMaterial, in: .rect(cornerRadius: 12)).styled(.topBar))
        }
        let line = AnyView(Capsule().fill(Color(cgColor: colors.accent.cg)).frame(width: 3, height: side * 0.7))
        let face: AnyView = switch carried {
        case .divider: line
        case .widget(let slot), .item(.widget(let slot)): widget(slot)
        case .pin(let pin): icon(DockApp(bundleID: pin.bundleID, url: pin.url, name: pin.name, pinned: true, pid: nil, windows: 0, front: false))
        case .item(.app(let key)):
            if let app = state.editing.apps.first(where: { $0.key == key }), !app.divider { icon(app) } else { line }
        }
        let ghost = DockGhost(rootView: AnyView(face.pilotTheme()))
        ghost.frame.size = ghost.fittingSize
        addSubview(ghost)
        ghost.follow(convert(at, from: nil))
        self.ghost = ghost
    }

    private func letGo() {
        ghost?.removeFromSuperview()
        ghost = nil
    }
}

/// What a drag carries, under the pointer.
private final class DockGhost: NSHostingView<AnyView> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func accessibilityChildren() -> [Any]? { [] }
    func follow(_ point: CGPoint) { setFrameOrigin(CGPoint(x: point.x - frame.width / 2, y: point.y - frame.height / 2)) }
}
