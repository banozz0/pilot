import AppKit
import PilotCore

/// What each capture key does, on the wallpaper in small (a DrawnDesk under the card): the Captures page's pictures.
@MainActor
struct CaptureScenes {
    enum Scene: CaseIterable { case area, window, full, tool, record, pause, talk, thumbnail, editor, copied }

    let kit: DrawnParts
    private var colors: StyleColors { kit.colors }
    /// On the dimmed wallpaper, light in every theme.
    private static let light = Paint(0xF8F8F2), night: UInt32 = 0x0D0E14

    /// A picture's own 222 × 150, in the middle of its box.
    private struct Place {
        let sheet: DrawnSheet, box: CGRect, k: CGFloat
        init(_ sheet: DrawnSheet, _ box: CGRect, wide: CGFloat = 222, tall: CGFloat = 150) {
            (self.sheet, self.box, self.k) = (sheet, box, min(box.width / wide, box.height / tall))
            (x, y) = (box.midX - wide * k / 2, box.midY - tall * k / 2)
        }
        let x: CGFloat, y: CGFloat
        func at(_ px: CGFloat, _ py: CGFloat) -> CGPoint { CGPoint(x: x + px * k, y: y + py * k) }
        func rect(_ px: CGFloat, _ py: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect { CGRect(origin: at(px, py), size: CGSize(width: width * k, height: height * k)) }
    }

    func draw(_ scene: Scene, _ sheet: DrawnSheet, _ box: CGRect) {
        let p = Place(sheet, box)
        switch scene {
        case .area:
            dim(p, but: p.rect(58, 38, 110, 72))
            handled(p, p.rect(58, 38, 110, 72))
        case .window:
            sheet.fill(box, 0, Paint(Self.night, 0.42))
            window(p, 26, 26, 104, 72)
            window(p, 96, 48, 98, 74, picked: true)
        case .full:
            sheet.ring(box.insetBy(dx: 7, dy: 7), 4, Self.light, 2)
        case .tool:
            sheet.fill(box, 0, Paint(Self.night, 0.3))
            let strip = p.rect(25, 98, 172, 34)
            face(sheet, strip, 10 * p.k)
            sheet.fill(p.rect(30, 103, 26, 24), 6 * p.k, colors.line2)
            for (i, name) in ["rectangle.dashed", "macwindow", "rectangle.inset.filled", "arrow.up.and.down.text.horizontal", "record.circle", "mic.and.signal.meter"].enumerated() {
                symbol(p, name, 43 + CGFloat(i) * 27.2, 115, 11.5, colors.text)
            }
        case .record:
            dim(p, but: p.rect(34, 24, 154, 88))
            sheet.ring(p.rect(34, 24, 154, 88), 0, colors.accent, 1.6)
            face(sheet, p.rect(74, 120, 74, 21), 10.5 * p.k)
            sheet.fill(p.rect(84, 126.5, 8, 8), 4 * p.k, colors.accent)
            words(p, "0:12", 10.5, 98, 130.5)
            sheet.fill(p.rect(130, 127, 7, 7), 1.5 * p.k, colors.text2)
        case .pause:
            sheet.fill(box, 0, Paint(Self.night, 0.42))
            face(sheet, p.rect(62, 56, 98, 36), 18 * p.k)
            for x in [82.0, 89] { sheet.fill(p.rect(x, 66, 4, 16), 2 * p.k, colors.accent) }
            words(p, "0:12", 14, 106, 74)
        case .talk:
            window(p, 40, 28, 142, 86, lines: 4)
            loop(p, p.rect(66, 44, 88, 42))
            face(sheet, p.rect(146, 92, 62, 22), 11 * p.k)
            for (i, height) in [4.0, 9, 14, 7, 11, 5, 12, 8, 4].enumerated() { sheet.fill(p.rect(157 + CGFloat(i) * 4.7, 103 - height / 2, 2, height), p.k, colors.text) }
        case .thumbnail: break
        case .editor:
            let p = Place(sheet, box, wide: 264, tall: 124), frame = p.rect(32, 10, 200, 104), shot = p.rect(33, 31, 198, 77)
            face(sheet, frame, 7 * p.k)
            lights(p, 41, 20)
            for (i, name) in ["cursorarrow", "pencil", "rectangle.dashed", "scribble", "photo"].enumerated() { symbol(p, name, 128 + CGFloat(i) * 20, 20.5, 9, i == 1 ? colors.accent : colors.text2) }
            sheet.clipped(shot) { wallpaper(sheet, shot) }
            loop(p, p.rect(92, 52, 78, 34))
        case .copied:
            let mark = kit.symbol("checkmark.circle", size: 17, colors.accent), text = kit.text("Copied", \.strong, colors.text)
            let row = Piece.row([mark, text], gap: 8).boxed(side: 13, height: 42) { face($0, $1, 12) }
            row.boxed(width: box.width, height: box.height).put(sheet, box.origin)
        }
    }

    /// Where a thumbnail can go in a picture of the screen: its corners and the middle, the picked one bigger.
    static func spot(_ place: CaptureSettings.ThumbnailPlace, picked: Bool, in box: CGRect) -> CGRect {
        let size = picked ? CGSize(width: 58, height: 38) : CGSize(width: 46, height: 30), room = box.insetBy(dx: 10, dy: 10)
        let left = [.topLeft, .bottomLeft].contains(place), top = [.topLeft, .topRight].contains(place)
        guard place != .middle else { return CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height) }
        return CGRect(x: left ? room.minX : room.maxX - size.width, y: top ? room.minY : room.maxY - size.height, width: size.width, height: size.height)
    }
    func thumbnail(_ sheet: DrawnSheet, _ rect: CGRect, picked: Bool, on: Bool) {
        guard picked else {
            sheet.fill(rect, 4, Paint(Self.night, 0.35))
            sheet.line(DrawnSheet.round(rect.insetBy(dx: 0.6, dy: 0.6), 4).copy(dashingWithPhase: 0, lengths: [4, 3]), Paint(Self.light.rgb, 0.63), 1.2)
            return sheet.hover(DrawnSheet.round(rect, 4), Paint(0xFFFFFF, 0.16))
        }
        sheet.clipped(rect, 4) { wallpaper(sheet, rect) }
        sheet.ring(rect, 4, on ? colors.accent : Self.light, 2)
    }

    // MARK: Parts

    /// A window or a strip: solid in every theme, glass too.
    private func face(_ sheet: DrawnSheet, _ rect: CGRect, _ radius: CGFloat) {
        sheet.fill(rect, radius, Paint(colors.canvas.rgb))
        sheet.fill(rect, radius, colors.panel)
        sheet.ring(rect, radius, colors.line3)
    }
    private func wallpaper(_ sheet: DrawnSheet, _ box: CGRect) {
        guard let desk = DockDesk.shared.small else { return sheet.fill(box, 0, colors.well) }
        sheet.image(desk, MarkupRenderer.cover(desk.size, box))
    }
    private func lights(_ p: Place, _ x: CGFloat, _ y: CGFloat) { for i in 0..<3 { p.sheet.fill(p.rect(x + CGFloat(i) * 7, y - 2, 4, 4), 2 * p.k, colors.text3) } }
    private func window(_ p: Place, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, picked: Bool = false, lines: Int = 3) {
        let rect = p.rect(x, y, width, height)
        face(p.sheet, rect, 5 * p.k)
        if picked { p.sheet.ring(rect, 5 * p.k, colors.accent, 2) }
        lights(p, x + 6, y + 7.2)
        p.sheet.fill(p.rect(x + 1, y + 13.5, width - 2, 1), 0, colors.line)
        for (i, share) in [0.7, 0.86, 0.5, 0.62].prefix(lines).enumerated() { p.sheet.fill(p.rect(x + 9, y + 23 + CGFloat(i) * 9, (width - 18) * share, 3), 1.5 * p.k, colors.text3) }
    }
    private func dim(_ p: Place, but hole: CGRect) { p.sheet.fill(CGPath(rect: p.box, transform: nil).subtracting(CGPath(rect: hole, transform: nil)), Paint(Self.night, 0.5)) }
    private func handled(_ p: Place, _ rect: CGRect) {
        p.sheet.ring(rect, 0, Self.light, 1.2)
        for x in [rect.minX, rect.midX, rect.maxX] {
            for y in [rect.minY, rect.midY, rect.maxY] where x != rect.midX || y != rect.midY { p.sheet.fill(CGRect(x: x - 2.6, y: y - 2.6, width: 5.2, height: 5.2), 2.6, Self.light) }
        }
    }
    private func symbol(_ p: Place, _ name: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ paint: Paint) {
        // To the half point: each size is kept as its own picture.
        let piece = kit.symbol(name, size: (size * p.k * 2).rounded() / 2, paint), middle = p.at(x, y)
        piece.put(p.sheet, CGPoint(x: middle.x - piece.size.width / 2, y: middle.y - piece.size.height / 2))
    }
    private func words(_ p: Place, _ text: String, _ size: CGFloat, _ x: CGFloat, _ y: CGFloat) {
        var face = kit.type.mono
        face.size = size * p.k
        let piece = kit.plain(text, face, colors.text), at = p.at(x, y)
        piece.put(p.sheet, CGPoint(x: at.x, y: at.y - piece.size.height / 2))
    }
    /// A loop drawn by hand round `rect`, its end past its start.
    private func loop(_ p: Place, _ rect: CGRect) {
        let path = CGMutablePath()
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y) }
        path.move(to: at(0.16, 0.14))
        path.addCurve(to: at(0.05, 0.8), control1: at(-0.06, 0.28), control2: at(-0.1, 0.62))
        path.addCurve(to: at(0.87, 0.72), control1: at(0.2, 1.06), control2: at(0.7, 1))
        path.addCurve(to: at(0.55, 0.03), control1: at(1.05, 0.44), control2: at(0.86, 0.08))
        path.addCurve(to: at(0, 0.34), control1: at(0.3, -0.02), control2: at(0.08, 0.1))
        p.sheet.line(path, colors.accent, 3)
    }
}
