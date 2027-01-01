import AppKit
import PilotCore
import SwiftUI

/// Launcher › Your menu, drawn by hand (four settings pages, Sven 2027-01-01): the launcher as it opens on his wallpaper, in the
/// look he picked. Its rows are the setting: a drag, or a click and the arrows, moves one; the minus or Delete takes it off, to More
/// rows beside it. When nothing matches is the same launcher with a search nothing answers.
struct DrawnLauncherPage: NSViewRepresentable {
    @Environment(Engine.self) private var engine
    @Environment(AppWindowModel.self) private var model
    @Environment(\.style) private var style
    @Environment(\.pageShown) private var shown
    @Environment(\.blockLanding) private var landing
    @Environment(\.lookPreviewStill) private var still

    func makeNSView(context: Context) -> DrawnLauncherView { DrawnLauncherView(engine: engine, model: model, settings: .shared, style: style) }
    func updateNSView(_ view: DrawnLauncherView, context: Context) {
        (view.style, view.shown, view.landing) = (style, shown, landing)
        view.still(still)
    }
}

/// What Hub lists over its Go to rows, as the launcher would open now: the main app's own list, read once the page shows.
@MainActor @Observable
final class LauncherHome {
    static let shared = LauncherHome()
    /// Each group's first rows, by its heading as `pilot menu search` says it.
    var groups: [String: [MenuEntry]] = [:]
    /// Column's favourites, over its Go to rows; nil until they are read.
    var favourites: [MenuEntry]?

    func read() {
        let hub = Look.shared.launcherLook == .hub
        Task {
            // A look just picked may still be on its way to the main app, and only Hub's root lists the apps.
            for wait in [0, 600] {
                try? await Task.sleep(for: .milliseconds(wait))
                let answer: JSONValue?
                if PilotFolder.readOnly { answer = try? await MainApp.press("menu", ["search"], quiet: true) }
                else { answer = await ControlSocket.own("menu", ["search"]).result }
                var now: [String: [MenuEntry]] = [:], group = ""
                for row in (answer?.fields["rows"]?.items ?? []).map(\.fields) {
                    let key = row["target"]?.string ?? ""
                    group = row["heading"]?.string ?? group
                    guard !hub || now[group, default: []].count < 8 else { continue }
                    now[group, default: []].append(MenuEntry(title: row["title"]?.string ?? "", target: .told(key)))
                }
                guard !now.isEmpty, hub == (now["apps"] != nil) else { continue }
                if !hub { favourites = now["Favourites"] ?? [] } else if now != groups { groups = now }
                return
            }
        }
    }
}

/// Which of the page's two lists a row is in.
private enum LauncherList { case rows, fallbacks }

/// One list's picked row, and the one in hand with where it would land: kept by list, so a drag writes its own card alone.
@MainActor @Observable
private final class LauncherListState {
    var picked: String?
    var held: String?
    var to = 0
}

@MainActor @Observable
private final class DrawnLauncherState {
    let rows = LauncherListState(), fallbacks = LauncherListState()
    var options = MenuFallbacks.builtIn

    subscript(list: LauncherList) -> LauncherListState { list == .rows ? rows : fallbacks }
    var held: (list: LauncherList, id: String)? { rows.held.map { (.rows, $0) } ?? fallbacks.held.map { (.fallbacks, $0) } }
    var picked: (list: LauncherList, id: String)? { rows.picked.map { (.rows, $0) } ?? fallbacks.picked.map { (.fallbacks, $0) } }
    func pick(_ id: String?, _ list: LauncherList) {
        let other = self[list == .rows ? .fallbacks : .rows]
        if other.picked != nil { other.picked = nil }
        if self[list].picked != id { self[list].picked = id }
    }
    func letGo() { (rows.held, fallbacks.held) = (nil, nil) }
}

final class DrawnLauncherView: DrawnPageView {
    private let settings: MenuRootSettings
    private let state = DrawnLauncherState()
    private let launcher = DrawnPanel("Hyper+Space"), look = DrawnPanel("Look"), more = DrawnPanel("More rows"), nothing = DrawnPanel("When nothing matches")
    private let hand = DrawnPanel(nil)
    /// Under the launcher, Look's two pictures and When nothing matches.
    private let desks = [DrawnDesk(), DrawnDesk(radius: 8), DrawnDesk(radius: 8), DrawnDesk()]

    /// What the cards are drawn for: the look, and how tall the two with a launcher stand.
    private var hub = true, tall: CGFloat = 0, rest: CGFloat = 0
    private var across: Bool { middle.width >= 900 }
    private var left: CGFloat { !across ? middle.width : hub ? (middle.width * 822 / 1440).rounded() : ((middle.width - Self.gap) / 2).rounded() }
    private var right: CGFloat { across ? middle.width - Self.gap - left : middle.width }
    /// Where each list's first row is in its panel, for a drag over it.
    private var first: [LauncherList: CGRect] = [:]
    /// From the top of the row in hand to the mouse.
    private var grip: CGFloat = 0

    private static let gap: CGFloat = 18, groupRow: CGFloat = 44, thumb: CGFloat = 118

    init(engine: Engine, model: AppWindowModel, settings: MenuRootSettings, style: StyleTokens) {
        self.settings = settings
        super.init(engine: engine, model: model, style: style)
        for desk in desks { page.addSubview(desk) }
        add(launcher, look, more, nothing, hand, to: page)
    }

    override var hasBar: Bool { false }
    override var part: String { "menu" }

    func still(_ image: NSImage?) { for desk in desks { desk.still = image } }

    /// The keyboard, when nothing else has it, so the first arrow works without a click; and what the page reads from
    /// elsewhere, once it is on the screen.
    override func attend() {
        guard shown, window != nil else { return }
        AfterCommit.observe(repeats: false) { [weak self] in
            if let self, shown, let window, window.firstResponder === window { takeKeys() }
            LauncherHome.shared.read()
            Task {
                let options = MenuRootSettings.fallbackOptions(fills: await Task.detached { ScriptCommand.fills(ScriptCommand.find()) }.value)
                if self?.state.options != options { self?.state.options = options }
            }
        }
    }

    // MARK: Where things stand

    override func writeParts() {
        let now = Look.shared.launcherLook == .hub
        if now != hub { hub = now; forget() }
        write(look) { lookCard(right) }
        write(more) { moreCard(right) }

        let fixed = kit.head + 1 + DrawnParts.side * 2 + 36, least = fixed + height(.rows), last = fixed + height(.fallbacks)
        let above = look.sheet.size.height + more.sheet.size.height + Self.gap * 2
        let tall = across ? max(bounds.height - Self.gap * 2, least, above + last) : least, rest = across ? tall - above : last
        if (tall, rest) != (self.tall, self.rest) { (self.tall, self.rest) = (tall, rest); launcher.stale = true; nothing.stale = true }
        write(launcher) { launcherCard(CGSize(width: left, height: tall)) }
        write(nothing) { nothingCard(CGSize(width: right, height: rest)) }
        writeHand()
    }

    override func stand() -> CGFloat {
        let gap = Self.gap, x = middle.x, beside = across ? x + left + gap : x
        func at(_ panel: DrawnPanel, _ x: CGFloat, _ y: CGFloat) { put(panel, CGRect(origin: CGPoint(x: x, y: y), size: panel.sheet.size)) }
        at(launcher, x, gap)
        at(look, beside, across ? gap : launcher.frame.maxY + gap)
        at(more, beside, look.frame.maxY + gap)
        at(nothing, beside, more.frame.maxY + gap)
        let under = [(launcher, kit.room(in: launcher.sheet.size)), (look, picture(0, right)), (look, picture(1, right)), (nothing, kit.room(in: nothing.sheet.size))]
        for (desk, (panel, rect)) in zip(desks, under) {
            put(desk, rect.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY))
            desk.ground = style.colors.well
        }
        return max(launcher.frame.maxY, nothing.frame.maxY) + gap
    }

    override func frame(of place: AppSection) -> CGRect? {
        switch place {
        case .launcherLook: look.frame.insetBy(dx: 0, dy: -Self.gap)
        case .menuExtras: more.frame.insetBy(dx: 0, dy: -Self.gap)
        default: nil
        }
    }

    /// One of Look's two pictures.
    private func picture(_ i: Int, _ width: CGFloat) -> CGRect {
        let each = ((width - DrawnParts.side * 2 - 16) / 2).rounded(.down)
        return CGRect(x: DrawnParts.side + CGFloat(i) * (each + 16), y: kit.head + 1 + DrawnParts.side, width: each, height: Self.thumb)
    }

    // MARK: Cards

    private func launcherCard(_ size: CGSize) -> Piece {
        let hub = hub, stage = kit.room(in: size)
        let face = face(.rows, width: faceWidth(stage.width))
        let reset = settings.root.isDefault() ? [] : [kit.button("Reset", kind: .ghost, label: "Reset the rows", tip: "Puts every row back in Pilot's order") { [settings] in settings.reset() }]
        return kit.headed(size, "eye", hub ? "Hyper+Space" : "Hyper+Space opens with", reset, holes: [DrawnSheet.round(stage, 9)]) { [style] sheet in
            sheet.ring(stage, 9, style.colors.line2)
            face.put(sheet, Self.centred(face.size, stage))
        }
    }

    private func nothingCard(_ size: CGSize) -> Piece {
        let stage = kit.room(in: size), picked = fallbacks, left = state.options.filter { !picked.contains($0.id) }
        let face = face(.fallbacks, width: min(stage.width - 40, 560))
        var tail = [kit.button("Add a fallback", kind: .ghost, symbol: "plus", tip: "Pick something else Hyper+Space can do when nothing on your Mac matches your words", enabled: !left.isEmpty, opens: { [weak self] panel, rect in
            let menu = NSMenu()
            for option in left { menu.addItem(DrawnMenuItem(option.title) { self?.save(picked + [option.id]) }) }
            menu.popUp(positioning: nil, at: CGPoint(x: rect.minX, y: rect.maxY + 4), in: panel)
        }) {}]
        if settings.fallbacks != nil { tail.append(kit.button("Reset", kind: .ghost, label: "Reset the fallbacks", tip: "Brings back Pilot's own four") { [settings] in settings.fallbacks = nil }) }
        return kit.headed(size, "magnifyingglass", "When nothing matches", tail, holes: [DrawnSheet.round(stage, 9)]) { [style] sheet in
            sheet.ring(stage, 9, style.colors.line2)
            face.put(sheet, Self.centred(face.size, stage))
        }
    }

    private static func centred(_ size: CGSize, _ rect: CGRect) -> CGPoint {
        CGPoint(x: (rect.midX - size.width / 2).rounded(), y: (rect.midY - size.height / 2).rounded())
    }

    // MARK: Look

    private func lookCard(_ width: CGFloat) -> Piece {
        let style = style, kit = kit, look = Look.shared, at = [picture(0, width), picture(1, width)]
        let names = LauncherLook.allCases.map { kit.text($0.label, $0 == look.launcherLook ? \.strong : \.body, $0 == look.launcherLook ? style.colors.text : style.colors.text2) }
        let foot = names.map(\.size.height).max() ?? 0, height = at[0].maxY + 10 + foot + 14
        return kit.headed(CGSize(width: width, height: height), "rectangle.and.text.magnifyingglass", "Look", info: LookPage.Info.launcherLook, holes: at.map { DrawnSheet.round($0, 8) }) { [style = skin().style, colors = style.colors] sheet in
            for (i, choice) in LauncherLook.allCases.enumerated() {
                let on = choice == look.launcherLook, box = at[i], name = names[i]
                let whole = CGRect(x: box.minX, y: box.minY, width: box.width, height: height - box.minY - 8)
                sheet.press(DrawnSpot(id: "look \(choice.rawValue)", label: choice.label, on: on, act: { look.launcherLook = choice; LauncherHome.shared.read() }, rect: whole)) {
                    Self.small(choice, in: box, style, sheet)
                    sheet.ring(box, 8, on ? colors.accent : colors.line2, on ? 2 : 1)
                    name.put(sheet, CGPoint(x: box.midX - name.size.width / 2, y: box.maxY + 10 + (foot - name.size.height) / 2))
                }
            }
        }
    }

    /// The look in small: its shape, its first row lit, no words.
    private static func small(_ look: LauncherLook, in box: CGRect, _ style: StyleTokens, _ sheet: DrawnSheet) {
        let colors = style.colors, hub = look == .hub, size = hub ? CGSize(width: 150, height: 92) : CGSize(width: 64, height: 98)
        let face = CGRect(origin: centred(size, box), size: size), radius: CGFloat = hub ? 6 : 5
        sheet.fill(face, radius, colors.panel)
        sheet.ring(face, radius, hub ? colors.line3 : colors.accentLine)
        func bar(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ paint: Paint) { sheet.fill(CGRect(x: face.minX + x, y: face.minY + y, width: width, height: 3.5), 1.75, paint) }
        func dot(_ x: CGFloat, _ y: CGFloat, _ side: CGFloat, _ paint: Paint) { sheet.fill(CGRect(x: face.minX + x, y: face.minY + y, width: side, height: side), side / 3, paint) }
        let line: CGFloat = hub ? 12 : 9.5, top: CGFloat = hub ? 21 : 20
        dot(hub ? 8 : 7, hub ? 6 : 7.5, hub ? 6 : 5, colors.accent)
        bar(hub ? 19 : 16, hub ? 7.5 : 8.5, hub ? 46 : 22, colors.text3)
        if hub { sheet.edge(face.minX, face.minY + 17, face.width) }
        sheet.fill(CGRect(x: face.minX + (hub ? 4 : 1), y: face.minY + top, width: face.width - (hub ? 8 : 2), height: line), hub ? 3 : 0, colors.raised)
        for (i, long) in (hub ? [40, 28, 52, 34, 43] : [30, 23, 33, 26, 36, 21, 28, 24]).enumerated() where top + CGFloat(i + 1) * line <= face.height {
            let y = top + CGFloat(i) * line + (line - 3.5) / 2
            dot(hub ? 8 : 7, y - 1, 5.5, i == 0 ? colors.text : colors.text2)
            bar(hub ? 20 : 17, y, CGFloat(long), i == 0 ? colors.text2 : colors.text3)
            if hub { bar(face.width - 20, y, 12, colors.line3) }
        }
    }

    // MARK: More rows

    /// What the launcher could list and does not: the rows taken off, and Pilot's extra ones.
    private var off: [MenuRoot.Row] {
        let root = settings.root
        return root.rows().filter { !root.isShown($0) } + MenuRoot.extraRows.filter { !root.extras.contains($0.id) }.map { .extra($0) }
    }
    private static func offTitle(_ row: MenuRoot.Row) -> String { isBrowser(row) ? "Browser \(row.title.lowercased())" : row.title }
    private static func isBrowser(_ row: MenuRoot.Row) -> Bool { row.extra.map { MenuRoot.browserExtras.contains($0.id) } == true }
    private static func info(_ row: MenuRoot.Row) -> String? { row.branch.flatMap { holds[$0] } ?? row.extra.flatMap { browser[$0.id] } }

    private func moreCard(_ width: CGFloat) -> Piece {
        let style = style, kit = kit, settings = settings, colors = style.colors, off = off, room = width - DrawnParts.side * 2, gap: CGFloat = 8, tall: CGFloat = 40
        let faces = off.map { row in
            (row, Piece.row([icon(row, kit), kit.text(Self.offTitle(row), \.body, colors.text)] + (Self.info(row).map { [kit.info($0)] } ?? []), gap: 8))
        }
        let plus = kit.symbol("plus", size: style.type.caption.size, weight: .medium, colors.text2)
        func least(_ face: Piece) -> CGFloat { min(room, face.size.width + 12 * 2 + 14 + plus.size.width) }
        var lines: [[(MenuRoot.Row, Piece)]] = [], used: CGFloat = 0
        for face in faces {
            if lines.isEmpty || used + gap + least(face.1) > room { lines.append([]); used = -gap }
            lines[lines.count - 1].append(face)
            used += gap + least(face.1)
        }
        let body: CGFloat = lines.isEmpty ? 24 : CGFloat(lines.count) * (tall + gap) - gap, top = kit.head + 1 + DrawnParts.side
        let none = kit.text("Every row is already in Hyper+Space.", \.body, colors.text3)
        return kit.headed(CGSize(width: width, height: top + body + DrawnParts.side), "plus.circle", "More rows", off.isEmpty ? [] : [kit.text("\(off.count)", \.mono, colors.text3)]) { [weak self] sheet in
            if lines.isEmpty { none.put(sheet, CGPoint(x: DrawnParts.side, y: top + (body - none.size.height) / 2)) }
            for (i, line) in lines.enumerated() {
                // What the line has over goes round to each of its tiles; a lone last one keeps its size.
                let over = room - line.reduce(-gap) { $0 + least($1.1) + gap }, each = line.count == 1 ? 0 : over / CGFloat(line.count)
                var x = DrawnParts.side
                for (row, face) in line {
                    let box = CGRect(x: x, y: top + CGFloat(i) * (tall + gap), width: least(face) + each, height: tall).integral
                    sheet.press(DrawnSpot(id: "add \(row.id)", label: "Add \(Self.offTitle(row))", tip: row.extra.map(Self.place) ?? "Shows this row before you type anything", act: { settings.root.show(row, true); self?.pick(row.id, .rows) }, rect: box)) {
                        sheet.fill(box, 8, Paint(colors.raised.rgb, colors.raised.alpha * 0.5))
                        sheet.hover(DrawnSheet.round(box, 8), colors.raised)
                        sheet.ring(box, 8, colors.line)
                        face.put(sheet, CGPoint(x: box.minX + 12, y: box.midY - face.size.height / 2))
                        plus.put(sheet, CGPoint(x: box.maxX - 12 - plus.size.width, y: box.midY - plus.size.height / 2))
                    }
                    x += least(face) + each + gap
                }
            }
        }
    }

    // MARK: The launcher

    /// The launcher's own look, whatever the window's; `root`, the face of Column's rows as it opens (ClassicRoot).
    private func skin(root: Bool = false) -> DrawnParts {
        let look = Look.shared, tokens = StyleTokens.of(look.style, theme: look.theme).scaled(StyleSurface.menu.scale)
        if hub { return DrawnParts(style: tokens, layerKeys: []) }
        guard root else { return DrawnParts(style: LineMenu.face(tokens), layerKeys: []) }
        let face = ClassicMenu.face(tokens)
        var type = face.type
        type.row = TypeRole(face: type.row.face, size: ClassicMenu.rootRow)
        return DrawnParts(style: face.retyped(type), layerKeys: [])
    }

    private struct Line { let id: String, title: String, icon: Piece, info: String?, dim: Bool, off: String }

    private func faceWidth(_ room: CGFloat) -> CGFloat { min(room - 36, hub ? MenuPanelSize.width : MenuPanelSize.lineRootWidth) }
    private var rowHeight: CGFloat { hub ? MenuPanelSize.instrumentRow : MenuPanelSize.lineRow }
    private var groups: [(title: String, key: String, rest: String?)] {
        let known = LauncherHome.shared.groups, read = !known.isEmpty
        return [("Favourites", "Favourites", nil), ("Suggestions", "Suggestions", nil), ("Apps", "apps", "and every other app"), ("Actions", "actions", "and every other action")].filter {
            // Until the list is read its lines keep their place, Favourites only where there are any.
            known[$0.1] != nil || !read && ($0.1 != "Favourites" || !FavouriteBook.shared.rows.isEmpty)
        }
    }

    /// How many lines Column's favourites take: as many as are saved until they are read.
    private var pinned: Int { LauncherHome.shared.favourites?.count ?? FavouriteBook.shared.rows.count }

    /// The room between Hub's groups and its Go to rows.
    private static let groupGap: CGFloat = 18

    /// How tall each face is, by its rows.
    private func height(_ list: LauncherList) -> CGFloat {
        let count = list == .rows ? settings.root.shownRows().count : fallbacks.count, rows = CGFloat(count) * rowHeight
        if list == .rows, !hub { return MenuPanelSize.lineRoot(rows: count + pinned, headings: pinned > 0 ? 2 : 1, room: .infinity).height }
        let bars = hub ? MenuPanelSize.hubSearch + MenuPanelSize.hubFoot : MenuPanelSize.lineSearch + 1 + MenuPanelSize.s(42)
        return bars + (list == .rows ? 6 + CGFloat(groups.count) * Self.groupRow + Self.groupGap + 39 : 6 + MenuPanelSize.instrumentHeading) + rows + 8
    }

    private func face(_ list: LauncherList, width: CGFloat) -> Piece {
        let menu = skin(), opening = list == .rows, rowMenu = opening ? skin(root: true) : menu, colors = menu.colors, hub = hub, radius = menu.style.radii.pop
        let height = height(list), tall = rowHeight, state = state[list]
        let search = search(menu, opening ? nil : "zigzag paper", width: width), foot = foot(menu, width: width)
        let lines = lines(list, rowMenu), gathered = hub && opening ? groups.map { group($0, menu, width: width) } : []
        let title = opening ? MenuGroups.Group.goTo.title(goTo: true) : MenuGroups.Group.askOrSearch.title(goTo: true), column = opening && !hub
        let heading = rowMenu.text(column ? title.lowercased() : title, \.caption, hub && opening ? colors.text2 : colors.text3, heading: true)
        // Each is on its Go to row too where it has one, which is moved and taken off there.
        let pinned = column ? pinned : 0, favourites = (pinned > 0 ? LauncherHome.shared.favourites ?? [] : []).enumerated().map { i, entry in
            (icon(entry, rowMenu), rowMenu.text(entry.title, \.row, colors.text), i < 9 ? rowMenu.text("⌘\(i + 1)", \.mono, colors.text3) : .space(0))
        }
        let rows = ordered(list).compactMap { id in lines.first { $0.id == id } }
        let carried = state.held, pick = state.picked ?? rows.first?.id
        return Piece(size: CGSize(width: width, height: height)) { [self] sheet, at in
            let box = CGRect(origin: at, size: CGSize(width: width, height: height))
            sheet.fill(box, radius, colors.panel)
            sheet.clipped(box, radius) {
                var y = at.y
                search.put(sheet, at)
                y += search.size.height
                if column {
                    y += 6
                    @MainActor func divide(_ heading: Piece) {
                        let tall = MenuPanelSize.classicRootHeading, lined = BarEdge.lined
                        heading.put(sheet, CGPoint(x: at.x + (lined ? 40 : 20), y: y + (tall - heading.size.height) / 2 + (lined ? 0 : ClassicMenu.headingDrop)))
                        if lined {
                            let mid = (y + tall / 2).rounded(), from = at.x + 48 + heading.size.width
                            sheet.fill(CGRect(x: at.x + 20, y: mid, width: 12, height: 1), 0, colors.line2)
                            sheet.fill(CGRect(x: from, y: mid, width: at.x + width - 20 - from, height: 1), 0, colors.line)
                        }
                        y += tall
                    }
                    if pinned > 0 {
                        divide(rowMenu.text("favourites", \.caption, colors.text3, heading: true))
                        for (i, (icon, name, number)) in favourites.enumerated() {
                            let mid = y + (CGFloat(i) + 0.5) * tall
                            for (piece, x) in [(icon, 36), (name, 68), (number, width - 20 - number.size.width)] { piece.put(sheet, CGPoint(x: at.x + x, y: mid - piece.size.height / 2)) }
                        }
                        y += CGFloat(pinned) * tall
                    }
                    divide(heading)
                } else {
                    y += 6
                    for line in gathered { line.put(sheet, CGPoint(x: at.x, y: y)); y += Self.groupRow }
                    if opening { y += Self.groupGap; sheet.edge(at.x, y, width); y += 1 }
                    let tall = opening ? 38 : MenuPanelSize.instrumentHeading
                    heading.put(sheet, CGPoint(x: at.x + 18, y: y + (tall - heading.size.height) / 2))
                    y += tall
                }
                first[list] = CGRect(x: at.x, y: y, width: width, height: tall)
                for (i, line) in rows.enumerated() {
                    let place = CGRect(x: at.x, y: y + CGFloat(i) * tall, width: width, height: tall)
                    if line.id == carried { sheet.fill(place.insetBy(dx: 8, dy: 2), 7, Paint(colors.raised.rgb, colors.raised.alpha * 0.4)) }
                    else { row(line, list, rowMenu, in: place, on: carried == nil && line.id == pick, picked: line.id == state.picked, alone: rows.count == 1, sheet) }
                }
                foot.put(sheet, CGPoint(x: at.x, y: box.maxY - foot.size.height))
            }
            sheet.ring(box, radius, hub ? colors.line2 : colors.accentLine, hub ? 1 : 2)
        }
    }

    private func search(_ menu: DrawnParts, _ typed: String?, width: CGFloat) -> Piece {
        let hub = hub, colors = menu.colors, tall = hub ? MenuPanelSize.hubSearch : MenuPanelSize.lineSearch + 1
        let words = menu.text(typed ?? (hub ? "Search apps, actions, windows…" : "Go…"), \.search, typed == nil ? colors.text3 : colors.text)
        let caret = Piece(size: CGSize(width: 2, height: 22)) { $0.fill(CGRect(origin: $1, size: CGSize(width: 2, height: 22)), 0, colors.accent) }
        let start = Piece.row([kit.mark(18, colors.text2, colors.accent), .row([words] + (typed == nil ? [] : [caret]), gap: 2)], gap: 12)
        let kinds = Piece.row([menu.text("All kinds", \.caption, colors.text2), menu.text("⇥", \.caption, colors.text3)], gap: 6)
            .boxed(side: 9, height: menu.style.points(26)) { $0.ring($1, menu.style.radii.control, colors.line2) }
        let end = hub && start.size.width + kinds.size.width + 48 < width ? kinds : .space(0)
        let line = Piece.ends(start, end, width: width - 36, height: tall - 1)
        return Piece(size: CGSize(width: width, height: tall)) { sheet, at in
            sheet.quietly { line.put(sheet, CGPoint(x: at.x + 18, y: at.y)) }
            sheet.edge(at.x, at.y + tall - 1, width)
        }
    }

    private func foot(_ menu: DrawnParts, width: CGFloat) -> Piece {
        let hub = hub, colors = menu.colors, tall = hub ? MenuPanelSize.hubFoot : MenuPanelSize.s(42)
        let place = Piece.row([kit.mark(13, colors.text3, colors.accent), menu.text("Pilot", \.caption, colors.text2)], gap: 6)
        let open = Piece.row([menu.text("Open", \.strong, colors.text), menu.key("↵")], gap: 8)
        let actions = Piece.row([menu.text("Actions", \.caption, colors.text2), .row([menu.key("⌘"), menu.key("K")], gap: 3)], gap: 8)
        let rule = Piece(size: CGSize(width: 1, height: 16)) { $0.fill(CGRect(origin: $1, size: CGSize(width: 1, height: 16)), 0, colors.line2) }
        let line = Piece.ends(place, .row(hub ? [open, rule, actions] : [open, actions], gap: 14), width: width - 32, height: tall)
        return Piece(size: CGSize(width: width, height: tall)) { sheet, at in
            sheet.edge(at.x, at.y, width)
            sheet.quietly { line.put(sheet, CGPoint(x: at.x + 16, y: at.y)) }
        }
    }

    /// One of Hub's groups on a line: its name, as many of its first rows as fit, and that there are more.
    private func group(_ group: (title: String, key: String, rest: String?), _ menu: DrawnParts, width: CGFloat) -> Piece {
        let colors = menu.colors, start: CGFloat = 18 + 96
        let name = menu.text(group.title, \.caption, colors.text3), rest = group.rest.map { menu.text($0, \.caption, colors.text3) }
        let room = width - 18 - start - (rest.map { $0.size.width + 16 } ?? 0)
        var items: [Piece] = [], used: CGFloat = 0
        for row in LauncherHome.shared.groups[group.key] ?? [] {
            let item = Piece.row([icon(row, menu), menu.text(row.title, \.body, colors.text)], gap: 7)
            guard used + item.size.width <= room else { break }
            used += item.size.width + 18
            items.append(item)
        }
        let list = Piece.row(items, gap: 18)
        return Piece(size: CGSize(width: width, height: Self.groupRow)) { sheet, at in
            @MainActor func put(_ piece: Piece, _ x: CGFloat) { piece.put(sheet, CGPoint(x: at.x + x, y: at.y + (Self.groupRow - piece.size.height) / 2)) }
            put(name, 18)
            put(list, start)
            if let rest, !items.isEmpty || width > 480 { put(rest, width - 18 - rest.size.width) }
        }
    }

    // MARK: Its rows

    /// A row: the dots to drag it by, its icon and name, and the minus that takes it off.
    private func row(_ line: Line, _ list: LauncherList, _ menu: DrawnParts, in place: CGRect, on: Bool, picked: Bool = false, alone: Bool, held: Bool = false, _ sheet: DrawnSheet) {
        let colors = menu.colors, hub = hub, box = hub ? place.insetBy(dx: 8, dy: 0) : place, radius = hub ? menu.style.radii.control : 0
        let paint = line.dim ? colors.text3 : colors.text
        func draw() {
            if on {
                sheet.fill(box, radius, colors.raised)
                if hub {
                    sheet.ring(box, radius, colors.line2)
                    sheet.fill(CGRect(x: box.minX + 4, y: box.midY - 7, width: 2, height: 14), 1, colors.accent)
                } else { sheet.fill(CGRect(x: box.minX, y: box.minY, width: 3, height: box.height), 0, colors.accent) }
                if picked { sheet.ring(box.insetBy(dx: 1, dy: 1), radius, colors.accent, 2) }
            } else if !held { sheet.hover(DrawnSheet.round(box, radius), Paint(colors.raised.rgb, colors.raised.alpha * 0.6)) }
            @MainActor func put(_ piece: Piece, _ x: CGFloat) { piece.put(sheet, CGPoint(x: x, y: place.midY - piece.size.height / 2)) }
            for column in 0..<2 { for row in 0..<3 {
                sheet.fill(CGRect(x: place.minX + 18 + CGFloat(column) * 5, y: place.midY - 6.25 + CGFloat(row) * 5, width: 2.5, height: 2.5), 1.25, colors.text3)
            } }
            put(line.icon, place.minX + 36)
            let name = menu.text(line.title, \.row, paint)
            put(name, place.minX + 68)
            if let info = line.info { put(menu.info(info), place.minX + 68 + name.size.width + 10) }
            let minus = menu.symbol("minus.circle", size: menu.type.icon.size, alone ? colors.line3 : colors.text2).boxed(width: 24, height: 24)
            let spot = DrawnSpot(id: "off \(line.id)", label: "Take \(line.title) off", tip: alone ? "The last one has to stay" : line.off, enabled: !alone, shrinks: true) { [weak self] in self?.takeOff(line.id, list) }
            put(held ? minus : minus.pressed(spot), place.maxX - 40)
        }
        if held { return sheet.quietly(draw) }
        sheet.press(DrawnSpot(id: "row \(line.id)", label: line.title, tip: "Drag to move it. Or click it, then press ↑ or ↓ to move it and ⌫ to take it off", on: picked,
                              act: { [weak self] in self?.pick(line.id, list) },
                              drag: DrawnDrag(began: { [weak self] in self?.lift(line.id, list, at: $0) }, moved: { [weak self] in self?.carry(to: $0) },
                                              ended: { [weak self] _ in self?.drop() }, cancelled: { [weak self] in self?.state.letGo() }),
                              actions: [("Move up", { [weak self] in self?.move(line.id, list, by: -1) }), ("Move down", { [weak self] in self?.move(line.id, list, by: 1) })],
                              rect: box), draw)
    }

    private func lines(_ list: LauncherList, _ menu: DrawnParts) -> [Line] {
        switch list {
        case .rows:
            let root = settings.root, offered = Set(settings.offered.shownRows().map(\.id))
            return root.shownRows().map { row in
                Line(id: row.id, title: row.title, icon: icon(row, menu), info: Self.info(row), dim: !offered.contains(row.id),
                     off: Self.isBrowser(row) ? "Take it off. Search then leaves out its pages too" : row.branch == nil ? "Take it off" : "Take it off. You can still find it by typing its name")
            }
        case .fallbacks:
            let links = QuicklinkBook.shared.links
            return fallbacks.map { id in
                // A quicklink or script since removed keeps its id, quiet, until it is taken off.
                let title = state.options.first { $0.id == id }?.title
                let row = MenuFallbacks.templates([id], links: links, among: []).first
                return Line(id: id, title: title ?? id, icon: row.map { icon($0, menu) } ?? menu.icon("terminal", menu.colors.text2).boxed(width: 22, height: 22), info: nil, dim: title == nil, off: "Take it off")
            }
        }
    }

    /// A row's icon as the launcher draws it; an action's is the page's own, its entry being the main app's to make.
    private func icon(_ row: MenuRoot.Row, _ menu: DrawnParts) -> Piece {
        switch row {
        case .branch(let branch): return icon(MenuEntry(title: branch.title, target: .branch(branch)), menu)
        case .extra(let extra):
            if case .action = extra.target { return menu.icon(extra.symbol, menu.colors.text2).boxed(width: 22, height: 22) }
            return icon(MenuEntry(title: extra.title, target: extra.target), menu)
        }
    }

    private func icon(_ row: MenuEntry, _ menu: DrawnParts) -> Piece {
        if case .icon(let image, _)? = InstrumentRowIcon.art(row) {
            return Piece(size: CGSize(width: 22, height: 22)) { $0.image(image, CGRect(x: $1.x + 1, y: $1.y + 1, width: 20, height: 20)) }
        }
        return menu.icon(InstrumentRowIcon.glyph(row) ?? "bolt", menu.colors.text2).boxed(width: 22, height: 22)
    }

    // MARK: Moving and taking off

    private var fallbacks: [String] { settings.fallbacks ?? MenuFallbacks.builtIn.map(\.id) }
    private func save(_ list: [String]) { settings.fallbacks = list }

    private func ids(_ list: LauncherList) -> [String] { list == .rows ? settings.root.shownRows().map(\.id) : fallbacks }
    /// The ids as they show: the one in hand where it would land.
    private func ordered(_ list: LauncherList) -> [String] {
        guard let held = state[list].held else { return ids(list) }
        var others = ids(list).filter { $0 != held }
        others.insert(held, at: min(state[list].to, others.count))
        return others
    }

    private func pick(_ id: String, _ list: LauncherList) {
        state.pick(id, list)
        takeKeys()
    }

    /// Puts `id` at `index` of what the list shows.
    private func place(_ id: String, _ list: LauncherList, at index: Int) {
        state.pick(id, list)
        var others = ids(list).filter { $0 != id }
        let index = min(max(index, 0), others.count)
        guard ids(list).firstIndex(of: id) != index else { return }
        if list == .fallbacks { others.insert(id, at: index); return save(others) }
        // The rows taken off keep their places between the ones that show.
        let all = settings.root.rows(), rest = all.filter { $0.id != id }
        guard let row = all.first(where: { $0.id == id }) else { return }
        let at = others.indices.contains(index) ? rest.firstIndex { $0.id == others[index] } : rest.lastIndex { $0.id == others.last }.map { $0 + 1 }
        settings.root.move(row, to: at ?? 0)
    }

    private func move(_ id: String, _ list: LauncherList, by step: Int) {
        guard let at = ids(list).firstIndex(of: id), ids(list).indices.contains(at + step) else { return }
        place(id, list, at: at + step)
    }

    private func takeOff(_ id: String, _ list: LauncherList) {
        let all = ids(list)
        // The last one stays, as its minus says: with no fallback, Pilot's own would come back unasked.
        guard let at = all.firstIndex(of: id), all.count > 1 else { return }
        if state[list].picked == id { state.pick(all.indices.contains(at + 1) ? all[at + 1] : at > 0 ? all[at - 1] : nil, list) }
        if list == .fallbacks { return save(all.filter { $0 != id }) }
        if let row = settings.root.rows().first(where: { $0.id == id }) { settings.root.show(row, false) }
    }

    /// An arrow that is still down made the pick: its repeats move nothing.
    private var picking = false

    override func take(_ event: NSEvent) -> Bool {
        let arrow = [125, 126].contains(event.keyCode)
        if !event.isARepeat { picking = false }
        // A picked row that has gone since is none.
        guard let picked = state.picked, ids(picked.list).contains(picked.id) else {
            // The first row looks as the launcher opens, not picked: an arrow picks it, with the ring, and the next press moves it.
            guard arrow, let first = ids(.rows).first else { return false }
            if !event.isARepeat { picking = true; state.pick(first, .rows) }
            return true
        }
        if picking && arrow { return true }
        // A held Delete takes off one row, and no key moves a list while one of its rows is in hand.
        let takesOff = [51, 117].contains(event.keyCode)
        if takesOff && event.isARepeat || state.held != nil && (takesOff || arrow) { return true }
        switch event.keyCode {
        case 126: move(picked.id, picked.list, by: -1)
        case 125: move(picked.id, picked.list, by: 1)
        case 51, 117: takeOff(picked.id, picked.list)
        case 53: state.pick(nil, picked.list)
        default: return false
        }
        return true
    }

    // MARK: The row in hand

    private func panel(_ list: LauncherList) -> DrawnPanel { list == .rows ? launcher : nothing }

    private func lift(_ id: String, _ list: LauncherList, at point: CGPoint) {
        guard let first = first[list], let at = ids(list).firstIndex(of: id) else { return }
        grip = panel(list).convert(point, from: nil).y - first.minY - CGFloat(at) * first.height
        pick(id, list)
        (state[list].to, state[list].held) = (at, id)
        carry(to: point)
    }

    private func carry(to point: CGPoint) {
        guard let (list, _) = state.held, let first = first[list] else { return }
        if let event = NSApp.currentEvent { page.autoscroll(with: event) }
        let count = ids(list).count, panel = panel(list)
        let y = min(max(panel.convert(point, from: nil).y - grip, first.minY - first.height / 2), first.minY + (CGFloat(count) - 0.5) * first.height)
        let to = max(min(Int(((y - first.minY) / first.height).rounded()), count - 1), 0)
        if to != state[list].to { state[list].to = to }
        hand.frame = CGRect(x: panel.frame.minX + first.minX, y: panel.frame.minY + y, width: first.width, height: first.height)
    }

    private func drop() {
        guard let (list, id) = state.held else { return }
        state.letGo()
        // One taken off elsewhere meanwhile stays off.
        guard ids(list).contains(id) else { return }
        place(id, list, at: state[list].to)
    }

    private func writeHand() {
        write(hand) {
            guard let held = state.held, let first = first[held.list] else { return .space(0) }
            let menu = skin(root: held.list == .rows), size = first.size
            guard let line = lines(held.list, menu).first(where: { $0.id == held.id }) else { return .space(0) }
            return Piece(size: size) { [self] sheet, at in
                let box = CGRect(origin: at, size: size).insetBy(dx: 4, dy: 0)
                sheet.fill(box, menu.style.radii.control, menu.colors.panel)
                sheet.fill(box, menu.style.radii.control, menu.colors.raised)
                sheet.ring(box, menu.style.radii.control, menu.colors.accentLine)
                row(line, held.list, menu, in: CGRect(origin: at, size: size), on: false, alone: false, held: true, sheet)
            }
        }
        hand.isHidden = state.held == nil
    }

    // MARK: Words

    /// What a branch holds, for its ⓘ: only the ones whose names don't say it (Sven's Q3).
    static let holds: [MenuBranch: String] = [
        .learn: "Shows your keybindings, so you can look one up or run it.",
        .trigger: "Captures, emoji, the colour picker, clipboard, stickers and GIFs, translate, reminders, snippets, notes and AI.",
        .clean: "Cleans caches and leftovers with Mole, and shows them to you first. Disk usage is here too.",
    ]

    private static let browser = [
        "bookmarks": "Lists the bookmarks of " + BrowserBookmarks.browsers.map(\.name).formatted(.list(type: .and))
            + ", by browser. Search finds them too. Pilot reads them when the menu opens, and only with Full Disk Access.",
        "history": "Lists the pages you visited in those browsers, newest first. A search shows up to 3 of them, after everything else, or first when nothing else matches. Type hist and your words to search only these pages. Pilot reads them only then, and never saves or logs them.",
    ]

    /// Where an extra row lives today, or what it runs.
    private static func place(_ extra: MenuRoot.Extra) -> String {
        switch extra.target {
        case .branch(let b): b.parent.map { "You can also find it in \($0.title)" } ?? "You can also find it by typing its name"
        case .searchFiles: "Opens the Files view"
        case .openPage(let place): "Opens Pilot's \(place.page.title) page"
        default: "Runs \(extra.title) right away"
        }
    }
}
