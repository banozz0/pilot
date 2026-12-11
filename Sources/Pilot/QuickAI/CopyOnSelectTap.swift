@preconcurrency import Cocoa
import Carbon.HIToolbox
import Clipboard
import PilotCore

/// Copy on select (Settings › Clipboard, `clipboard.copyOnSelect`; Sven, 2026-12-11; spec copy-on-select): text selected
/// with a drag, a double click or a triple click goes on the clipboard, as Ghostty and X11 do it. A listen-only session tap
/// on the left button's down and up alone, never a move or a drag event, armed only while the switch is on (Engine): off,
/// an idle Pilot sees no click. A first click's down stores its point and reads the selection as the gesture starts; an up
/// that may have selected (CopyOnSelect.selects) reads it again a moment later, and only a selection the gesture changed
/// is written, so a drag that selects nothing (a window, a scrollbar) never puts an old selection over a later Cmd+C.
/// Both reads are the focused element's selected text through Accessibility, off the main thread; never Cmd+C or the
/// app's Copy (ADR 0001): no Accessibility text, nothing happens. The text is written marked transient, so the clipboard
/// history keeps none of it. Not in the pill's skip list (terminals copy on select themselves), Never record from's apps,
/// Pilot itself, or while secure input is on (a password field has the keyboard). Nothing is kept but the hash of the
/// selection the gesture started with.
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
    /// The selection's hash as the gesture started (its first click's down), never the text; nil while none was read.
    private var before: Task<Int?, Never>?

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
            down = nil; before = nil
            armed = false
        }
        cliplog.notice("copy on select \(self.armed ? "on" : "off", privacy: .public)")
    }

    private func handle(_ event: CGEvent) {
        switch event.type {
        case .leftMouseDown:
            reading?.cancel(); reading = nil
            down = event.location
            // A double or triple click's later downs keep the first click's read: the gesture started there.
            guard event.getIntegerValueField(.mouseEventClickState) <= 1 else { return }
            before = reads() ? Task { await SelectedText.focused(copy: { nil })?.text.hashValue } : nil
        case .leftMouseUp:
            let from = down
            down = nil
            guard CopyOnSelect.selects(from: from, to: event.location, clicks: event.getIntegerValueField(.mouseEventClickState)),
                  reads() else { return }
            let started = before
            reading = Task { [weak self] in
                let was = await started?.value
                try? await Task.sleep(for: Self.settle)
                guard !Task.isCancelled, let read = await SelectedText.focused(copy: { nil }), !Task.isCancelled else { return }
                self?.write(read.text, was: was)
            }
        default:
            break
        }
    }

    /// Whether the app in front is read: not Pilot, not under secure input, not a terminal (the pill's skip list) or one of
    /// Never record from's apps.
    private func reads() -> Bool {
        guard !IsSecureEventInputEnabled(), let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else { return false }
        guard let id = app.bundleIdentifier else { return true }
        return SelectionPill.starts(app: id, skip: SelectionTools.shared.skipped) && !ClipboardHistory.shared.settings.ignoredApps.contains(id)
    }

    private func write(_ text: String, was: Int?) {
        let board = NSPasteboard.general
        guard CopyOnSelect.writes(text, clipboard: board.string(forType: .string), before: was) else { return }
        // The panel's plain-text write: the text alone, marked transient.
        PanelRows.write([.init(contents: [], text: text)], plain: true, to: board)
    }
}
