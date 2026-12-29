#if DEBUG
import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import WebApps
@testable import Pilot

/// Tools › Extras offscreen (Sven's pick A, 2026-12-27), opt-in like the other renders: the page with a tool picked in Tokyo
/// Night and Porcelain, Shake to dim's desktop with its blur, every tool in the whole window at its first size, the widest
/// two at its smallest, and the places the tools that left Extras went to. Stores of their own in a moved home; nothing is dimmed or drawn on screen.
/// `CFFIXED_USER_HOME=<tmp> PILOT_RENDER_DIR=<tmp> swift test -j 3 --filter ExtrasPageRenders`
extension SharedLook {
@MainActor
@Suite("Extras page renders")
struct ExtrasPageRenders {
    /// Build 4160's card grew a row for each hidden app and left the page's other column empty beside it.
    @Test("The hidden apps' card is as tall with 60 apps as with none")
    func hiddenAppsCardHeight() {
        func height(_ count: Int) -> CGFloat {
            let store = HiddenApps(defaults: UserDefaults(suiteName: testSuite())!)
            store.set(["com.apple.finder", "com.apple.Safari"].prefix(count) + (0..<max(0, count - 2)).map { "com.example.gone-\($0)" })
            return NSHostingController(rootView: HiddenAppsBlock(store: store)).sizeThatFits(in: CGSize(width: 460, height: 10_000)).height
        }
        #expect(height(0) > 0 && height(0) == height(60) && height(0) == height(1))
    }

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
            try writeRender(ExtrasPage(tools: tools).styled(.page(.extras), look: look).frame(width: page, height: 700, alignment: .top)
                                .pilotTheme(look: look).background(Theme.background),
                            to: dir.appendingPathComponent("page-\(theme).png"), wait: 0.6)
        }
        look.themeID = "tokyo-night"
        LookRenders.mirror(look, spot: nil)
        for tool in SmallTool.extras {
            try writeRender(ExtraPopup(tool: tool, tools: tools).environment(try SharedLook.HomeRenders.engine()).styled(.page(.extras), look: look).pilotTheme(look: look).background(Theme.background),
                            to: dir.appendingPathComponent("popup-\(tool.id).png"), wait: 0.6)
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
            let moved: [(String, AppPlace)] = name == "least" ? [] : [("files-folders", AppPlace(.folders)), ("files-openWith", AppPlace(.openWith)),
                ("system", AppPlace(.keepAwake)), ("binds-lock", AppPlace(.cleaning)), ("look-effects", AppPlace(.cursorEffects)),
                ("pilot-hidden", AppPlace(.hiddenApps)), ("pilot-tools", AppPlace(.helpers)), ("upkeep", AppPlace(.installLists)), ("voice", AppPlace(.voice))]
            // The cards alone: a tool's popup is a window of its own, drawn above without one.
            for (part, place) in [("cards", AppPlace(.extras))] + moved {
                model.go(place)
                RunLoop.main.run(until: Date().addingTimeInterval(0.8))
                frame.layoutSubtreeIfNeeded()
                try #require(snapshot(frame, scale: 2)?.representation(using: .png, properties: [:]))
                    .write(to: dir.appendingPathComponent("window-\(name)-\(part).png"))
            }
        }
    }

    /// The pages with a card whose list can run long, filled up (build 4160's column of hidden apps, Sven 2026-12-27): the
    /// Pilot page with none, 3, 40 and 60 hidden apps and with Acknowledgements open, the hidden apps' sheet, 15 web apps, 50
    /// runs. Stores of their own, so nothing is hidden; the icons are this Mac's apps'.
    @Test("Long lists keep their pages level", .enabled(if: opted))
    func renderLongLists() async throws {
        let (look, base) = try LookRenders.setUp()
        defer { LookRenders.resetShared() }
        let dir = base.deletingLastPathComponent().appendingPathComponent("long")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let engine = try SharedLook.HomeRenders.engine()
        engine.gate.seed(trusted: true)
        // A real list is mostly macOS's own apps, and two from Applications, which this store cannot hide in Finder.
        let every = await AppsModule.pickableAppsOffMain(hidden: true)
        let own = every.filter { AppsModule.url(forBundle: $0.bundle)?.path.hasPrefix("/System/") == true }
        let apps = every.filter { app in !own.contains { $0.bundle == app.bundle } }.prefix(2) + own
        try #require(apps.count >= 40)
        func store(_ count: Int) -> HiddenApps {
            let store = HiddenApps(defaults: UserDefaults(suiteName: testSuite())!)
            store.set((0..<count).map { apps.indices.contains($0) ? apps[$0].bundle : "com.example.gone-\($0)" })
            return store
        }
        func shot(_ name: String, _ view: some View, width: CGFloat, height: CGFloat? = nil) throws {
            try writeRender(view.environment(engine).styled(.page(.general), look: look).frame(width: width, height: height, alignment: .top)
                                .pilotTheme(look: look).background(Theme.background),
                            to: dir.appendingPathComponent("\(name).png"), wait: 1)
        }
        look.themeID = "tokyo-night"
        LookRenders.mirror(look, spot: nil)
        for (name, width, height) in [("least", AppWindowController.minSize.width, CGFloat(3000)), ("first", AppWindowController.size.width, 2000), ("wide", 1590, 1500)] {
            try shot("pilot-\(name)-40", GeneralPage(hiddenApps: store(40)), width: width, height: height)
        }
        for count in [0, 3, 60] {
            for (name, width) in [("first", AppWindowController.size.width), ("wide", 1590)] {
                try shot("pilot-\(name)-\(count)", GeneralPage(hiddenApps: store(count)), width: width, height: 1500)
            }
        }
        try shot("pilot-first-acknowledgements", GeneralPage(acknowledgementsOpen: true, hiddenApps: store(40)), width: AppWindowController.size.width, height: 2000)
        let all = every.map { HiddenAppsSheet.Item(bundle: $0.bundle, name: $0.name) }
        for theme in ["tokyo-night", "porcelain"] {
            look.themeID = theme
            LookRenders.mirror(look, spot: nil)
            for (name, sheet) in [("40", HiddenAppsSheet(store: store(40))), ("3", HiddenAppsSheet(store: store(3))), ("search", HiddenAppsSheet(store: store(60), query: "ca")),
                                  ("picked", HiddenAppsSheet(store: store(40), picked: 8, moved: all.last)), ("empty", HiddenAppsSheet(store: store(0), side: .hidden)),
                                  ("more", HiddenAppsSheet(store: store(3), side: .more, installed: all))] {
                try shot("sheet-\(name)-\(theme)", sheet.pilotSheet(), width: 640)
            }
        }
        look.themeID = "tokyo-night"
        LookRenders.mirror(look, spot: nil)
        let made = try (1...15).map { n in
            let spec = try WebAppSpec(name: "Site \(n)", url: "https://site\(n).example")
            return InstalledWebApp(spec: spec, bundleID: spec.bundleID, location: URL(filePath: "/Applications/Site \(n).app"))
        }
        for count in [3, 15] { try shot("webapps-\(count)", WebAppsSettingsView(apps: Array(made.prefix(count))), width: 1590 - InstrumentFrame.listWidth - 1, height: 1300) }
        for n in 1...60 { DictationVocabulary.shared.learn("Brandname\(n)") }
        for n in 1...30 { _ = FileSearchSettings.shared.add("Folder\(n)") }
        try shot("voice-wide", VoicePage(), width: 1590, height: 1300)
        try shot("files-wide", ConvertPage(), width: 1590, height: 1300)
        let history = ClipboardHistory(defaults: UserDefaults(suiteName: testSuite())!)
        var settings = history.settings
        settings.ignoredApps = every.prefix(15).map(\.bundle)
        history.apply(settings)
        try shot("clipboard-wide", ClipboardSettingsView(history: history), width: 1590, height: 1500)
        let runs = FileManager.default.temporaryDirectory.appending(path: "long-runs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: runs) }
        let reports = ReportStore(folder: runs)
        for n in 0..<50 {
            try reports.finished(RunReport(kind: n.isMultiple(of: 3) ? .clean : .update, title: "Update all", command: "brew upgrade",
                                        started: .now.addingTimeInterval(Double(-n) * 86_400), items: (0..<(n == 30 ? 25 : 3)).map { .init(name: "package-\($0)", from: "2.1", to: "2.2") }),
                                 output: String(repeating: "==> Upgrading a package\n", count: 40))
        }
        for (name, width) in [("least", AppWindowController.minSize.width), ("first", AppWindowController.size.width), ("wide", 1590)] {
            ReportPick.shared.id = name == "wide" ? reports.list().dropFirst(30).first?.id : nil
            try shot("upkeep-\(name)", UpkeepPage(store: reports, mole: true, homebrew: true), width: width, height: 1700)
        }
    }
}
}
#endif
