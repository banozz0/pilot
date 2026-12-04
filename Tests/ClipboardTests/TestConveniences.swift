import AppKit
@testable import Clipboard

// Members only the tests call, moved out of the app (code audit 2026-12-04, Q479): the tests drive them as before.

extension PanelRows {
    /// One stored copy back on the pasteboard; see the several-copies write.
    public static func write(_ contents: [[String: Data]], text: String, plain: Bool, to pasteboard: NSPasteboard) {
        write([Paste(contents: contents, text: text)], plain: plain, to: pasteboard)
    }
}
