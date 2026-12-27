#if DEBUG
import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// Tools › Extras offscreen (Sven's pick A, 2026-12-27), opt-in like the other renders: the page with a tool picked in Tokyo
/// Night and Porcelain, Shake to dim's desktop with its blur, every tool in the whole window at its first size, the widest
/// two at its smallest, and the places the tools that left Extras went to. Stores of their own in a moved home; nothing is dimmed or drawn on screen.
/// `CFFIXED_USER_HOME=<tmp> PILOT_RENDER_DIR=<tmp> swift test -j 3 --filter ExtrasPageRenders`
extension SharedLook {
@MainActor
@Suite("Extras page renders")
struct ExtrasPageRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment
    nonisolated static let opted = env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil

    @Test("Extras renders in two themes", .enabled(if: opted))
    func render() throws {
        let (look, base) = try LookRenders.setUp()
        defer { LookRenders.resetShared() }
        let dir = base.deletingLastPathComponent().appendingPathComponent("extras")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let rig = SmallToolsTests.Rig(), tools = rig.tools
        tools.look = { look }
        for tool in SmallTool.extras { tools.set(tool, on: [.readAloud, .shakeToDim, .canvas, .terminalDrop, .desktopWidgets].contains(tool)) }
        let page = AppWindowController.size.width - InstrumentFrame.listWidth - 1
        for theme in ["tokyo-night", "porcelain"] {
            look.themeID = theme
            LookRenders.mirror(look, spot: nil)
            try writeRender(ExtrasPage(section: .terminalDrop, tools: tools).styled(.page(.extras), look: look).frame(width: page, height: 700, alignment: .top)
                                .pilotTheme(look: look).background(Theme.background),
                            to: dir.appendingPathComponent("page-\(theme).png"), wait: 0.6)
        }
        // The stage once more by ImageRenderer, which draws the windows' blur; `cacheDisplay` above leaves it out.
        for theme in ["tokyo-night", "porcelain"] {
            look.themeID = theme
            LookRenders.mirror(look, spot: nil)
            let blurred = ImageRenderer(content: ShakeStage(look: look).padding(.bottom, 14).styled(.page(.extras), look: look).frame(width: page)
                .pilotTheme(look: look).background(Theme.background))
            blurred.scale = 2
            try #require(blurred.nsImage?.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?.representation(using: .png, properties: [:]))
                .write(to: dir.appendingPathComponent("stage-blur-\(theme).png"))
        }
    }

    @Test("Extras in the whole window, smallest and first size", .enabled(if: opted))
    func renderWindow() throws {
        let (_, base) = try LookRenders.setUp()
        defer { LookRenders.resetShared() }
        let dir = base.deletingLastPathComponent().appendingPathComponent("extras")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let engine = try SharedLook.HomeRenders.engine()
        let model = AppWindowModel(defaults: try #require(UserDefaults(suiteName: testSuite())))
        let window = AppWindowController.makeWindow(content: NSHostingView(rootView: AppWindowView(model: model).environment(engine)))
        defer { window.close() }
        let frame = try #require(window.contentView?.superview)
        Look.shared.themeID = "tokyo-night"
        AppWindowController.applyLook(.shared, to: window)
        for (name, size) in [("least", AppWindowController.minSize), ("first", AppWindowController.size)] {
            window.setContentSize(size)
            let tools: [SmallTool] = name == "least" ? [.shakeToDim, .rings, .diskImages] : SmallTool.extras
            let moved: [(String, AppPlace)] = name == "least" ? [] : [("files-folders", AppPlace(.folders)), ("files-openWith", AppPlace(.openWith)),
                ("system", AppPlace(.keepAwake)), ("binds-lock", AppPlace(.cleaning)), ("look-effects", AppPlace(.cursorEffects)),
                ("pilot-hidden", AppPlace(.hiddenApps)), ("pilot-tools", AppPlace(.helpers)), ("upkeep", AppPlace(.installLists)), ("voice", AppPlace(.voice))]
            for (part, place) in tools.map({ ($0.id, AppPlace($0.place)) }) + moved {
                model.go(place)
                RunLoop.main.run(until: Date().addingTimeInterval(0.8))
                frame.layoutSubtreeIfNeeded()
                try #require(snapshot(frame, scale: 2)?.representation(using: .png, properties: [:]))
                    .write(to: dir.appendingPathComponent("window-\(name)-\(part).png"))
            }
        }
    }
}
}
#endif
