import ApplicationServices
import AppKit
import Observation
import PilotCore

/// Onboarding step one. Prompts once, then polls macOS's answer (AccessTrust) so the grant is seen live: no restart.
@Observable @MainActor
final class AccessibilityGate {
    private(set) var trust: AccessTrust
    var isTrusted: Bool { trust == .yes }
    /// System Settings › Privacy & Security › AccessPage's page, where Pilot's switch lives. The link kept its name on 27.3.
    static let pane = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    var onGranted: () -> Void = {}
    /// The grant was taken away while Pilot ran: its row switched off or removed, or rewritten for another build's
    /// signature (a worktree build's onboarding did that on 2026-12-04, and the taps of the Pilot left untrusted held every
    /// key and click until it quit).
    var onRevoked: () -> Void = {}
    private var poll: Timer?
    private var revokeWatch: Watch?
    private var pending: Watch?
    /// Posted by macOS whenever an app's Accessibility row changes.
    static let changed = Notification.Name("com.apple.accessibility.api")
    /// Polling for the grant (the starts report, off-until-onboarding T4).
    var isPolling: Bool { poll != nil }

    init() {
        trust = AccessTrust.read()
    }

    /// Shows the macOS prompt (once per app identity) and opens the Accessibility pane with the drag panel beside it, then
    /// watches for the grant. A row left by an older signature of Pilot keeps the prompt from showing: the panel says so.
    /// `panel: false` is onboarding's Access, which shows Pilot's icon to drag in its own window (Sven, 2026-11-19).
    func request(panel: Bool = true) {
        trust = AccessTrust.ask()
        if isTrusted { onGranted(); return }
        NSWorkspace.shared.open(Self.pane)
        if panel { PermissionDragPanel.show(.accessibility) }
        startPolling()
    }

    func startPolling() {
        guard poll == nil, !isTrusted else { return }
        poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        poll?.tolerance = 0.1
    }

    func check() {
        #if DEBUG
        guard !seeded else { return }
        #endif
        // The settings process shows the main app's grant (adopt), never its own.
        guard !PilotFolder.readOnly else { return }
        let was = isTrusted, now = AccessTrust.read()
        guard now != trust else { return }
        trust = now
        guard isTrusted != was else { return }
        if isTrusted {
            poll?.invalidate(); poll = nil
            onGranted()
        } else {
            onRevoked()
            startPolling()
        }
    }

    /// Once the engine runs: every Accessibility row change is checked, so a revoke is seen at once rather than at a tap's
    /// timeout.
    func watchForRevoke() {
        guard revokeWatch == nil else { return }
        revokeWatch = Watch.observing(Self.changed, on: DistributedNotificationCenter.default()) { [weak self] _ in
            MainActor.assumeIsolated {
                // tccd answers with the new row a moment after the notification; a burst of toggles is one check.
                self?.pending?.cancel()
                self?.pending = Watch.after(0.5) { self?.check() }
            }
        }
    }

    /// The settings process's: the main app's grant, as its problems say it (Home's Needs you, General's Accessibility).
    func adopt(trusted: Bool) {
        guard PilotFolder.readOnly, trusted != isTrusted else { return }
        poll?.invalidate()
        poll = nil
        trust = trusted ? .yes : .no
    }

    #if DEBUG
    /// The renders draw the every-day dropdown, which needs Accessibility the test process never has.
    /// Set by a seed, so no later check puts the real answer back mid-render.
    private var seeded = false
    func seed(trusted: Bool) {
        seeded = true
        poll?.invalidate()
        poll = nil
        trust = trusted ? .yes : .no
    }
    #endif
}
