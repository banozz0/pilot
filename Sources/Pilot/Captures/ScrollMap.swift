import AppKit
import PilotCore
import SwiftUI

/// What a running scrolling capture shows round its area (Sven, 2026-12-31): everything outside it dimmed a little, on
/// every screen, and a small map of the capture so far beside it, which grows as the page scrolls. Clicks and scrolls pass
/// through both. Their windows are up before the stream starts and are never made anew while it runs, as the stream leaves
/// out only the windows it was told of then (ScrollCapture.start).
struct ScrollMap: @unchecked Sendable {
    let image: CGImage
    /// Its size on screen, in points.
    let size: CGSize
    /// All of the capture is in it; false once it is so tall that only its newest part is.
    let whole: Bool
    /// The way the capture grows: how the page first moved, whatever was meant.
    let upward: Bool

    /// How wide the map starts, and how narrow it gets before it shows only the newest part; how tall it gets.
    static let widest: CGFloat = 132, narrowest: CGFloat = 44, tallest: CGFloat = 520
    /// Its window: the map's room, and the warning's past the map's growing end.
    static let window: CGFloat = 156, note: CGFloat = 92
    private static let gap: CGFloat = 12, edge: CGFloat = 8

    /// The map of what `stitch` holds, in `room` points of height at `scale` pixels a point; read on the frames' queue.
    static func draw(_ stitch: ScrollStitch, room: CGFloat, scale: CGFloat, upward: Bool) -> ScrollMap? {
        let upward = stitch.direction.map { $0 == .up } ?? upward
        let (size, rows) = shape(width: stitch.width, height: stitch.height, frame: stitch.frameHeight, room: room, upward: upward)
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded())
        guard let image = ScrollCapture.image(stitch.small(w, h, rows: rows), width: w, height: h) else { return nil }
        return ScrollMap(image: image, size: size, whole: rows.count == stitch.height, upward: upward)
    }

    /// How large a result of `width` x `height` pixels is drawn, and which of its rows: as wide as at the start while it
    /// grows taller, then ever narrower so all of it fits, then only its newest rows. `frame`, the area's own height, takes
    /// a third of the room at most, so there is room to grow in.
    static func shape(width: Int, height: Int, frame: Int, room: CGFloat, upward: Bool) -> (size: CGSize, rows: Range<Int>) {
        let start = max(narrowest, min(widest, room / 3 * CGFloat(width) / CGFloat(frame)))
        let w = max(narrowest, min(start, room * CGFloat(width) / CGFloat(height)))
        let shown = min(height, Int((room * CGFloat(width) / w).rounded()))
        return (CGSize(width: w, height: max(1, min(room, CGFloat(shown) * w / CGFloat(width)))), upward ? 0..<shown : (height - shown)..<height)
    }

    /// Where its window goes, in AppKit's points: right of the area, else left of it, else inside the area's own corner;
    /// clear of the control, past it where it is wider than the area, and starting level with the end the page is scrolled from. `leading`: the map keeps to the
    /// window's left edge, the one nearest the area.
    static func place(area: CGRect, control: CGRect, in visible: CGRect, upward: Bool) -> (frame: CGRect, leading: Bool) {
        let room = visible.insetBy(dx: edge, dy: edge), height = min(tallest + note, room.height)
        let y = upward ? min(max(area.minY, room.minY), room.maxY - height) : max(min(area.maxY, room.maxY) - height, room.minY)
        func at(_ x: CGFloat) -> CGRect { CGRect(x: x, y: y, width: window, height: height) }
        let right = [area.maxX, control.maxX].map { (at($0 + gap), true) }, left = [area.minX, control.minX].map { (at($0 - gap - window), false) }
        let inside = [(at(min(area.maxX, room.maxX) - gap - window), false), (at(max(area.minX, room.minX) + gap), true)]
        let clear = (right + left).first { $0.0.minX >= room.minX && $0.0.maxX <= room.maxX && !$0.0.intersects(control) && !$0.0.intersects(area) }
        return clear ?? inside.first { !$0.0.intersects(control) } ?? inside[0]
    }
}

/// Where a running capture's windows go, in AppKit's points: the area itself, its ring, the control, and the map with the
/// height it may grow to.
struct ScrollLayout {
    let area: CGRect, ring: CGRect, control: CGRect
    let map: (frame: CGRect, leading: Bool)
    var mapRoom: CGFloat { map.frame.height - ScrollMap.note }

    /// `area` in `screen`'s points from its top left, as the capture has it; `control` the control's size.
    init(area: CGRect, on screen: CGRect, visible: CGRect, control size: CGSize, upward: Bool) {
        self.area = CGRect(x: screen.minX + area.minX, y: screen.maxY - area.maxY, width: area.width, height: area.height)
        ring = self.area.insetBy(dx: -3, dy: -3)
        // The control under the ring, over it when there is no room there, and on the screen in any case (an area as tall
        // as the screen put it past the top).
        var y = ring.minY - size.height - 8
        if y < screen.minY + 8 { y = min(ring.maxY + 8, screen.maxY - size.height - 8) }
        control = CGRect(origin: CGPoint(x: min(max(ring.midX - size.width / 2, screen.minX + 8), screen.maxX - size.width - 8), y: y), size: size)
        map = ScrollMap.place(area: self.area, control: control, in: visible, upward: upward)
    }
}

/// The dimming round the area.
@MainActor
enum ScrollDim {
    /// The capture box dims by it too, so the screen does not jump as one gives way to the other.
    static let shade: CGFloat = 0.3

    /// `bounds` without `hole`: above, below, left and right of it; all of `bounds` on a screen the area is not on.
    static func bands(_ bounds: CGRect, around hole: CGRect?) -> [CGRect] {
        guard let hole = hole?.intersection(bounds), !hole.isEmpty else { return [bounds] }
        return [CGRect(x: bounds.minX, y: hole.maxY, width: bounds.width, height: bounds.maxY - hole.maxY),
                CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: hole.minY - bounds.minY),
                CGRect(x: bounds.minX, y: hole.minY, width: hole.minX - bounds.minX, height: hole.height),
                CGRect(x: hole.maxX, y: hole.minY, width: bounds.maxX - hole.maxX, height: hole.height)].filter { !$0.isEmpty }
    }

    /// Plain filled layers, which need no picture the size of the screen.
    static func view(_ bounds: CGRect, around hole: CGRect?) -> NSView {
        let view = NSView(frame: bounds)
        view.wantsLayer = true
        for band in bands(bounds, around: hole) {
            let layer = CALayer()
            layer.frame = band
            layer.backgroundColor = CGColor(gray: 0, alpha: shade)
            view.layer?.addSublayer(layer)
        }
        return view
    }
}

/// The map: its growing end in the accent. While what is on screen does not join the capture, a line past that end says so,
/// with the yellow sign the dictation overlay warns by: the look has no colour of its own for a warning.
struct ScrollMapView: View {
    @Environment(\.style) private var style
    let capture: ScrollCapture
    /// The map keeps to its window's left edge.
    let leading: Bool
    private var upward: Bool { capture.map?.upward ?? capture.upward }

    var body: some View {
        VStack(alignment: leading ? .leading : .trailing, spacing: 8) {
            if upward { note }
            if let map = capture.map { picture(map) }
            if !upward { note }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: Alignment(horizontal: leading ? .leading : .trailing, vertical: upward ? .bottom : .top))
    }

    private func picture(_ map: ScrollMap) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return Image(decorative: map.image, scale: 1).resizable().frame(width: map.size.width, height: map.size.height)
            .overlay { shape.strokeBorder(style.color(\.line3)) }
            .overlay(alignment: upward ? .top : .bottom) { Rectangle().fill(style.color(\.accent)).frame(height: 3) }
            .clipShape(shape)
            .mask {
                // Fading where it starts says that the capture goes on past it.
                LinearGradient(colors: [.black.opacity(map.whole ? 1 : 0), .black], startPoint: upward ? .bottom : .top, endPoint: upward ? .init(x: 0.5, y: 0.9) : .init(x: 0.5, y: 0.1))
            }
            .accessibilityElement().accessibilityLabel("Map of the capture so far")
    }

    @ViewBuilder private var note: some View {
        if capture.lost {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow).accessibilityHidden(true)
                Text("Pilot can't add this part. It keeps what you have. Scroll back to where the map ends to go on.").foregroundStyle(style.color(\.text))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .styleText(\.caption).padding(.horizontal, 8).padding(.vertical, 6)
            .background(style.color(\.panel), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}
