import PilotCore
import Testing
@testable import Pilot

/// Zoom in Ghostex, whose menus carry no zoom item (Sven, Q623): the one app Pilot posts a zoom key to, and only then.
@Suite("Zoom keys for Ghostex")
struct AppZoomKeyTests {
    static let ghostex = "com.madda.ghostex.host"

    @Test("No zoom in Ghostex's menus: Command and the key, no other modifier",
          arguments: zip(DriveModule.AppZoom.allCases, ["=", "-", "0"]))
    func key(_ zoom: DriveModule.AppZoom, _ name: String) throws {
        let key = try #require(zoom.key(for: Self.ghostex, found: .missing))
        #expect(key == Key(name, .cmd, hyper: false))
        let command = KeyEvent.cmdMask | KeyEvent.leftCmdDeviceMask
        let typed = KeyEvent.keystroke(key.keyCode, modifiers: key.modifiers).filter { $0.kind != .flagsChanged }
        #expect(typed.map(\.flags) == [command, command])
    }

    @Test("A found item or any other app posts nothing", arguments: DriveModule.AppZoom.allCases)
    func nothing(_ zoom: DriveModule.AppZoom) {
        #expect(zoom.key(for: Self.ghostex, found: .pressed) == nil)
        #expect(zoom.key(for: Self.ghostex, found: .disabled) == nil)
        for other in ["com.apple.TextEdit", "com.madda.ghostex.host.editor", "?"] { #expect(zoom.key(for: other, found: .missing) == nil) }
    }
}
