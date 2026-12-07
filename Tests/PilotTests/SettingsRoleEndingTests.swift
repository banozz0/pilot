import Testing
@testable import Pilot

/// macOS's own Quit & Reopen (System Settings' sheet after Screen Recording is turned on) quits the settings process, waits
/// for it to end, then opens Pilot. A settings process that ended before the main app had the open handed to the main app,
/// still quitting, and no Pilot came back (Sven's 1.4.6 VM check 5, 2026-12-07; a probe app laid out the same way).
@Suite("Settings process ending")
struct SettingsRoleEndingTests {
    @Test("A quit or relaunch the main app took ends the settings process with the main app; a close, or a quit not taken, at once")
    func endsAfterMainApp() {
        #expect(SettingsRole.ending(asked: ["quit"], answered: true) == .withMainApp)
        #expect(SettingsRole.ending(asked: ["relaunch", "Screen Recording"], answered: true) == .withMainApp)
        #expect(SettingsRole.ending(asked: nil, answered: false) == .now)
        #expect(SettingsRole.ending(asked: ["quit"], answered: false) == .now)
    }
}
