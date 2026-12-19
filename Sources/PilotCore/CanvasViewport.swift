import CoreGraphics

/// How the canvas window looks at an endless canvas (spec canvas T4): the canvas point at the window's top left and the
/// zoom, window points per canvas point. Marks stay in canvas points; only this changes as the canvas is panned or zoomed.
public struct CanvasViewport: Codable, Equatable, Sendable {
    public var offset: CGPoint
    public var zoom: CGFloat

    public static let zooms: ClosedRange<CGFloat> = 0.1...30
    /// The space left round the marks by Fit (⇧1).
    public static let margin: CGFloat = 48

    public init(offset: CGPoint = .zero, zoom: CGFloat = 1) {
        self.offset = offset
        self.zoom = min(Self.zooms.upperBound, max(Self.zooms.lowerBound, zoom))
    }

    /// A saved view read back with its zoom held in range: a file's zoom of 0 never divides by zero.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(offset: try c.decode(CGPoint.self, forKey: .offset), zoom: try c.decode(CGFloat.self, forKey: .zoom))
    }

    /// A window point (from its top left) as a canvas point.
    public func canvas(_ p: CGPoint) -> CGPoint { CGPoint(x: offset.x + p.x / zoom, y: offset.y + p.y / zoom) }

    /// A canvas point as a window point.
    public func window(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - offset.x) * zoom, y: (p.y - offset.y) * zoom) }

    /// A canvas rect as a window rect.
    public func window(_ r: CGRect) -> CGRect {
        let o = window(r.origin)
        return CGRect(x: o.x, y: o.y, width: r.width * zoom, height: r.height * zoom)
    }

    /// The canvas rect a window of `size` shows.
    public func shown(_ size: CGSize) -> CGRect { CGRect(origin: offset, size: CGSize(width: size.width / zoom, height: size.height / zoom)) }

    /// Moved by `d` window points: the canvas follows the hand.
    public mutating func pan(by d: CGSize) {
        offset.x -= d.width / zoom
        offset.y -= d.height / zoom
    }

    /// Zoomed to `z`, the canvas point under the window point `anchor` staying put.
    public mutating func zoom(to z: CGFloat, about anchor: CGPoint) {
        let held = canvas(anchor)
        zoom = min(Self.zooms.upperBound, max(Self.zooms.lowerBound, z))
        offset = CGPoint(x: held.x - anchor.x / zoom, y: held.y - anchor.y / zoom)
    }

    /// Every mark in view in a window of `size`, at most 100%; an empty canvas at 100% with the origin in the middle.
    public static func fit(_ bounds: CGRect?, in size: CGSize) -> CanvasViewport {
        guard let bounds, bounds.width > 0 || bounds.height > 0, size.width > 0, size.height > 0 else {
            return CanvasViewport(offset: CGPoint(x: -size.width / 2, y: -size.height / 2), zoom: 1)
        }
        let room = CGSize(width: max(1, size.width - 2 * margin), height: max(1, size.height - 2 * margin))
        let z = min(1, room.width / max(1, bounds.width), room.height / max(1, bounds.height))
        var v = CanvasViewport(zoom: z)
        let z2 = v.zoom
        v.offset = CGPoint(x: bounds.midX - size.width / 2 / z2, y: bounds.midY - size.height / 2 / z2)
        return v
    }
}
