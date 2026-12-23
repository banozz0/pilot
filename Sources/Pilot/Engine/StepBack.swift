import AppKit
import PilotCore
import PilotTiler

/// Tells the key tap which apps Pilot steps back in (StepBackApps): the tap then asks the window server itself, as a key
/// goes down, whether one is in front, since macOS's word of a switch came up to 55 ms after it (measured 2026-12-23).
/// With none of them running the tap has nothing to ask.
@MainActor
final class StepBack {
    private let tap: HyperTap
    var apps: () -> [String] = { [] }
    /// The processes of an app, by bundle id, as `front` names them.
    var running: (_ bundleID: String) -> [UInt64] = {
        NSRunningApplication.runningApplications(withBundleIdentifier: $0).compactMap { SkyLight.process(of: $0.processIdentifier) }
    }
    var front: @Sendable () -> UInt64? = SkyLight.frontProcess
    private var watch: Watch?

    init(tap: HyperTap) { self.tap = tap }

    func start() {
        guard watch == nil else { return }
        // No app is in front before it is activated, so this one notice finds each that opens and drops each that quit.
        watch = Watch.observing(NSWorkspace.didActivateApplicationNotification, on: NSWorkspace.shared.notificationCenter) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
        follow()
    }

    func stop() {
        watch?.cancel()
        watch = nil
        tap.stepBack(when: nil)
    }

    /// Another app came to the front, or the list changed.
    func follow() {
        let remote = Set(apps().flatMap(running)), front = front
        tap.stepBack(when: remote.isEmpty ? nil : { front().map(remote.contains) == true })
    }
}
