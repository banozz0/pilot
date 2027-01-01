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
    /// How far into the fade each edge is; still once past it, so a long scroll redraws nothing.
    @State private var depth = Depth()

    struct Depth: Equatable {
        var top: CGFloat = 0, bottom: CGFloat = 0
    }

    func body(content: Content) -> some View {
        let depth = BarEdge.lined ? Depth() : depth, edges = edges
        content
            .onScrollGeometryChange(for: Depth.self) { scroll in
                let above = scroll.contentOffset.y + scroll.contentInsets.top
                let below = scroll.contentSize.height + scroll.contentInsets.bottom - scroll.containerSize.height - scroll.contentOffset.y
                return Depth(top: edges.contains(.top) ? BarEdge.depth(above) : 0, bottom: edges.contains(.bottom) ? BarEdge.depth(below) : 0)
            } action: { self.depth = $1 }
            // The content fades, not a strip of ground over it: on glass a strip would show.
            .mask {
                VStack(spacing: 0) {
                    if depth.top > 0 { ramp(depth.top, .top, .bottom) }
                    Color.black
                    if depth.bottom > 0 { ramp(depth.bottom, .bottom, .top) }
                }
            }
    }

    private func ramp(_ depth: CGFloat, _ from: UnitPoint, _ to: UnitPoint) -> some View {
        LinearGradient(colors: [.black.opacity(1 - depth / BarEdge.fade), .black], startPoint: from, endPoint: to).frame(height: BarEdge.fade)
    }
}

extension Cut {
    /// Brings `new` into view clear of EdgeFade as the selection moved from `old`: the row past it the way it moved shows too.
    @MainActor static func near<ID: Hashable>(_ proxy: ScrollViewProxy, from old: Int?, to new: Int?, in ids: [ID]) {
        guard let new, ids.indices.contains(new) else { return }
        let next = new + (new > old ?? new ? 1 : new < old ?? new ? -1 : 0)
        proxy.scrollTo(ids[ids.indices.contains(next) ? next : new])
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
