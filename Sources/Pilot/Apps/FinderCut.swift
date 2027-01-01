import AppKit
import ApplicationServices
import OSLog
import PilotCore
import Synchronization

private let cutLog = Logger(subsystem: "dev.banozz.pilot", category: "finder-cut")

/// Cut and paste in Finder (Sven, 2026-12-05; ideas from Command X and CutX, none of their code): ⌘X with Finder in front
/// presses Finder's own Edit › Copy and remembers the cut; the next ⌘V there presses Edit › Move Items Here (⌥⌘V's
/// alternate item), so Finder moves the files itself, with its name-clash ask, its progress and its Undo. ADR 0001: menu
/// items over Accessibility, never a posted key. A text field focused (a rename, the search field, Go to Folder) leaves
/// both keys to Finder, as does ⌘V with nothing cut; any copy after the cut forgets it (the pasteboard's count moves).
/// No observer, timer or tap of its own: the key tap asks `take` of each key it lets through. Its switch is its
/// card's on Tools › Extras (FileSearchSettings.finderCut).
enum FinderCut {
    /// The switch, for the tap's thread.
    nonisolated static let on = Atomic(true)
    /// The pasteboard's change count Finder's Copy left at the cut; -1 with nothing cut.
    nonisolated private static let cutCount = Atomic(-1)
    /// Menu presses wait on Finder, so they run here, never on the tap's thread or the main one.
    nonisolated private static let queue = DispatchQueue(label: "dev.banozz.pilot.finder-cut", qos: .userInitiated)
    /// Roles where ⌘X and ⌘V edit text: a rename's field, the search field, Go to Folder's.
    nonisolated private static let textRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]

    /// Off forgets a cut that waits, so back on, ⌘V never moves files cut before.
    nonisolated static func switched(_ isOn: Bool) {
        on.store(isOn, ordering: .relaxed)
        if !isOn { cutCount.store(-1, ordering: .relaxed) }
    }

    /// Inside the key tap, for each key down the layer let through: true takes it (with its repeats and release). Any
    /// key but X or V pays one compare; ⌘X or ⌘V pays the front app's id and, in Finder, one Accessibility read of its focus.
    nonisolated static func take(_ e: KeyEvent) -> Bool {
        guard e.keyCode == KeyCode.x || e.keyCode == KeyCode.v, !e.autorepeat,
              e.flags & (KeyEvent.chordMask | KeyEvent.shiftMask) == KeyEvent.cmdMask, on.load(ordering: .relaxed),
              let pid = finderInFront() else { return false }
        let paste = e.keyCode == KeyCode.v
        if paste {
            let count = cutCount.load(ordering: .relaxed)
            guard count >= 0 else { return false }
            guard NSPasteboard.general.changeCount == count else {
                cutCount.store(-1, ordering: .relaxed)
                cutLog.notice("finder cut: the pasteboard changed since the cut, so ⌘V pastes as usual")
                return false
            }
        }
        // Unsure is Finder's: no answer passes the key, as a text field does.
        let focus = focusedRole(pid)
        guard let role = focus, !textRoles.contains(role) else {
            cutLog.notice("finder cut: \(paste ? "⌘V" : "⌘X", privacy: .public) left to Finder, focus \(focus ?? "unread", privacy: .public)")
            return false
        }
        queue.async { paste ? move(pid) : cut(pid) }
        return true
    }

    /// The action (no default key: ⌘X is its key): cuts Finder's selection while Finder is in front.
    @MainActor static func cutNow() {
        guard on.load(ordering: .relaxed) else { return HUD.offTip(.finderCut) }
        guard let pid = finderInFront() else { return NSSound.beep() }
        queue.async { cut(pid) }
    }

    nonisolated private static func finderInFront() -> pid_t? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == DesktopIcons.finder else { return nil }
        return app.processIdentifier
    }

    /// The role of Finder's focused element, waiting at most 0.25 s each ask, as the tap holds every key meanwhile.
    nonisolated private static func focusedRole(_ pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success, let focused,
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.25)
        return AXMenu.string(element, kAXRoleAttribute)
    }

    nonisolated private static func cut(_ pid: pid_t) {
        let before = NSPasteboard.general.changeCount
        let found = AXMenu.press(pid: pid, titles: []) { AXMenu.on($0, [("C", 0)]) }
        guard found == .pressed else {
            cutCount.store(-1, ordering: .relaxed)
            cutLog.notice("finder cut: Copy \(String(describing: found), privacy: .public), nothing cut")
            if found == .disabled { DispatchQueue.main.async { NSSound.beep() } }
            return
        }
        // A moment for Finder to write the pasteboard; the cut holds only if it now holds files.
        queue.asyncAfter(deadline: .now() + 0.15) {
            let board = NSPasteboard.general, count = board.changeCount
            let files = count != before && board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            cutCount.store(files ? count : -1, ordering: .relaxed)
            cutLog.notice("finder cut: \(files ? "files cut" : "Copy left no files", privacy: .public)")
        }
    }

    /// Finder's Move Items Here, found by its shortcut (⌥⌘V) whatever Finder's language. The cut is forgotten whatever
    /// happens, so a ⌘V that found no item does Finder's own paste the next time.
    nonisolated private static func move(_ pid: pid_t) {
        cutCount.store(-1, ordering: .relaxed)
        // pressed, disabled (shown but greyed) or missing (Accessibility does not list it): the log tells them apart.
        let found = AXMenu.press(pid: pid, titles: []) { AXMenu.on($0, [("V", 2)]) }
        cutLog.notice("finder cut: Move Items Here \(String(describing: found), privacy: .public)")
        if found != .pressed { DispatchQueue.main.async { NSSound.beep() } }
    }
}
