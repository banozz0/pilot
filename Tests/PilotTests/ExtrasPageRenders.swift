#if DEBUG
import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// Tools › Extras offscreen (spec extras-page T7, T8), opt-in like the other renders: the cards, some of them on, and
/// Shake to dim's page in Tokyo Night and Porcelain; each picture at five moments of its loop; the large desktop with its
/// blur; the head of a tool's page; and both pages in the whole window, smallest and first size, with every page of the second set. Stores of their own in a
/// moved home; nothing is dimmed or drawn on screen.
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
        for tool in SmallTool.allCases { tools.set(tool, on: [.shakeToDim, .dictation, .canvas, .terminalDrop, .keepAwake, .desktopWidgets, .folderDesigns, .bitwarden].contains(tool)) }
        func shot(_ view: some View, _ name: String, width: CGFloat, height: CGFloat? = nil) throws {
            LookRenders.mirror(look, spot: nil)
            try writeRender(view.styled(.page(.extras), look: look).frame(width: width, height: height, alignment: .top)
                                .pilotTheme(look: look).background(Theme.background),
                            to: dir.appendingPathComponent("\(name).png"), wait: 0.6)
        }
        let page = AppWindowController.size.width - InstrumentFrame.listWidth - 1
        for theme in ["tokyo-night", "porcelain"] {
            look.themeID = theme
            try shot(ExtrasPage(tools: tools), "cards-\(theme)", width: page, height: 860)
            try shot(ShakeToDimPage(look: look, tools: tools), "shake-\(theme)", width: page, height: 760)
        }
        try shot(ExtrasPage(tools: tools), "cards-narrow", width: AppWindowController.minSize.width - InstrumentFrame.listWidth - 1, height: 1500)
        look.themeID = "tokyo-night"
        // Each picture's loop, a row a tool: how it stands still, then four moments on.
        try shot(VStack(spacing: 8) {
            ForEach(SmallTool.allCases) { tool in
                HStack(spacing: 8) { ForEach([0, 0.72, 1.15, 1.9, 2.7], id: \.self) { ToolPicture(tool: tool, t: $0) } }
            }
        }.padding(12), "loops", width: 1180)
        try shot(VStack(spacing: 8) {
            ShakeStage(look: look, at: 0.62); ShakeStage(look: look, at: 1.6)
            ExtraHead(tool: .rings, tools: tools); ExtraHead(tool: .canvas, tools: tools)
        }.padding(12), "stage-and-heads", width: page)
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
            let second: [SmallTool] = name == "least" ? [] : [.keepAwake, .zoomBox, .keyboardLock, .desktopWidgets, .webApps, .folderDesigns, .bitwarden, .lazygit]
            for (part, place) in [("cards", AppPlace(.extras)), ("shake", AppPlace(.focusedDim))] + second.map({ ($0.id, AppPlace($0.place)) }) {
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
