import AppKit
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// The app window on any of its pages, whole, as a Mac with a moved home shows it: names from `pilot open` in PILOT_PAGES.
/// `CFFIXED_USER_HOME=<tmp> PILOT_RENDER_DIR=<tmp> PILOT_PAGES=wallpapers,cursor swift test --filter AnyPageRenders`
/// PILOT_SIZES (`1296x838,1653x1235`) draws each page at those window sizes, not only the default; PILOT_NEW_MAC=1 draws them before
/// Accessibility is granted, PILOT_SCROLL=<points> scrolled down that far.
/// Settings come from `<CFFIXED_USER_HOME>/defaults.plist`, written by hand before the run.
extension SharedLook {
@MainActor @Suite("Any page renders", .serialized)
struct AnyPageRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment

    @Test("Each named page in the window", .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil && env["PILOT_PAGES"] != nil))
    func render() async throws {
        let (_, dir) = try LookRenders.setUp()
        let still = WallpaperScreen.thumbnail(try LookRenders.shippedPicture("tokyo-night"), size: 640)
        let model = AppWindowModel(defaults: try #require(UserDefaults(suiteName: testSuite())))
        let engine = try HomeRenders.engine()
        if Self.env["PILOT_NEW_MAC"] == "1" { engine.gate.seed(trusted: false) }
        // What Hub opens with is the running app's to say: every Mac's own apps stand in for it.
        let apps = [("Safari", "com.apple.Safari"), ("Mail", "com.apple.mail"), ("Notes", "com.apple.Notes")].map { MenuEntry(title: $0.0, target: .app($0.1)) }
        LauncherHome.shared.groups = ["Suggestions": apps, "apps": apps.reversed(), "actions": [MenuEntry(title: "Lock screen", target: .action("system.lock"))]]
        LauncherHome.shared.favourites = Array(apps.prefix(3))
        // Only the page's own state: no test changes the Mac's cursor (CursorSets.mayApply).
        CursorSets.shared.drawn = Self.env["PILOT_CURSOR"] == "1"
        let sizes = Self.env["PILOT_SIZES"]?.split(separator: ",").map { NSSizeFromString("{" + $0.replacing("x", with: ",") + "}") }
        let names = Self.env["PILOT_PAGES"]!.split(separator: ",").map(String.init)
        let window = AppWindowController.makeWindow(content: NSHostingView(rootView: AppWindowView(model: model)
            .environment(engine).environment(\.lookPreviewStill, still)))
        defer { window.close(); LookRenders.resetShared() }
        let frame = try #require(window.contentView?.superview), look = Look.shared
        for theme in ["tokyo-night", "porcelain"] {
            look.themeID = theme; look.glass = false
            AppWindowController.applyLook(look, to: window)
            for (size, name) in (sizes ?? [AppWindowController.size]).flatMap({ size in names.map { (size, $0) } }) {
                window.setContentSize(size)
                let at = sizes == nil ? "" : "-\(Int(size.width))"
                let place = try #require(AppPlace.named(name), "no page \(name)")
                // A popup is a window of its own, which macOS may put on the screen: only when asked for.
                if place.section?.popupCard != nil, Self.env["PILOT_POPUPS"] != "1" { continue }
                model.go(place)
                // Asleep first: what a page reads off the main thread comes back only then.
                try await Task.sleep(for: .seconds(0.9))
                PanelTestSupport.pump(0.3)
                if let down = Self.env["PILOT_SCROLL"].flatMap(Double.init) {
                    Self.scrolls(in: frame).forEach { $0.contentView.scroll(to: NSPoint(x: 0, y: down)); $0.reflectScrolledClipView($0.contentView) }
                    PanelTestSupport.pump(0.4)
                }
                frame.layoutSubtreeIfNeeded()
                try #require(snapshot(frame, scale: 2)?.representation(using: .png, properties: [:]))
                    .write(to: dir.appendingPathComponent("page-\(name)-\(theme)\(at).png"))
                // A place in a popup opens it: its own picture, then closed for the next page.
                let popup = window.attachedSheet
                if place.section?.popupCard != nil { #expect(popup != nil, "\(name) opened no popup") }
                guard let popup, let sheet = popup.contentView?.superview else { continue }
                sheet.layoutSubtreeIfNeeded()
                try #require(snapshot(sheet, scale: 2)?.representation(using: .png, properties: [:]))
                    .write(to: dir.appendingPathComponent("popup-\(name)-\(theme)\(at).png"))
                window.endSheet(popup)
                PanelTestSupport.pump(0.4)
            }
        }
    }

    private static func scrolls(in view: NSView) -> [NSScrollView] {
        view.subviews.flatMap { ($0 as? NSScrollView).map { [$0] } ?? scrolls(in: $0) }.filter { ($0.documentView?.frame.height ?? 0) > $0.contentSize.height + 1 }
    }

    /// The cards' popups, each drawn alone, so no window opens. `… PILOT_PAGES=popups swift test --filter AnyPageRenders`
    @Test("Each card's popup", .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil && env["PILOT_PAGES"] != nil))
    func popups() async throws {
        let (look, dir) = try LookRenders.setUp()
        defer { LookRenders.resetShared() }
        let engine = try HomeRenders.engine()
        let sound = SetupSound(audio: SetupSoundTests.FakeAudio()), displays = SetupDisplays(system: SetupDisplaysTests.FakeDisplays())
        sound.read(); displays.start()
        var floats = PilotBlock()
        floats.floatAppIds = ["com.apple.finder", "com.apple.Preview"]
        floats.floatTitles = ["Picture in Picture"]
        let defaults = try #require(UserDefaults(suiteName: testSuite()))
        defaults.set(try JSONEncoder().encode(floats), forKey: "pilotBlock")
        let block = PilotBlockStore(tiler: EngineObservers().tiler, defaults: defaults) { _ in [:] }
        let apps = await AppsModule.pickableAppsOffMain()
        let pilot = PilotPageState()
        pilot.read(engine)
        let reading = Task { await pilot.readUse() }
        defer { reading.cancel() }
        for _ in 0..<300 where pilot.tools == nil || pilot.use == nil { try await Task.sleep(for: .milliseconds(10)) }
        for theme in ["tokyo-night", "porcelain"] {
            look.themeID = theme
            LookRenders.mirror(look, spot: nil)
            func shot(_ name: String, _ popup: some View) throws {
                try writeRender(popup.pilotSheet().environment(engine).styled(.page(.system), look: look).pilotTheme(look: look).background(Theme.background),
                                to: dir.appendingPathComponent("alone-\(name)-\(theme).png"), wait: 0.8)
            }
            try shot("sound", SoundPopup(sound: sound, settings: engine.settings))
            try shot("displays", DisplaysPopup(displays: displays, settings: engine.settings))
            try shot("float", AlwaysFloatPopup(block: block, apps: apps))
            try shot("floatTitles", AlwaysFloatPopup(block: block, apps: apps, titles: .constant(true)))
            try shot("themeApps", ThemeAppsPopup(apps: .init(zedFound: true, zedOn: true, obsidianOn: true, ghosttyFound: true, ghosttyOn: true, ghostexFound: true, ghostexOn: true,
                othersOn: true, vaults: [.init(root: "/Notes/Work", on: true)],
                apps: [ThemeAppKind.btop, .lazygit, .neovim, .fish, .vesktop, .claude].map { .init(kind: $0.rawValue, name: $0.name, on: $0 != .vesktop) })) { _, _ in })
            try shot("cursorColours", CursorColoursPopup(look: look, cursors: .of(look), samples: CursorSamples()))
            try shot("neverSearch", NeverSearchPopup(settings: .shared))
            try shot("aliases", AliasesPopup(aliases: .shared, links: .shared, asked: .constant(nil), side: .constant(.aliases)))
            try shot("quicklinks", AliasesPopup(aliases: .shared, links: .shared, asked: .constant(nil), side: .constant(.quicklinks)))
            try shot("hyperKey", HyperKeyCard().padding(30))
            for popup in [PilotPageState.Popup.status, .tools, .folder, .credits, .save, .open] { try shot("pilot-\(popup)", PilotPopup(popup: popup, state: pilot)) }
        }
    }
}
}
