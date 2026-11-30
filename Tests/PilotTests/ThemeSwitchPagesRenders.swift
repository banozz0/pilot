#if DEBUG
import AppKit
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// A theme switch with the settings window open (W155, Sven 2026-11-27 and 28), in a transparent window off screen: the
/// switch's main-thread time with one page kept and with the warm set built as the window opens, each kept page's first
/// visit after it and its return visit later; and Look › Catalogue's gallery alone. Each first frame is read from its
/// committed layers (nothing redrawn to read it) and must wear the theme just worn. Isolated run only: every store is a
/// throwaway one, so it refuses a moved home.
/// `PILOT_RENDER_DIR=<fresh dir> swift test --filter ThemeSwitchPagesRenders`
extension SharedLook {
@MainActor
@Suite("Theme switch pages renders")
struct ThemeSwitchPagesRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment
    /// A dark theme and a light one, so a page drawn in the wrong one is unmistakable.
    static let themes = (dark: "tokyo-night", light: "porcelain")

    @Test("A theme switch with pages kept: its time, and each kept page's first frame after it in the new theme",
          .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] == nil))
    func render() throws {
        let dir = try prepare("theme-switch-pages")
        let look = Look.shared
        // Worn, not tried on: leaving Look ends a try-on. The store is the run's own.
        let saved = look.themeID
        defer { look.themeID = saved }
        let log = Log()

        for kept in [1, 9] {
            look.themeID = Self.themes.dark
            let model = AppWindowModel(defaults: try #require(UserDefaults(suiteName: testSuite())))
            let window = AppWindowController.makeWindow(content: NSHostingView(rootView: AppWindowView(model: model).environment(Engine())
                .environment(\.homeSources, .inert)))
            defer { window.close() }
            hide(window)
            settle(1)
            let content = try #require(window.contentView)
            let deck = try #require(Self.deck(in: content))
            // The warm set, built ahead as the window opens in use, as Sven's is.
            if kept > 1 {
                (model.onScreen, model.isKey) = (true, true)
                let until = Date().addingTimeInterval(30)
                while deck.order.count < kept, Date() < until { settle(0.5) }
                settle(3)
            }
            log.note("kept \(kept): \(deck.order.count) parts \(deck.order), \(deck.subviews.count) in the deck")
            for round in 1...3 {
                let theme = Self.theme(round)
                let start = ContinuousClock.now
                look.themeID = theme
                // The control: committed layers are what the screen has, not what the views will draw. Still the theme left.
                let before = try lightness(try shownLayer(deck)).light
                let ms = measure(since: start)
                let after = try lightness(try shownLayer(deck)).light
                log.note("kept \(kept) round \(round): theme switch to \(theme) \(f(ms)) ms; \(deck.subviews.count) in the deck; "
                     + "the part shown \(f(before * 100)) % light as committed before it, \(f(after * 100)) % after")
                #expect(look.theme.dark ? before > 0.6 && after < 0.45 : before < 0.45 && after > 0.6)
                settle(0.5)
                guard kept > 1 else { continue }
                // Each kept part's first visit after the switch, then the one shown first again.
                let parts = deck.order.dropLast().compactMap(Self.place)
                let first = deck.shown.flatMap(Self.place)
                var firsts: [String] = []
                for (key, place) in parts {
                    let start = ContinuousClock.now
                    model.go(place)
                    // Rule 1: the frame committed in the turn that showed it, read before any other turn runs.
                    var turns = 0
                    while deck.shown != key, turns < 20 { CFRunLoopRunInMode(.defaultMode, 0, true); turns += 1 }
                    firsts.append("\(key) \(f(elapsed(since: start)))")
                    try checkFrame(deck, dark: look.theme.dark, "\(key) after switch \(round)", dir: round == 1 ? dir : nil)
                    settle(0.3)
                }
                log.note("kept \(kept) round \(round): first visits after it (ms to its first frame): \(firsts.joined(separator: ", "))")
                var returns: [String] = []
                for (key, place) in parts {
                    let start = ContinuousClock.now
                    model.go(place)
                    returns.append("\(key) \(f(measure(since: start)))")
                    settle(0.3)
                }
                log.note("kept \(kept) round \(round): return visits (ms): \(returns.joined(separator: ", "))")
                if let first { model.go(first.1); settle(0.5) }
            }
        }
        try log.write(to: dir)
    }

    /// Look › Catalogue's gallery alone (W155 Q434, Sven 2026-11-28: a switch with it showing took the "planned" step to
    /// 1.5 s): every catalogue theme Pilot ships as a tile over its wallpaper, at the window's size. A switch's main-thread
    /// time, and its first frame as committed: the page's ground and each tile's frame in the theme just worn.
    @Test("A theme switch with Look › Catalogue showing redraws the tiles' frames, not their desks",
          .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] == nil))
    func gallery() throws {
        let dir = try prepare("theme-switch-gallery")
        let look = Look.shared
        let saved = look.themeID
        defer { look.themeID = saved }
        look.themeID = Self.themes.dark
        let tiles = Self.catalogueTiles()
        let host = NSHostingView(rootView: ThemeCatalogueGallery(tiles: tiles, load: .loaded).background { GalleryGround() }
            .styled(.page(.look)).pilotWindowStyles().pilotTheme())
        let window = AppWindowController.makeWindow(content: host)
        defer { window.close() }
        hide(window)
        settle(1.5)
        let log = Log()
        log.note("gallery: \(tiles.count) tiles")
        for round in 1...6 {
            let theme = Self.theme(round)
            let start = ContinuousClock.now
            look.themeID = theme
            let ms = measure(since: start)
            let layer = try #require(host.layer)
            let (ground, image) = try lightness(layer, at: [(layer.bounds.width - 6, 6), (layer.bounds.width - 8, 30)])
            let (frame, _) = try lightness(layer, at: [(21, 100), (21, 120), (21, 140)])
            let dark = look.theme.dark
            #expect(dark ? ground < 0.45 && frame < 0.45 : ground > 0.6 && frame > 0.6,
                    "round \(round): ground \(f(ground * 100)) %, a tile's frame \(f(frame * 100)) % in a \(dark ? "dark" : "light") theme")
            if round <= 2 {
                try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                    .write(to: dir.appendingPathComponent("gallery-\(theme).png"))
            }
            log.note("gallery round \(round): theme switch to \(theme) \(f(ms)) ms")
            settle(0.5)
        }
        try log.write(to: dir)
    }

    /// Every theme Pilot ships with a wide wallpaper in the catalogue, as the model makes its tile: the picture made small.
    static func catalogueTiles() -> [ThemeCatalogueTile] {
        PilotTheme.designed.compactMap { theme in
            (try? SharedLook.LookRenders.shippedPicture(theme.id)).map {
                ThemeCatalogueTile(id: theme.id, theme: theme, author: nil, standing: .builtIn, picture: WallpaperScreen.thumbnail($0, size: 480))
            }
        }
    }

    /// The run's folder under PILOT_RENDER_DIR, once the run is known to be isolated, with Pilot.app's faces registered:
    /// without them every styled text reads a font file again.
    private func prepare(_ name: String) throws -> URL {
        try #require(isIsolatedTestRun, "not an isolated run: a store would be Sven's")
        let dir = URL(fileURLWithPath: try #require(Self.env["PILOT_RENDER_DIR"])).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        testApp()
        DisplayFaces.directory = LookThemeTests.fonts
        DisplayFaces.register()
        return dir
    }

    /// Drawn by the window server, so its layers hold what it committed, yet nowhere Sven sees it.
    private func hide(_ window: NSWindow) {
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: -8000, y: -8000))
        window.orderFrontRegardless()
    }

    /// Round 1's theme is the light one, the run having started dark; then they take turns.
    static func theme(_ round: Int) -> String { round.isMultiple(of: 2) ? themes.dark : themes.light }

    /// The run's lines, printed as they come and written to its folder at the end.
    private final class Log {
        var lines: [String] = []
        func note(_ line: String) { lines.append(line); print(line) }
        func write(to dir: URL) throws {
            try lines.joined(separator: "\n").write(to: dir.appendingPathComponent("timings.txt"), atomically: true, encoding: .utf8)
        }
    }

    /// The page's ground under the gallery, as the window paints it.
    private struct GalleryGround: View {
        @Environment(\.style) private var style
        var body: some View { style.color(\.canvas) }
    }

    /// The shown part's committed layers, read without drawing anything again: its page's ground is dark in a dark theme
    /// and light in a light one. `dir`: its picture saved there too.
    private func checkFrame(_ deck: PageDeck, dark: Bool, _ label: String, dir: URL?) throws {
        let (light, image) = try lightness(try shownLayer(deck))
        if let dir {
            try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                .write(to: dir.appendingPathComponent(label.replacingOccurrences(of: " ", with: "-") + ".png"))
        }
        #expect(dark ? light < 0.45 : light > 0.6, "\(label): its ground's lightness is \(f(light * 100)) % in a \(dark ? "dark" : "light") theme")
    }

    private func shownLayer(_ deck: PageDeck) throws -> CALayer {
        try #require(deck.subviews.last { !$0.isHidden && $0.layer?.isHidden == false }?.layer)
    }

    /// `layer` as committed, and its ground's lightness, 0 to 1: low in the page and clear of the list, the brightest of a
    /// few points, so a card's text never decides.
    private func lightness(_ layer: CALayer) throws -> (light: Double, image: CGImage) {
        let w = layer.bounds.width, h = layer.bounds.height
        return try lightness(layer, at: [(w - 30, h - 30), (w - 60, h - 40), (w / 2 + 100, h - 25)])
    }

    /// `layer` as committed, and the brightest of `points` (top-left origin, in points), 0 to 1.
    private func lightness(_ layer: CALayer, at points: [(CGFloat, CGFloat)]) throws -> (light: Double, image: CGImage) {
        let w = Int(layer.bounds.width), h = Int(layer.bounds.height)
        let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        // CALayer's origin is bottom left; the context's rows run top down.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        layer.render(in: ctx)
        let p = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
        var light = 0.0
        for (x, y) in points {
            let i = (h - 1 - Int(y)) * ctx.bytesPerRow + Int(x) * 4
            let a = max(Double(p[i + 3]), 1)
            light = max(light, (Double(p[i]) + Double(p[i + 1]) + Double(p[i + 2])) / 3 / a)
        }
        return (light, try #require(ctx.makeImage()))
    }

    /// The main-thread time since `start`, with the run loop turns a change causes: SwiftUI's updates, AppKit's layout and
    /// display and the commit, polled without waiting.
    private func measure(since start: ContinuousClock.Instant) -> Double {
        for _ in 0..<4 { CFRunLoopRunInMode(.defaultMode, 0, true) }
        return elapsed(since: start)
    }

    private func elapsed(since start: ContinuousClock.Instant) -> Double { (ContinuousClock.now - start) / .milliseconds(1) }

    private func settle(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    private func f(_ v: Double) -> String { String(format: "%.1f", v) }

    /// A kept part's place, for the parts that are a page's first part.
    static func place(_ key: String) -> (String, AppPlace)? { AppPage(rawValue: key).map { (key, AppPlace($0)) } }

    static func deck(in view: NSView) -> PageDeck? {
        (view as? PageDeck) ?? view.subviews.lazy.compactMap { deck(in: $0) }.first
    }
}
}
#endif
