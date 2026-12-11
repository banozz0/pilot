import Foundation
import PilotCore
import Testing
@testable import Pilot

/// Hyper+Space's look at the first launch of this build (launcher-familiar): a store Pilot never ran on gets Wide, every
/// store it ran on keeps Line, a fresh install since ADR 0020 included, and a saved pick stands.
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

    @Test("A new store gets Wide; a store Pilot ran on keeps Line; a saved look stands")
    func firstLaunch() {
        let fresh = store()
        #expect(first(fresh) == .wide)
        #expect(fresh.string(forKey: LauncherLook.key) == "wide")
        // Its next launch finds install.new saved, and still reads Wide.
        fresh.set(true, forKey: Install.key)
        #expect(first(fresh) == .wide)
        // An install since ADR 0020 (install.new true), one from before it (false), one with only binds.json: Line.
        #expect(first(store([Install.key: true])) == .line)
        #expect(first(store([Install.key: false])) == .line)
        #expect(first(store(), files: true) == .line)
        #expect(first(store([LauncherLook.key: "line"])) == .line)
        #expect(LauncherLook.saved(nil) == .line && LauncherLook.saved("bogus") == .line)
    }
}
