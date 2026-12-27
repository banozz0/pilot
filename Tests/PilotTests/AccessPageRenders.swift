#if DEBUG
import AppKit
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// Access and the helper beside System Settings, as the macOS named by PILOT_MACOS shows them. Opt-in, in a moved home, once
/// for each macOS:
/// `PILOT_MACOS=27.3 CFFIXED_USER_HOME=<fresh dir> PILOT_RENDER_DIR=<dir> swift test --filter AccessPageRenders`
extension SharedLook {
@MainActor
@Suite("Access page renders")
struct AccessPageRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment

    @Test("Access before and after Allow, allowed for some apps only, granted, and the helper for each list",
          .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil))
    func render() throws {
        try #require(NSHomeDirectory() == Self.env["CFFIXED_USER_HOME"], "the home directory did not move")
        let dir = URL(fileURLWithPath: try #require(Self.env["PILOT_RENDER_DIR"])).appendingPathComponent("access-\(Self.env["PILOT_MACOS"] ?? "this")")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        testApp()
        DisplayFaces.directory = LookThemeTests.fonts
        DisplayFaces.register()
        let engine = try SharedLook.HomeRenders.engine()
        if let app = Self.env["PILOT_RENDER_APP"] {
            let icon = NSWorkspace.shared.icon(forFile: app)
            icon.size = NSSize(width: 256, height: 256)
            NSApp.applicationIconImage = icon
        }
        let look = Look.shared
        look.themeID = Self.env["PILOT_RENDER_THEME"] ?? "tokyo-night"
        look.style = .instrument
        defer { look.themeID = PilotTheme.defaultID }

        let suite = "pilot-access-renders-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func access(_ name: String, _ set: (OnboardingModel) -> Void) throws {
            let model = OnboardingModel(setup: OnboardingSetup(system: RecordingMac(defaults: defaults), defaults: defaults), walk: GrantWalk(system: RecordingGrants()))
            model.step = .permissions
            set(model)
            try SharedLook.InstrumentPanelsRenders.renderWindow(InstrumentOnboarding(model: model, confirming: .constant(nil), finish: {})
                .environment(engine).styled(.onboarding).pilotTheme(), name: name, in: dir)
        }
        try access("access-1-first") { _ in }
        try access("access-2-after-allow") { $0.accessAsked = true; $0.settingsOpen = true }
        if AccessPage.current == .protectionOverride {
            try access("access-4-some-apps") { $0.accessAsked = true; $0.settingsOpen = true; $0.accessSomeApps = true }
        }
        engine.gate.seed(trusted: true)
        try access("access-3-granted") { $0.start(engine); $0.stop() }
        for list in [PermissionDragPanel.List.accessibility, .fullDiskAccess, .screenRecording] {
            try SharedLook.InstrumentPanelsRenders.render(PermissionDragView(model: .init(list: list), close: {}, relaunch: {}).fixedSize(),
                                                          .hud, "helper-\(list)", in: dir)
        }
    }
}
}
#endif
