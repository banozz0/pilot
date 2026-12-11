#if DEBUG
import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// The Hyper+Space menu as Wide draws it (`launcher.look` wide, launcher-familiar), from Line's own states
/// (LineMenuRenders) with the look switched, Tokyo Night and Porcelain: the root, a search, the calculator, a translation,
/// Cmd+K's actions panel, System, every window Tab lists, the Files view, no match and Emoji, opt-in like the other renders
/// (features get no always-on tests):
/// `CFFIXED_USER_HOME=<tmp> PILOT_RENDER_DIR=<tmp> swift test --filter WideMenuRenders`
extension SharedLook {
@MainActor
@Suite("Wide menu renders")
struct WideMenuRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment

    static let frames = ["L1-root", "L2-notes", "L3-calculator", "L5-translate", "L6-actions", "L8-system", "L9-tab-windows",
                         "L10-no-match", "L11-files", "L13-emoji-heart"]

    static func states() throws -> [(String, MenuModel)] {
        try LineMenuRenders.states().filter { frames.contains($0.0) }.map { name, model in
            model.look = .wide
            return (name.replacingOccurrences(of: "L", with: "W", options: .anchored), model)
        }
    }

    @Test("Wide renders in Tokyo Night and Porcelain", .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil))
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
        let fixed = CGSize(width: MenuPanelSize.width, height: MenuPanelSize.wideHeight)
        for (name, model) in try Self.states() where ["W1-root", "W2-notes", "W6-actions", "W8-system", "W9-tab-windows", "W10-no-match"].contains(name) {
            #expect(model.instrumentSize == fixed, "\(name): \(model.instrumentSize)")
        }
        for themeID in ["tokyo-night", "porcelain"] {
            look.themeID = themeID
            let dir = URL(fileURLWithPath: try #require(Self.env["PILOT_RENDER_DIR"]))
                .appendingPathComponent("menu-wide-\(themeID == "tokyo-night" ? "dark" : "light")")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let thumbnails = FileThumbnails.shared
            thumbnails.make = FileThumbnailRenders.fake
            defer { thumbnails.make = FileThumbnails.quickLook }
            for (name, model) in try Self.states() {
                try await LineMenuRenders.render(model, name, in: dir, wait: name == "W11-files" ? 1.5 : 0.3)
            }
        }
    }
}
}
#endif
