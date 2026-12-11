import Foundation
import PilotCore
import Testing
@testable import Pilot

/// Hyper+Space's look at the first launch of this build (launcher-familiar): a store Pilot never ran on gets Hub, every
/// store it ran on keeps Column, a fresh install since ADR 0020 included; a saved pick stands, an earlier build's word
/// (wide, line) rewritten as today's.
@MainActor
@Suite("Launcher look")
struct LauncherLookTests {
    private func store(_ values: [String: Any] = [:]) -> UserDefaults {
        let suite = UserDefaults(suiteName: NSTemporaryDirectory() + "dev.banozz.pilot.test.\(UUID().uuidString)")!
        for (key, value) in values { suite.set(value, forKey: key) }
        return suite
    }

    private func first(_ defaults: UserDefaults, files: Bool = false) -> LauncherLook {
        DefaultsSnapshot.keepLauncherLook(defaults, ranBefore: DefaultsSnapshot.ranBefore(defaults, files: files))
    }

    @Test("A new store gets Hub; a store Pilot ran on keeps Column; a saved look stands, an old word rewritten")
    func firstLaunch() {
        let fresh = store()
        #expect(first(fresh) == .hub)
        #expect(fresh.string(forKey: LauncherLook.key) == "hub")
        // Its next launch finds install.new saved, and still reads Hub.
        fresh.set(true, forKey: Install.key)
        #expect(first(fresh) == .hub)
        // An install since ADR 0020 (install.new true), one from before it (false), one with only binds.json: Column.
        #expect(first(store([Install.key: true])) == .column)
        #expect(first(store([Install.key: false])) == .column)
        #expect(first(store(), files: true) == .column)
        // An earlier build's words read as today's looks and are saved as today's.
        let line = store([LauncherLook.key: "line"]), wide = store([LauncherLook.key: "wide"])
        #expect(first(line) == .column && line.string(forKey: LauncherLook.key) == "column")
        #expect(first(wide) == .hub && wide.string(forKey: LauncherLook.key) == "hub")
        #expect(LauncherLook.saved(nil) == .column && LauncherLook.saved("bogus") == .column)
    }
}
