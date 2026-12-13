import AppKit
import WebApps

/// Lane B's hooks (spec pilot-web-apps T5–T7: the menu-bar popover and sleep), stubs until it fills them. Lane B owns
/// this file; AppDelegate and main.swift call each hook at its one place.
@MainActor enum Modes {
    /// The activation policy a launch that is not headless starts with (main.swift).
    static var activationPolicy: NSApplication.ActivationPolicy { .regular }

    /// At launch, once the first window is made and its page is loading, before it shows: true when Modes shows the
    /// app its own way, and the window is not put on screen.
    static func start(_ app: AppDelegate) -> Bool { false }

    /// A Dock click, or a second open of the running app (Pilot's apps.web bind): true when Modes handled it.
    static func reopen(_ app: AppDelegate, hasVisibleWindows: Bool) -> Bool { false }

    /// Headless runs, once a page loads: true when a test hook of Modes' took the run over (it ends the run itself).
    static func loaded(_ page: WebPage) -> Bool { false }
}
