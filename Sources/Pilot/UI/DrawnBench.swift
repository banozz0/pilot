import AppKit
import PilotCore
import SwiftUI

// Branch-only (speed spec T30): the drawn page as a list for a program outside the repo, and its keys, mouse, search and
// VoiceOver tried off screen.

extension DrawnBinds {
    /// One thing the drawn page paints, for a program outside the repo that paints the same list.
    private struct Mark: Codable {
        var kind: String, x: CGFloat, y: CGFloat, w: CGFloat = 0, h: CGFloat = 0, radius: CGFloat = 0, line: CGFloat = 0, rgba: [Double] = []
        var text = "", font = "", size: CGFloat = 0, tracking: CGFloat = 0, image = ""
    }

    /// Everything the drawn page shows now as one list in the window's points, its pictures beside it.
    static func writeList(_ folder: String) {
        guard let root = AppWindowController.shared.window?.contentView else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        var marks: [Mark] = [], images: [ObjectIdentifier: String] = [:]
        func colour(_ paint: Paint, _ opacity: Double = 1) -> [Double] { [Double(paint.rgb >> 16 & 0xFF) / 255, Double(paint.rgb >> 8 & 0xFF) / 255, Double(paint.rgb & 0xFF) / 255, paint.alpha * opacity] }
        // The path's own corner: where its top edge starts.
        func corner(_ path: CGPath) -> CGFloat {
            let box = path.boundingBox
            var least = CGFloat.infinity
            path.applyWithBlock { element in
                let e = element.pointee, last = [CGPathElementType.addLineToPoint: 0, .moveToPoint: 0, .addQuadCurveToPoint: 1, .addCurveToPoint: 2][e.type]
                if let last, abs(e.points[last].y - box.minY) < 0.01 { least = min(least, e.points[last].x - box.minX) }
            }
            return least.isFinite ? min(least, box.width / 2, box.height / 2) : 0
        }
        func walk(_ view: NSView) {
            for child in view.subviews { walk(child) }
            guard let panel = view as? DrawnPanel, !panel.isHiddenOrHasHiddenAncestor else { return }
            let at = root.convert(panel.convert(NSPoint.zero, to: nil), from: nil), left = at.x, top = root.isFlipped ? at.y : root.bounds.height - at.y
            for entry in panel.sheet.ops {
                switch entry.op {
                case .fill(let path, let paint):
                    let b = path.boundingBox
                    marks.append(Mark(kind: "fill", x: left + b.minX, y: top + b.minY, w: b.width, h: b.height, radius: corner(path), rgba: colour(paint)))
                case .line(let path, let paint, let width):
                    let b = path.boundingBox.insetBy(dx: -width / 2, dy: -width / 2)
                    marks.append(Mark(kind: "line", x: left + b.minX, y: top + b.minY, w: b.width, h: b.height, radius: corner(path) + width / 2, line: width, rgba: colour(paint)))
                case .words(let words, let point, let paint, let opacity):
                    let font = StyleTokens.nsFont(words.role)
                    for (i, line) in words.lines.enumerated() {
                        let range = CTLineGetStringRange(line), all = words.text as NSString
                        let text = all.substring(with: NSRange(location: range.location, length: min(range.length, all.length - range.location))).trimmingCharacters(in: .whitespacesAndNewlines)
                        let weight = switch words.role.face { case .system(let w): w; case .bundled(let face): face.weight }
                        let family = switch words.role.face { case .system: "system"; case .bundled(let face): face.family }
                        marks.append(Mark(kind: "words", x: left + point.x, y: top + point.y + words.rise + CGFloat(i) * words.step, w: words.size.width, h: words.step, line: CGFloat(weight), rgba: colour(paint, opacity),
                                          text: text, font: family, size: font.pointSize, tracking: words.role.size * words.role.tracking))
                    }
                case .image(let image, let rect, let opacity):
                    let name = images[ObjectIdentifier(image)] ?? "image\(images.count).png"
                    if images[ObjectIdentifier(image)] == nil {
                        images[ObjectIdentifier(image)] = name
                        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((rect.width * 2).rounded(.up)), pixelsHigh: Int((rect.height * 2).rounded(.up)), bitsPerSample: 8, samplesPerPixel: 4,
                                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                        rep.size = rect.size
                        NSGraphicsContext.saveGraphicsState()
                        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                        image.draw(in: CGRect(origin: .zero, size: rect.size))
                        NSGraphicsContext.restoreGraphicsState()
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder + "/" + name))
                    }
                    marks.append(Mark(kind: "image", x: left + rect.minX, y: top + rect.minY, w: rect.width, h: rect.height, rgba: [1, 1, 1, opacity], image: name))
                default: break
                }
            }
        }
        walk(root)
        try? JSONEncoder().encode(marks).write(to: URL(filePath: folder + "/list.json"))
        try? JSONEncoder().encode([root.bounds.width, root.bounds.height]).write(to: URL(filePath: folder + "/size.json"))
    }
}

extension DrawnBinds {
    /// The drawn page tried without a hand or a window on the screen: each line is what was done and what came of it.
    static func check() async -> [String] {
        let model = AppWindowController.shared.model
        guard let root = AppWindowController.shared.window?.contentView else { return ["no window"] }
        func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? { (view as? T) ?? view.subviews.lazy.compactMap { find(type, in: $0) }.first }
        func settle() async { try? await Task.sleep(for: .milliseconds(400)) }
        model.go(AppPlace(.binds))
        await settle()
        guard let page = find(DrawnBindsView.self, in: root) else { return ["the drawn page is not in the window"] }
        var said = page.tryOut(root)
        await settle()
        said.append("after the clicks: tab \(page.tab), \(page.told)")
        model.query = "terminal"
        await settle()
        said.append("search typed: drawn page shown \(find(DrawnBindsView.self, in: root) != nil)")
        model.query = ""
        await settle()
        said.append("search cleared: drawn page shown \(find(DrawnBindsView.self, in: root) != nil)")
        return said
    }
}
