#if DEBUG
import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// The Hyper+Space menu as Hub draws it (`launcher.look` hub, launcher-familiar), Tokyo Night and Porcelain: its home
/// (Favourites, Suggestions, then Apps further down, Cmd+K on a favourite), and from Column's own states
/// (LineMenuRenders) with the look switched: a search, the calculator, a translation,
/// Cmd+K's actions panel, System, every window Tab lists, the Files view, no match and Emoji, opt-in like the other renders
/// (features get no always-on tests):
/// `CFFIXED_USER_HOME=<tmp> PILOT_RENDER_DIR=<tmp> swift test --filter HubMenuRenders`
extension SharedLook {
@MainActor
@Suite("Hub menu renders")
struct HubMenuRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment

    static let frames = ["L2-notes", "L3-calculator", "L5-translate", "L6-actions", "L8-system", "L9-tab-windows",
                         "L10-no-match", "L11-files", "L13-emoji-heart"]

    static func states() throws -> [(String, MenuModel)] {
        try homes() + LineMenuRenders.states().filter { frames.contains($0.0) }.map { name, model in
            model.look = .hub
            return (name.replacingOccurrences(of: "L", with: "H", options: .anchored), model)
        }
    }

    /// Hub's home over Column's root entries: two favourites (an app and an action), picks that make four suggestions,
    /// then the list; again with Apps' first row selected, with Cmd+K on a favourite, and as a new install sees it (no
    /// favourites, nothing picked: Apps first).
    static func homes() throws -> [(String, MenuModel)] {
        let built = try LineMenuRenders.built(), now = Date.now
        // By title: the built entries' order varies between runs, and each theme should show the same rows.
        func named(_ rows: [MenuEntry]) -> [MenuEntry] { rows.sorted { $0.title < $1.title } }
        let apps = named(built.filter { $0.kind == .app && $0.frecencyKey != nil })
        let actions = named(built.filter { $0.kind.tab == .action && $0.inSearch && $0.frecencyKey != nil })
        let keys = (apps.compactMap(\.frecencyKey), actions.compactMap(\.frecencyKey))
        let favourites: Set<String> = [keys.0[0], keys.1[0]]
        var picks: [String: [Date]] = [:]
        for (key, times) in [(keys.0[1], 6), (keys.0[2], 3), (keys.1[1], 4), (keys.0[3], 1)] {
            picks[key] = (0..<times).map { now.addingTimeInterval(Double(-$0) * 3_600) }
        }
        func model(_ nav: MenuNavigator) -> MenuModel {
            let m = MenuModel(nav: nav)
            m.look = .hub
            m.ownKey = "Hyper+Space"
            m.waiting = MenuModel.waiting(updates: 3, clean: "2.1 GB")
            return m
        }
        let home = MenuNavigator(entries: built, frecency: Frecency(picks: picks), favourites: favourites, hub: true, now: now)
        var down = home
        let apps0 = try #require(home.homeHeadings.first { $0.value == .apps }?.key)
        for _ in 0..<apps0 { _ = down.handle(.down) }
        var commandK = home
        _ = commandK.handle(.commandK)
        return [("H1-home", model(home)), ("H1b-home-apps", model(down)), ("H1c-home-actions", model(commandK)),
                ("H1d-home-new", model(MenuNavigator(entries: built, hub: true, now: now)))]
    }

    @Test("Hub renders in Tokyo Night and Porcelain", .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil))
    func render() async throws {
        let home = try #require(Self.env["CFFIXED_USER_HOME"])
        try #require(NSHomeDirectory() == home, "the home directory did not move; refusing to touch Sven's data")
        testApp()
        let faces = DisplayFaces.directory
        DisplayFaces.directory = LookThemeTests.fonts
        defer { DisplayFaces.directory = faces }
        let look = Look.shared
        let (style, theme) = (look.style, look.themeID)
        defer { look.style = style; look.themeID = theme }
        look.style = .instrument
        for (path, text) in LineMenuRenders.notesFiles(home: home) {
            try FileManager.default.createDirectory(at: URL(filePath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(toFile: path, atomically: true, encoding: .utf8)
        }
        // One size at the root, a search and Cmd+K alike.
        let fixed = CGSize(width: MenuPanelSize.width, height: MenuPanelSize.hubHeight)
        for (name, model) in try Self.states() where ["H1-home", "H2-notes", "H6-actions", "H8-system", "H9-tab-windows", "H10-no-match"].contains(name) {
            #expect(model.instrumentSize == fixed, "\(name): \(model.instrumentSize)")
        }
        for themeID in ["tokyo-night", "porcelain"] {
            look.themeID = themeID
            let dir = URL(fileURLWithPath: try #require(Self.env["PILOT_RENDER_DIR"]))
                .appendingPathComponent("menu-hub-\(themeID == "tokyo-night" ? "dark" : "light")")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let thumbnails = FileThumbnails.shared
            thumbnails.make = FileThumbnailRenders.fake
            defer { thumbnails.make = FileThumbnails.quickLook }
            for (name, model) in try Self.states() {
                try await LineMenuRenders.render(model, name, in: dir, wait: name == "H11-files" ? 1.5 : 0.3)
            }
        }
    }
}
}
#endif
