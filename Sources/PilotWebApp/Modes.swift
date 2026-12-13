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
        say("PILOT_MODE \(settings.mode) \(isPopover ? "accessory" : "regular")")
        if isPopover, let first = app.windows.first {
            let popover = Popover(window: first)
            self.popover = popover
            // Opened by its key or at login, it shows at once; on the next pass, once the menu-bar item has its place.
            if !headless { DispatchQueue.main.async { popover.show() } }
        }
        // A headless run sleeps only once its page has loaded (loaded), so the test sees the page process first. Never
        // is fixed at stamp time; Automatic still watches, since the site may be allowed to notify later.
        if !headless, settings.sleepAfter != 0 { sleep = Sleep(app) }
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
            if popover == nil { say("PILOT_POPOVER none") } else {
                for _ in 0..<count { _ = app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { NSApp.terminate(nil) }
            return true
        }
        guard env["PILOT_SLEEP_SECONDS"] != nil else { return false }
        sleepTest(page, app)
        return true
    }

    /// PILOT_SLEEP_SECONDS: the page process before, the fresh web view's while asleep (0: none), the wake on a
    /// reopen and the address it loads again, then quit.
    private static func sleepTest(_ page: WebPage, _ app: AppDelegate) {
        func pid() -> Int32 { page.webView.value(forKey: "_webProcessIdentifier") as? Int32 ?? -1 }  // test runs only
        say("PILOT_WEB_PID \(pid())")
        let sleep = Sleep(app)
        self.sleep = sleep
        sleep.onAsleep = {
            say("PILOT_WEB_PID_ASLEEP \(pid())")
            Task {
                try? await Task.sleep(for: .seconds(env["PILOT_SLEEP_HOLD"].flatMap(Double.init) ?? 5))
                _ = reopen(app, hasVisibleWindows: false)
                for _ in 0..<20 where page.webView.isLoading || page.webView.url == nil {
                    try? await Task.sleep(for: .milliseconds(500))
                }
                say("PILOT_SLEEP loaded \(page.webView.url?.absoluteString ?? "none")")
                NSApp.terminate(nil)
            }
        }
    }
}

/// A headless run's PILOT_* line, flushed at once for the test reading it; a normal run prints nothing.
func say(_ line: String) {
    guard headless else { return }
    print(line)
    fflush(stdout)
}
