import AppKit
import WebApps

/// Lane B's modes (spec pilot-web-apps T5–T7): the menu-bar popover and sleep. AppDelegate and main.swift call each hook
/// at its one place. Headless test hooks: every run prints PILOT_MODE <mode> <activation policy>; PILOT_REOPEN=<n> sends
/// the app n reopens once the page loads, as a second open of the running app does, and quits; PILOT_SLEEP_SECONDS=<s>
/// is the sleep wait: asleep, the app waits PILOT_SLEEP_HOLD seconds (5) for the test to look, then a reopen wakes it,
/// and it quits once the page is back.
@MainActor enum Modes {
    static var isPopover: Bool { settings.mode == "popover" }

    /// The activation policy a launch that is not headless starts with (main.swift): popover mode has no Dock icon.
    static var activationPolicy: NSApplication.ActivationPolicy { isPopover ? .accessory : .regular }

    private(set) static var popover: Popover?
    private(set) static var sleep: Sleep?

    /// At launch, once the first window is made and its page is loading, before it shows: true when Modes shows the
    /// app its own way, and the window is not put on screen.
    static func start(_ app: AppDelegate) -> Bool {
        if headless { print("PILOT_MODE \(settings.mode) \(isPopover ? "accessory" : "regular")"); fflush(stdout) }
        if isPopover, let first = app.windows.first {
            let popover = Popover(window: first)
            self.popover = popover
            // Opened by its key or at login, it shows at once; on the next pass, once the menu-bar item has its place.
            if !headless { DispatchQueue.main.async { popover.show() } }
        }
        // A headless run sleeps only once its page has loaded (loaded), so the test sees the page process first.
        if !headless { sleep = Sleep(app) }
        return popover != nil
    }

    /// A Dock click, or a second open of the running app (Pilot's apps.web bind): true when Modes handled it. An asleep
    /// app wakes; in popover mode the popover shows or hides.
    static func reopen(_ app: AppDelegate, hasVisibleWindows: Bool) -> Bool {
        sleep?.wake()
        guard let popover else { return false }
        popover.toggle()
        return true
    }

    /// Headless runs, once a page loads: true when a test hook of Modes' took the run over (it ends the run itself).
    static func loaded(_ page: WebPage) -> Bool {
        guard let app = NSApp.delegate as? AppDelegate else { return false }
        if let count = env["PILOT_REOPEN"].flatMap(Int.init) {
            // Through the delegate, as macOS delivers a reopen; a window-mode run would show its window, so it says so.
            if popover == nil { print("PILOT_POPOVER none"); fflush(stdout) } else {
                for _ in 0..<count { _ = app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { NSApp.terminate(nil) }
            return true
        }
        guard env["PILOT_SLEEP_SECONDS"] != nil else { return false }
        if let pid = page.webView.value(forKey: "_webProcessIdentifier") as? Int32 { print("PILOT_WEB_PID \(pid)"); fflush(stdout) }
        let sleep = Sleep(app)
        self.sleep = sleep
        sleep.onAsleep = {
            // The fresh web view an unloaded page keeps: 0 while it has no page process.
            let fresh = page.webView.value(forKey: "_webProcessIdentifier") as? Int32 ?? -1
            print("PILOT_WEB_PID_ASLEEP \(fresh)"); fflush(stdout)
            let hold = env["PILOT_SLEEP_HOLD"].flatMap(TimeInterval.init) ?? 5
            DispatchQueue.main.asyncAfter(deadline: .now() + hold) {
                _ = reopen(app, hasVisibleWindows: false)
                // Once the page that came back has loaded: its address, then quit.
                @MainActor func check(_ tries: Int) {
                    let back = page.webView
                    if !back.isLoading, back.url != nil || tries == 0 {
                        print("PILOT_SLEEP loaded \(back.url?.absoluteString ?? "none")"); fflush(stdout)
                        return NSApp.terminate(nil)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { check(tries - 1) }
                }
                check(20)
            }
        }
        return true
    }
}
