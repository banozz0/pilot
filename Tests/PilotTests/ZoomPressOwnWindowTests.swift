import Foundation
import Testing
@testable import Pilot

/// Review 1 of the zoom box: with Option as the zoom key, an Option-click in the settings window (its own process,
/// ADR 0019) was swallowed and a drag drew a box, since only the main pid's windows counted as Pilot's own.
@Suite("Zoom press over Pilot's own windows")
struct ZoomPressOwnWindowTests {
    @Test("Another process with Pilot's bundle id is Pilot's own; another app's is not")
    func own() {
        let me = "dev.banozz.pilot.dev", other: pid_t = ProcessInfo.processInfo.processIdentifier + 1
        #expect(MouseDragTap.isPilot(pid: ProcessInfo.processInfo.processIdentifier, bundle: nil, me: me))
        #expect(MouseDragTap.isPilot(pid: other, bundle: me, me: me))
        #expect(!MouseDragTap.isPilot(pid: other, bundle: "com.apple.Safari", me: me))
        #expect(!MouseDragTap.isPilot(pid: other, bundle: nil, me: nil))
    }
}
