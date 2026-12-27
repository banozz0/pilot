import PilotCore
import SwiftUI

/// Shake to dim: the user's own blur and darkness on a large desktop, then every row Tiling's block had.
struct ShakeToDimPage: View {
    var look: Look = .shared
    var tools: SmallToolSettings = .shared

    var body: some View {
        KitLanding {
            KitPage {
                ExtraHead(tool: .shakeToDim, tools: tools, more: "Shake the mouse to start, and again to bring them back.")
                ShakeStage(look: look)
                FocusedWindowBlock(look: look, place: .focusedDim)
            }
        }
    }
}

/// The large desktop on Shake to dim's page: dimmed as the rows under it say, it plays while pointed at, or once through on
/// a press. The pointer makes as many swings in as many seconds as a real shake is set to take.
struct ShakeStage: View {
    @Environment(\.ink) private var ink
    @Environment(\.accessibilityReduceMotion) private var still
    let look: Look
    /// A render's second; the page's is 0.
    var at = 0.0
    @State private var over = false
    /// The press playing now, 0 for none.
    @State private var press = 0
    /// Room for its full height; lower in a narrow window, so the rows it follows stay in view under it.
    @State private var wide = true

    var body: some View {
        Button { if !still { press += 1 } } label: {
            Played(on: over || press > 0) { t in
                let play = ShakePlay(at: at + t, swings: look.defocusShakeSwings, within: look.defocusShakeWithin)
                Desk(dimmed: play.dim > 0.5, look: Defocus.look(strength: look.defocusStrength, dim: look.defocusDim, reduceTransparency: look.reduceTransparency))
                    .overlay {
                        GeometryReader { g in
                            PointerShape().fill(.white).stroke(.black, lineWidth: 1.5).frame(width: 20, height: 30)
                                .offset(x: g.size.width * (0.28 + 0.09 * play.swing), y: g.size.height * 0.5)
                        }
                    }
            }
            .frame(height: wide ? 290 : 190)
            .onGeometryChange(for: Bool.self) { $0.size.width >= 760 } action: { wide = $0 }
        }
        .buttonStyle(.plain).accessibilityLabel("Play the preview").accessibilityHidden(still)
        .modifier(PointedAt(over: $over))
        .onChange(of: over) { if !over { press = 0 } }
        .onPageLeave { press = 0 }
        .task(id: press) {
            guard press > 0 else { return }
            try? await Task.sleep(for: .seconds(ShakePlay.loop(look.defocusShakeWithin)))
            if !Task.isCancelled { press = 0 }
        }
        .padding(.top, 14)
    }

    /// Drawn again only when the dimming turns or a row changes, never per frame of the pointer.
    private struct Desk: View {
        @Environment(\.ink) private var ink
        let dimmed: Bool
        let look: Defocus.Look?
        var body: some View {
            MiniDesktop(windows: ["Ghostty", "Zen", "Notes"], inner: 14, outer: 18, border: 2, defocus: dimmed ? look : nil, large: true)
        }
    }
}

/// Whether the pointer is on a picture. A page hidden or a window gone under the pointer never tells it that it left.
private struct PointedAt: ViewModifier {
    @Environment(AppWindowModel.self) private var model: AppWindowModel?
    @Binding var over: Bool
    func body(content: Content) -> some View {
        content.onHover { over = $0 }.onPageLeave { over = false }.onChange(of: model?.onScreen) { over = false }
    }
}

/// The preview's clock: `content` at 0 seconds, and while `on` a moving copy over it, at the seconds since it
/// came on. The still one stays underneath, so the preview fades back rather than jumps. Nothing ticks with Reduce motion on,
/// on a page kept hidden or in a window nobody can see.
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

/// The preview in time: dimmed at rest, a shake brings the windows back, the next dims them again, for ever.
struct ShakePlay {
    /// Where the pointer is between its two sides, -1 to 1, and how far the dimming has come.
    var swing = 0.0, dim = 1.0

    /// The pause before a shake and after one, and how long the dimming takes.
    private static let before = 0.5, after = 1.2, fade = 0.18
    private static func ease(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let x = min(1, max(0, (t - a) / (b - a)))
        return x * x * (3 - 2 * x)
    }
    static func loop(_ within: Double) -> Double { 2 * (before + within + after) }

    /// `swings` turns within `within` seconds, as the user set them.
    init(at t: Double, swings: Int, within: Double) {
        let half = Self.loop(within) / 2, turn = Int(t / half) % 2, u = t.truncatingRemainder(dividingBy: half) - Self.before
        if (0..<within).contains(u) { swing = sin(.pi * Double(swings) * u / within) }
        let done = Self.ease(u, within, within + Self.fade)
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
