import Foundation
import PilotCore

/// Other apps' Dock badges (spec dropdown-panel T5): the label each app set on its Dock tile, by bundle id. LaunchServices
/// keeps it as the app's `StatusLabel`, which `lsappinfo` reads with no permission; menu bar apps that never show in the
/// Dock (UI elements) carry it too, which the Dock's own AXStatusLabel would miss. Spike on macOS 27.2.1 (2026-12-19): a
/// keyed read (by pid, ASN or `-app`) answers `[ NULL ]`; the full list carries every app's label in 0.03 to 0.9 s of wall
/// time, so it is read once per ask, in a child (ChildProcess), and never polled. A badge change fires no LaunchServices
/// event (`lsappinfo listen +all` heard a probe's launch and quit, never its badge set or cleared), so the panel reads
/// badges at its open, a hover, a launch or quit (open question 4). A label is never logged.
protocol AppBadgeReading: Sendable {
    /// Each app's badge label by bundle id, an app with none left out; nil when the read failed (timed out, did not run),
    /// so the last labels stay rather than every dot going.
    func labels() async -> [String: String]?
}

struct LaunchServicesBadges: AppBadgeReading {
    /// The most a read may take before it is given up: a stuck LaunchServices never holds the panel's news.
    static let timeout: Duration = .seconds(2)

    func labels() async -> [String: String]? { await Self.read() }

    /// The child's wait, its text and the parse all off the main thread. An answer with no app records is a failed read
    /// too, so it never clears every dot.
    @concurrent private static func read() async -> [String: String]? {
        guard let text = try? await ChildProcess.run("/usr/bin/lsappinfo", ["-all", "list"], timeout: timeout),
              text.contains("\"CFBundleIdentifier\"") else { return nil }
        return AppBadges.parse(text)
    }
}

enum AppBadges {
    /// `lsappinfo -all list`'s records, one per line, to each app's non-empty badge label by its bundle id. A label is cut
    /// to 8 characters, so an odd one never breaks the panel's layout.
    static func parse(_ text: String) -> [String: String] {
        var labels: [String: String] = [:]
        for line in text.split(separator: "\n") where line.contains("\"StatusLabel\"") {
            guard let bundle = value(after: "\"CFBundleIdentifier\"=\"", in: line),
                  let label = value(after: "\"StatusLabel\"={ \"label\"=\"", in: line), !label.isEmpty else { continue }
            labels[bundle] = String(label.prefix(8))
        }
        return labels
    }

    /// The quoted text after `marker`, up to the next quote.
    private static func value(after marker: String, in line: Substring) -> String? {
        guard let start = line.range(of: marker)?.upperBound, let end = line[start...].firstIndex(of: "\"") else { return nil }
        return String(line[start..<end])
    }
}

/// Each app's news for the Other apps panel and its chevron's dot (T5): its Dock badge, else its unread rows in Pilot's
/// notification bell (only while Notifications is on; the dot never turns it on), matched by the app's name, as a
/// notification carries its app's display name. Read at the panel's open, a hover (at most every `gap`), a launch or
/// quit; one read at a time, never polled. A bell change reapplies the last badges with the bell's new counts, no read.
@MainActor
enum OtherAppsNews {
    static var badges: any AppBadgeReading = SandboxMenuExtras.standIn ?? LaunchServicesBadges()
    /// The bell's unread rows by app name, lower case: the sandbox's `bell.json`, else the notification drawer's.
    static var bell: @MainActor () -> [String: Int] = {
        if let sandbox = SandboxMenuExtras.standIn {
            return Dictionary(sandbox.bell.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: +)
        }
        guard NotificationSettings.shared.enabled else { return [:] }
        let feed = PilotNotifications.shared.feed
        // A new row goes in first and raises unread by one, so the unread rows are the newest `unread`.
        return feed.drawer.prefix(feed.unread).reduce(into: [:]) { counts, entry in
            if let app = entry.app?.lowercased(), !app.isEmpty { counts[app, default: 0] += 1 }
        }
    }
    static let gap: TimeInterval = 10
    private static var reading = false
    private static var last = Date.distantPast
    /// The last read's labels, which a bell change reapplies.
    private static var labels: [String: String] = [:]

    /// Reads afresh now, unless a read is under way; `hover` keeps to `gap`, and an open right after a hover's read reads
    /// nothing more.
    static func refresh(_ apps: MenuApps, hover: Bool = false) {
        guard !reading, Date().timeIntervalSince(last) >= (hover ? gap : 2) else { return }
        reading = true
        Task {
            await read(apps)
            reading = false
        }
    }

    /// The same read, awaited: `pilot list other-apps` answers with it.
    static func read(_ apps: MenuApps) async {
        last = Date()
        if let read = await badges.labels() { labels = read }
        apply(labels: labels, bell: bell(), to: apps)
    }

    /// The bell changed: its counts with the last badges, no read.
    static func bellChanged(_ apps: MenuApps) { apply(labels: labels, bell: bell(), to: apps) }

    /// Each listed app's news, keyed as MenuApps.news(for:) looks it up; written only when it changed.
    static func apply(labels: [String: String], bell: [String: Int], to apps: MenuApps) {
        var news: [String: OtherAppsPanel.News] = [:]
        for entry in apps.list {
            let app = entry.app
            let found = OtherAppsPanel.News.of(badge: app.bundleId.flatMap { labels[$0] }, bell: bell[app.name.lowercased()] ?? 0)
            if found.has { news[app.bundleId ?? app.name] = found }
        }
        if news != apps.news { apps.news = news }
    }
}
