import AppKit
import Testing
@testable import Pilot

@MainActor
@Suite struct DockTinterTests {
    /// Kept at the icon's own 256 px, 24 icons took 16 MB a theme (W18).
    @Test("A coloured icon is made at the size the dock draws it, never the icon's own")
    func size() throws {
        let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/Calendar.app")
        let made = try #require(DockTinter.render(icon, ends: (0x1E2A38, 0xA8C7E8), points: 72))
        let pixels = try #require(made.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(made.size == NSSize(width: 72, height: 72))
        #expect(pixels.width == 144 && pixels.height == 144)
    }
}
