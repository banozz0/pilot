import AppKit
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// Offscreen pictures of a running scrolling capture (Sven, 2026-12-31): a made-up desktop with the dimming, the ring, the
/// map and the control where the real windows go, fed frames as the stream would. Opt-in, in a moved home:
/// `CFFIXED_USER_HOME=/tmp/pilot-render-home PILOT_RENDER_DIR=/tmp/pilot-renders swift test --filter ScrollMapRenders`
extension SharedLook {
@MainActor
@Suite("Scroll map renders")
struct ScrollMapRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment
    static let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080), page = 21_000

    struct Shot { let name: String, area: CGRect, rows: [Int]; var upward = false, plain = false }

    @Test("A scrolling capture on a desktop: early, later, very long, not joined, upward, with room only on the left, and on a whole screen",
          .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil))
    func render() async throws {
        let dir = try ClipboardTabsRenders.prepare("scroll-map")
        defer { Look.shared.glass = false }
        let middle = CGRect(x: 460, y: 190, width: 900, height: 620)
        func to(_ end: Int) -> [Int] { Array(stride(from: 0, through: end, by: 300)) }
        for shot in [Shot(name: "0-before", area: middle, rows: to(1800), plain: true), Shot(name: "1-early", area: middle, rows: to(300)),
                     Shot(name: "2-later", area: middle, rows: to(1800)), Shot(name: "3-very-long", area: middle, rows: to(19_200)),
                     Shot(name: "4-not-joined", area: middle, rows: to(1800) + [4000]),
                     Shot(name: "5-upward", area: middle, rows: to(1800).reversed(), upward: true),
                     Shot(name: "6-left", area: CGRect(x: 980, y: 120, width: 900, height: 760), rows: to(1500)),
                     Shot(name: "7-whole-screen", area: Self.screen, rows: to(1800))] {
            let image = try await Self.draw(shot)
            try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(shot.name).png"))
        }
    }

    static func draw(_ shot: Shot) async throws -> CGImage {
        let area = shot.area, page = try #require(makePage(width: Int(area.width)))
        let session = ScrollCapture(area: area, display: 1, scale: 1, upward: shot.upward) { _, _ in }
        session.quiet = .seconds(60)
        session.losesAfter = .milliseconds(20)
        let control = try #require(snapshot(drawing: ScrollControl(capture: session).fixedSize().styled(.hud).pilotTheme(), scale: 1)).size
        let layout = ScrollLayout(area: area, on: screen, visible: screen, control: control, upward: shot.upward), place = layout.area
        session.mapRoom = (layout.mapRoom, 1)
        for row in shot.rows {
            let pixels = try #require(frame(page, row, area.size))
            session.queue.sync { session.feed(pixels) }
        }
        try await Task.sleep(for: .milliseconds(400))
        try #require(session.map != nil && session.lost == (shot.name == "4-not-joined"))

        let out = try #require(context(Int(screen.width), Int(screen.height)))
        out.setFillColor(CGColor(srgbRed: 0.27, green: 0.36, blue: 0.5, alpha: 1))
        out.fill(screen)
        let window = place.insetBy(dx: -24, dy: -24).intersection(screen)
        out.setFillColor(CGColor(srgbRed: 0.86, green: 0.87, blue: 0.89, alpha: 1))
        out.fill(window)
        out.draw(try #require(page.cropping(to: CGRect(x: 0, y: shot.rows.last!, width: Int(area.width), height: Int(area.height)))), in: place)
        if !shot.plain {
            out.setFillColor(CGColor(gray: 0, alpha: ScrollDim.shade))
            ScrollDim.bands(screen, around: place).forEach { out.fill($0) }
        }
        out.setStrokeColor(CaptureOverlay.accent().cgColor)
        out.stroke(layout.ring.insetBy(dx: 1, dy: 1), width: 2)
        func put(_ view: some View, at frame: CGRect) throws {
            let rep = try #require(snapshot(drawing: view.frame(width: frame.width, height: frame.height).styled(.hud).pilotTheme(), scale: 1))
            out.draw(try #require(rep.cgImage), in: frame)
        }
        if !shot.plain { try put(ScrollMapView(capture: session, leading: layout.map.leading), at: layout.map.frame) }
        try put(ScrollControl(capture: session), at: layout.control)
        session.cancel()
        return try #require(out.makeImage())
    }

    static func context(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    /// A made-up article, each line its own: headings, text and coloured pictures.
    static func makePage(width: Int) -> CGImage? {
        guard let c = context(width, page) else { return nil }
        c.setFillColor(CGColor(srgbRed: 0.98, green: 0.98, blue: 0.97, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: width, height: page))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        for line in 0..<(page / 30) {
            let y = page - (line + 1) * 30
            switch line % 20 {
            case 0:
                ("Chapter \(line / 20 + 1)" as NSString).draw(at: NSPoint(x: 60, y: y), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 24), .foregroundColor: NSColor.black])
            case 11..<18:
                NSColor(hue: CGFloat(line / 20 * 37 % 100) / 100, saturation: 0.55, brightness: 0.75, alpha: 1).setFill()
                NSRect(x: 60, y: y, width: width - 120 - line % 20 * 30, height: 30).fill()
            default:
                ("\(line)  The \(line * 7919 % 997) small boats left at \(line * 31 % 24):\(line * 17 % 50 + 10) and came back with \(line * 104_729 % 9973) fish" as NSString)
                    .draw(at: NSPoint(x: 60, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.darkGray])
            }
        }
        return c.makeImage()
    }

    /// What the area shows with the page scrolled to `row`, as the stream gives it.
    static func frame(_ page: CGImage, _ row: Int, _ size: CGSize) -> [UInt8]? {
        page.cropping(to: CGRect(origin: CGPoint(x: 0, y: row), size: size)).flatMap(ScrollFrameDumpTests.bgra)
    }
}
}
