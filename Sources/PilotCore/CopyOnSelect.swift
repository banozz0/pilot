import CoreGraphics
import Foundation

/// Copy on select's rules (Settings › Clipboard, `clipboard.copyOnSelect`; Sven, 2026-12-11; spec copy-on-select): a
/// release that ends a drag, a double click or a triple click selected text, and that text goes on the clipboard when it
/// is new. The tap, the Accessibility read and the write are CopyOnSelectTap's.
public enum CopyOnSelect {
    /// Whether a left-button release may have selected text: a drag (the pill's distance, SelectionPill.minimumDrag) or a
    /// second or third click. A plain click selects nothing.
    public static func selects(from down: CGPoint?, to up: CGPoint, clicks: Int64) -> Bool {
        clicks >= 2 || down.map { SelectionPill.dragged(from: $0, to: up) } ?? false
    }

    /// Whether the selection read after the gesture goes on the clipboard (the read already drops blank text): the gesture
    /// changed it (`before`, the hash of the selection as it started), and the clipboard does not hold it, read only once
    /// the first check passes. The first check keeps a drag that selects nothing (a window moved, a scrollbar) from
    /// putting an old selection back over a later Cmd+C.
    public static func writes(_ text: String, clipboard: @autoclosure () -> String?, before: Int?) -> Bool {
        !text.isEmpty && text.hashValue != before && text != clipboard()
    }

    /// Where a selecting gesture's text is read from.
    public enum Reader: Equatable, Sendable {
        /// Pilot's own window, where the gesture started: its text view, in this process.
        case pilot
        /// The app in front: Accessibility, else its Copy menu item.
        case app
        /// Not read, and why (for the log).
        case skip(String)
    }

    /// Where a gesture is read: `overPilot` when a Pilot window was under the pointer at its first down.
    public static func reader(secureInput: Bool, overPilot: Bool, frontIsPilot: Bool, front: String?, skip: [String],
                              ignored: [String]) -> Reader {
        if secureInput { return .skip("secure input is on") }
        // Pilot's panels (Notes, the launcher) take the keyboard without taking the front from the app behind them, and
        // Accessibility never reads Pilot's own process: the window the gesture started in says it is Pilot's.
        if overPilot { return .pilot }
        if frontIsPilot { return .skip("Pilot is in front") }
        guard let front else { return .app }
        if !SelectionPill.starts(app: front, skip: skip) { return .skip("on the selection pill's skip list") }
        if ignored.contains(front) { return .skip("on Never record from") }
        return .app
    }

    /// Roles whose element is text.
    public static let textRoles: Set<String> = ["AXTextArea", "AXTextField", "AXStaticText"]
    /// Roles of a window's bars: a drag that starts in one moves a window or a tab, never selects.
    public static let barRoles: Set<String> = ["AXTitleBar", "AXToolbar", "AXTabGroup", "AXTab", "AXMenuBar"]
    /// Roles that are no text either: controls, lists and their rows, pictures. A drag on one moves, scrolls or picks.
    public static let partRoles: Set<String> = barRoles.union([
        "AXScrollBar", "AXButton", "AXRadioButton", "AXCheckBox", "AXPopUpButton", "AXMenuButton", "AXSlider", "AXSplitter",
        "AXIncrementor", "AXDisclosureTriangle", "AXImage", "AXRow", "AXCell", "AXTable", "AXOutline", "AXList", "AXBrowser",
        "AXMenu", "AXMenuItem", "AXMenuBarItem",
    ])

    /// Whether the app's Copy is pressed for a gesture that started on the element whose role and ancestors' roles are
    /// `roles` (the element first, up to its window), in an app whose Accessibility gave no selected text. Chromium
    /// (Chrome, Electron, Ghostex) builds no page tree until asked, so its content is plain groups (Sven's build 3687 log):
    /// pressed unless the element is a known part that is no text, or in one (a bar, a tab, a control, a list), a window's
    /// own title or frame, nothing at all, or the app is Finder (a drag there moves files). In a web page, always.
    public static func copies(at roles: [String], app: String?) -> Bool {
        guard app != "com.apple.finder", let first = roles.first, first != "AXWindow" else { return false }
        if roles.contains("AXWebArea") { return true }
        if roles.contains(where: partRoles.contains) { return false }
        // Text the window holds itself is its title, in the title bar.
        return !(textRoles.contains(first) && roles.dropFirst().first == "AXWindow")
    }
}
