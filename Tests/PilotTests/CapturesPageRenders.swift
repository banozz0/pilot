#if DEBUG
import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// The Captures page's popups, offscreen in Tokyo Night and Porcelain (AnyPageRenders draws the page), on a store of its own
/// in a moved home, so nothing of the user's is read. Opt-in like the other renders:
/// `CFFIXED_USER_HOME=<fresh dir> PILOT_RENDER_DIR=<fresh dir> swift test --filter CapturesPageRenders`
extension SharedLook {
@MainActor
@Suite("Captures page renders")
struct CapturesPageRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment

    @Test("Each of the Captures page's popups in both themes", .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil))
    func render() async throws {
        let home = try #require(Self.env["CFFIXED_USER_HOME"])
        try #require(NSHomeDirectory() == home, "the home directory did not move; refusing to touch Sven's files")
        let dir = URL(fileURLWithPath: try #require(Self.env["PILOT_RENDER_DIR"])).appendingPathComponent("captures")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        testApp()
        DisplayFaces.directory = LookThemeTests.fonts
        DisplayFaces.register()
        let store = CaptureSettingsStore(defaults: try #require(UserDefaults(suiteName: testSuite())))
        let look = Look.shared
        let saved = (look.themeID, look.style)
        defer { (look.themeID, look.style) = saved }
        look.style = .instrument
        store.settings.cameraBackground = .ocean
        let pictures = CameraPictures(), engine = try HomeRenders.engine()
        // The camera's pictures are made off the main thread: asked for once, and given the time.
        for _ in 0..<2 {
            _ = try rendered(CapturesPopup(popup: .camera, store: store, pictures: pictures).environment(engine).pilotSheet().fixedSize())
            try await Task.sleep(for: .seconds(1))
        }
        for theme in ["tokyo-night", "porcelain"] {
            look.themeID = theme
            for popup in [CapturesPageState.Popup.keys, .options, .recording, .camera, .talk] {
                let view = CapturesPopup(popup: popup, store: store, pictures: pictures).pilotSheet().environment(engine)
                    .styled(.page(.captures), look: look).pilotTheme(look: look).background(Theme.background).fixedSize()
                try writeRender(view, to: dir.appendingPathComponent("\(popup.rawValue)-\(theme).png"))
            }
        }
    }
}
}
#endif
