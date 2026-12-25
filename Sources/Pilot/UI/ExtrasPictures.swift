import PilotCore
import SwiftUI

/// The clock of the Extras pictures: `content` at 0 seconds, and while `on` a moving copy over it, at the seconds since it
/// came on. The still one stays underneath, so a picture fades back rather than jumps. Nothing ticks with Reduce motion on,
/// on a page kept hidden (a card pressed leaves its page under the pointer) or in a window nobody can see.
struct Played<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.pageShown) private var shown
    @Environment(AppWindowModel.self) private var model: AppWindowModel?
    let on: Bool
    @ViewBuilder let content: (Double) -> Content

    var body: some View {
        let runs = on && !still && shown && model?.onScreen != false
        ZStack {
            content(0)
            if runs { Ticking(content: content).transition(.opacity) }
        }
        .animation(Kit.change, value: runs)
    }

    private struct Ticking: View {
        @State private var start = Date.now
        let content: (Double) -> Content
        var body: some View {
            TimelineView(.animation(minimumInterval: 1 / 60)) { content(max(0, $0.date.timeIntervalSince(start))) }
        }
    }
}

/// A tool's picture, which plays while pointed at. Its own view so the card and the page's head share one.
struct PlayedPicture: View {
    let tool: SmallTool
    let on: Bool
    let over: Bool

    var body: some View { Played(on: over) { ToolPicture(tool: tool, lit: on || $0 > 0, t: $0) } }
}

/// Shake to dim's picture in time: dimmed at rest, a shake brings the windows back, the next dims them again, for ever.
struct ShakePlay {
    /// Where the pointer is between its two sides, -1 to 1, and how far the dimming has come.
    var swing = 0.0, dim = 1.0

    /// The pause before a shake and after one, and how long the dimming takes.
    private static let before = 0.5, after = 1.2, fade = 0.18
    static func loop(_ within: Double) -> Double { 2 * (before + within + after) }

    /// `swings` turns within `within` seconds, as the user set them.
    init(at t: Double, swings: Int, within: Double) {
        let half = Self.loop(within) / 2, turn = Int(t / half) % 2, u = t.truncatingRemainder(dividingBy: half) - Self.before
        if (0..<within).contains(u) { swing = sin(.pi * Double(swings) * u / within) }
        let done = ToolPen.ease(u, within, within + Self.fade)
        dim = turn == 0 ? 1 - done : done
    }
}

/// The pointer, its tip at the rect's corner; 10 by 15 at size 1.
struct PointerShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.addLines([(0, 0), (0, 13), (3.4, 10), (5.6, 15), (7.6, 14.1), (5.4, 9.2), (10, 9.2)].map { CGPoint(x: $0.0, y: $0.1) })
        p.closeSubpath()
        return p.applying(.init(scaleX: rect.width / 10, y: rect.height / 15)).offsetBy(dx: rect.minX, dy: rect.minY)
    }
}

/// What one of Pilot's small tools does, in small: the theme's colours while the tool is on or its picture plays, grey
/// while it is off. `t` is the second it is drawn at; 0 is how it stands still. One Canvas on a 160 by 72 desk.
struct ToolPicture: View {
    @Environment(\.ink) private var ink
    let tool: SmallTool
    var lit = true
    var t = 0.0

    static let size = CGSize(width: 160, height: 72)

    var body: some View {
        Canvas { context, size in
            var context = context
            context.scaleBy(x: size.width / Self.size.width, y: size.height / Self.size.height)
            ToolPen(c: context, ink: ink, lit: lit).draw(tool, t)
        }
        .aspectRatio(Self.size, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// The pen the pictures share: a desk, a window with its lines, words, a pointer.
@MainActor struct ToolPen {
    var c: GraphicsContext
    let ink: Ink
    let lit: Bool

    var accent: Color { lit ? ink.accent : ink.muted }

    /// 0 before `a`, 1 after `b`, eased between.
    nonisolated static func ease(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let x = min(1, max(0, (t - a) / (b - a)))
        return x * x * (3 - 2 * x)
    }

    private func ease(_ t: Double, _ a: Double, _ b: Double) -> Double { Self.ease(t, a, b) }
    private func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double = 0) -> Path {
        Path(roundedRect: CGRect(x: x, y: y, width: max(0, w), height: h), cornerRadius: r, style: .continuous)
    }
    private func ring(_ x: Double, _ y: Double, _ r: Double) -> Path { Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)) }
    private func fill(_ path: Path, _ colour: Color, _ opacity: Double = 1) { c.fill(path, with: .color(colour.opacity(opacity))) }
    private func stroke(_ path: Path, _ colour: Color, _ width: Double = 1, _ opacity: Double = 1) {
        c.stroke(path, with: .color(colour.opacity(opacity)), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
    private func pointer(_ x: Double, _ y: Double) {
        let path = PointerShape().path(in: CGRect(x: x, y: y, width: 10, height: 15))
        stroke(path, .black, 1.8); fill(path, .white)
    }
    private func window(_ x: Double, _ y: Double, _ w: Double, _ h: Double, lines: Int = 0, edge: Color? = nil) {
        let path = box(x, y, w, h, 4)
        fill(path, ink.selected)
        for i in 0..<lines { fill(box(x + 6, y + 8 + 7 * Double(i), (w - 12) * [0.9, 0.66, 0.8, 0.45][i % 4], 2.4, 1.2), ink.line3) }
        stroke(path, edge ?? ink.line3, edge == nil ? 0.8 : 1.5)
    }
    /// Words as bars, wrapped at `width`.
    private func words(_ x: Double, _ y: Double, _ width: Double, _ words: [Double], step: Double = 9) -> [CGRect] {
        var at = CGPoint(x: x, y: y)
        return words.map { w in
            if at.x + w > x + width { at = CGPoint(x: x, y: at.y + step) }
            defer { at.x += w + 4 }
            return CGRect(x: at.x, y: at.y, width: w, height: 3)
        }
    }

    func draw(_ tool: SmallTool, _ t: Double) {
        fill(box(0, 0, 160, 72), ink.well)
        if lit {
            c.fill(box(0, 0, 160, 72), with: .radialGradient(Gradient(colors: [ink.accent.opacity(0.16), .clear]), center: CGPoint(x: 80, y: 80),
                                                             startRadius: 0, endRadius: 100))
        }
        switch tool {
        case .shakeToDim: shake(t)
        case .cursorEffects: cursor(t)
        case .rings: rings(t)
        case .dictation: dictation(t)
        case .readAloud: read(t)
        case .canvas: canvas(t)
        case .terminalDrop: terminal(t)
        case .diskImages: disk(t)
        case .keepAwake: awake(t)
        case .zoomBox: zoom(t)
        case .keyboardLock: lock(t)
        case .desktopWidgets: widgets(t)
        case .webApps: webApp(t)
        case .folderDesigns: folders(t)
        case .bitwarden: login(t)
        case .lazygit: branches(t)
        }
    }

    /// Two windows behind blur and darken; the one in front stays as it is.
    private func shake(_ t: Double) {
        let play = ShakePlay(at: t, swings: ShakeDetector.defaultSwings, within: ShakeDetector.defaultWithin)
        c.drawLayer { layer in
            if play.dim > 0 { layer.addFilter(.blur(radius: 1.6 * play.dim)) }
            var back = self
            back.c = layer
            back.window(8, 9, 62, 46, lines: 5)
            back.window(96, 14, 56, 48, lines: 5)
        }
        fill(box(0, 0, 160, 72), .black, 0.45 * play.dim)
        window(47, 19, 66, 44, lines: 5, edge: accent)
        pointer(76 + 15 * play.swing, 36)
    }

    /// A comet and a ring follow the pointer; each lap it clicks once.
    private func cursor(_ t: Double) {
        func at(_ t: Double) -> CGPoint {
            let a = t * 2 * .pi / 3.2
            return CGPoint(x: 84 + 50 * sin(a), y: 34 + 17 * sin(2 * a + 0.5))
        }
        for i in stride(from: 26, to: 0, by: -1) {
            let far = Double(i) / 26, back = t - far * 0.62
            var step = Path()
            step.move(to: at(back)); step.addLine(to: at(back + 0.62 / 26))
            c.stroke(step, with: .color(accent.opacity(0.7 * (1 - far))), lineWidth: 1 + 6 * (1 - far))
        }
        let tip = at(t), click = (t + 2.2).truncatingRemainder(dividingBy: 3.2)
        stroke(ring(tip.x, tip.y, 11 - 3 * ease(click, 0, 0.1) * (1 - ease(click, 0.1, 0.3))), accent, 1.6)
        if t > 0, click < 0.7 {
            let spot = at(t - click)
            stroke(ring(spot.x, spot.y, 8 + 22 * ease(click, 0, 0.7)), accent, 2, 1 - click / 0.7)
        }
        pointer(tip.x, tip.y)
    }

    /// The pointer flicks from the middle to one wedge after another.
    private func rings(_ t: Double) {
        let picks = [1, 4, 6], beat = 1.0
        let n = Int(t / beat), u = t - Double(n) * beat
        // Out at a wedge, back to the middle, out to the next.
        let out = max(1 - ease(u, 0.35, 0.55), ease(u, 0.75, 0.95)), aim = picks[(n + (u > 0.6 ? 1 : 0)) % picks.count]
        func way(_ p: Int, _ r: Double) -> CGPoint {
            let a = Double(p) * .pi / 4 - .pi / 2
            return CGPoint(x: 80 + r * cos(a), y: 36 + r * sin(a))
        }
        for p in 0..<8 {
            let on = p == aim && out > 0.4, middle = Double(p) * 45 - 90
            var arc = Path()
            arc.addArc(center: CGPoint(x: 80, y: 36), radius: 21.5, startAngle: .degrees(middle - 20.5), endAngle: .degrees(middle + 20.5), clockwise: false)
            c.stroke(arc, with: .color(on ? accent : ink.selected), style: StrokeStyle(lineWidth: 18))
            let dot = way(p, 22)
            fill(ring(dot.x, dot.y, 2.4), on ? ink.onAccent : ink.muted)
        }
        let tip = way(aim, 20 * out)
        pointer(tip.x, tip.y)
    }

    /// Words land in the window as the wave under it moves.
    private func dictation(_ t: Double) {
        let u = t.truncatingRemainder(dividingBy: 4)
        window(26, 7, 108, 38)
        let all = words(34, 16, 92, [16, 9, 20, 13, 18, 11, 22, 8, 15])
        let said = u < 0.6 ? 6 : min(all.count, Int((u - 0.8) / 2.6 * Double(all.count + 1)))
        for word in all.prefix(max(0, said)) { fill(Path(roundedRect: word, cornerRadius: 1.5), ink.text2) }
        let caret = said > 0 ? CGPoint(x: all[said - 1].maxX + 3, y: all[said - 1].minY) : CGPoint(x: 34, y: 16)
        fill(box(caret.x, caret.y - 2.5, 1.4, 8, 0.7), accent)
        fill(box(48, 50, 64, 16, 8), .black, 0.85)
        for i in 0..<13 {
            let k = Double(i), h = 2.5 + 8 * abs(sin(k * 1.7 + t * 5) * cos(k * 0.6 - t * 3))
            fill(box(56 + k * 3.8, 58 - h / 2, 2, h, 1), lit ? ink.accent : .white, lit ? 1 : 0.55)
        }
    }

    /// The word being read is marked, and the speaker sends out waves.
    private func read(_ t: Double) {
        window(14, 9, 92, 54)
        let all = words(23, 18, 76, [18, 10, 24, 12, 9, 26, 15, 20, 11, 16, 22, 14]), now = (5 + Int(t * 3.4)) % all.count
        for (i, word) in all.enumerated() {
            if i == now { fill(Path(roundedRect: word.insetBy(dx: -2.5, dy: -2.5), cornerRadius: 3), accent, 0.3) }
            fill(Path(roundedRect: word, cornerRadius: 1.5), i == now ? accent : ink.muted, i == now ? 1 : 0.6)
        }
        fill(ring(122, 36, 3.4), accent)
        for i in 0..<3 {
            var arc = Path()
            arc.addArc(center: CGPoint(x: 120, y: 36), radius: 9 + 7 * Double(i), startAngle: .degrees(-42), endAngle: .degrees(42), clockwise: false)
            stroke(arc, accent, 2.2, 0.9 - 0.25 * Double(i) - (t == 0 ? 0 : 0.3 * (1 + sin(Double(i) * 1.3 - t * 7)) / 2))
        }
    }

    /// A sketch drawn stroke by stroke on a dotted page.
    private func canvas(_ t: Double) {
        var dots = Path()
        for x in 0..<16 { for y in 0..<7 { dots.addEllipse(in: CGRect(x: 4.6 + Double(x) * 10, y: 5.6 + Double(y) * 10, width: 0.9, height: 0.9)) } }
        fill(dots, ink.muted, 0.6)
        var arrow = Path(), wave = Path()
        arrow.move(to: CGPoint(x: 68, y: 26)); arrow.addQuadCurve(to: CGPoint(x: 98, y: 32), control: CGPoint(x: 84, y: 16))
        arrow.addLine(to: CGPoint(x: 90, y: 31)); arrow.move(to: CGPoint(x: 98, y: 32)); arrow.addLine(to: CGPoint(x: 96, y: 24))
        wave.move(to: CGPoint(x: 28, y: 56))
        for i in 0..<4 { let x = 28 + Double(i) * 14; wave.addQuadCurve(to: CGPoint(x: x + 14, y: 56), control: CGPoint(x: x + 7, y: i % 2 == 0 ? 47 : 65)) }
        let strokes = [(box(22, 14, 44, 26, 6), accent), (arrow, ink.text2), (Path(ellipseIn: CGRect(x: 100, y: 24, width: 42, height: 32)), accent), (wave, accent)]
        // Whole at first, then wiped and drawn again.
        let u = t.truncatingRemainder(dividingBy: 4.4), fresh = u > 0.9
        for (i, (path, colour)) in strokes.enumerated() {
            let from = 1 + 0.65 * Double(i), part = fresh ? ease(u, from, from + 0.6) : 1
            guard part > 0 else { continue }
            let drawn = path.trimmedPath(from: 0, to: part)
            stroke(drawn, colour, 2.2, fresh ? 1 : 1 - ease(u, 0.6, 0.9))
            if part < 1, let end = drawn.currentPoint { pointer(end.x, end.y) }
        }
    }

    /// The terminal goes up behind the menu bar and drops back, and a command is typed in it.
    private func terminal(_ t: Double) {
        let u = t.truncatingRemainder(dividingBy: 4), away = ease(u, 0.6, 0.85) * (1 - ease(u, 1.4, 1.7)), typed = u < 0.9 ? 1 : ease(u, 1.9, 2.6)
        window(14, 16, 60, 48, lines: 5)
        window(82, 16, 64, 48, lines: 5)
        let y = 5 - 50 * away
        fill(box(28, y, 104, 46, 5), Color(white: 0.07))
        stroke(box(28, y, 104, 46, 5), .white, 0.8, 0.18)
        var prompt = Path()
        prompt.addLines([CGPoint(x: 37, y: y + 11), CGPoint(x: 41, y: y + 14.5), CGPoint(x: 37, y: y + 18)])
        stroke(prompt, lit ? ink.green : .white, 1.8, lit ? 1 : 0.6)
        fill(box(46, y + 13, 30 * typed, 3, 1.5), .white, 0.85)
        fill(box(48 + 30 * typed, y + 10.5, 4, 8, 0.8), lit ? ink.accent : .white, lit ? 1 : 0.6)
        if typed == 1 { for (i, w) in [58.0, 44, 66].enumerated() { fill(box(37, y + 24 + 6.5 * Double(i), w, 2.6, 1.3), .white, 0.35) } }
        // The menu bar, with its menus and clock: bare, it reads as the card's own edge.
        fill(box(0, 0, 160, 5), ink.selected)
        for (x, w) in [(6.0, 2.0), (12, 9), (24, 7), (34, 8), (146, 8)] { fill(box(x, 1.6, w, 1.8, 0.9), ink.muted) }
    }

    /// The app goes from its disk image into the folder, and the image is cleared away.
    private func disk(_ t: Double) {
        let u = t.truncatingRemainder(dividingBy: 3.6), moved = ease(u, 0.4, 1.2), gone = ease(u, 1.4, 1.8) * (1 - ease(u, 2.9, 3.3))
        let image = 1 - gone
        fill(box(22, 17, 42, 38, 6), ink.selected, image); stroke(box(22, 17, 42, 38, 6), ink.line3, 1, image)
        fill(box(28, 48, 14, 2, 1), ink.muted, image); fill(ring(57, 49, 1.4), accent, image)
        for i in 0..<3 { fill(ring(74 + 6 * Double(i), 36, 1.3), ink.muted, u > 0 && u < 1.4 ? 0.35 + 0.65 * abs(sin(u * 5 - Double(i))) : 0.8 * image) }
        var folder = box(98, 20, 18, 12, 3)
        folder.addPath(box(98, 24, 42, 31, 4))
        fill(folder, accent, 0.45)
        // The app's tile, back in the image as it returns.
        let back = u > 2.4, x = back ? 43 : 43 + 76 * moved, y = 32 + (back ? 0 : 7 * moved - 26 * moved * (1 - moved)), size = 9.0
        let seen = back ? image : 1 - ease(u, 2.1, 2.4)
        fill(box(x - size, y - size, 2 * size, 2 * size, 5), accent, seen)
        fill(ring(x, y, 3.6), ink.onAccent, seen)
    }

    /// A cup of coffee whose steam rises.
    private func awake(_ t: Double) {
        var handle = Path()
        handle.addArc(center: CGPoint(x: 97, y: 43), radius: 7.5, startAngle: .degrees(-80), endAngle: .degrees(80), clockwise: false)
        stroke(handle, accent, 3.4)
        fill(box(62, 32, 36, 24, 7), accent)
        fill(box(62, 32, 36, 9), accent)
        fill(box(54, 60, 52, 3, 1.5), ink.line3)
        for i in 0..<3 {
            let x = 70 + 10 * Double(i), sway = 2.4 * sin(t * 2.2 + Double(i) * 1.4)
            var steam = Path()
            steam.move(to: CGPoint(x: x, y: 27))
            steam.addCurve(to: CGPoint(x: x + sway, y: 10), control1: CGPoint(x: x - 4 - sway, y: 21), control2: CGPoint(x: x + 4 + sway, y: 16))
            stroke(steam, ink.text2, 2, t == 0 ? 0.7 : 0.45 + 0.35 * sin(t * 2.2 + Double(i)))
        }
    }

    /// A box is dragged over a window, and what is in it grows.
    private func zoom(_ t: Double) {
        let u = t.truncatingRemainder(dividingBy: 3.6), drawn = t == 0 ? 1 : ease(u, 0.3, 1), grown = t == 0 ? 0 : ease(u, 1.3, 1.8) * (1 - ease(u, 2.9, 3.3))
        window(26, 8, 108, 56, lines: 4)
        let small = CGRect(x: 32, y: 13, width: 48 * drawn, height: 22 * drawn)
        guard grown > 0 else {
            fill(Path(small), accent, 0.16); stroke(Path(roundedRect: small, cornerRadius: 2), accent, 1.6)
            return pointer(small.maxX, small.maxY)
        }
        func at(_ a: Double, _ b: Double) -> Double { a + (b - a) * grown }
        let big = box(at(32, 12), at(13, 6), at(48, 136), at(22, 60), 4)
        fill(big, ink.selected)
        for i in 0..<3 { fill(box(at(34, 22), at(16, 16) + at(7, 16) * Double(i), at(42, 112) * [1, 0.7, 0.86][i], at(2.4, 7), at(1.2, 3.5)), ink.text2, 0.8) }
        stroke(big, accent, 1.8)
    }

    /// Keys pressed one after another do nothing under a lock.
    private func lock(_ t: Double) {
        let pressed = t == 0 ? -1 : Int(t * 4) * 7 % 27
        fill(box(20, 13, 120, 46, 6), ink.selected)
        for i in 0..<27 {
            let x = 26 + 12.2 * Double(i % 9), y = 18.5 + 12.2 * Double(i / 9)
            fill(box(x, y, 10, 10, 2.4), i == pressed ? ink.muted : ink.line3, i == pressed ? 0.9 : 0.75)
        }
        fill(ring(80, 36, 17), ink.well)
        var shackle = Path()
        shackle.move(to: CGPoint(x: 75, y: 36)); shackle.addLine(to: CGPoint(x: 75, y: 31))
        shackle.addArc(center: CGPoint(x: 80, y: 31), radius: 5, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        shackle.addLine(to: CGPoint(x: 85, y: 36))
        stroke(shackle, accent, 2.4)
        fill(box(72, 34, 16, 12, 3), accent)
        fill(ring(80, 40, 1.8), ink.onAccent)
    }

    /// A clock, a chart and a note on the desktop, all of them live.
    private func widgets(_ t: Double) {
        for (x, y, w, h) in [(18.0, 12.0, 46.0, 48.0), (70, 12, 72, 28), (70, 45, 72, 15)] {
            fill(box(x, y, w, h, 7), ink.selected); stroke(box(x, y, w, h, 7), ink.line3, 0.8)
        }
        stroke(ring(41, 36, 15), ink.muted, 1.6)
        for (length, turn, colour) in [(8.0, 0.85 + t / 24, ink.text2), (12, 0.17 + t / 4, accent)] {
            let a = (turn - 0.25) * 2 * .pi
            var hand = Path()
            hand.move(to: CGPoint(x: 41, y: 36)); hand.addLine(to: CGPoint(x: 41 + length * cos(a), y: 36 + length * sin(a)))
            stroke(hand, colour, 2)
        }
        for i in 0..<9 {
            let h = 5 + 14 * abs(sin(Double(i) * 0.9 + t * 1.6))
            fill(box(77 + 6.8 * Double(i), 35 - h, 4, h, 1.4), accent, 0.55 + 0.05 * Double(i))
        }
        fill(box(77, 51, 34, 3, 1.5), ink.text2); fill(ring(133, 52.5, 2.4), lit ? ink.green : ink.muted)
    }

    /// A browser's page lifts out into an app of its own with an icon.
    private func webApp(_ t: Double) {
        let u = t.truncatingRemainder(dividingBy: 3.6), out = t == 0 ? 1 : ease(u, 0.5, 1.2) * (1 - ease(u, 3, 3.4))
        window(14, 12, 66, 48)
        fill(box(20, 17, 54, 6, 3), ink.line3); fill(ring(23.6, 20, 1.5), ink.muted)
        for i in 0..<3 { fill(box(20, 30 + 8 * Double(i), [48.0, 34, 42][i], 2.6, 1.3), ink.line3) }
        let x = 47 + 73 * out, r = 9 + 11 * out
        for i in 0..<3 where t == 0 || out > 0 { fill(ring(85 + 5 * Double(i), 36, 1.2), ink.muted, 0.8 * out) }
        fill(box(x - r, 36 - r, 2 * r, 2 * r, r * 0.46), accent)
        let g = r * 0.55
        stroke(ring(x, 36, g), ink.onAccent, 1.4)
        stroke(Path(ellipseIn: CGRect(x: x - g * 0.42, y: 36 - g, width: g * 0.84, height: 2 * g)), ink.onAccent, 1.2)
        var line = Path()
        line.move(to: CGPoint(x: x - g, y: 36)); line.addLine(to: CGPoint(x: x + g, y: 36))
        stroke(line, ink.onAccent, 1.2)
    }

    /// Three folders, dressed one after another.
    private func folders(_ t: Double) {
        let u = t.truncatingRemainder(dividingBy: 4)
        for i in 0..<3 {
            let x = 20 + 43 * Double(i), dressed = t == 0 ? (i == 2 ? 0 : 1) : ease(u, 0.4 + 0.6 * Double(i), 0.8 + 0.6 * Double(i)) * (1 - ease(u, 3.5, 3.9))
            var folder = box(x, 19, 15, 11, 3)
            folder.addPath(box(x, 23, 35, 29, 4))
            fill(folder, ink.line3)
            fill(folder, accent, dressed * [1, 0.8, 0.9][i])
            let middle = CGPoint(x: x + 17.5, y: 38)
            switch i {
            case 0:
                var heart = Path()
                heart.move(to: CGPoint(x: middle.x, y: middle.y + 7))
                heart.addCurve(to: CGPoint(x: middle.x, y: middle.y - 3), control1: CGPoint(x: middle.x - 13, y: middle.y - 2), control2: CGPoint(x: middle.x - 5, y: middle.y - 10))
                heart.addCurve(to: CGPoint(x: middle.x, y: middle.y + 7), control1: CGPoint(x: middle.x + 5, y: middle.y - 10), control2: CGPoint(x: middle.x + 13, y: middle.y - 2))
                fill(heart, ink.onAccent, dressed)
            case 1:
                for k in 0..<3 { fill(box(middle.x - 8, middle.y - 6 + 5 * Double(k), [16.0, 11, 14][k], 2.4, 1.2), ink.onAccent, dressed) }
            default:
                stroke(ring(middle.x, middle.y, 5.6), ink.onAccent, 2.2, dressed)
            }
        }
    }

    /// A login's two fields fill in, and its button lights.
    private func login(_ t: Double) {
        let u = t.truncatingRemainder(dividingBy: 3.6), name = t == 0 ? 1 : ease(u, 0.5, 0.9), dots = t == 0 ? 8 : Int(8 * ease(u, 1, 1.6))
        window(38, 6, 84, 60)
        for y in [13.0, 29] { fill(box(46, y, 68, 12, 3), ink.well); stroke(box(46, y, 68, 12, 3), ink.line3, 0.8) }
        fill(box(51, 17.5, 38 * name, 3, 1.5), ink.text2)
        for i in 0..<dots { fill(ring(53 + 6 * Double(i), 35, 1.7), ink.text2) }
        let done = t == 0 || u > 1.8
        fill(box(46, 46, 68, 13, 4), done ? accent : ink.line3)
        fill(box(68, 51, 24, 3, 1.5), done ? ink.onAccent : ink.muted)
        fill(ring(107, 19, 2.6), accent); fill(box(98, 18, 8, 2, 1), accent)
    }

    /// Commits join two branches, one after another.
    private func branches(_ t: Double) {
        let u = t.truncatingRemainder(dividingBy: 4), grown = t == 0 ? 1 : ease(u, 0.3, 2.4) * (1 - ease(u, 3.6, 3.95))
        window(18, 7, 124, 58)
        var side = Path()
        side.move(to: CGPoint(x: 44, y: 24)); side.addCurve(to: CGPoint(x: 68, y: 48), control1: CGPoint(x: 56, y: 24), control2: CGPoint(x: 56, y: 48))
        side.addLine(to: CGPoint(x: 92, y: 48))
        side.addCurve(to: CGPoint(x: 116, y: 24), control1: CGPoint(x: 104, y: 48), control2: CGPoint(x: 104, y: 24))
        var main = Path()
        main.move(to: CGPoint(x: 30, y: 24)); main.addLine(to: CGPoint(x: 130, y: 24))
        stroke(main.trimmedPath(from: 0, to: grown), ink.muted, 2.2)
        stroke(side.trimmedPath(from: 0, to: grown), accent, 2.2)
        for (x, y, own) in [(30.0, 24.0, false), (44, 24, false), (68, 48, true), (80, 24, false), (92, 48, true), (116, 24, false), (130, 24, false)]
        where grown * 100 >= x - 31 {
            fill(ring(x, y, 4.4), own ? accent : ink.text2); fill(ring(x, y, 1.8), ink.selected)
        }
    }
}
