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
}
