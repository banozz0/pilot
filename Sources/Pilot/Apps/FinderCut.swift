import AppKit
import ApplicationServices
import Observation
import OSLog
import PilotCore
import Synchronization

private let cutLog = Logger(subsystem: "dev.banozz.pilot", category: "finder-cut")

/// Cut and paste in Finder (Sven, 2026-12-05; ideas from Command X and CutX, none of their code): ⌘X with Finder in front
/// presses Finder's own Edit › Copy and remembers the cut; the next ⌘V there presses Edit › Move Items Here (⌥⌘V's
/// alternate item), so Finder moves the files itself, with its name-clash ask, its progress and its Undo. ADR 0001: menu
/// items over Accessibility, never a posted key. A text field focused (a rename, the search field, Go to Folder) leaves
/// both keys to Finder, as does ⌘V with nothing cut; any copy after the cut forgets it (the pasteboard's count moves).
/// No observer, timer or tap of its own: the key tap asks `take` of each key it lets through.
@Observable @MainActor
final class FinderCut {
    static let shared = FinderCut()
    static let key = "finder.cut"

    /// Settings › Files' switch, on at first.
    var isOn: Bool {
        didSet {
            defaults.set(isOn, forKey: Self.key)
            Self.on.store(isOn, ordering: .relaxed)
        }
    }
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .pilot()) {
        self.defaults = defaults
        isOn = defaults.object(forKey: Self.key) as? Bool ?? true
        Self.on.store(isOn, ordering: .relaxed)
    }

    /// `isOn` for the tap's thread.
    nonisolated private static let on = Atomic(true)
    /// The pasteboard's change count Finder's Copy left at the cut; -1 with nothing cut.
    nonisolated private static let cutCount = Atomic(-1)
    /// Menu presses wait on Finder, so they run here, never on the tap's thread or the main one.
    nonisolated private static let queue = DispatchQueue(label: "dev.banozz.pilot.finder-cut", qos: .userInitiated)
    nonisolated private static let finder = "com.apple.finder", xKey: Int64 = 7
    /// Roles where ⌘X and ⌘V edit text: a rename's field, the search field, Go to Folder's.
    nonisolated private static let textRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]

    /// Inside the key tap, for each key down the layer let through: true takes it (with its repeats and release). Any
    /// key but X or V pays one compare; ⌘X or ⌘V pays the front app's name and one Accessibility read of its focus.
    nonisolated static func take(_ e: KeyEvent) -> Bool {
        guard e.keyCode == xKey || e.keyCode == KeyCode.v, !e.autorepeat,
              e.flags & (KeyEvent.chordMask | KeyEvent.shiftMask) == KeyEvent.cmdMask, on.load(ordering: .relaxed) else { return false }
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
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == finder else { return false }
        // Unsure is Finder's: no answer passes the key, as a text field does.
        let role = AXFront.focusedElement().flatMap(role(of:))
        guard let role, !textRoles.contains(role) else {
            cutLog.notice("finder cut: \(paste ? "⌘V" : "⌘X", privacy: .public) left to Finder, focus \(role ?? "unread", privacy: .public)")
            return false
        }
        let pid = app.processIdentifier
        queue.async { paste ? move(pid) : cut(pid) }
        return true
    }

    /// The action (no default key: ⌘X is its key): cuts Finder's selection while Finder is in front.
    static func cutNow() {
        guard shared.isOn, let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == finder else { return NSSound.beep() }
        let pid = app.processIdentifier
        queue.async { cut(pid) }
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
        // Finder writes the pasteboard as its Copy runs; one more look a moment later in case it had not yet.
        if !arm(after: before) {
            queue.asyncAfter(deadline: .now() + 0.15) {
                if !arm(after: before) { cutLog.notice("finder cut: Copy pressed, the pasteboard did not change") }
            }
        }
    }

    /// Whether the pasteboard moved past `before`: the cut is armed if it holds files, forgotten if not.
    nonisolated private static func arm(after before: Int) -> Bool {
        let board = NSPasteboard.general, count = board.changeCount
        guard count != before else { return false }
        let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])?.count ?? 0
        cutCount.store(files > 0 ? count : -1, ordering: .relaxed)
        cutLog.notice("finder cut: \(files, privacy: .public) items cut")
        return true
    }

    /// Finder's Move Items Here, found by its shortcut (⌥⌘V) whatever Finder's language. The cut is forgotten whatever
    /// happens, so a ⌘V that found no item does Finder's own paste the next time.
    nonisolated private static func move(_ pid: pid_t) {
        cutCount.store(-1, ordering: .relaxed)
        let found = AXMenu.press(pid: pid, titles: []) { AXMenu.on($0, [("V", 2)]) }
        cutLog.notice("finder cut: Move Items Here \(String(describing: found), privacy: .public)")
        if found != .pressed { DispatchQueue.main.async { NSSound.beep() } }
    }

    nonisolated private static func role(of element: AXUIElement) -> String? {
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success ? role as? String : nil
    }
}
