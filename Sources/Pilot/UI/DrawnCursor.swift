import AppKit
import PilotCore
import SwiftUI

/// Desktop › Cursor, drawn: the desktop to try it on, and its two cards beside it or under it.
struct DrawnCursorHost: NSViewRepresentable {
    @Environment(Engine.self) private var engine
    @Environment(AppWindowModel.self) private var model
    @Environment(\.style) private var style
    @Environment(\.pageShown) private var shown
    @Environment(\.blockLanding) private var landing
    @Environment(\.lookPreviewStill) private var still
    let look: Look, cursors: CursorSets, effects: CursorEffects
    let state: CursorPageState
    let ringed: String?

    func makeNSView(context: Context) -> DrawnCursorView {
        DrawnCursorView(engine: engine, model: model, look: look, cursors: cursors, effects: effects, state: state, style: style)
    }
    func updateNSView(_ view: DrawnCursorView, context: Context) {
        (view.style, view.shown, view.landing, view.ringed) = (style, shown, landing, ringed)
        view.still(still)
    }
}

final class DrawnCursorView: DrawnPageView {
    private let look: Look, cursors: CursorSets, effects: CursorEffects, state: CursorPageState
    private let notice = DrawnPanel("Cursor"), stage = DrawnPanel("Try it"), paper = DrawnPanel("Drag me.txt"), sample = DrawnPanel(nil)
    private let drawing = DrawnPanel("Pilot draws the cursor"), around = DrawnPanel("Effects")
    private let desk = DrawnDesk(radius: 0), spotlight = DrawnDesk(radius: 9), area = CursorTryArea()
    /// Effect colour's well, a view of its own: its colour panel stays with it while the card is written again.
    private lazy var well = NSHostingView(rootView: EffectWell(look: look, effects: effects))

    /// The setting a search result landed on: its card comes in sight, and one of the effects wears the ring.
    var ringed: String? {
        didSet {
            guard ringed != oldValue else { return }
            redo(around)
            guard let ringed, ringed.hasPrefix("look.cursor") else { return }
            let card = SmallTool.cursorEffects.settings.contains(ringed) ? around : drawing
            Task { card.scrollToVisible(card.bounds) }
        }
    }

    private struct Shape: Equatable {
        var x: CGFloat = 0, column: CGFloat = 0, across = true, left: CGFloat = 0, right: CGFloat = 0, notice = false
        var stage: CGFloat = 0, drawing: CGFloat = 0
    }
    private var shape = Shape()
    private var wellAt: CGRect?, spotAt = CGRect.zero
    /// The desktop's pictures are this many times the drawing's size.
    private var k: CGFloat { min(1, shape.left / 970, deskRect.height / 1000) }

    private static let gap: CGFloat = 18, side = DrawnParts.side, cards: CGFloat = 448

    init(engine: Engine, model: AppWindowModel, look: Look, cursors: CursorSets, effects: CursorEffects, state: CursorPageState, style: StyleTokens) {
        (self.look, self.cursors, self.effects, self.state) = (look, cursors, effects, state)
        super.init(engine: engine, model: model, style: style)
        page.addSubview(desk)
        page.addSubview(spotlight)
        add(notice, stage, drawing, around, to: page)
        add(paper, sample, to: area)
        page.addSubview(area)
        area.owner = self
        desk.layer?.cornerRadius = style.radii.card
        desk.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
    }

    override var hasBar: Bool { false }
    override var part: String { "cursor" }
    func still(_ image: NSImage?) { (desk.still, spotlight.still) = (image, image) }

    override func attend() {
        guard shown, window != nil else { return }
        AfterCommit.observe(repeats: false) { [weak self] in self.map { $0.state.sharpen($0.cursors.shape) } }
    }

    // MARK: What is drawn

    private var drawn: Bool { cursors.drawn || state.offered != nil }
    private var set: CursorSetID { state.offered ?? cursors.shape }
    private var size: CursorSize { cursors.size.fits(set) ? cursors.size : .large }
    private var effect: CursorEffectColours { .of(look.themeID, colour: effects.colour, resolved: look.packAppearance) }
    private func palette(_ set: CursorSetID, _ colours: CursorColours) -> [String: String] {
        state.samples.palette(set, colours, theme: look.themeID, custom: cursors.custom(set), resolved: look.packAppearance)
    }
    /// The arrow as it is now, macOS's own while Pilot draws none.
    private var arrow: CursorPreview.Picture? {
        drawn ? state.samples.picture(set, "arrow", palette: palette(set, cursors.colours), side: side(size.scale(set))) : CursorPreview.macOS["arrow"]
    }
    /// The pixels a picture `scale` times its size wants, no more than the small art has until the big is read.
    private func side(_ scale: CGFloat) -> Int { state.sharp.contains(set) ? Int(64 * scale) : 64 }

    private func turn(_ on: Bool) {
        if on && !cursors.drawn && CursorSets.accessibilityColoursOn { state.offered = cursors.shape; return }
        state.offered = nil
        cursors.drawn = on
    }

    private func pick(_ shape: CursorSetID) {
        if cursors.drawn && shape != cursors.shape && CursorSets.accessibilityColoursOn {
            state.offered = shape
        } else {
            state.offered = nil
            cursors.shape = shape
        }
        state.sharpen(shape)
    }

    // MARK: Where things stand

    override func writeParts() {
        let gap = Self.gap, (x, column) = middle, across = column >= 900
        var now = shape
        (now.x, now.column, now.across) = (x, column, across)
        (now.left, now.right) = across ? (column - gap - Self.cards, Self.cards) : (column, column)
        now.notice = state.offered != nil
        if now != shape { shape = now; forget() }
        if now.notice { write(notice) { offer(column) } }
        write(around) { effectsCard(shape.right) }
        let top = gap + (now.notice ? notice.sheet.size.height + gap : 0), least = drawingLeast
        let tall = across ? max(least + gap + around.sheet.size.height, bounds.height - top - gap, 560) : 480
        (now.stage, now.drawing) = (tall, across ? min(tall - gap - around.sheet.size.height, least + 90) : least)
        if now != shape { shape = now; for panel in [stage, drawing, sample, paper] { panel.stale = true } }
        write(stage) { stageCard(CGSize(width: shape.left, height: shape.stage)) }
        write(drawing) { drawingCard(CGSize(width: shape.right, height: shape.drawing)) }
        write(sample) { sampleCursor() }
        write(paper) { file() }
    }

    override func stand() -> CGFloat {
        let gap = Self.gap, x = shape.x
        func at(_ panel: DrawnPanel, _ x: CGFloat, _ y: CGFloat) -> CGFloat {
            put(panel, CGRect(origin: CGPoint(x: x, y: y), size: panel.sheet.size))
            return panel.frame.maxY + gap
        }
        notice.isHidden = !shape.notice
        let top = shape.notice ? at(notice, x, gap) : gap, under = at(stage, x, top), right = shape.across ? x + shape.left + gap : x
        let end = at(around, right, at(drawing, right, shape.across ? top : under))
        put(desk, deskRect.offsetBy(dx: stage.frame.minX, dy: stage.frame.minY))
        put(area, desk.frame)
        put(spotlight, spotAt.offsetBy(dx: around.frame.minX, dy: around.frame.minY))
        (desk.ground, spotlight.ground) = (style.colors.well, style.colors.well)
        put(sample, CGRect(origin: CGPoint(x: 230 * k, y: deskRect.height - 640 * k), size: sample.sheet.size))
        standFile()
        if let wellAt {
            if well.superview == nil { page.addSubview(well) }
            put(well, wellAt.offsetBy(dx: around.frame.minX, dy: around.frame.minY))
        }
        well.isHidden = wellAt == nil
        return max(under, end)
    }

    override func frame(of place: AppSection) -> CGRect? { place == .cursorEffects ? around.frame.insetBy(dx: 0, dy: -Self.gap) : nil }

    // MARK: The desktop

    private var deskRect: CGRect { CGRect(x: 1, y: kit.head + 1, width: max(0, shape.left - 2), height: max(0, shape.stage - kit.head - 2)) }
    private var notes: CGRect { CGRect(x: 64 * k, y: 64 * k, width: 580 * k, height: 236 * k) }
    private var export: CGRect { CGRect(x: deskRect.width - (64 + 490) * k, y: deskRect.height - (130 + 290) * k, width: 490 * k, height: 290 * k) }

    private func stageCard(_ size: CGSize) -> Piece {
        let kit = kit, colors = style.colors, hole = deskRect, radius = style.radii.card, k = k, notes = notes, export = export, room = size.width - 180
        let path = CGMutablePath()
        path.move(to: CGPoint(x: hole.minX, y: hole.minY))
        path.addLine(to: CGPoint(x: hole.maxX, y: hole.minY))
        path.addArc(tangent1End: CGPoint(x: hole.maxX, y: hole.maxY), tangent2End: CGPoint(x: hole.minX, y: hole.maxY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: hole.minX, y: hole.maxY), tangent2End: CGPoint(x: hole.minX, y: hole.minY), radius: radius)
        path.closeSubpath()
        // The last apply's line, the one place a failed apply shows; a long one goes on its info mark.
        let status: [Piece] = cursors.status.map { line in
            let whole = kit.text(line, \.caption, colors.text2)
            return whole.size.width <= room ? [whole] : [kit.text("Part of the cursor did not change", \.caption, colors.problem), kit.info(line)]
        } ?? []
        let called = drawn ? "\(set.title) cursor, \(self.size.title.lowercased())" : "macOS's own cursor"
        var texts: [CGRect] = [], links: [CGRect] = []
        let card = kit.headed(size, "cursorarrow", "Try it", status, holes: [path]) { [style] sheet in
            sheet.quietly {
                @MainActor func words(_ text: String, _ role: KeyPath<StyleTypography, TypeRole>, _ points: CGFloat, _ rgb: UInt32) -> Piece {
                    var face = style.type[keyPath: role]
                    face.size = points * k
                    return kit.plain(text, face, Paint(rgb))
                }
                @MainActor func window(_ at: CGRect, _ title: String, _ ground: UInt32, bar: UInt32, line: UInt32, ink: UInt32) {
                    let box = at.offsetBy(dx: hole.minX, dy: hole.minY), head = CGRect(x: box.minX, y: box.minY, width: box.width, height: 38 * k)
                    sheet.clipped(box, 11 * k) {
                        sheet.fill(box, 0, Paint(ground))
                        sheet.fill(head, 0, Paint(bar))
                        sheet.fill(CGRect(x: box.minX, y: head.maxY - 1, width: box.width, height: 1), 0, Paint(line))
                    }
                    sheet.ring(box, 11 * k, Paint(0x000000, 0.3))
                    for (i, light) in [UInt32(0xFF5F57), 0xFEBC2E, 0x28C840].enumerated() {
                        sheet.fill(CGRect(x: box.minX + (13 + 20 * CGFloat(i)) * k, y: head.midY - 6 * k, width: 12 * k, height: 12 * k), 6 * k, Paint(light))
                    }
                    let name = words(title, \.strong, 13, ink)
                    name.put(sheet, CGPoint(x: box.midX - name.size.width / 2, y: head.midY - name.size.height / 2))
                }
                @MainActor func link(_ piece: Piece, _ at: CGPoint, _ rgb: UInt32) {
                    piece.put(sheet, at)
                    sheet.fill(CGRect(x: at.x, y: at.y + piece.size.height + 1, width: piece.size.width, height: 1), 0, Paint(rgb))
                    links.append(CGRect(origin: at, size: piece.size).insetBy(dx: -3, dy: -4))
                }
                window(notes, "Notes", 0xFFFFFF, bar: 0xEEF0F4, line: 0xD9DCE4, ink: 0x22232B)
                var at = CGPoint(x: hole.minX + notes.minX + 40 * k, y: hole.minY + notes.minY + 72 * k)
                let day = words("Saturday", \.strong, 27, 0x22232B), line = words("Coffee with Sam at four. The new site is up: ", \.body, 17, 0x22232B)
                day.put(sheet, at)
                texts.append(CGRect(x: at.x - 6, y: at.y, width: notes.width - 68 * k, height: notes.height - 90 * k))
                at.y += day.size.height + 20 * k
                line.put(sheet, at)
                link(words("pilot.banozz.dev", \.body, 17, 0x5B3FB0), CGPoint(x: at.x + line.size.width, y: at.y), 0x5B3FB0)

                window(export, "Export", 0x1B1C24, bar: 0x23242E, line: 0x34353F, ink: 0xF8F8F2)
                let (left, wide) = (hole.minX + export.minX + 40 * k, export.width - 80 * k)
                var y = hole.minY + export.minY + 116 * k
                let light = Paint(0xF8F8F2), busy = words("Exporting…", \.body, 17, 0xF8F8F2), wheel = CGPoint(x: left + 12 * k, y: y + busy.size.height / 2)
                for (from, to, alpha) in [(0.0, 2 * Double.pi, 0.18), (-Double.pi / 2, 0, 1)] {
                    let arc = CGMutablePath()
                    arc.addArc(center: wheel, radius: 10 * k, startAngle: from, endAngle: to, clockwise: false)
                    sheet.line(arc, Paint(light.rgb, alpha), 2 * k)
                }
                busy.put(sheet, CGPoint(x: left + 38 * k, y: y))
                y += busy.size.height + 20 * k
                sheet.fill(CGRect(x: left, y: y, width: wide, height: 6 * k), 3 * k, Paint(light.rgb, 0.14))
                sheet.fill(CGRect(x: left, y: y, width: wide * 0.58, height: 6 * k), 3 * k, light)
                y += 24 * k
                link(words("Show in Finder", \.body, 15, 0xF8F8F2), CGPoint(x: left, y: y), 0xF8F8F2)
                let cancel = words("Cancel", \.strong, 14, 0xF8F8F2), button = CGRect(x: left + wide - cancel.size.width - 24 * k, y: y - 5 * k, width: cancel.size.width + 24 * k, height: 30 * k)
                sheet.ring(button, 6 * k, Paint(0x616372))
                cancel.put(sheet, CGPoint(x: button.midX - cancel.size.width / 2, y: button.midY - cancel.size.height / 2))
            }
            sheet.said.append((called, hole, false))
        }
        return Piece(size: size) { [area] sheet, at in
            card.put(sheet, at)
            area.texts = texts.map { $0.offsetBy(dx: -hole.minX, dy: -hole.minY) }
            area.links = links.map { $0.offsetBy(dx: -hole.minX, dy: -hole.minY) }
        }
    }

    /// The cursor at the end of its trail; away while the real one is on the desktop.
    private func sampleCursor() -> Piece {
        let size = CGSize(width: 590 * k, height: 200 * max(k, 0.5)), scale = drawn ? self.size.scale(set) : 1
        let image = CursorPreview.image(arrow, scale: scale, pixelated: drawn && set == .classic, trail: effects.trail, ring: effects.ring, ripple: effects.ripple,
                                        effect: effect, size: size, still: false)
        return Piece(size: size) { sheet, at in image.map { sheet.image($0, CGRect(origin: at, size: size)) } }
    }

    private func file() -> Piece {
        let k = k, page = CGRect(x: 20 * k, y: 2, width: 50 * k, height: 64 * k), fold = 16 * k
        var face = style.type.strong
        face.size = 14 * max(k, 0.8)
        let name = kit.plain("Drag me.txt", face, Paint(0xFFFFFF)), width = max(90 * k, name.size.width + 8)
        return Piece(size: CGSize(width: width, height: page.maxY + 8 + name.size.height)) { sheet, at in
            let page = page.offsetBy(dx: at.x + width / 2 - page.midX, dy: at.y), path = CGMutablePath(), turned = CGMutablePath()
            path.addLines(between: [CGPoint(x: page.minX, y: page.minY), CGPoint(x: page.maxX - fold, y: page.minY), CGPoint(x: page.maxX, y: page.minY + fold), CGPoint(x: page.maxX, y: page.maxY), CGPoint(x: page.minX, y: page.maxY)])
            path.closeSubpath()
            sheet.fill(path, Paint(0xFFFFFF))
            turned.addLines(between: [CGPoint(x: page.maxX - fold, y: page.minY), CGPoint(x: page.maxX - fold, y: page.minY + fold), CGPoint(x: page.maxX, y: page.minY + fold)])
            turned.closeSubpath()
            sheet.fill(turned, Paint(0xC9C9D2))
            for i in 0..<4 { sheet.fill(CGRect(x: page.minX + 9 * k, y: page.minY + (27 + 8 * CGFloat(i)) * k, width: (i == 3 ? 20 : 32) * k, height: 2 * k), 1, Paint(0xB4B5C0)) }
            name.put(sheet, CGPoint(x: at.x + (width - name.size.width) / 2, y: page.maxY + 8))
        }
    }

    /// Where the file was dropped, from where it first stands.
    private var dropped = CGSize.zero
    private var fileHome: CGPoint { CGPoint(x: 130 * k, y: deskRect.height - 190 * k - paper.sheet.size.height) }
    private func standFile() {
        let size = paper.sheet.size, home = CGPoint(x: fileHome.x + dropped.width, y: fileHome.y + dropped.height)
        put(paper, CGRect(origin: CGPoint(x: min(max(0, home.x), max(0, deskRect.width - size.width)), y: min(max(0, home.y), max(0, deskRect.height - size.height))), size: size))
        area.file = paper.frame
    }
    func drag(_ by: CGSize) {
        dropped = CGSize(width: dropped.width + by.width, height: dropped.height + by.height)
        standFile()
    }
    /// Let go: it is where it shows, not where the mouse went past an edge.
    func letGo() { dropped = CGSize(width: paper.frame.minX - fileHome.x, height: paper.frame.minY - fileHome.y) }
    func pointer(inside: Bool) { sample.isHidden = inside }

    // MARK: The cards

    /// Accessibility's pointer colours are on: Reset Colors first, or the set shows only in the front window.
    private func offer(_ width: CGFloat) -> Piece {
        let style = style, kit = kit, state = state, cursors = cursors, shape = set, room = width - Self.side * 2
        let words = kit.text("Your pointer has its own colours in macOS, so \(shape.title) would only show in the front window. Press Reset Colors in Pointer settings first.", \.body, style.colors.text, width: room)
        let buttons = Piece.row([
            kit.button("Open Pointer settings", kind: .primary) { NSWorkspace.shared.open(CursorSets.pointerSettings) },
            kit.button("Use it anyway") { state.offered = nil; cursors.set = shape },
            kit.button("Cancel", kind: .ghost) { state.offered = nil },
        ], gap: 8)
        return kit.surface(Piece.column([words, buttons], gap: 12).inset(Self.side, top: 16, bottom: 16, width: width), depth: style.depth.card, fill: style.colors.panel, radius: style.radii.card)
    }

    /// One of a few to pick, its name under its picture.
    private func tile(_ name: String, _ on: Bool, _ size: CGSize, ground: Paint, enabled: Bool = true, tip: String? = nil, label: String, picture: @escaping (DrawnSheet, CGRect) -> Void, act: @escaping () -> Void) -> Piece {
        let colors = style.colors, radius = style.radii.card, words = kit.text(name, on ? \.strong : \.caption, on ? colors.text : colors.text2)
        return Piece(size: CGSize(width: size.width, height: size.height + 24)) { sheet, at in
            let box = CGRect(origin: at, size: size)
            sheet.clipped(box, radius) { sheet.fill(box, 0, ground); picture(sheet, box) }
            sheet.ring(box, radius, on ? colors.accent : colors.line2, on ? 2 : 1)
            words.put(sheet, CGPoint(x: box.midX - words.size.width / 2, y: box.maxY + 6))
        }
        .pressed(DrawnSpot(label: label, tip: tip, on: on, enabled: enabled, shrinks: true, act: act))
    }

    private func put(_ image: NSImage?, _ sheet: DrawnSheet, _ centre: CGPoint) {
        guard let image else { return }
        sheet.image(image, CGRect(x: centre.x - image.size.width / 2, y: centre.y - image.size.height / 2, width: image.size.width, height: image.size.height))
    }

    private func title(_ text: String) -> Piece { kit.text(text, \.strong, style.colors.text) }

    private var drawingLeast: CGFloat { kit.head + 1 + 14 + (Self.shapeTall * 2 + 10) + 14 + (26 + Self.sizeTall + 24) + 12 + (26 + Self.colourTall + 24) + 14 }
    private static let shapeTall: CGFloat = 120, sizeTall: CGFloat = 86, colourTall: CGFloat = 58, trailTall: CGFloat = 70, haloTall: CGFloat = 76

    private func drawingCard(_ size: CGSize) -> Piece {
        let style = style, kit = kit, colors = style.colors, state = state, cursors = cursors, samples = state.samples, now = set, on = drawn
        let room = size.width - Self.side * 2, free = cursors.drawn && !cursors.working, night = Paint(CursorPage.darkGround)
        let toggle = kit.toggle("Pilot draws the cursor", on: on, enabled: !cursors.working,
                                tip: "Pilot draws every cursor in the shape, size and colours you pick below. Turn this off to get the macOS cursor back. If part of Pilot's cursor stays, restart your Mac.") { [weak self] in self?.turn(!on) }
        let half = ((room - 10) / 2).rounded(.down), quarter = ((room - 30) / 4).rounded(.down)
        let shapes = CursorSetID.shapes.map { shape in
            let arts = ["arrow", "pointing-hand"].map { samples.art(shape, $0, palette: palette(shape, cursors.colours), scale: shape == .classic ? 1 : 1.15, side: 64) }
            let picked = shape == now, name = kit.text(shape.title, picked ? \.strong : \.caption, picked ? colors.text : colors.text2)
            return Piece(size: CGSize(width: half, height: Self.shapeTall)) { [weak self] sheet, at in
                let box = CGRect(origin: at, size: CGSize(width: half, height: Self.shapeTall)), top = CGRect(x: at.x, y: at.y, width: half, height: Self.shapeTall - 34)
                sheet.clipped(box, style.radii.card) {
                    sheet.fill(CGRect(x: top.minX, y: top.minY, width: half / 2, height: top.height), 0, Paint(CursorPage.lightGround))
                    sheet.fill(CGRect(x: top.midX, y: top.minY, width: half / 2, height: top.height), 0, night)
                }
                for (i, image) in (arts + arts).enumerated() { self?.put(image, sheet, CGPoint(x: top.minX + half * (0.14 + 0.24 * CGFloat(i)), y: top.midY)) }
                sheet.ring(box, style.radii.card, picked ? colors.accent : colors.line2, picked ? 2 : 1)
                name.put(sheet, CGPoint(x: box.midX - name.size.width / 2, y: top.maxY + (34 - name.size.height) / 2))
            }.pressed(DrawnSpot(label: "\(shape.title) shape", on: picked, enabled: free, shrinks: true, act: { [weak self] in self?.pick(shape) }))
        }
        let current = palette(now, cursors.colours)
        let sizes = CursorSize.allCases.filter { $0.fits(now) }.map { size in
            let scale = size.scale(now), image = samples.art(now, "arrow", palette: current, scale: scale, side: side(scale))
            return tile(size.title, size == self.size, CGSize(width: quarter, height: Self.sizeTall), ground: night, enabled: free,
                        tip: "Small is the normal macOS size. Medium is one and a half times as big, Large twice and Huge two and a half times.", label: "\(size.title) size",
                        // The arrow stands in its canvas's top left.
                        picture: { [weak self] sheet, box in self?.put(image, sheet, CGPoint(x: box.midX + 5 * scale, y: box.midY + 3 * scale)) }) { cursors.size = size }
        }
        let colours = CursorColours.allCases.map { colours in
            let image = samples.art(now, "arrow", palette: palette(now, colours), scale: now == .classic ? 2 : 1.7, side: now == .classic ? side(2) : 64)
            return tile(colours == .custom ? "Custom…" : colours.title, cursors.colours == colours, CGSize(width: half, height: Self.colourTall), ground: night, enabled: free && !look.themePressing,
                        label: "\(colours.title) colours", picture: { [weak self] sheet, box in self?.put(image, sheet, CGPoint(x: box.midX + 8, y: box.midY + 5)) }) {
                cursors.colours = colours
                if colours == .custom { state.customising = true }
            }
        }
        let parts = [Piece.column([.row(Array(shapes.prefix(2)), gap: 10), .row(Array(shapes.dropFirst(2)), gap: 10)], gap: 10),
                     .column([title("Size"), .row(sizes, gap: 10)], gap: 8), .column([title("Colours"), .row(colours, gap: 10)], gap: 8)]
        let top = kit.head + 15, over = max(0, size.height - top - 14 - parts.reduce(0) { $0 + $1.size.height }) / 2
        return kit.headed(size, "hand.point.up.left", "Pilot draws the cursor", [toggle]) { sheet in
            @MainActor func body() {
                var y = top
                for part in parts { part.put(sheet, CGPoint(x: Self.side, y: y.rounded())); y += part.size.height + over }
            }
            if free { body() } else { sheet.faded(0.45, CGRect(x: 0, y: top, width: size.width, height: size.height - top), body) }
        }
    }

    private func effectsCard(_ width: CGFloat) -> Piece {
        let style = style, kit = kit, colors = style.colors, effects = effects, engine = engine, effect = effect, room = width - Self.side * 2
        let quarter = ((room - 30) / 4).rounded(.down), third = ((room - 20) / 3).rounded(.down)
        // The pictures keep the cursor small, whatever its Size is.
        let arrow = drawn ? state.samples.picture(set, "arrow", palette: palette(set, cursors.colours), side: 64) : CursorPreview.macOS["arrow"]
        func art(_ width: CGFloat, _ height: CGFloat, trail: CursorTrail = .off, ring: Bool = false, ripple: Bool = false) -> NSImage? {
            CursorPreview.image(arrow, scale: 0.8, trail: trail, ring: ring, ripple: ripple, effect: effect, size: CGSize(width: width, height: height), still: trail == .off)
        }
        let trails = CursorTrail.allCases.map { trail in
            let image = art(quarter, Self.trailTall, trail: trail)
            return tile(trail.title, effects.trail == trail, CGSize(width: quarter, height: Self.trailTall), ground: colors.sunken,
                        tip: "A fading line follows the pointer while it moves. It stays off while Reduce motion is on.", label: trail == .off ? "No trail" : "\(trail.title) trail",
                        picture: { [weak self] sheet, box in self?.put(image, sheet, CGPoint(x: box.midX, y: box.midY)) }) { effects.trail = trail }
        }
        let halos: [(name: String, key: String, tip: String, on: Bool, image: NSImage?, flip: () -> Void)] = [
            ("Ring", "look.cursorRing", "A ring stays around the pointer and squeezes when you click. It hides when the pointer hasn't moved for 3 seconds.", effects.ring,
             art(third, Self.haloTall, ring: true), { effects.ring.toggle() }),
            ("Click ripple", "look.cursorRipple", "A ring spreads out from each click. A right click uses the theme's second colour.", effects.ripple,
             art(third, Self.haloTall, ripple: true), { effects.ripple.toggle() }),
            ("Spotlight", "look.cursorSpotlight", "Dims the screen around the pointer while you hold its key.", effects.spotlight, art(third, Self.haloTall), { effects.spotlight.toggle() }),
        ]
        let trailRow = Piece.column([title("Trail"), .row(trails, gap: 10)], gap: 8), under = title("Around the cursor")
        let top = kit.head + 15, second = top + trailRow.size.height + 12, pictures = second + under.size.height + 8, rows = pictures + Self.haloTall + 30 + 12, tall: CGFloat = 46
        let spot = CGRect(x: Self.side + (third + 10) * 2, y: pictures, width: third, height: Self.haloTall)
        spotAt = spot

        let custom = effects.colour != .theme, theme = ColourChoicePicker.effectTheme(look.themeID, resolved: look.packAppearance)
        let segments = kit.segments([false, true].map { to in
            (to ? "Custom" : "Theme", custom == to, { if let new = ColourChoicePicker.selecting(to, choice: effects.colour, theme: theme) { effects.colour = new } })
        })
        let well = CGSize(width: 44, height: 24), colour = Piece.ends(title("Effect colour"), .row((custom ? [.space(well.width, well.height)] : []) + [segments], gap: 10), width: room, height: tall)
        wellAt = custom ? CGRect(x: width - Self.side - segments.size.width - 10 - well.width, y: rows + (tall - well.height) / 2, width: well.width, height: well.height) : nil

        var key: [Piece] = []
        if let bound = engine.binds.store.trigger(for: CursorEffects.spotlightID)?.label { key.append(kit.keys(bound)) } else {
            if let refused = engine.binds.store.refusal(for: CursorEffects.spotlightID) { key.append(kit.text(BindKey.taken(refused, engine: engine), \.caption, colors.text3)) }
            key.append(kit.small("Set key", symbol: "plus", tip: "Pick a key for it", label: "Set a key", act: { AppWindowController.shared.open(AppPlace(.binds), editBind: CursorEffects.spotlightID) }))
        }
        let keyRow = Piece.ends(title("Spotlight key"), .row(key, gap: 8), width: room, height: tall), ringed = ringed
        let size = CGSize(width: width, height: rows + tall * 2 + 1)
        return kit.headed(size, "sparkles", "Effects", holes: [DrawnSheet.round(spot, style.radii.card)]) { [weak self] sheet in
            @MainActor func landed(_ key: String, _ box: CGRect) {
                guard ringed == key else { return }
                sheet.fill(box.insetBy(dx: -8, dy: -4), style.radii.control + 2, colors.accentSoft)
                sheet.ring(box.insetBy(dx: -8, dy: -4), style.radii.control + 2, colors.accent, 2)
            }
            landed("look.cursorTrail", CGRect(x: Self.side, y: top, width: room, height: trailRow.size.height))
            trailRow.put(sheet, CGPoint(x: Self.side, y: top))
            under.put(sheet, CGPoint(x: Self.side, y: second))
            for (i, halo) in halos.enumerated() {
                let box = CGRect(x: Self.side + (third + 10) * CGFloat(i), y: pictures, width: third, height: Self.haloTall)
                landed(halo.key, CGRect(x: box.minX, y: box.maxY + 6, width: third, height: 22))
                if i < 2 { sheet.fill(box, style.radii.card, colors.sunken) } else {
                    let dark = CGMutablePath()
                    dark.addPath(DrawnSheet.round(box, style.radii.card))
                    sheet.fill(dark.subtracting(CGPath(ellipseIn: CGRect(x: box.midX - 30, y: box.midY - 30, width: 60, height: 60), transform: nil)), Paint(0x000000, 0.55))
                }
                self?.put(halo.image, sheet, CGPoint(x: box.midX, y: box.midY))
                sheet.ring(box, style.radii.card, colors.line2)
                Piece.ends(kit.text(halo.name, \.strong, colors.text, width: third - 30), kit.toggle(halo.name, on: halo.on, tip: halo.tip, flip: halo.flip), width: third, height: 22)
                    .put(sheet, CGPoint(x: box.minX, y: box.maxY + 6))
            }
            sheet.edge(0, rows, width)
            landed("look.cursorEffectColour", CGRect(x: Self.side, y: rows + 6, width: room, height: tall - 12))
            colour.put(sheet, CGPoint(x: Self.side, y: rows + 1))
            sheet.rule(0, rows + tall, width)
            keyRow.put(sheet, CGPoint(x: Self.side, y: rows + tall + 1))
        }
    }
}

/// Effect colour's well (ColourChoicePicker).
private struct EffectWell: View {
    let look: Look, effects: CursorEffects
    var body: some View {
        if case .custom(let rgb) = effects.colour { CursorWell(name: "Effect colour", rgb: rgb) { effects.colour = .custom($0) } }
    }
}

/// The desktop's own pointer: an I-beam on its words, a hand on its links, an open one on the file, which can be dragged.
final class CursorTryArea: NSView {
    weak var owner: DrawnCursorView?
    var texts: [CGRect] = [] { didSet { window?.invalidateCursorRects(for: self) } }
    var links: [CGRect] = []
    var file = CGRect.zero { didSet { if file != oldValue { window?.invalidateCursorRects(for: self) } } }
    private var dragging = false

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingAreas.isEmpty else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { owner?.pointer(inside: true) }
    override func mouseExited(with event: NSEvent) { owner?.pointer(inside: false) }

    override func resetCursorRects() {
        addCursorRect(file, cursor: .openHand)
        for link in links { addCursorRect(link, cursor: .pointingHand) }
        // A link's own rect lies over its words.
        for text in texts { for part in links.reduce([text], { parts, link in parts.flatMap { Self.without(link, $0) } }) { addCursorRect(part, cursor: .iBeam) } }
    }
    private static func without(_ hole: CGRect, _ rect: CGRect) -> [CGRect] {
        guard rect.intersects(hole) else { return [rect] }
        return [CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: hole.minY - rect.minY), CGRect(x: rect.minX, y: hole.maxY, width: rect.width, height: rect.maxY - hole.maxY),
                CGRect(x: rect.minX, y: hole.minY, width: hole.minX - rect.minX, height: hole.height), CGRect(x: hole.maxX, y: hole.minY, width: rect.maxX - hole.maxX, height: hole.height)]
            .filter { $0.width > 0 && $0.height > 0 }
    }

    override func mouseDown(with event: NSEvent) {
        dragging = file.contains(convert(event.locationInWindow, from: nil))
        if dragging { NSCursor.closedHand.push() }
    }
    override func mouseDragged(with event: NSEvent) { if dragging { owner?.drag(CGSize(width: event.deltaX, height: event.deltaY)) } }
    override func mouseUp(with event: NSEvent) { letGo() }
    /// The page may go away under the drag.
    override func viewDidHide() { super.viewDidHide(); letGo() }
    override func viewWillMove(toWindow window: NSWindow?) { super.viewWillMove(toWindow: window); if window == nil { letGo() } }
    private func letGo() {
        guard dragging else { return }
        NSCursor.pop()
        dragging = false
        owner?.letGo()
    }
}
