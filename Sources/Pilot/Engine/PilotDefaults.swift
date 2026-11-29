import Foundation
import PilotCore

extension UserDefaults {
    /// Where a Pilot store saves its settings: the app's defaults, and in a test run a fresh throwaway suite per store, so a
    /// test never leaves a setting in the runner's shared defaults for the next run (cards agent-bo-95423261 and
    /// agent-bo-95423301). A run with a throwaway store shares one suite instead (`runStore`): a render run and PILOT_STORE.
    /// Take it once per store.
    static func pilot(testRun: Bool = isIsolatedTestRun) -> UserDefaults {
        if let runStore { return runStore }
        return testRun ? UserDefaults(suiteName: NSTemporaryDirectory() + "dev.banozz.pilot.test.\(UUID().uuidString)")! : .standard
    }

    /// The one suite every store of this run shares, nil for the app's own defaults or a test run's per-store suites
    /// (settings-process T9). CFFIXED_USER_HOME moves Application Support but never CFPreferences on this Mac, so a render
    /// run's .standard was the test runner's own real domain (`swiftpm-testing-helper`, pinned 2026-11-28): it takes
    /// `<CFFIXED_USER_HOME>/defaults.plist`, which the renders seed. PILOT_STORE takes `<dir>/defaults.plist` (PilotStore),
    /// so a second run reads what the first wrote. `PILOT_STORE_SENTINEL=<key>` writes `<key> = 1` here as the suite is
    /// made, so a run that writes settings can prove where they went; it is never written anywhere else. UserDefaults is
    /// thread-safe, so the one instance is shared as .standard is.
    nonisolated(unsafe) static let runStore: UserDefaults? = {
        let environment = ProcessInfo.processInfo.environment
        let renderHome = isTestRun && !isIsolatedTestRun ? environment["CFFIXED_USER_HOME"] : nil
        // The settings process without one (settings-process T1): a suite of its own under its temporary folder, deleted
        // at its exit (SettingsRole), so it never writes Pilot's real domain; its pages read the main app's through the link.
        let role = PilotFolder.readOnly ? SettingsRole.throwawaySuite : nil
        guard let path = (PilotStore.folder?.path(percentEncoded: false) ?? renderHome).map({
            URL(filePath: $0).appending(path: "defaults").path(percentEncoded: false)
        }) ?? role else { return nil }
        let suite = UserDefaults(suiteName: path)!
        if let key = environment["PILOT_STORE_SENTINEL"], !key.isEmpty {
            suite.set(1, forKey: key)
            suite.synchronize()
        }
        return suite
    }()

    /// The app's own defaults, or the run's one shared suite; never a test run's per-store throwaway one.
    var isApp: Bool { self === (Self.runStore ?? Self.standard) }
}

/// Pilot's first launch on this Mac: a new install starts with Hyper alone, every feature off until onboarding turns it on
/// (ADR 0020); an install from before keeps every switch as it was (DefaultsSnapshot). The sandbox and onboarding read it.
@MainActor
enum Install {
    static let key = "install.new"

    /// Decided at its first read, early in the first launch: binds.json is written by every launch's first bind load and
    /// onboarding leaves its key, both later than this, so either one means Pilot ran here before. Saved at once, so every
    /// later launch reads the same.
    static let isNew: Bool = {
        // A test or render run is an install from before, the defaults its tests were written for; the sandbox host
        // (PILOT_SANDBOX) is a first launch, or an upgrade with PILOT_SANDBOX_PRIOR's binds.json.
        if isTestRun, ProcessInfo.processInfo.environment["PILOT_SANDBOX"] == nil { return false }
        let defaults = UserDefaults.pilot()
        if let saved = defaults.object(forKey: key) as? Bool { return saved }
        let new = !ranBefore(defaults)
        defaults.set(new, forKey: key)
        return new
    }()

    /// Pilot ran on this store before, as far as its files tell: a binds.json, or onboarding's key. Install.isNew saves its
    /// answer; DefaultsSnapshot reads it ahead of that, with the saved answer.
    static func ranBefore(_ defaults: UserDefaults) -> Bool {
        Binds.ranBefore || defaults.object(forKey: OnboardingWindow.unfinishedKey) != nil
    }
}
