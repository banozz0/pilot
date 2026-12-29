import AppKit
import SwiftUI

/// A double-click at the speed set in System Settings: macOS counts the clicks. SwiftUI's own count-2 tap gives up before
/// 0.3 s whatever is set there (measured on macOS 27.2.1).
extension NSEvent {
    /// Whether the click being handled ends a double-click; four quick clicks are two of them.
    @MainActor static var endsDoubleClick: Bool {
        guard let click = NSApp.currentEvent, click.type == .leftMouseUp else { return false }
        return click.clickCount > 0 && click.clickCount.isMultiple(of: 2)
    }
}

extension View {
    /// A double-click runs `open`: a tap simultaneous with what is under it, so the first click still does its own work at
    /// once, with no wait to see whether a second follows.
    func opensOnDoubleClick(_ open: @escaping () -> Void) -> some View {
        simultaneousGesture(TapGesture().onEnded { if NSEvent.endsDoubleClick { open() } })
    }
}
