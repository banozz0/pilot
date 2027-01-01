import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// Story 152 (N6): Defaults › Menu keeps the root's order and hidden rows in Pilot's settings, survives an id no branch
/// has, and Reset gives today's root back. The block drawn offscreen and read back; PILOT_RENDER_DIR keeps the PNGs.
@MainActor
@Suite("Menu root settings")
struct MenuRootSettingsTests {
    static func defaults() -> UserDefaults { UserDefaults(suiteName: testSuite())! }

    @Test("Order and hidden rows are kept; a stored unknown id is ignored, not a crash; Reset is today's root")
    func kept() throws {
        let store = Self.defaults()
        store.set(["reports-from-the-future", "config", "apps"], forKey: "menu.rootOrder")
        store.set(["reports-from-the-future"], forKey: "menu.rootHidden")
        let settings = MenuRootSettings(defaults: store)
        // "config" is no branch now (an extra since Sven 2026-10-21): the rest stand in their default places.
        #expect(settings.root.shown() == [.apps, .learn, .trigger, .install, .remove, .update, .clean, .extensions, .about, .system])
        settings.root.move(.clean, to: 0)
        settings.root.show(.learn, false)
        let again = MenuRootSettings(defaults: store)
        #expect(again.root.shown() == [.clean, .apps, .trigger, .install, .remove, .update, .extensions, .about, .system])
        again.reset()
        #expect(MenuRootSettings(defaults: store).root.isDefault())

        // Bookmarks' place goes when its switch does (spec launcher-best T9): moved first, off, on again, it stands last.
        let browsers = BrowserSettings(defaults: Self.defaults()), marks = try #require(MenuRoot.extraRows.first { $0.id == "bookmarks" })
        browsers.bookmarks = true   // off until set (ADR 0020)
        let mine = MenuRootSettings(defaults: store, browsers: browsers)
        mine.root.move(.extra(marks), to: 0)
        #expect(mine.root.shownRows().first == .extra(marks) && store.stringArray(forKey: "menu.rootOrder")?.first == "extra:bookmarks")
        browsers.bookmarks = false
        #expect(store.stringArray(forKey: "menu.rootOrder")?.contains("extra:bookmarks") == false)
        browsers.bookmarks = true
        #expect(mine.root.shownRows().last == .extra(marks))
    }
}

extension SharedLook {
    @MainActor @Suite("Your menu drawn") struct YourMenuDrawn {
        @Test("Your menu draws the look picked, its rows in order, and one taken off under More rows")
        func draws() throws {
            let settings = MenuRootSettings(defaults: MenuRootSettingsTests.defaults()), look = Look.shared, was = look.launcherLook
            defer { look.launcherLook = was }
            settings.root.move(.system, to: 0)
            settings.root.show(.clean, false)
            let model = AppWindowModel(defaults: MenuRootSettingsTests.defaults())
            let view = DrawnLauncherView(engine: try HomeRenders.engine(), model: model, settings: settings, style: StyleTokens.of(look.style, theme: look.theme))
            for (choice, heading) in [(LauncherLook.column, "go to"), (.hub, "Go to")] {
                look.launcherLook = choice
                view.frame = CGRect(x: 0, y: 0, width: 1650 + (choice == .hub ? 1 : 0), height: 1100)
                view.layoutSubtreeIfNeeded()
                let sheets = view.panels.map(\.sheet), spots = sheets.flatMap(\.spots)
                #expect(sheets.flatMap(\.said).contains { $0.text == heading }, "\(choice) not drawn")
                #expect(spots.compactMap(\.id).filter { $0.hasPrefix("row ") }.prefix(3) == ["row system", "row apps", "row learn"])
                #expect(spots.contains { $0.label == "Add Clean" } && !spots.contains { $0.id == "row clean" })
            }
        }

        @Test("A held Delete takes off one row, and the last one stays")
        func deletes() throws {
            let settings = MenuRootSettings(defaults: MenuRootSettingsTests.defaults()), look = Look.shared
            let view = DrawnLauncherView(engine: try HomeRenders.engine(), model: AppWindowModel(defaults: MenuRootSettingsTests.defaults()), settings: settings,
                                         style: StyleTokens.of(look.style, theme: look.theme))
            view.frame = CGRect(x: 0, y: 0, width: 1650, height: 1100)
            view.layoutSubtreeIfNeeded()
            func delete(held: Bool) throws {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                             characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: held, keyCode: 51)
                _ = view.take(try #require(event))
            }
            let first = try #require(settings.root.shownRows().first), count = settings.root.shownRows().count
            let spots = view.panels.map(\.sheet).flatMap(\.spots), row = try #require(spots.first { $0.id == "row \(first.id)" })
            row.act()
            try delete(held: false)
            for _ in 0..<5 { try delete(held: true) }
            #expect(settings.root.shownRows().count == count - 1)
            for _ in 0..<count * 2 { try delete(held: false) }
            #expect(settings.root.shownRows().count == 1)
        }

        @Test("A saved fallback that is gone stays; one never saved is refused")
        func goneFallback() throws {
            let known = MenuFallbacks.builtIn[0].id
            let kept = try SettingsSchema.fallbacks("quicklink:gone,\(known)", saved: ["quicklink:gone"])
            #expect(kept == ["quicklink:gone", known])
            #expect(throws: ControlError.self) { try SettingsSchema.fallbacks("quicklink:gone", saved: []) }
        }
    }
}
