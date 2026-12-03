#if DEBUG
import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// Markets' popover and page as Pilot draws what the extension really prints (Sven, 2026-12-03: "how can i make the
/// markets one look better"): its blocks are read from `PILOT_MARKETS_BLOCKS`, a folder holding `popover.json` and
/// `page.json` as `catalogue/extensions/markets/main.py` printed them, decoded by the decoder a widget's answer goes through
/// (the surfaces' own). Each in Instrument, dark and light. Opt-in like the other renders:
/// `CFFIXED_USER_HOME=<tmp> PILOT_RENDER_DIR=<tmp> PILOT_MARKETS_BLOCKS=<dir> swift test --filter MarketsRenders`
extension SharedLook {
@MainActor
@Suite("Markets renders")
struct MarketsRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment

    /// The blocks printed in `name`.json, as Pilot reads them.
    static func blocks(_ name: String) throws -> [Extension.Block] {
        let folder = URL(fileURLWithPath: try #require(env["PILOT_MARKETS_BLOCKS"]))
        let printed = try String(contentsOf: folder.appendingPathComponent("\(name).json"), encoding: .utf8)
        guard case .blocks(let blocks) = Widget.answer(#"{"type":"blocks","blocks":\#(printed)}"#) else {
            Issue.record("\(name).json is no blocks answer")
            return []
        }
        return blocks
    }

    @Test("Markets' popover and page in Instrument, dark and light",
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
        let popover = try Self.blocks("popover"), page = try Self.blocks("page")
        #expect(!popover.isEmpty && !page.isEmpty)
        let item = ExtensionBar.Item(id: "markets", title: "Markets", icon: "📈", hasPage: true, answer: nil, problem: nil)
        for (theme, shade) in [("tokyo-night", "dark"), ("dracula", "dracula"), ("porcelain", "light")] {
            (look.themeID, look.style) = (theme, .instrument)
            let tokens = StyleTokens.of(.instrument, theme: look.theme)
            let model = ExtensionPopoverModel(id: "markets", folder: exts, storage: storage, run: { _, _, _ in .blocks(popover) })
            await model.open()
            try writeRender(ExtensionPopoverView(item: item, model: model).styled(.barPopovers, look: look).pilotTheme(look: look).padding(24)
                .background(Color(tokens.colors.canvas)), to: out.appendingPathComponent("popover-\(shade).png"), wait: 0.6)
            let pageModel = ExtensionPageModel(id: "markets", folder: exts, storage: storage, run: { _, _ in .blocks(page) })
            await pageModel.refresh()
            try writeRender(SurfaceGround { ExtensionSurfacePage(id: "markets", onScreen: false, model: pageModel) { _ in }.frame(width: 900, height: 620) }
                .styled(.page(.extensions), look: look).pilotTheme(look: look), to: out.appendingPathComponent("page-\(shade).png"), wait: 0.6)
        }
    }
}
}
#endif
