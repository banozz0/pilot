import AppKit
import OSLog

/// A non-activating panel that can turn the keyboard down: canBecomeKey answers `!refusesKey`.
@MainActor
protocol KeyRefusing: NSPanel {
    var refusesKey: Bool { get set }
}

extension KeyPanel: KeyRefusing {}
extension PinPanel: KeyRefusing {}

/// The keyboard rule of a panel that stays on screen over other apps (the pinned quick notes panel, a capture pin): it
/// has the keyboard only while Sven works in it. AppKit hands a closing key window's keyboard to Pilot's next window
/// that can take it, so Hyper+V's clipboard closing over Safari gave it to a pinned note and its Cmd+V pasted there, and
/// the typing after it went there too (Sven, 2026-12-08). So once another app has the keyboard, or Sven presses in one,
/// the panel refuses it until a press in it (or its own key, a show). Lost to Pilot's own pop-up, it keeps taking it
/// back, so Hyper+V over a note still pastes into the note.
@MainActor
final class PinnedKeyboard {
    /// Who took the keyboard from the panel: one of Pilot's own windows (a pop-up over it), or another app.
    enum Taker { case pilot, otherApp }

    /// The rule when the panel lost the keyboard while `pinned`: to another app it refuses it until pressed in.
    static func lost(_ panel: KeyRefusing, pinned: Bool, to taker: Taker) {
        if pinned, taker == .otherApp { panel.refusesKey = true }
    }

    /// A press in the panel, its key or a show: it takes the keyboard again.
    static func takes(_ panel: KeyRefusing) { panel.refusesKey = false }

    private weak var panel: (any KeyRefusing)?
    private let pinned: @MainActor () -> Bool
    private var monitors: [Any] = []
    private var resignObserver: Any?

    /// Watches `panel` while `pinned()` holds: its resigns, a press in another app and a press in it.
    init(_ panel: some KeyRefusing, pinned: @escaping @MainActor () -> Bool) {
        self.panel = panel
        self.pinned = pinned
        let presses: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        // Another app's windows, the desktop and the menu bar: every event a global monitor sees is outside Pilot.
        let global = NSEvent.addGlobalMonitorForEvents(matching: presses) { [weak self] _ in
            MainActor.assumeIsolated { self?.pressedInOtherApp() }
        }
        // Before the panel's own handling of the press, which makes it key only while it may take the keyboard.
        let local = NSEvent.addLocalMonitorForEvents(matching: presses) { [weak self] event in
            let window = event.window
            MainActor.assumeIsolated {
                if let panel = self?.panel, window === panel { Self.takes(panel) }
            }
            return event
        }
        monitors = [global, local].compactMap { $0 }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.resigned() }
        }
    }

    /// Lets go of the monitors and the observer; the panel's owner calls it as the panel goes.
    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
    }

    /// A press in another app leaves the panel: it refuses the keyboard, and one the window server left key (the app
    /// pressed in was already active, as a non-activating panel never activates Pilot) hands it back, ordered out and
    /// in again at once, as a closing bar drop does.
    private func pressedInOtherApp() {
        guard let panel, panel.isVisible, pinned() else { return }
        Self.lost(panel, pinned: true, to: .otherApp)
        // Once the window server's own key change would have reached Pilot, so a panel it did take the keyboard from is
        // never reordered; a press back in the panel meanwhile (refusesKey cleared) keeps it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let panel = self?.panel, panel.refusesKey, panel.isKeyWindow else { return }
            pinnedKeyLog.notice("\(String(describing: type(of: panel)), privacy: .public): still had the keyboard after a press in another app; hands it back")
            panel.orderOut(nil)
            panel.orderFront(nil)
        }
    }

    /// On the run loop's next turn, once the taker is key: another app makes the panel refuse the keyboard, Pilot's own
    /// pop-up leaves it to take it back.
    private func resigned() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible, self.pinned(), !panel.isKeyWindow else { return }
            let taker: Taker = NSApp.keyWindow == nil ? .otherApp : .pilot
            Self.lost(panel, pinned: true, to: taker)
            pinnedKeyLog.debug("\(String(describing: type(of: panel)), privacy: .public): lost the keyboard to \(taker == .pilot ? "Pilot" : "another app", privacy: .public)")
        }
    }
}

private let pinnedKeyLog = Logger(subsystem: "dev.banozz.pilot", category: "pinned")
