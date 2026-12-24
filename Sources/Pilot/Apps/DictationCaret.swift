import AppKit
import ApplicationServices
import Carbon.HIToolbox
import PilotCore

/// Where the text cursor is, for Dictation's popup Beside cursor (DictationOverlay). Asked of the front app once, as a take
/// starts, and off the main thread; its place alone is read, never its text. Many apps don't say (Ghostex and the terminals
/// among them), and in any doubt the answer is nil and the pill shows.
enum DictationCaret {
    /// How long a take waits for the answer before the pill shows.
    static let limit: TimeInterval = 0.15

    /// Where the bubble goes, in AppKit's coordinates, and whether that is over the cursor's line.
    struct Place: Equatable {
        var frame: CGRect
        var above = false
    }

    /// The bubble's place by the front app's text cursor; nil in a password field.
    @MainActor static func live() async -> Place? {
        guard !IsSecureEventInputEnabled() else { return nil }
        let height = Screens.primaryHeight
        let cursor = await SelectionEdit.offMain { read(primaryHeight: height) }
        return cursor.flatMap { place($0, screens: NSScreen.screens.map(\.visibleFrame)) }
    }

    /// The cursor's line, from the empty place at the end of the selection, else from the letter before it.
    private static func read(primaryHeight: CGFloat) -> CGRect? {
        guard let element = AXFront.focusedElement(), let selected = SelectionEdit.selectedRange(element),
              (0...Int(Int32.max)).contains(selected.location), (0...Int(Int32.max)).contains(selected.length) else { return nil }
        let end = selected.location + selected.length
        func bounds(_ at: Int, _ length: Int) -> CGRect? {
            SelectionEdit.bounds(of: CFRange(location: at, length: length), in: element, primaryHeight: primaryHeight)
        }
        return bounds(end, 0).flatMap { cursor($0) } ?? (end > 0 ? bounds(end - 1, 1).flatMap { cursor(afterLetter: $0) } : nil)
    }

    /// A text cursor's own bounds, or nil for a rectangle no cursor has: some apps answer with their whole text box.
    static func cursor(_ bounds: CGRect) -> CGRect? {
        lines.contains(bounds.height) && bounds.width < bounds.height ? CGRect(x: bounds.minX, y: bounds.minY, width: 0, height: bounds.height) : nil
    }

    /// The cursor behind a letter. A line break has no width, or the rest of its line's: the cursor is on the line below it.
    static func cursor(afterLetter bounds: CGRect) -> CGRect? {
        lines.contains(bounds.height) && bounds.width > 0 && bounds.width < 2 * bounds.height
            ? CGRect(x: bounds.maxX, y: bounds.minY, width: 0, height: bounds.height) : nil
    }

    /// The heights a line of text has.
    private static let lines: ClosedRange<CGFloat> = 6...100

    /// Under the cursor's line, its words starting straight below the cursor; over the line where the screen ends first.
    /// nil for a cursor on no screen.
    static func place(_ cursor: CGRect, screens: [CGRect]) -> Place? {
        guard let screen = WindowGeometry.screen(holding: cursor, among: screens).map({ screens[$0] }) else { return nil }
        let size = DictationBubble.size, gap: CGFloat = 7, edge: CGFloat = 8
        let x = max(screen.minX + edge, min(cursor.minX - DictationBubble.inset, screen.maxX - edge - size.width))
        let below = cursor.minY - gap - size.height, above = below < screen.minY
        return Place(frame: CGRect(origin: CGPoint(x: x, y: above ? cursor.maxY + gap : below), size: size), above: above)
    }
}
