import AppKit
import PilotCore
import SwiftUI

// Where a header, tabs or a search field meets what is under it, a foot what is over it, and one group the next (Sven,
// 2027-01-01: "remove the dividers"): no line, the space does it, and what scrolls fades out under the header. Lines
// between rows, upright ones and the edges of cards and fields stay InstrumentRule's.

/// Whether these edges are drawn as lines: only with macOS's Increase contrast on.
@MainActor enum BarEdge {
    static var lined: Bool { Look.shared.increaseContrast }
    /// How far what scrolls fades, and how much of its own room above its first row may pass before it starts.
    nonisolated static let fade: CGFloat = 16, slack: CGFloat = 8

    /// How far into the fade `past` points under an edge are, in whole points: 0 at the list's end, where nothing shows.
    nonisolated static func depth(_ past: CGFloat) -> CGFloat { min(fade, max(0, (past - slack).rounded())) }
}

/// The edge itself, a point high either way, so a header keeps its height: clear, or a hairline with Increase contrast on.
struct EdgeRule: View {
    var role: KeyPath<StyleColors, Paint> = \.line
    var body: some View {
        if BarEdge.lined { InstrumentRule(role: role) } else { Color.clear.frame(height: 1).accessibilityHidden(true) }
    }
}

/// The line over a row that draws its own: the `first` one stands right under a heading, so only an edge.
struct RowRule: View {
    let first: Bool
    var body: some View { if first { EdgeRule() } else { InstrumentRule() } }
}

extension DrawnSheet {
    /// A drawn page's EdgeRule.
    func edge(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat) { if BarEdge.lined { rule(x, y, width) } }
}

// MARK: - The fade

extension View {
    /// On a ScrollView under a header, over a foot or both: what scrolls fades out at `edges` while it goes on past them,
    /// and nothing shows at its very top or end. Nothing fades with Increase contrast on, where EdgeRule draws a line.
    func fadesAtEdges(_ edges: VerticalEdge.Set = [.top, .bottom]) -> some View { modifier(EdgeFade(edges: edges)) }
}

private struct EdgeFade: ViewModifier {
    let edges: VerticalEdge.Set
    @State private var depth = EdgeDepth()

    func body(content: Content) -> some View {
        let edges = edges
        content
            .onScrollGeometryChange(for: EdgeDepth.Edges.self) { scroll in
                let above = scroll.contentOffset.y + scroll.contentInsets.top
                let below = scroll.contentSize.height - scroll.containerSize.height - above
                return .init(top: edges.contains(.top) ? BarEdge.depth(above) : 0, bottom: edges.contains(.bottom) ? BarEdge.depth(below) : 0)
            } action: { depth.edges = $1 }
            // The content fades, not a strip of ground over it: on glass a strip would show.
            .mask { EdgeMask(edges: edges, depth: depth) }
    }
}

/// How far into the fade each edge is; still once past it, so a long scroll redraws nothing. Held apart from EdgeFade, which
/// never reads it: a step of the fade redraws the mask alone.
@MainActor @Observable private final class EdgeDepth {
    struct Edges: Equatable {
        var top: CGFloat = 0, bottom: CGFloat = 0
    }
    var edges = Edges()
}

/// A fixed ramp at each edge, covered as far as the edge is not in the fade: only the cover's opacity changes as it scrolls.
private struct EdgeMask: View {
    let edges: VerticalEdge.Set
    let depth: EdgeDepth

    var body: some View {
        let depth = BarEdge.lined ? EdgeDepth.Edges() : depth.edges
        VStack(spacing: 0) {
            if edges.contains(.top) { ramp(depth.top, .top, .bottom) }
            Color.black
            if edges.contains(.bottom) { ramp(depth.bottom, .bottom, .top) }
        }
    }

    private func ramp(_ depth: CGFloat, _ from: UnitPoint, _ to: UnitPoint) -> some View {
        LinearGradient(colors: [.clear, .black], startPoint: from, endPoint: to)
            .overlay { Color.black.opacity(1 - depth / BarEdge.fade) }
            .frame(height: BarEdge.fade)
    }
}

extension Cut {
    /// Brings the picked row, `new` of `ids`, into view clear of the fade, wherever the list was scrolled to: the row, then
    /// the one before and after it (`step` away in a grid), each once the one before is drawn, as a scroll is worked out from
    /// where the list was last drawn, and the row again, which a list too low for all three would lose. A yield was not
    /// enough: with the main thread busy the last one found the row still in view and did nothing. The next pick ends these.
    /// The first line's rows bring the list's very top, heading and all, and the last line's its end. A list under
    /// `fadesAtEdges` whose keys move a pick scrolls with this.
    @MainActor static func near<IDs: RandomAccessCollection>(_ proxy: ScrollViewProxy, to new: Int?, in ids: IDs, step: Int = 1,
                                                                list file: String = #fileID, _ line: Int = #line)
        where IDs.Index == Int, IDs.Element: Hashable {
        guard let new, ids.indices.contains(new) else { return }
        let list = "\(file):\(line)"
        steps[list]?.cancel()
        if new < step { return proxy.scrollTo(ids[new], anchor: .bottom) }
        if new >= ids.count - step { return proxy.scrollTo(ids[new], anchor: .top) }
        let before = ids[new - step], picked = ids[new], after = ids[new + step]
        proxy.scrollTo(picked)
        steps[list] = Task {
            for row in [before, after, picked] {
                await drawn()
                if Task.isCancelled { return }
                proxy.scrollTo(row)
            }
        }
    }

    /// Each list's own, by the line that scrolls it, so a pick in one leaves another's alone.
    @MainActor private static var steps: [String: Task<Void, Never>] = [:]

    /// The main run loop has done all it had and drawn: its last observer before it waits.
    @MainActor private static func drawn() async {
        await withCheckedContinuation { done in
            let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, CFIndex.max) { _, _ in done.resume() }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }
}

/// The same fade under the header of an AppKit scroll view (the drawn pages). Its mask is there only while something is
/// under the header, so a page at its top, a switch and an opening cost nothing.
@MainActor final class ScrollFade {
    private let ramp = CAGradientLayer()

    func follow(_ scroll: NSScrollView) {
        let depth = BarEdge.lined ? 0 : BarEdge.depth(scroll.contentView.bounds.minY), size = scroll.bounds.size
        guard depth > 0, size.height > BarEdge.fade else {
            if scroll.layer?.mask != nil { scroll.layer?.mask = nil }
            return
        }
        scroll.wantsLayer = true
        guard let layer = scroll.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let top = NSColor.black.withAlphaComponent(1 - depth / BarEdge.fade).cgColor
        if ramp.frame.size != size {
            let flipped = layer.contentsAreFlipped()
            ramp.frame = CGRect(origin: .zero, size: size)
            (ramp.startPoint, ramp.endPoint) = (CGPoint(x: 0.5, y: flipped ? 0 : 1), CGPoint(x: 0.5, y: flipped ? 1 : 0))
            ramp.locations = [0, NSNumber(value: BarEdge.fade / size.height), 1]
        }
        if (ramp.colors as? [CGColor])?.first != top { ramp.colors = [top, NSColor.black.cgColor, NSColor.black.cgColor] }
        if layer.mask !== ramp { layer.mask = ramp }
        CATransaction.commit()
    }
}
