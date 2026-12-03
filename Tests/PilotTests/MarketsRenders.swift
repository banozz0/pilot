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
}
}
#endif
