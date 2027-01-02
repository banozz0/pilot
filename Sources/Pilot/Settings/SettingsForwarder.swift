import Foundation
import OSLog
import PilotCore

/// A page's change in the settings process reaches the main app (settings-process T2): the pages bind to the child's own
/// stores as they always have, and each store saves into the child's one defaults suite. When that suite changes, every
/// setting the schema knows is read again and each one that moved since the last read goes to the main app as `set`.
/// Only the child's own changes go: the baseline is the child's own first read, never the mirror, so an open that changes
/// nothing sends nothing. A set the main app refuses puts the child's store back and is not sent again. Secrets stay
/// page-only. Stores kept in files (binds, aliases, rings, quicklinks) save nothing here and need their own verbs.
/// The other way, a `setting` event from the main app is applied to the child's store (`adopt`), its baseline moved
/// first, so it is never sent back.
@MainActor
enum SettingsForwarder {
    private static var baseline: [String: JSONValue] = [:]
    /// The blobs a page saves whole (StoreSync.blobKeys), as the child last held them.
    private static var blobs: [String: Data] = [:]
    private static var pending: Task<Void, Never>?
    /// Ends once every send begun so far has its answer.
    private static var sending: Task<Void, Never>?
    private static var observer: NSObjectProtocol?
    private static var blobWatch: Task<Void, Never>?

    static func start() {
        guard let suite = UserDefaults.runStore else { return }
        baseline = read()
        for key in StoreSync.blobKeys { blobs[key] = suite.data(forKey: key) }
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: suite, queue: .main) { _ in
            MainActor.assumeIsolated { schedule() }
        }
        // The blobs are also looked at twice a second: a save no change notice reached (the bar's, in a sandbox run)
        // still goes. Two small comparisons.
        blobWatch = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                checkBlobs()
            }
        }
        linkLog.notice("link: forwarding changes to \(baseline.count) settings")
    }

    /// Before the process ends: what changed since the last look goes now (a page's release saves at its close), and what
    /// was already on its way gets its answer.
    static func drain() async {
        checkBlobs()
        await flush()
        await sending?.value
    }

    /// Starts `work` at once, beside a send still unanswered (the main app may take its time over one), for `drain` to wait for.
    static func begin(_ work: @escaping @MainActor () async -> Void) {
        let before = sending, now = Task { @MainActor in await work() }
        sending = Task { await before?.value; await now.value }
    }

    /// A page saved this blob and it has not been looked at yet. Before `start` nothing is sent, so nothing waits.
    static func isUnsent(_ key: String) -> Bool { observer != nil && UserDefaults.runStore?.data(forKey: key) != blobs[key] }
    /// `take` puts the main app's blob in the child's store. Neither it nor a setting read out of it (the clock's format) is
    /// the child's own change, so none is sent, and the next change there is taken at once.
    static func taking(_ key: String, _ take: () -> Void) {
        let before = read()
        take()
        for (name, value) in read() where before[name] != value { baseline[name] = value }
        blobs[key] = UserDefaults.runStore?.data(forKey: key)
    }

    private static func checkBlobs() {
        guard let suite = UserDefaults.runStore else { return }
        for key in StoreSync.blobKeys {
            let now = suite.data(forKey: key)
            guard now != blobs[key] else { continue }
            blobs[key] = now
            if let now { StoreSync.send("defaults:\(key)", now) }
        }
    }

    /// A burst of saves (a slider's drag) goes as one read, at most every 200 ms: never put off for good by a page that
    /// keeps saving.
    private static func schedule() {
        guard pending == nil else { return }
        pending = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            pending = nil
            begin(flush)
        }
    }

    private static func flush() async {
        checkBlobs()
        if SettingsSeed.seeded { for key in inBar { baseline[key] = try? SettingsSchema.live.get(key) } }
        for (key, _) in moved(read(), since: baseline) {
            // Read again: another send may have taken a newer value while this one waited for an answer.
            guard let value = try? SettingsSchema.live.get(key), baseline[key] != value else { continue }
            let old = baseline[key]
            baseline[key] = value
            guard let word = ControlPlan.word(value) else { continue }
            let answer = await SettingsMirror.shared.set(key, word)
            guard !answer.ok, let setting = try? SettingsSchema.live.setting(key), let back = SettingsMirror.shared.values[key] ?? old else { continue }
            // Refused: the page shows what the main app holds again.
            _ = try? await setting.apply(back)
            baseline[key] = (try? SettingsSchema.live.get(key)) ?? back
            linkLog.notice("link: \(key, privacy: .public) put back, the main app refused it")
        }
    }

    /// The main app changed `key`: the child's store takes it, so the page shows it. The baseline moves before the
    /// apply and is read again after, as the put-back does, so the apply's own save is not sent back. A change of the
    /// child's own not yet answered (its store differs from the baseline) wins: it is sent next, and the main app's
    /// answer to it comes back as its own event.
    static func adopt(_ key: String, _ value: JSONValue) async {
        let schema = SettingsSchema.live
        // The bar itself brings these.
        if SettingsSeed.seeded, inBar.contains(key) { return }
        guard let setting = try? schema.setting(key), setting.kind != .secret, let now = try? schema.get(key) else { return }
        guard now != value else { baseline[key] = value; return }
        guard baseline[key] == nil || baseline[key] == now else { return }
        baseline[key] = value
        _ = try? await setting.apply(value)
        baseline[key] = (try? schema.get(key)) ?? value
        linkLog.notice("link: \(key, privacy: .public) taken from the main app, the child's store reads \(SettingsMirror.line(baseline[key] ?? .null), privacy: .public)")
    }

    /// What a flush sends: each setting in `now` that moved since `baseline`, but a reading of others.
    static func moved(_ now: [String: JSONValue], since baseline: [String: JSONValue],
                      seeded: Bool = SettingsSeed.seeded) -> [(key: String, value: JSONValue)] {
        now.filter { baseline[$0.key] != $0.value && !readings.contains($0.key) && !(seeded && inBar.contains($0.key)) }.map { (key: $0.key, value: $0.value) }
    }

    /// Settings read from others, never sent: Look's Material is the top bar's Background, the dock's style and Look's
    /// Glass and Blur added up (LookMaterial), and each of those goes as itself. Sent, its Custom was refused and the
    /// put-back picked the old Material in the child, undoing the page's change (Sven, 2026-12-11: Clear back to Glass).
    private static let readings: Set<String> = ["look.material"]

    /// Settings kept in the bar's own data (BarSettings), which goes whole. Sent too, each left before the bar: the main app
    /// put it into its old bar and told the window of that one.
    private static let inBar: Set<String> = ["bar.readingsLook", "bar.clock", "bar.clockStyle", "bar.clockZone", "bar.clockEvents", "stats.combineProcesses"]

    /// Every setting's value in the child's own stores, secrets left out.
    static func read(_ schema: SettingsSchema = .live) -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        for (key, setting) in schema.keys where setting.kind != .secret {
            if let value = try? schema.get(key) { values[key] = value }
        }
        return values
    }
}
