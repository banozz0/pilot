import AppKit
import PilotCore
import Testing
@testable import Pilot

/// Speed T27: the launcher's panel and view tree kept built while hidden. A test's own PilotMenu; its panel hidden (alpha
/// 0, no mouse, off screen) and never made key. show() is never called here: it takes the keys on the screen.
/// It reads Look.shared (the launcher's look), so it runs inside Shared look (LookIsolationTests).
extension SharedLook {
@MainActor
@Suite("Kept launcher", .serialized)
struct KeptLauncherTests {
    static func list(_ rows: Int) -> MenuModel {
        MenuModel(nav: MenuNavigator(list: (0..<rows).map { MenuEntry(title: "Row \($0)", target: .action("test.row.\($0)")) }, title: "Rows"))
    }

    /// `panel` ordered in, hidden and off screen, until its first commit: the ms since `start`.
    static func drawn(_ panel: NSPanel, from start: ContinuousClock.Instant) -> Double? {
        var drawn: Duration?
        PanelTestSupport.hide(panel).setFrameOrigin(NSPoint(x: -20000, y: -20000))
        panel.orderFront(nil)
        _ = AfterCommit.observe(repeats: false) { drawn = ContinuousClock.now - start }
        let until = Date().addingTimeInterval(5)
        while drawn == nil, Date() < until { RunLoop.current.run(mode: .default, before: Date() + 0.004) }
        return drawn.map { $0 / .milliseconds(1) }
    }

    @Test("Every open shows in the one panel built")
    func onePanel() {
        testApp()
        let menu = PilotMenu()
        var first: NSPanel?
        #expect(MemPagesProbe.counted("launcher panels built") { first = menu.keptPanel(Self.list(40)) } == 1)
        var again: [NSPanel] = []
        let built = MemPagesProbe.counted("launcher panels built") {
            for _ in 0..<3 {
                menu.putAway()
                again.append(menu.keptPanel(Self.list(40)))
            }
        }
        #expect(built == 0 && again.allSatisfy { $0 === first })
    }

    /// Sven's first open after a theme took 657 ms (2026-12-28): the theme threw the kept panel away.
    @Test("A theme change builds no other panel, and the kept one draws as one built in that theme", arguments: LauncherLook.allCases)
    func followsTheme(_ look: LauncherLook) throws {
        testApp()
        let shared = Look.shared, before = shared.themeID
        defer { shared.preview(before) }
        func list() -> MenuModel {
            let model = Self.list(40)
            model.look = look
            return model
        }
        func picture(_ panel: NSPanel) throws -> Data {
            PanelTestSupport.hide(panel).setFrameOrigin(NSPoint(x: -20000, y: -20000))
            panel.orderFront(nil)
            PanelTestSupport.pump()
            defer { panel.orderOut(nil) }
            let content = try #require(panel.contentView)
            return try #require(snapshot(content)?.tiffRepresentation)
        }
        shared.preview("void")
        let menu = PilotMenu()
        let dark = try picture(menu.keptPanel(list()))
        menu.putAway(look)
        shared.preview("porcelain")
        var again: NSPanel?
        #expect(MemPagesProbe.counted("launcher panels built") { again = menu.keptPanel(list()) } == 0)
        let kept = try picture(#require(again)), fresh = try picture(PilotMenu().keptPanel(list()))
        #expect(kept != dark)
        #expect(kept == fresh)
    }

    /// R31's open (entries, model, panel, to its first commit) on the kept path, the launcher built ahead as PilotApp
    /// has it built after launch: no entries and no panel built by any open. Prints each open's ms.
    @Test("With the launcher built ahead, no open builds entries or a panel", arguments: LauncherLook.allCases)
    func builtAhead(_ look: LauncherLook) {
        testApp()
        let engine = Engine(), menu = PilotMenu()
        PilotMenu.forgetEntries()
        _ = PilotMenu.entries(engine, scripts: ScriptCommand.find(), extensions: Extension.find().extensions)
        _ = menu.keptPanel(KeptMenu.blank(look))
        var times: [Double] = [], panels = 0
        let entries = MemPagesProbe.counted("launcher entries built") {
            panels = MemPagesProbe.counted("launcher panels built") {
                for _ in 0..<6 {
                    let start = ContinuousClock.now
                    let nav = MenuNavigator(entries: PilotMenu.entries(engine, scripts: ScriptCommand.find(), extensions: Extension.find().extensions),
                                            branch: nil, frecency: Frecency(), favourites: FavouriteBook.shared.favourites, aliases: AliasBook.shared.aliases,
                                            root: MenuRootSettings.shared.root, hub: Look.shared.launcherLook == .hub)
                    let model = MenuModel(nav: nav)
                    model.look = look
                    let panel = menu.keptPanel(model)
                    times.append(Self.drawn(panel, from: start) ?? .infinity)
                    panel.orderOut(nil)
                    menu.putAway(look)
                    PanelTestSupport.pump(0.3)
                }
            }
        }
        #expect(entries == 0 && panels == 0)
        print("[kept-launcher] \(look) opens built ahead, entries to drawn: " + times.map { String(format: "%.1f", $0) }.joined(separator: " ") + " ms")
    }

    /// SwiftUI keeps a kept tree's scroll: the close scrolls every list back to its top (PilotMenu.putAway), so the next
    /// open's starts there, as a new panel's does.
    @Test("A list scrolled down and closed opens again at its top")
    func scrollStartsAtTop() throws {
        testApp()
        let menu = PilotMenu()
        let panel = menu.keptPanel(Self.list(200))
        PanelTestSupport.hide(panel).orderFront(nil)
        PanelTestSupport.pump()
        let scroll = try #require(SharedLook.MenuScrollTests.scrollViews(in: panel.contentView).first)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: (scroll.documentView?.bounds.height ?? 0) / 2))
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(AliasesListTests.fromTop(scroll) > 100)
        panel.orderOut(nil)
        menu.putAway()
        #expect(menu.keptPanel(Self.list(200)) === panel)
        panel.orderFront(nil)
        PanelTestSupport.pump()
        let again = try #require(SharedLook.MenuScrollTests.scrollViews(in: panel.contentView).first)
        #expect(AliasesListTests.fromTop(again) < 1, "\(AliasesListTests.fromTop(again)) pt below the top")
        panel.orderOut(nil)
    }
}
}
