import AppKit
import PilotCore
import SwiftUI

// Dev builds only (speed spec T30): the drawn page's keys, mouse, search and VoiceOver tried off screen.

@MainActor enum DrawnBinds {
    /// The drawn page tried without a hand or a window on the screen: each line is what was done and what came of it.
    static func check() async -> [String] {
        let model = AppWindowController.shared.model
        guard let root = AppWindowController.shared.window?.contentView else { return ["no window"] }
        func settle() async { try? await Task.sleep(for: .milliseconds(400)) }
        model.go(AppPlace(.binds))
        await settle()
        guard let page = Self.page(in: root) else { return ["the drawn page is not in the window"] }
        var said = await page.tryOut(root)
        await settle()
        said.append("after the clicks: \(page.told)")
        model.query = "terminal"
        await settle()
        said.append("search typed: drawn page shown \(Self.page(in: root) != nil)")
        model.query = ""
        await settle()
        said.append("search cleared: drawn page shown \(Self.page(in: root) != nil)")
        return said
    }

    /// Presses the button `name` on the page as a click does, and says what came of it.
    static func press(_ name: String) async -> String {
        guard let root = AppWindowController.shared.window?.contentView, let page = Self.page(in: root) else { return "the drawn page is not in the window" }
        let before = page.told
        guard let (panel, spot) = page.panels.lazy.compactMap({ panel in panel.sheet.spots.firstIndex { $0.label == name && $0.enabled }.map { (panel, $0) } }).first
        else {
            // What it says by itself, then once laid out: a page that missed a change says the same twice.
            page.layoutSubtreeIfNeeded()
            return "no button \(name); \(before); laid out: \(page.told)"
        }
        panel.press(spot)
        try? await Task.sleep(for: .milliseconds(400))
        return "\(name); before: \(before); after: \(page.told)"
    }

    private static func page(in view: NSView) -> DrawnBindsView? { (view as? DrawnBindsView) ?? view.subviews.lazy.compactMap { page(in: $0) }.first }
}
