import AppKit
import PilotCore
import SwiftUI

/// The Dock page's pictures: a small dock for each choice of Look, in the real dock's outline and icons, and a widget's face
/// with nothing going on. Painted straight into the sheet, so a page full of them costs no view.
@MainActor
struct DockPictures {
    let kit: DrawnParts
    let settings: DockSettings
    /// The dock's first apps, as the pictures' icons.
    let apps: [DockApp]
    private var colors: StyleColors { kit.colors }

    static let height: CGFloat = 66
    /// How small the dock stands in them.
    private static let scale: CGFloat = 0.62

    /// What one picture shows in place of what is set.
    struct Choice {
        var style: TopBarBackground?, size: DockSize?, magnify: DockMagnification?, placement: DockPlacement?, tint: DockIconTint?
        /// How far in the dock starts, running out of the picture at the right; nil stands it in the middle.
        var inset: CGFloat? = 14
    }

    /// A picture of the dock with `choice`, its name under it, ringed while it is the one set.
    func tile(_ title: String, _ choice: Choice, on: Bool, label: String, width: CGFloat, act: @escaping () -> Void) -> Piece {
        let name = kit.text(title, on ? \.strong : \.body, on ? colors.text : colors.text2, width: width)
        let size = CGSize(width: width, height: Self.height + 6 + name.size.height)
        return Piece(size: size) { sheet, at in
            let box = CGRect(x: at.x, y: at.y, width: width, height: Self.height), radius = kit.style.radii.control + 2
            sheet.clipped(box, radius) {
                sheet.fill(box, 0, colors.sunken)
                if let desk = DockDesk.shared.small { sheet.image(desk, Self.filling(desk.size, box)) }
                dock(sheet, box, choice)
            }
            sheet.ring(box, radius, on ? colors.accent : colors.imageOutline, on ? 2 : 1)
            if !on { sheet.hover(DrawnSheet.round(box, radius), Paint(0xFFFFFF, 0.08)) }
            name.put(sheet, CGPoint(x: at.x + (width - name.size.width) / 2, y: box.maxY + 6))
        }
        .pressed(DrawnSpot(id: "\(label) \(title)", label: "\(label): \(title)", on: on, act: act))
    }

    private static func filling(_ size: CGSize, _ box: CGRect) -> CGRect {
        let scale = max(box.width / size.width, box.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: box.midX - fitted.width / 2, y: box.midY - fitted.height / 2, width: fitted.width, height: fitted.height)
    }

    private func dock(_ sheet: DrawnSheet, _ box: CGRect, _ choice: Choice) {
        let k = Self.scale, size = choice.size ?? .medium, placement = choice.placement ?? settings.placement, tint = choice.tint ?? settings.tint
        let style = (choice.style ?? settings.style).shown(transparency: Look.shared.transparency)
        let icon = CGFloat(size.icon) * k, gap = (CGFloat(size.icon) * DockPill.gapRatio).rounded() * k, flare = DockPill.flareRun(placement) * k
        let count = CGFloat(apps.count), width = count * icon + max(0, count - 1) * gap + 2 * DockPill.ends * k + 2 * flare
        let height = CGFloat(size.pill) * k, foot = box.maxY - (placement == .attached ? 0 : CGFloat(DockSize.margin(.floating)) * k)
        let pill = CGRect(x: choice.inset.map { box.minX + $0 } ?? box.midX - width / 2, y: foot - height, width: width, height: height)
        let full = DockPill.shape(placement), shape = GrownEdgeShape(edge: full.edge, radius: full.radius * k, flare: full.flare * k)
        let outline = shape.path(in: pill).cgPath
        switch style {
        case .solid:
            sheet.fill(outline, colors.canvas)
            sheet.line(outline, colors.line3, 1)
        case .glass:
            sheet.fill(outline, Paint(0xFFFFFF, 0.24))
            sheet.line(outline, Paint(0xFFFFFF, 0.34), 1)
        case .clear: break
        }
        let line = pill.maxY - CGFloat(DockSize.bottom + DockSize.lane + DockSize.laneGap) * k, zoom = CGFloat((choice.magnify ?? .off).scale)
        for (i, app) in apps.enumerated() {
            let side = i == apps.count / 2 ? icon * zoom : icon, middle = pill.minX + flare + DockPill.ends * k + CGFloat(i) * (icon + gap) + icon / 2
            // Made at the real dock's size once, and scaled down here.
            sheet.image(DockAppIcon.image(app, tint: tint, points: DockTinter.points(settings.size, settings.magnify)),
                        CGRect(x: middle - side / 2, y: line - side, width: side, height: side))
            // The one in front and the ones running, as the real dock marks them.
            let mark: CGFloat = i == 1 ? 9 : 3
            sheet.fill(CGRect(x: middle - mark / 2, y: line + CGFloat(DockSize.laneGap) * k + 0.5, width: mark, height: 3), 1.5, colors.accent)
        }
    }

    // MARK: Faces

    /// A widget's face in the tray: its glyph, and what it says with nothing going on.
    func face(_ body: DockWidgetBody, symbol: String) -> Piece {
        switch body {
        case .faces(let faces) where !faces.isEmpty:
            return .row(faces.prefix(4).map(face), gap: 7)
        case .timeline(let day): return timeline(day)
        default: return kit.symbol(symbol, size: 19, colors.text2)
        }
    }

    private func face(_ face: DockFace) -> Piece {
        if case .toggle = face.kind {
            return glyph(face, size: 11, colors.text).boxed(width: 26, height: 26) { sheet, box in
                sheet.fill(CGPath(ellipseIn: box, transform: nil), Paint(colors.text.rgb, 0.1))
            }
        }
        let mark = glyph(face, size: face.label.isEmpty && face.value.isEmpty ? 20 : 17, colors.text2)
        guard !face.label.isEmpty || !face.value.isEmpty else { return mark }
        return .row([mark, .column([kit.text(face.label, \.eyebrow, colors.text3), kit.text(face.value, \.strong, colors.text)], gap: 1)], gap: 7)
    }

    private func glyph(_ face: DockFace, size: CGFloat, _ paint: Paint) -> Piece {
        switch face.glyph {
        case .symbol(let name, _): return kit.symbol(name, size: size, paint)
        case .emoji(let icon): return kit.plain(icon, TypeRole(face: .system(400), size: size), paint)
        case .ring(let share): return ring(share, side: size + 5)
        case .day(let weekday, let date):
            return .column([kit.plain(weekday, TypeRole(face: .system(600), size: 8), colors.accentText), kit.plain(date, TypeRole(face: .system(500), size: 15), paint)], centred: true)
        case .analog(let hour, let minute): return clock(hour, minute, side: size + 7)
        case .gauge, .dots, .provider, .image: return kit.symbol("gauge.with.needle", size: size, paint)
        }
    }

    private func ring(_ share: Double, side: CGFloat) -> Piece {
        Piece(size: CGSize(width: side, height: side)) { sheet, at in
            let box = CGRect(x: at.x, y: at.y, width: side, height: side).insetBy(dx: 1.5, dy: 1.5)
            sheet.line(CGPath(ellipseIn: box, transform: nil), colors.line3, 3)
            guard share > 0 else { return }
            let arc = CGMutablePath()
            arc.addArc(center: CGPoint(x: box.midX, y: box.midY), radius: box.width / 2, startAngle: -.pi / 2, endAngle: -.pi / 2 + 2 * .pi * share, clockwise: false)
            sheet.line(arc, colors.accent, 3)
        }
    }

    private func clock(_ hour: Double, _ minute: Double, side: CGFloat) -> Piece {
        Piece(size: CGSize(width: side, height: side)) { sheet, at in
            let box = CGRect(x: at.x, y: at.y, width: side, height: side).insetBy(dx: 1, dy: 1), middle = CGPoint(x: box.midX, y: box.midY)
            sheet.line(CGPath(ellipseIn: box, transform: nil), colors.text3, 1.5)
            for (turn, long) in [(hour / 12, 0.5), (minute / 60, 0.78)] {
                let angle = turn * 2 * .pi, reach = box.width / 2 * long, hand = CGMutablePath()
                hand.move(to: middle)
                hand.addLine(to: CGPoint(x: middle.x + sin(angle) * reach, y: middle.y - cos(angle) * reach))
                sheet.line(hand, colors.text, 1.5)
            }
        }
    }

    private func timeline(_ day: DockTimeline) -> Piece {
        Piece(size: CGSize(width: 116, height: 18)) { sheet, at in
            let bar = CGRect(x: at.x, y: at.y + 6, width: 116, height: 6)
            sheet.fill(bar, 3, colors.line3)
            sheet.fill(CGRect(x: bar.minX + 116 * day.at(day.now) - 1, y: at.y, width: 2, height: 18), 1, colors.accent)
        }
    }
}

/// The wallpaper small enough to paint a page of pictures with: the pages' picture (DrawnDeskPicture), scaled once.
@MainActor @Observable
final class DockDesk {
    static let shared = DockDesk()
    /// A render's wallpaper.
    var still: NSImage?
    @ObservationIgnored private var made: (from: NSImage, image: NSImage)?

    var small: NSImage? {
        guard let picture = still ?? DrawnDeskPicture.shared.image else { return nil }
        if let made, made.from === picture { return made.image }
        guard picture.size.width > 0, let source = picture.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let size = CGSize(width: 400, height: (400 * picture.size.height / picture.size.width).rounded())
        guard let context = CGContext(data: nil, width: 400, height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(source, in: CGRect(origin: .zero, size: size))
        guard let small = context.makeImage() else { return nil }
        let image = NSImage(cgImage: small, size: size)
        made = (picture, image)
        return image
    }
}
