import Foundation
import OSLog
import PilotCore

/// A page's change in the settings process reaches the main app (settings-process T2): the pages bind to the child's own
/// stores as they always have, and each store saves into the child's one defaults suite. When that suite changes, every
/// setting the schema knows is read again and each one that moved since the last read goes to the main app as `set`.
/// Only the child's own changes go: the baseline is the child's own first read, never the mirror, so an open that changes
/// nothing sends nothing. A set the main app refuses puts the child's store back and is not sent again. Secrets stay
/// page-only. Stores kept in files (binds, aliases, rings, quicklinks) save nothing here and need their own verbs.
@MainActor
enum SettingsForwarder {
    private static var baseline: [String: JSONValue] = [:]
    /// The blobs a page saves whole (StoreSync.blobKeys), as the child last held them.
    private static var blobs: [String: Data] = [:]
    private static var pending: Task<Void, Never>?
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

    /// Before the process ends: what changed since the last look goes now (a page's release saves at its close).
    static func drain() async {
        checkBlobs()
        await flush()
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
            await flush()
        }
    }

    private static func flush() async {
        checkBlobs()
        for (key, value) in read() where baseline[key] != value {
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

    /// Every setting's value in the child's own stores, secrets left out.
    private static func read() -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        let schema = SettingsSchema.live
        for (key, setting) in schema.keys where setting.kind != .secret {
            if let value = try? schema.get(key) { values[key] = value }
        }
        return values
    }
}
