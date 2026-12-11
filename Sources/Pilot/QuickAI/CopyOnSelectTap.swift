@preconcurrency import Cocoa
import Carbon.HIToolbox
import Clipboard
import PilotCore

/// Copy on select (Settings › Clipboard, `clipboard.copyOnSelect`; Sven, 2026-12-11; spec copy-on-select): text selected
/// with a drag, a double click or a triple click goes on the clipboard, as Ghostty and X11 do it, in every app. A
/// listen-only session tap on the left button's down and up alone, never a move or a drag event, armed only while the
/// switch is on (Engine): off, an idle Pilot sees no click.
///
/// Where the text comes from (CopyOnSelect.reader): a gesture that starts in one of Pilot's own windows (Notes, which
/// leaves the app behind it in front) reads that window's text view in this process. Elsewhere the focused element's
/// selected text through Accessibility, off the main thread; where an app gives none (Chrome, Electron apps, Ghostex),
/// its own Copy menu item, pressed through Accessibility only while it is enabled: never a posted Cmd+C (ADR 0001 allows
/// a menu item), and the clipboard watcher keeps none of that copy (skipNextChange).
///
/// A first click's down reads the selection as the gesture starts; the up of one that may have selected
/// (CopyOnSelect.selects) reads it again a moment later, and only a selection the gesture changed is written, so a drag
/// that selects nothing (a window, a scrollbar) never puts an old selection over a later Cmd+C. The menu Copy has no such
/// check: the app copies what it has selected. Text Pilot writes is marked transient, so the history keeps none of it.
/// Not in the pill's skip list (terminals copy on select themselves), Never record from's apps, or while secure input is
/// on (a password field has the keyboard). Nothing is kept but the hash of the selection the gesture started with.
/// Each gesture that may have selected logs one line saying where it stopped: the app's name and counts, never the text.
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
    /// The Pilot window under the pointer at the gesture's first down; nil over any other app's.
    private weak var pilotWindow: NSWindow?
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
            down = nil; before = nil; pilotWindow = nil
            armed = false
        }
        cliplog.notice("copy on select \(self.armed ? "on" : "off", privacy: .public)")
    }

    private func handle(_ event: CGEvent) {
        switch event.type {
        case .leftMouseDown:
            reading?.cancel(); reading = nil
            down = event.location
            // A double or triple click's later downs keep the first click's window and read: the gesture started there.
            guard event.getIntegerValueField(.mouseEventClickState) <= 1 else { return }
            pilotWindow = Self.pilotWindowUnderPointer()
            switch reader() {
            case .pilot:
                let was = pilotWindow.flatMap(Self.selection)?.hashValue
                before = Task { was }
            case .app: before = Task { await SelectedText.focused(copy: { nil })?.text.hashValue }
            case .skip: before = nil
            }
        case .leftMouseUp:
            let from = down
            down = nil
            guard CopyOnSelect.selects(from: from, to: event.location, clicks: event.getIntegerValueField(.mouseEventClickState)) else { return }
            let reader = reader(), window = pilotWindow, started = before
            let app = window != nil ? "Pilot" : NSWorkspace.shared.frontmostApplication?.localizedName ?? "the app"
            if case .skip(let why) = reader {
                return cliplog.notice("copy on select: skipped in \(app, privacy: .public): \(why, privacy: .public)")
            }
            reading = Task { [weak self] in
                let was = await started?.value
                try? await Task.sleep(for: Self.settle)
                guard !Task.isCancelled, let self else { return }
                if reader == .pilot {
                    guard let text = window.flatMap(Self.selection) else {
                        return cliplog.notice("copy on select: no text selected in Pilot's window")
                    }
                    write(SelectedText(text: text, pid: getpid(), app: app), was: was)
                } else {
                    await readApp(app, was: was)
                }
            }
        default:
            break
        }
    }

    /// Where the gesture is read (CopyOnSelect.reader), from what is in front now.
    private func reader() -> CopyOnSelect.Reader {
        let front = NSWorkspace.shared.frontmostApplication
        return CopyOnSelect.reader(secureInput: IsSecureEventInputEnabled(), overPilot: pilotWindow != nil,
                                   frontIsPilot: front?.processIdentifier == getpid(), front: front?.bundleIdentifier,
                                   skip: SelectionTools.shared.skipped, ignored: ClipboardHistory.shared.settings.ignoredApps)
    }

    /// The app in front: its selected text through Accessibility, else its Copy menu item, pressed only while enabled.
    private func readApp(_ app: String, was: Int?) async {
        if let read = await SelectedText.focused(copy: { nil }) {
            guard !Task.isCancelled else { return }
            return write(read, was: was)
        }
        guard !Task.isCancelled, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid != getpid() else { return }
        // Before the press: the app may write its copy before the press returns, and a poll may come in between.
        ClipboardHistory.shared.skipNextChange()
        let found = await Self.pressCopy(pid)
        guard found != .pressed else {
            return cliplog.notice("copy on select: pressed Copy in \(app, privacy: .public)")
        }
        ClipboardHistory.shared.keepNextChange()
        cliplog.notice("copy on select: no Accessibility text in \(app, privacy: .public), Copy \(found == .disabled ? "greyed out" : "not found", privacy: .public)")
    }

    /// The enabled menu item on Command-C, pressed through Accessibility off the main thread (AXMenu, never Pilot's own):
    /// Edit › Copy in any language.
    private nonisolated static func pressCopy(_ pid: pid_t) async -> AXMenu.Found {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(returning: AXMenu.press(pid: pid, titles: [], within: 0.5) { AXMenu.on($0, [("C", 0)]) })
            }
        }
    }

    /// The Pilot window under the pointer, visible; nil over any other app's.
    private static func pilotWindowUnderPointer() -> NSWindow? {
        let number = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        return NSApp.windows.first { $0.windowNumber == number && $0.isVisible }
    }

    /// The selected text of a Pilot window's text view (Notes' editor, a field being edited), every range of it; nil when
    /// none has the keyboard there or only whitespace is selected.
    private static func selection(in window: NSWindow) -> String? {
        guard let view = window.firstResponder as? NSTextView else { return nil }
        let string = view.string as NSString
        let text = view.selectedRanges.map { string.substring(with: $0.rangeValue) }.filter { !$0.isEmpty }.joined(separator: "\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    private func write(_ read: SelectedText, was: Int?) {
        let board = NSPasteboard.general
        guard CopyOnSelect.writes(read.text, clipboard: board.string(forType: .string), before: was) else {
            let why = read.text.hashValue == was ? "the selection did not change" : "already on the clipboard"
            cliplog.notice("copy on select: nothing written in \(read.app, privacy: .public): \(why, privacy: .public)")
            return
        }
        // The panel's plain-text write: the text alone, marked transient.
        PanelRows.write([.init(contents: [], text: read.text)], plain: true, to: board)
        cliplog.notice("copy on select: wrote \(read.text.count) characters from \(read.app, privacy: .public)")
    }
}
