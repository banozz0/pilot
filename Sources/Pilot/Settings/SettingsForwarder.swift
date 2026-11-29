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
    private static var pending: Task<Void, Never>?
    private static var observer: NSObjectProtocol?

    static func start() {
        guard let suite = UserDefaults.runStore else { return }
        baseline = read()
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: suite, queue: .main) { _ in
            MainActor.assumeIsolated { schedule() }
        }
        linkLog.notice("link: forwarding changes to \(baseline.count) settings")
    }

    /// A burst of saves (a slider's drag) goes as one read, its last value.
    private static func schedule() {
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            await flush()
        }
    }

    private static func flush() async {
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
