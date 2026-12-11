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
/// its own Copy menu item, pressed through Accessibility only while it is enabled and only when the gesture started on
/// no known part that is no text (a bar, a tab, a control, a list), never in Finder or once the window itself moved
/// (CopyOnSelect.copies): never a posted Cmd+C (ADR 0001 allows a menu item), and the clipboard watcher keeps none of that
/// copy (skipNextChange).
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
    /// The window under the pointer at the gesture's first down and its frame then, from WindowServer (no Accessibility):
    /// a release that finds it moved or resized was a window's drag (a title bar, a top bar), never a selection.
    private var downWindow: (id: CGWindowID, frame: CGRect)?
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
            down = nil; before = nil; pilotWindow = nil; downWindow = nil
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
            pilotWindow = Self.pilotWindow(for: event)
            switch reader(NSWorkspace.shared.frontmostApplication) {
            case .pilot:
                let was = pilotWindow.flatMap(Self.selection)?.hashValue
                before = Task { was }
            case .app:
                before = Task { await SelectedText.focused(copy: { nil })?.text.hashValue }
                let id = CGWindowID(event.getIntegerValueField(.mouseEventWindowUnderMousePointer))
                downWindow = Self.frame(of: id).map { (id, $0) }
            case .skip: before = nil
            }
        case .leftMouseUp:
            let from = down
            down = nil
            guard CopyOnSelect.selects(from: from, to: event.location, clicks: event.getIntegerValueField(.mouseEventClickState)) else { return }
            let front = NSWorkspace.shared.frontmostApplication, window = pilotWindow, started = before
            let pid = front?.processIdentifier ?? 0, app = window != nil ? "Pilot" : front?.localizedName ?? "the app"
            let start = from ?? event.location, bundle = front?.bundleIdentifier
            let reader = reader(front), moved = downWindow.map { Self.frame(of: $0.id) != $0.frame } ?? false
            if case .skip(let why) = reader {
                return cliplog.notice("copy on select: skipped in \(app, privacy: .public): \(why, privacy: .public)")
            }
            if reader == .app, moved {
                return cliplog.notice("copy on select: skipped in \(app, privacy: .public): the window moved, a drag of the window")
            }
            reading = Task { [weak self] in
                let was = await started?.value
                try? await Task.sleep(for: Self.settle)
                guard !Task.isCancelled, let self else { return }
                switch reader {
                case .pilot:
                    guard let text = window.flatMap(Self.selection) else {
                        return cliplog.notice("copy on select: no text selected in Pilot's window")
                    }
                    write(SelectedText(text: text, pid: getpid(), app: app), was: was)
                case .app: await readApp(pid, app, bundle, from: start, was: was)
                case .skip: break
                }
            }
        default:
            break
        }
    }

    /// Where the gesture is read (CopyOnSelect.reader), with `front` the app in front now.
    private func reader(_ front: NSRunningApplication?) -> CopyOnSelect.Reader {
        CopyOnSelect.reader(secureInput: IsSecureEventInputEnabled(), overPilot: pilotWindow != nil,
                            frontIsPilot: front?.processIdentifier == getpid(), front: front?.bundleIdentifier,
                            skip: SelectionTools.shared.skipped, ignored: ClipboardHistory.shared.settings.ignoredApps)
    }

    /// The app checked at the release, while it is still in front (a double click may open another): its selected text
    /// through Accessibility, else its enabled Command-C menu item (Edit › Copy in any language), pressed through
    /// Accessibility off the main thread (AXMenu, never Pilot's own) only when the gesture started on no known part
    /// that is no text (CopyOnSelect.copies, from the element at `start`); the clipboard watcher keeps none of that copy.
    private func readApp(_ pid: pid_t, _ app: String, _ bundle: String?, from start: CGPoint, was: Int?) async {
        func inFront() -> Bool { !Task.isCancelled && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
        guard inFront() else { return }
        if let read = await SelectedText.focused(copy: { nil }), read.pid == pid {
            guard inFront() else { return }
            return write(read, was: was)
        }
        let roles = await SelectionEdit.offMain { Self.roles(at: start, in: pid) }
        guard CopyOnSelect.copies(at: roles, app: bundle) else {
            let on = roles.isEmpty ? "nothing" : roles.joined(separator: " < ")
            return cliplog.notice("copy on select: no Accessibility text in \(app, privacy: .public), started on no text (\(on, privacy: .public))")
        }
        guard inFront() else { return }
        let count = NSPasteboard.general.changeCount
        let found = await ClipboardHistory.shared.skippingNextChange {
            await SelectionEdit.offMain { AXMenu.press(pid: pid, titles: [], within: 0.5) { AXMenu.on($0, [("C", 0)]) } }
        }
        switch found {
        case .pressed:
            // Whether the app's copy landed: a press the app ignores leaves the clipboard as it was.
            try? await Task.sleep(for: .milliseconds(300))
            let changed = NSPasteboard.general.changeCount != count
            cliplog.notice("copy on select: pressed Copy in \(app, privacy: .public), clipboard \(changed ? "changed" : "unchanged", privacy: .public)")
        case .disabled: cliplog.notice("copy on select: no Accessibility text in \(app, privacy: .public), Copy greyed out")
        case .missing: cliplog.notice("copy on select: no Accessibility text in \(app, privacy: .public), no Copy found")
        }
    }

    /// The roles of the element at `point` in the app and of its ancestors, the element first, up to its window: one hit
    /// test, then a parent at a time until a role settles it (a web page, a bar, the window). Off the main thread.
    private nonisolated static func roles(at point: CGPoint, in pid: pid_t) -> [String] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AXTimeout.seconds)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success, var element = hit else { return [] }
        var roles: [String] = []
        for _ in 0..<32 {
            var role: CFTypeRef?, parent: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
            let named = role as? String ?? ""
            roles.append(named)
            if named == "AXWebArea" || named == kAXWindowRole || CopyOnSelect.partRoles.contains(named) { break }
            guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parent) == .success, let parent,
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            element = parent as! AXUIElement
        }
        return roles
    }

    /// A window's frame from WindowServer, by its number; nil for none.
    private static func frame(of id: CGWindowID) -> CGRect? {
        guard id != 0, let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              let bounds = info.first?[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds)
    }

    /// The Pilot window a mouse down goes to; nil when it goes to another app's. The event names the window that takes
    /// it, so a click through Pilot's own click-through windows (the window border round the focused window) is not
    /// Pilot's; where it names none, Pilot's visible windows that take clicks under the point, the top one asked of
    /// WindowServer only when there is one.
    private static func pilotWindow(for event: CGEvent) -> NSWindow? {
        let named = Int(event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent))
        if named != 0 { return NSApp.windows.first { $0.windowNumber == named } }
        let point = NSPoint(x: event.location.x, y: Screens.primaryHeight - event.location.y)
        let under = NSApp.windows.filter { $0.isVisible && !$0.ignoresMouseEvents && $0.frame.contains(point) }
        guard !under.isEmpty else { return nil }
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        return under.first { $0.windowNumber == number }
    }

    /// The selected text of the Pilot window's text view that has its keyboard (SelectionEdit.selected); nil when only
    /// whitespace is.
    private static func selection(in window: NSWindow) -> String? {
        SelectionEdit.selected(in: window).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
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
