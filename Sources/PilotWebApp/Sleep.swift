import AppKit
import WebKit
import WebApps

/// Sleep (spec pilot-web-apps T6): once the app has been idle (IdlePolicy.isIdle) for its wait, every window drops its
/// page (WebPage.unload), so the page process exits, and the Dock badge goes. It wakes when a window or the popover shows
/// again, or on a reopen: each page loads the address it kept. Asleep, no page runs, so nothing badges or notifies.
@MainActor final class Sleep {
    private unowned let app: AppDelegate
    private var pending: DispatchWorkItem?
    private(set) var asleep = false
    /// Headless test runs: told once the app is asleep.
    var onAsleep: (() -> Void)?

    init(_ app: AppDelegate) {
        self.app = app
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSApplication.didHideNotification, NSApplication.didUnhideNotification,
            NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification,
            NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
            NSPopover.didShowNotification, NSPopover.didCloseNotification, Popover.changed,
        ]
        for name in names {
            // On the next pass: a closing window is still visible while its willClose is posted.
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.changed() } }
            }
        }
        changed()
    }

    /// The app's wait from its settings, or nil when it never sleeps; read at each idle start, so an Allow for
    /// notifications keeps Automatic's app awake from then on. PILOT_SLEEP_SECONDS stands in for it in a headless run.
    static func wait() -> TimeInterval? {
        if headless, let seconds = env["PILOT_SLEEP_SECONDS"].flatMap(TimeInterval.init) { return seconds }
        return IdlePolicy.seconds(sleepAfter: settings.sleepAfter, mayNotify: NotificationDecisions().decision == .allowed)
    }

    private var idle: Bool {
        let onScreen = app.windows.filter { $0.window.isVisible && !$0.window.isMiniaturized }.count
            + app.windows.flatMap(\.page.popups).filter { $0.window.isVisible }.count
        return IdlePolicy.isIdle(appHidden: NSApp.isHidden, windowsOnScreen: onScreen, popoverShown: Modes.popover?.isShown ?? false)
    }

    /// Idle starts the wait once; anything shown stops it and wakes the app.
    func changed() {
        guard idle else {
            pending?.cancel(); pending = nil
            return wake()
        }
        guard !asleep, pending == nil, let wait = Self.wait() else { return }
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.fallAsleep() } }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
    }

    private func fallAsleep() {
        pending = nil
        guard idle, !asleep else { return }
        asleep = true
        app.windows.forEach { $0.page.unload() }
        NSApp.dockTile.badgeLabel = nil
        if headless { print("PILOT_SLEEP asleep"); fflush(stdout) }
        onAsleep?()
    }

    /// Each page loads the address it kept.
    func wake() {
        guard asleep else { return }
        asleep = false
        for window in app.windows {
            let url = window.page.asleepAt
            window.page.restore()
            if headless, let url { print("PILOT_SLEEP awake \(url.absoluteString)"); fflush(stdout) }
        }
    }
}
