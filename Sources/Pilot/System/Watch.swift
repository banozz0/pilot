import Foundation

/// A running watch on the Mac's state (sound devices, Bluetooth's and Location's answers) or a timer: cancelling it takes
/// its listeners away or stops the timer. The Setup page holds its watches only while it shows on screen.
@MainActor
final class Watch {
    /// Runs `fire` after a delay unless cancelled first: keep-awake's end, a display mode's way back. The tests pass a
    /// fake clock instead.
    typealias After = (TimeInterval, @escaping @MainActor () -> Void) -> Watch

    private let stop: () -> Void
    init(stop: @escaping () -> Void) { self.stop = stop }
    func cancel() { stop() }

    /// An observer of `name` on `center`, on the main queue, taken off that same centre when cancelled.
    static func observing(_ name: Notification.Name, on center: NotificationCenter = .default,
                          _ block: @escaping @Sendable (Notification) -> Void) -> Watch {
        let observer = center.addObserver(forName: name, object: nil, queue: .main, using: block)
        return Watch { center.removeObserver(observer) }
    }

    /// The real timer: a task that sleeps, cancelled with the watch.
    static let after: After = { seconds, fire in
        let task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { fire() }
        }
        return Watch { task.cancel() }
    }

    /// Every so many seconds until cancelled, a fifth late at the most, so macOS may join it to other wakes.
    static let repeating: After = { seconds, fire in
        let timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { _ in MainActor.assumeIsolated { fire() } }
        timer.tolerance = seconds / 5
        return Watch { timer.invalidate() }
    }
}
