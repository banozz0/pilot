@preconcurrency import Cocoa
import Synchronization

/// A listen-only session tap for the pointer's moves, on the tap thread (EventTapThread): a hand sends 250 a second, and
/// each one that reached the main thread cost it a turn of its run loop, every window's layout and animations looked over
/// with it, most of what Pilot spent while the mouse moved (W14, 2026-12-22: 12 to 18% CPU). `handle` runs on that thread
/// and wakes the main one only when something there has to change.
final class PointerTap: Sendable {
    private struct Running { let tap: CFMachPort, source: CFRunLoopSource, me: Unmanaged<PointerTap> }
    private let mask: CGEventMask
    private let running = Mutex<Running?>(nil)
    private let handler = Mutex<(@Sendable (CGEvent) -> Void)?>(nil)

    init(mask: CGEventMask) { self.mask = mask }

    /// False when the tap could not be made: without Accessibility it is not asked for, as macOS would ask for Input
    /// Monitoring, which Pilot never does.
    func start(_ handle: @escaping @Sendable (CGEvent) -> Void) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        stop()
        // Held by the tap until the tap thread is done with it: a callback may be running as `stop` returns.
        let me = Unmanaged.passRetained(self)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                          eventsOfInterest: mask, callback: pointerCallback, userInfo: me.toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            me.release()
            return false
        }
        handler.withLock { $0 = handle }
        nonisolated(unsafe) let made = Running(tap: tap, source: source, me: me)
        running.withLock { $0 = made }
        EventTapThread.shared.add(source)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        nonisolated(unsafe) var ended: Running?
        running.withLock { ended = $0; $0 = nil }
        guard let ended else { return }
        handler.withLock { $0 = nil }
        CGEvent.tapEnable(tap: ended.tap, enable: false)
        CFMachPortInvalidate(ended.tap)
        EventTapThread.shared.remove(ended.source)
        nonisolated(unsafe) let me = ended.me
        EventTapThread.shared.perform { me.release() }
    }

    fileprivate func received(_ type: CGEventType, _ event: CGEvent) {
        // Turned off by a slow callback; our own `stop` sends the other kind, after `running` is gone.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            return running.withLock { if let tap = $0?.tap { CGEvent.tapEnable(tap: tap, enable: true) } }
        }
        handler.withLock { $0 }?(event)
    }
}

private let pointerCallback: CGEventTapCallBack = { _, type, event, userInfo in
    if let userInfo { Unmanaged<PointerTap>.fromOpaque(userInfo).takeUnretainedValue().received(type, event) }
    return Unmanaged.passUnretained(event)
}
