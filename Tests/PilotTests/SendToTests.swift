import Foundation
@testable import Pilot
import Testing

/// Send to an app (spec launcher-themes-send-to T2): which copy of an app the file goes to.
@Suite("Send to an app")
struct SendToTests {
    @Test("An open app's row sends to the copy that runs, another app's to the first copy listed")
    func runningCopyWins() {
        let stale = URL(filePath: "/Applications/Old/Tool.app"), open = URL(filePath: "/Users/someone/Apps/Tool.app")
        let other = URL(filePath: "/Applications/Other.app")
        let targets = SelectionActions.sendTargets([("com.example.tool", stale), ("com.example.tool", open), ("com.example.other", other)],
                                                   running: ["com.example.tool": open])
        #expect(targets["com.example.tool"] == open)
        #expect(targets["com.example.other"] == other)
    }
}
