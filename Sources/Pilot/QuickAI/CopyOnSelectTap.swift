@preconcurrency import Cocoa
import Carbon.HIToolbox
import Clipboard
import PilotCore

/// Copy on select (Settings › Clipboard, `clipboard.copyOnSelect`; Sven, 2026-12-11; spec copy-on-select): text selected
/// with a drag, a double click or a triple click goes on the clipboard, as Ghostty and X11 do it. A listen-only session tap
/// on the left button's down and up alone, never a move or a drag event, armed only while the switch is on (Engine): off,
/// an idle Pilot sees no click. A down stores its point; an up that may have selected (CopyOnSelect.selects) reads the
/// focused element's selection through Accessibility a moment later, off the main thread, and never presses Cmd+C or the
/// app's Copy (ADR 0001): no Accessibility text, nothing happens. The text is written marked transient, so the clipboard
/// history keeps none of it. Not in the pill's skip list (terminals copy on select themselves), Never record from's apps,
/// Pilot itself, or while secure input is on (a password field has the keyboard). Nothing is kept but the last write's
/// hash.
///
/// The shared tap turns itself back on for either disable: this one never switches itself off while it exists (stop
/// invalidates it in the same turn), so the selection pill's build-59 loop cannot happen here.
@MainActor
final class CopyOnSelectTap {
    static let shared = CopyOnSelectTap()

    private let tap = ListenOnlyTap(mask: CGEventMask(1) << CGEventType.leftMouseDown.rawValue | CGEventMask(1) << CGEventType.leftMouseUp.rawValue)
    /// The tap is on (the starts report reads it).
    private(set) var armed = false
    /// The last down's point, until its up.
    private var down: CGPoint?
    /// The read under way after an up; the next down cancels it.
    private var reading: Task<Void, Never>?
    /// The hash of the text this last wrote, never the text.
    private var last: Int?

    /// Apps take a moment after the release to settle the selection they show.
    static let settle: Duration = .milliseconds(80)

    func arm(_ on: Bool) {
        guard on != armed else { return }
        if on {
            armed = tap.start { [unowned self] event in handle(event) }
            if !armed { cliplog.error("copy on select: mouse tap not created") }
        } else {
            tap.stop()
            reading?.cancel(); reading = nil
            down = nil; last = nil
            armed = false
        }
        cliplog.notice("copy on select \(self.armed ? "on" : "off", privacy: .public)")
    }

    private func handle(_ event: CGEvent) {
        switch event.type {
        case .leftMouseDown:
            reading?.cancel(); reading = nil
            down = event.location
        case .leftMouseUp:
            let from = down
            down = nil
            guard CopyOnSelect.selects(from: from, to: event.location, clicks: event.getIntegerValueField(.mouseEventClickState)),
                  !IsSecureEventInputEnabled(), let app = NSWorkspace.shared.frontmostApplication,
                  app.processIdentifier != getpid(), !skips(app.bundleIdentifier) else { return }
            reading = Task { [weak self] in
                try? await Task.sleep(for: Self.settle)
                guard !Task.isCancelled, let read = await SelectedText.focused(copy: { nil }), !Task.isCancelled else { return }
                self?.write(read.text)
            }
        default:
            break
        }
    }

    /// Terminals (the pill's skip list) and Never record from's apps.
    private func skips(_ app: String?) -> Bool {
        guard let app else { return false }
        return SelectionTools.shared.skipped.contains(app) || ClipboardHistory.shared.settings.ignoredApps.contains(app)
    }

    private func write(_ text: String) {
        let board = NSPasteboard.general
        guard CopyOnSelect.writes(text, clipboard: board.string(forType: .string), last: last) else { return }
        board.declareTypes([.string, ClipboardCapture.transient], owner: nil)
        board.setString(text, forType: .string)
        board.setData(Data(), forType: ClipboardCapture.transient)
        last = text.hashValue
    }
}
