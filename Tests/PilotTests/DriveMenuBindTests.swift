import PilotCore
import Testing
@testable import Pilot

/// Sven, 2026-12-16: "I had set the generate password to caps lock plus p and it wasn't working": the app was closed and
/// the press only said so. No app is opened or pressed here.
@MainActor
@Suite("A bind to another app's menu item")
struct DriveMenuBindTests {
    @Test("Closed, the app opens and its item is pressed, once; running, the item is pressed where the app is; macOS's own menus never open anything",
          arguments: [("com.example.vault", false, true), ("com.example.vault", true, false), ("com.apple.controlcenter", false, false)])
    func closedAppOpens(_ bundle: String, _ running: Bool, _ opens: Bool) throws {
        let route = DriveRoute.menu(bundle: bundle, path: ["View", "Generator"])
        var opened: [DriveRoute] = [], ran: [DriveRoute] = []
        let action = DriveModule.dynamic(route.id, isRunning: { _ in running }, open: { #expect($0 == bundle); opened.append($1) },
                                         run: { ran.append($0) })
        try #require(action).run()
        #expect(opened == (opens ? [route] : []) && ran == (opens ? [] : [route]))
    }
}
