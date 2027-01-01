#if DEBUG
import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// Home in the panel (pilot-ui-redesign T6, round 2's shots 7c-home and 7c-search), opt-in like the other renders: the
/// window at the panel's 780 by 560 in Tokyo Night and Porcelain, on Home at rest (the four switches and Jump back in),
/// on Home searching "border" (the grouped results with their values), Tools › Captures with the same words in its
/// field's drop (⌘F on any tab), and Tools › Captures after Return on "After a capture", its row ringed. Seeded in a moved home: the mockup's
/// workspaces and binds (fakes; nothing reaches the tiler or the clipboard), a schema on the render's own engine, and
/// two settings changed last. Its `engine()` and `seedPresets()` seed the other renders too.
/// `CFFIXED_USER_HOME=<fresh dir> PILOT_RENDER_DIR=<fresh dir> swift test --filter HomeRenders`
extension SharedLook {
@MainActor
@Suite("Home renders")
struct HomeRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment

    /// A clock the renders' timer reads.
    final class Clock: @unchecked Sendable { var now = Date() }

    /// The mockup's windows: Ghostex and Ghostty side by side on 1, Telegram and Zen on 2, Spotify on 4.
    static let windows = """
    [{"window-id": 1, "app-name": "Ghostex", "app-bundle-id": "com.madda.ghostex.gpui", "app-pid": 1, "workspace": "1", "monitor-id": 1,
      "window-layout": "h_tiles", "window-title": "pilot · Home and Stats mockups"},
     {"window-id": 2, "app-name": "Ghostty", "app-bundle-id": "com.mitchellh.ghostty", "app-pid": 2, "workspace": "1", "monitor-id": 1,
      "window-layout": "h_tiles", "window-title": "~/code/pilot"},
     {"window-id": 3, "app-name": "Telegram", "app-bundle-id": "com.tdesktop.Telegram", "app-pid": 3, "workspace": "2", "monitor-id": 1,
      "window-layout": "h_tiles", "window-title": "Telegram"},
     {"window-id": 4, "app-name": "Zen", "app-bundle-id": "app.zen-browser.zen", "app-pid": 4, "workspace": "2", "monitor-id": 1,
      "window-layout": "h_tiles", "window-title": "GitHub"},
     {"window-id": 5, "app-name": "Spotify", "app-bundle-id": "rocks.spotifast.Spotifast", "app-pid": 5, "workspace": "4", "monitor-id": 1,
      "window-layout": "h_tiles", "window-title": "Spotify"}]
    """

    /// Ten windows across workspaces 1 to 4, Sven's apps, as the page renders seed the tiler (from the Toybox Home renders,
    /// gone with Home's blocks in pilot-ui-redesign T6).
    static let tenWindows: String = {
        let rows: [(String, String, String)] = [
            ("Ghostty", "com.mitchellh.ghostty", "1"), ("Ghostex", "com.madda.ghostex.gpui", "1"),
            ("Zen", "app.zen-browser.zen", "2"), ("Claude", "com.anthropic.claudefordesktop", "2"),
            ("Obsidian", "md.obsidian", "3"), ("Notes", "com.apple.Notes", "3"), ("Reminders", "com.apple.reminders", "3"),
            ("Telegram", "com.tdesktop.Telegram", "4"), ("Vesktop", "dev.vencord.vesktop", "4"), ("Spotify", "rocks.spotifast.Spotifast", "4"),
        ]
        return "[" + rows.enumerated().map { i, row in
            """
            {"window-id": \(i + 1), "app-name": "\(row.0)", "app-bundle-id": "\(row.1)", "app-pid": \(i + 1), "workspace": "\(row.2)", \
            "monitor-id": 1, "window-layout": "h_tiles", "window-title": "\(row.0)"}
            """
        }.joined(separator: ",") + "]"
    }()

    /// The engine with the mockup's binds, workspaces and presses.
    static func engine() throws -> Engine {
        let engine = Engine()
        // Only the tiler's answer is left to need you: the test process has no Accessibility grant, and another app may
        // hold secure input.
        engine.gate.seed(trusted: true)
        engine.secureInput.seed(active: false)
        // My binds is listed only for a file that already holds it (SH8), as Sven's does.
        try Data(#"{"version": 3, "preset": "myBinds", "binds": []}"#.utf8).write(to: engine.binds.fileURL)
        engine.binds.load()
        for (bundle, key) in [("com.tdesktop.Telegram", "t"), ("app.zen-browser.zen", "b"), ("com.madda.ghostex.gpui", "g"),
                              ("cc.ffitch.shottr", "i"), ("dev.empryo.desktop", "z"), ("rocks.spotifast.Spotifast", "m")] {
            engine.binds.replace(AppsModule.openID(bundle: bundle), with: Key(key))
        }
        let windows = try AeroWindow.parse(Self.windows)
        engine.observers.tiler.seed(focused: "1", occupied: OccupiedWorkspace.list(windows), windows: windows)
        // Today: the mockup's busiest binds, pressed between 8 and 11.
        var today = TodayPresses()
        let midnight = Calendar.current.startOfDay(for: .now)
        let counts: [(String, Int)] = [("apps.terminal", 38), (AppsModule.openID(bundle: "app.zen-browser.zen"), 31), ("captures.area", 22),
                                       ("workspaces.go:1", 19), ("windows.close", 14), ("apps.clipboard", 8), ("windows.focusNext", 7),
                                       ("apps.launcher", 5)]
        let hours = [8, 9, 9, 9, 10, 10, 10, 10, 11, 11]
        var n = 0
        for (action, count) in counts {
            for _ in 0..<count {
                today.count(action, at: midnight.addingTimeInterval(Double(hours[n % hours.count]) * 3600 + Double(n % 50) * 60))
                n += 1
            }
        }
        engine.seedToday(today)
        engine.seedCounts(allTime(engine))
        return engine
    }

    /// Every Hyper bind pressed, each less than the one before it, but Talk and mark up, or the bind of the highest code.
    static func allTime(_ engine: Engine) -> [String: Int] {
        let bound = BindsKeyboard.bound(store: engine.binds.store, layer: .hyper).sorted { $0.key < $1.key }.compactMap(\.value.first)
        let never = bound.contains("captures.talkMarkup") ? "captures.talkMarkup" : bound.last
        return Dictionary(bound.enumerated().map { ($1, $1 == never ? 0 : Int(5200 / pow(1.16, Double($0 * 7 % bound.count)))) }, uniquingKeysWith: max)
    }

    /// The mockup's workspace names, in the moved home before the engine reads them.
    static func seedPresets() throws {
        var contents = WorkspacePresetStore.Contents()
        let app = { (bundle: String, name: String) in WorkspacePreset.App(bundleId: bundle, name: name, percent: 50) }
        contents.assign(WorkspacePreset(name: "Work", apps: [app("com.madda.ghostex.gpui", "Ghostex"), app("com.mitchellh.ghostty", "Ghostty")], layout: .scrolling), to: "1")
        contents.assign(WorkspacePreset(name: "Chat", apps: [app("com.tdesktop.Telegram", "Telegram"), app("app.zen-browser.zen", "Zen")], layout: .mainStack), to: "2")
        contents.assign(WorkspacePreset(name: "Music", apps: [app("rocks.spotifast.Spotifast", "Spotify")], layout: nil), to: "4")
        try FileManager.default.createDirectory(at: WorkspacePresetStore.standard.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try WorkspacePresetStore.standard.save(contents)
    }

    static let looks: [(name: String, theme: String)] = [("dark", "tokyo-night"), ("light", "porcelain")]

    /// The settings the render's Jump back in lists, newest first: short labels and whole sentences (home-layout).
    static let recent = ["capture.afterCapture", "look.windowBorder", "look.defocusPreset", "capture.historyCap", "look.windowBorderPreset",
                         "capture.autoScroll"]

    /// The window sizes Home is shot at besides the window's first (home-layout): a big tiled window, as Sven's on
    /// build 3160, and the smallest the window goes.
    static let sizes: [(name: String, size: NSSize)] = [("1700", NSSize(width: 1700, height: 1290)), ("1653", NSSize(width: 1653, height: 1235)),
                                                        ("1296", NSSize(width: 1296, height: 838)), ("1160", NSSize(width: 1160, height: 838)),
                                                        ("1000", NSSize(width: 1000, height: 900)),
                                                        ("min", AppWindowController.minSize)]

    /// The settings on the render's own engine, the stores in the moved home: Look, Captures and part 2 (Tiling's border
    /// among them), as the app's live schema registers them.
    static func schema(_ engine: Engine) -> SettingsSchema {
        let schema = SettingsSchema()
        schema.registerLook(.shared)
        schema.registerCaptures(.shared)
        schema.registerPart2(settings: engine.settings, list: engine.workspaceList, block: engine.pilotBlock, bar: .shared,
                             topBar: engine.topBar, wallpaper: .shared, pilotSwitch: engine.pilotSwitch,
                             notesIn: { _ in 0 }, changeNotes: { _ in })
        return schema
    }

    @Test("Home renders as shots 7c-home and 7c-search at 780 by 560, in Tokyo Night and Porcelain", .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil))
    func render() async throws {
        let home = try #require(Self.env["CFFIXED_USER_HOME"])
        try #require(NSHomeDirectory() == home, "the home directory did not move; refusing to start an engine on Sven's data")
        let dir = URL(fileURLWithPath: try #require(Self.env["PILOT_RENDER_DIR"])).appendingPathComponent("home")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        testApp()
        DisplayFaces.directory = LookThemeTests.fonts
        DisplayFaces.register()
        let toml = (home as NSString).appendingPathComponent(".aerospace.toml")
        if !FileManager.default.fileExists(atPath: toml) { FileManager.default.createFile(atPath: toml, contents: Data()) }
        try Self.seedPresets()
        try #require(WorkspacePresetStore.standard.url.path.hasPrefix(home), "the presets would land outside the moved home")

        let engine = try Self.engine()
        let schema = Self.schema(engine)
        var sources = HomeSources()
        // The shots' evening.
        let evening = Calendar.current.date(bySettingHour: 19, minute: 42, second: 0, of: .now) ?? .now
        sources.now = { _ in evening }
        sources.schema = { schema }
        sources.recent = { Self.recent }

        let look = Look.shared
        defer { look.themeID = PilotTheme.defaultID; look.style = .instrument }
        look.style = .instrument
        let model = AppWindowModel(defaults: UserDefaults(suiteName: "pilot.renders.home")!)
        let more = PanelMore()
        func open() -> NSWindow {
            AppWindowController.makeWindow(content: NSHostingView(rootView: AppWindowView(model: model, more: more)
                .environment(engine).environment(\.homeSources, sources)))
        }
        var window = open()
        defer { window.close() }
        var frame = try #require(window.contentView?.superview)
        window.setContentSize(AppWindowController.size)
        func shot(_ file: String, _ place: AppPlace = AppPlace(.home), query: String = "") throws {
            model.go(place)
            model.query = query
            RunLoop.main.run(until: Date().addingTimeInterval(0.9))
            frame.layoutSubtreeIfNeeded()
            let rep = try #require(snapshot(frame, scale: 2))
            try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(file).png"))
        }
        for (name, theme) in Self.looks {
            look.themeID = theme
            AppWindowController.applyLook(look, to: window)
            try shot("\(name)-home")
            try shot("\(name)-home-searching-border", query: "border")
            // ⌘F on another tab: the same results in the drop under its field.
            try shot("\(name)-captures-searching-border", AppPlace(.captures), query: "border")
            // Return on "After a capture": Tools › Captures, its row rung for 2 s (shot within the first second).
            let hit = try #require(SearchHits("after capture", engine: engine, schema: schema).rows.first { $0.id == "setting:capture.afterCapture" })
            model.open(hit)
            try #require(model.page == .captures && model.ringed == "capture.afterCapture")
            PanelTestSupport.pump(0.9)
            frame.layoutSubtreeIfNeeded()
            try #require(model.ringed == "capture.afterCapture", "the ring went before the shot")
            let rep = try #require(snapshot(frame, scale: 2))
            try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name)-captures-ringed.png"))
            for (suffix, size) in Self.sizes {
                window.setContentSize(size)
                try shot("\(name)-home-\(suffix)")
                if suffix == "1700" { try shot("\(name)-home-searching-border-\(suffix)", query: "border") }
            }
            window.setContentSize(AppWindowController.size)
        }
        // Glass at full transparency, at every size, then Command held on a page with the tab row, on Keys with its own, and
        // over More's card.
        let glass = (look.glass, look.transparency)
        (look.themeID, look.glass, look.transparency) = ("dracula", true, 100)
        defer { (look.glass, look.transparency) = glass }
        window.close()
        window = open()
        frame = try #require(window.contentView?.superview)
        AppWindowController.applyLook(look, to: window)
        for (suffix, size) in Self.sizes {
            window.setContentSize(size)
            try shot("glass-home-\(suffix)")
        }
        window.setContentSize(NSSize(width: 1296, height: 560))
        for place in [AppPlace(.captures), AppPlace(.binds)] {
            more.keysShown = false
            try shot("glass-\(place.page)-rest", place)
            more.keysShown = true
            // The Keys page's own bar draws again in a task, which the run loop alone never runs here.
            try await Task.sleep(for: .milliseconds(50))
            try shot("glass-\(place.page)-held", place)
        }
        window.setContentSize(AppWindowController.minSize)
        for held in [false, true] {
            model.go(AppPlace(.captures))
            PanelTestSupport.pump(0.3)
            (more.open, more.keysShown) = (true, held)
            try shot("glass-more-\(held ? "held" : "rest")", AppPlace(.captures))
        }
        (more.open, more.keysShown) = (false, false)
        model.query = ""
        try Self.firstVisit(engine: engine, sources: sources, look: look, to: dir)
    }

    /// How long Home takes to build, lay out and draw as a first visit does, alone in a host at the window's first size and
    /// at 1700 by 1290, in Tokyo Night: whole, and a piece at a time as PageDeck.buildInView builds it (passes until its
    /// 8 ms frame budget is spent, drawn, then the next frame), its first frame and the time until it is whole. The first
    /// run warms up and is left out, the median of the next nine is written to `home/first-visit.txt` (home-layout). A
    /// debug build's before-and-after measure, not the app's own milliseconds.
    static func firstVisit(engine: Engine, sources: HomeSources, look: Look, to dir: URL) throws {
        look.themeID = "tokyo-night"
        /// One build: whole (no stage), or staged, its first frame, its frames and the time until whole.
        func once(_ size: CGSize, staged: Bool) -> (first: Double, frames: Int, whole: Double) {
            drawingQoS()
            let stage = staged ? BuildStage() : nil
            stage?.inView = true
            let start = ContinuousClock.now
            let host = NSHostingView(rootView: HomePage { _ in }.environment(engine).environment(\.homeSources, sources)
                .environment(\.buildStage, stage)
                .styled(.page(.home)).frame(width: size.width, height: size.height).pilotTheme(look: look))
            host.frame = CGRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            var frames: [Double] = [], frameStart = start
            repeat {
                // PageDeck.step until the frame's budget is spent, at least once.
                repeat {
                    if let stage { stage.step += 1; stage.held = false; stage.tickets = 1 }
                    host.layoutSubtreeIfNeeded()
                    if let stage, stage.held, stage.tickets == 1, !stage.holders.isEmpty { stage.holders.removeLast() }
                } while stage?.held == true && ContinuousClock.now - frameStart < PageDeck.frameBudget
                host.display()
                CATransaction.flush()
                frames.append((ContinuousClock.now - frameStart) / .milliseconds(1))
                frameStart = .now
            } while stage?.held == true && frames.count < 60
            let whole = (ContinuousClock.now - start) / .milliseconds(1)
            window.close()
            PanelTestSupport.pump(0.05)
            return (frames[0], frames.count, whole)
        }
        func line(_ values: [Double]) -> String {
            String(format: "median %.1f ms (", values.sorted()[values.count / 2]) + values.map { String(format: "%.1f", $0) }.joined(separator: " ") + ")"
        }
        var lines: [String] = []
        for (name, size) in [("default", AppWindowController.size), ("1700", NSSize(width: 1700, height: 1290))] {
            _ = once(size, staged: false)
            let whole = (0..<9).map { _ in once(size, staged: false).whole }
            let staged = (0..<9).map { _ in once(size, staged: true) }
            lines.append("\(name) \(Int(size.width)) × \(Int(size.height)), whole: " + line(whole))
            lines.append("\(name) \(Int(size.width)) × \(Int(size.height)), first frame: " + line(staged.map(\.first))
                         + ", frames \(staged.map(\.frames).max() ?? 0), whole after " + line(staged.map(\.whole)))
        }
        try (lines + ["debug build"]).joined(separator: "\n").appending("\n").write(to: dir.appending(path: "first-visit.txt"), atomically: true, encoding: .utf8)
    }
}
}
#endif
