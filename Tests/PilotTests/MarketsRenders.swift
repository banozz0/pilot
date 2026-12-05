#if DEBUG
import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// Markets' popover and page as Pilot draws what the extension really prints (Sven, 2026-12-03: "how can i make the
/// markets one look better"). `PILOT_MARKETS_BLOCKS` is a folder holding `popover.json` and `page.json`, or folders that
/// each do, as `catalogue/scripts/markets-fixture.py` writes them from `catalogue/extensions/markets/main.py`, decoded by
/// the decoder a widget's answer goes through (the surfaces' own). Each in Instrument, dark, Dracula and light, the page
/// also 640 pt wide. Opt-in like the other renders:
/// `CFFIXED_USER_HOME=<tmp> PILOT_RENDER_DIR=<tmp> PILOT_MARKETS_BLOCKS=<dir> swift test --filter MarketsRenders`
extension SharedLook {
@MainActor
@Suite("Markets renders")
struct MarketsRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment

    /// The blocks printed in `name`.json in `folder`, as Pilot reads them.
    static func blocks(_ name: String, in folder: URL) throws -> [Extension.Block] {
        let printed = try String(contentsOf: folder.appendingPathComponent("\(name).json"), encoding: .utf8)
        guard case .blocks(let blocks) = Widget.answer(#"{"type":"blocks","blocks":\#(printed)}"#) else {
            Issue.record("\(folder.lastPathComponent)/\(name).json is no blocks answer")
            return []
        }
        return blocks
    }

    /// The fixtures: the folder itself when it holds a popover's blocks, else each folder in it that does, by name.
    static func fixtures() throws -> [(name: String, folder: URL)] {
        let root = URL(fileURLWithPath: try #require(env["PILOT_MARKETS_BLOCKS"]))
        let has = { (folder: URL) in FileManager.default.fileExists(atPath: folder.appendingPathComponent("popover.json").path) }
        if has(root) { return [("", root)] }
        let inside = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter(has)
        return inside.sorted { $0.lastPathComponent < $1.lastPathComponent }.map { ($0.lastPathComponent + "-", $0) }
    }

    @Test("Markets' popover and page in Instrument, dark, Dracula and light, the page wide and narrow",
          .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil && env["PILOT_MARKETS_BLOCKS"] != nil))
    func render() async throws {
        let out = try ExtensionSurfaceRenders.out("markets")
        let look = Look.shared
        let saved = (look.themeID, look.style, look.glass)
        look.glass = false
        defer { (look.themeID, look.style, look.glass) = saved }
        let dir = try ExtensionSurfaceTests.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exts = dir.appending(path: "Extensions"), storage = ExtensionSurfaceTests.storage(dir)
        try ExtensionSurfaceTests.write("markets", title: "Markets", in: exts)
        let item = ExtensionBar.Item(id: "markets", title: "Markets", icon: "📈", hasPage: true, answer: nil, problem: nil)
        let fixtures = try Self.fixtures()
        #expect(!fixtures.isEmpty)
        for (name, folder) in fixtures {
            let popover = try Self.blocks("popover", in: folder), page = try Self.blocks("page", in: folder)
            #expect(!popover.isEmpty && !page.isEmpty)
            for (theme, shade) in [("tokyo-night", "dark"), ("dracula", "dracula"), ("porcelain", "light")] {
                (look.themeID, look.style) = (theme, .instrument)
                let tokens = StyleTokens.of(.instrument, theme: look.theme)
                let model = ExtensionPopoverModel(id: "markets", folder: exts, storage: storage, run: { _, _, _ in .blocks(popover) })
                await model.open()
                try writeRender(ExtensionPopoverView(item: item, model: model).styled(.barPopovers, look: look).pilotTheme(look: look).padding(24)
                    .background(Color(tokens.colors.canvas)), to: out.appendingPathComponent("\(name)popover-\(shade).png"), wait: 0.6)
                let pageModel = ExtensionPageModel(id: "markets", folder: exts, storage: storage, run: { _, _ in .blocks(page) })
                await pageModel.refresh()
                for (width, size) in [(900.0, ""), (640.0, "-narrow")] where shade == "dark" || size.isEmpty {
                    try writeRender(SurfaceGround { ExtensionSurfacePage(id: "markets", onScreen: false, model: pageModel) { _ in }.frame(width: width, height: 620) }
                        .styled(.page(.extensions), look: look).pilotTheme(look: look), to: out.appendingPathComponent("\(name)page-\(shade)\(size).png"), wait: 0.6)
                }
            }
        }
    }

    /// Over a busy photo (Sven, 2026-12-04: "just visually it can look better"): each fixture's popover, dark and light,
    /// on glass at Blur Off (its face Pilot's own tint) over the photo blurred, the stand-in for the blur an offscreen window
    /// does not draw; beside the Desk's own Markets tile, Large, on the same photo. `<fixture>photo-<shade>.png`.
    @Test("Markets' popover and the Desk tile over a busy photo, dark and light",
          .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil && env["PILOT_MARKETS_BLOCKS"] != nil))
    func overPhoto() async throws {
        let out = try ExtensionSurfaceRenders.out("markets")
        let look = Look.shared
        let saved = (look.themeID, look.style, look.glass, look.glassBlur)
        defer { (look.themeID, look.style, look.glass, look.glassBlur) = saved }
        let dir = try ExtensionSurfaceTests.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exts = dir.appending(path: "Extensions"), storage = ExtensionSurfaceTests.storage(dir)
        try ExtensionSurfaceTests.write("markets", title: "Markets", in: exts)
        let item = ExtensionBar.Item(id: "markets", title: "Markets", icon: "📈", hasPage: true, answer: nil, problem: nil)
        let size = CGSize(width: 900, height: 560)
        for (name, folder) in try Self.fixtures() {
            let popover = try Self.blocks("popover", in: folder)
            for (theme, shade, light) in [("tokyo-night", "dark", false), ("porcelain", "light", true)] {
                (look.themeID, look.style, look.glass, look.glassBlur) = (theme, .instrument, true, .off)
                #expect(look.extensionGlass)
                let model = ExtensionPopoverModel(id: "markets", folder: exts, storage: storage, run: { _, _, _ in .blocks(popover) })
                await model.open()
                let tile = WidgetTileModel()
                tile.title = "Markets"; tile.markets = WidgetRenders.board(["pair:BITSTAMP:BTCUSD"])
                let scene = ZStack(alignment: .topLeading) {
                    Self.photo(light: light, size: size)
                    HStack(alignment: .top, spacing: 40) {
                        ExtensionPopoverView(item: item, model: model).styled(.barPopovers, look: look).pilotTheme(look: look)
                            .background { Self.blurred(light: light, size: size, radius: 14).padding(.top, PopoverMetrics.arrowHeight) }
                        WidgetTile(model: tile, look: look).frame(width: 340, height: 340).styled(.hud).pilotTheme(look: look)
                            .background { Self.blurred(light: light, size: size, radius: DeskKit.radius) }
                    }
                    .padding(32)
                }
                .frame(width: size.width, height: size.height)
                .coordinateSpace(.named("photo"))
                try writeRender(scene, to: out.appendingPathComponent("\(name)photo-\(shade).png"), wait: 0.8)
            }
        }
    }

    /// A busy made-up photo, the same every run: foliage-like bokeh, light spots and dark leaves, green over shade (as Sven's
    /// wallpaper) or a bright sunlit one.
    /// `blur` blurs it inside its Canvas: an offscreen window draws no layer filter, so `.blur` would do nothing.
    static func photo(light: Bool, size: CGSize, blur: CGFloat = 0) -> some View {
        Canvas { context, box in
            if blur > 0 { context.addFilter(.blur(radius: blur)) }
            context.fill(Path(CGRect(origin: .zero, size: box)), with: .linearGradient(
                Gradient(colors: light ? [Color(red: 0.93, green: 0.9, blue: 0.72), Color(red: 0.55, green: 0.75, blue: 0.5)]
                                       : [Color(red: 0.05, green: 0.16, blue: 0.08), Color(red: 0.3, green: 0.5, blue: 0.18)]),
                startPoint: .zero, endPoint: CGPoint(x: box.width, y: box.height)))
            var seed: UInt64 = light ? 7 : 3
            func next() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 33) / Double(1 << 31) }
            for i in 0..<140 {
                let r = 8 + next() * 70, x = next() * box.width, y = next() * box.height
                let bright = next() > (light ? 0.35 : 0.6)
                let colour = bright ? Color(red: 0.75 + next() * 0.25, green: 0.85 + next() * 0.15, blue: 0.4 + next() * 0.5)
                                    : Color(red: 0.02, green: 0.1 + next() * 0.25, blue: 0.03)
                var layer = context
                if i % 3 != 0 { layer.addFilter(.blur(radius: 2 + next() * 10)) }
                layer.opacity = 0.35 + next() * 0.6
                layer.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * (i % 4 == 0 ? 0.5 : 2))), with: .color(colour))
            }
        }
        .frame(width: size.width, height: size.height)
    }

    /// The blur's stand-in: the photo under a panel blurred, in its shape.
    static func blurred(light: Bool, size: CGSize, radius: CGFloat) -> some View {
        GeometryReader { g in
            let f = g.frame(in: .named("photo"))
            photo(light: light, size: size, blur: 22).offset(x: -f.minX, y: -f.minY)
                .frame(width: f.width, height: f.height, alignment: .topLeading)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }
}
}
#endif
