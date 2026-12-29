import Foundation
import OSLog
import PilotCore

private let seedLog = Logger(subsystem: "dev.banozz.pilot", category: "settings")

/// The settings process's stores start as the main app's (settings-process T2): before its Engine opens a store, the child
/// asks the main app for its defaults over the link and writes them into its own throwaway suite, so every page shows the
/// values the main app holds, in the store shape it binds to today. The child never opens Pilot's real domain itself.
enum SettingsSeed {
    /// The main app's half, `settings-seed`: its defaults as a binary property list, base64, for the child it spawned only
    /// (ControlPeer.trusted). A test run without one shared store (PILOT_STORE) has none to give.
    @MainActor static func registerVerb(_ verbs: ControlVerbs) {
        verbs.register(ControlVerb("settings-seed", help: "The settings process's starting values; answers only the settings process Pilot spawned.",
                                   usage: "pilot settings-seed", flags: []) { call throws(ControlError) in
            guard call.peer?.trusted == true else { throw ControlError(.denied, "settings-seed answers only the settings process Pilot spawned") }
            let domain = snapshot()
            guard let plist = try? PropertyListSerialization.data(fromPropertyList: domain, format: .binary, options: 0) else {
                throw ControlError(.badValue, "the defaults do not make a property list")
            }
            return .object(["keys": .number(Double(domain.count)), "plist": .string(plist.base64EncodedString())])
        })
    }

    /// The run's one shared suite, or the app's own domain; nothing in a test run's per-store suites.
    @MainActor private static func snapshot() -> [String: Any] {
        guard let name = UserDefaults.runStorePath ?? (isTestRun ? nil : Bundle.main.bundleIdentifier) else { return [:] }
        return UserDefaults().persistentDomain(forName: name) ?? [:]
    }

    /// The child's stores start as the main app's: until then no blob is sent back, which would put defaults over them.
    nonisolated(unsafe) static var seeded = false

    /// How long the child waits for the seed's answer: past it, the pages start from defaults (speed spec T16).
    static let wait: TimeInterval = 3

    /// The child's half, run once at launch before any store opens (LaunchRole): a blocking read, timed in the log.
    static func load() {
        guard let suite = UserDefaults.runStore, let name = UserDefaults.runStorePath,
              let path = ProcessInfo.processInfo.environment["PILOT_SOCKET"] else { return }
        let start = Date()
        let answer = SettingsLink.exchange(path, ControlRequest(verb: "settings-seed"), wait: wait)
        guard answer.ok, case .object(let fields)? = answer.result, let text = fields["plist"]?.string, let data = Data(base64Encoded: text),
              let domain = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return seedLog.error("settings: not seeded, \(answer.error?.message ?? "no values", privacy: .public); pages show defaults")
        }
        let asked = Date()
        fill(suite, name: name, with: domain)
        SpeedCounts.add("seed writes")  // speed spec T1's R18
        seeded = true
        seedLog.notice("settings: seeded \(domain.count) keys in \(ms(start)) ms (answer \(ms(start, asked)) ms, write \(ms(asked)) ms)")
    }

    /// `domain` into the suite `name` in one write, not one a key (speed spec T16: 213 on Sven's Mac, about 150 ms), over
    /// what the suite already holds (a seam's sentinel). One key goes in by `set` first: a suite whose very first write is
    /// a whole domain keeps answering with those first values whatever is set after (seen on macOS 27.2.1), so a page's
    /// change was never seen and never sent to Pilot (Sven, 2026-12-28: a bar layout picked in Settings changed nothing).
    static func fill(_ suite: UserDefaults, name: String, with domain: [String: Any]) {
        if let (key, value) = domain.first { suite.set(value, forKey: key) }
        suite.setPersistentDomain((suite.persistentDomain(forName: name) ?? [:]).merging(domain) { $1 }, forName: name)
    }

    private static func ms(_ from: Date, _ to: Date = Date()) -> Int { Int(to.timeIntervalSince(from) * 1000) }
}
