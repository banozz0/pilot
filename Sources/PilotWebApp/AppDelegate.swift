import AppKit
import WebKit
import WebApps

/// The app: its windows, the configuration every page is made from, launch and reopen. Every page shares one website
/// data store and one content controller, so a new window has the same logins and page scripts.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Every window, the first first. A closed one stays: a Dock click brings it back, page intact.
    var windows: [WebWindow] = []
    let content = WKUserContentController()
    /// The app's own store, derived from its bundle id, so a re-stamp keeps its logins; nil uses WebKit's default.
    lazy var dataStore: WKWebsiteDataStore? = (info[WebAppKey.dataStoreID] as? String).flatMap(UUID.init(uuidString:))
        .map { WKWebsiteDataStore(forIdentifier: $0) }
    /// The page's Notification API (card agent-bo-95422812); a headless run prints instead of asking anyone.
    lazy var notifications = WebNotifications(notifier: headless ? PrintingNotifier() : MacNotifier()) { [weak self] in self?.current }

    /// The page whose window is key, else the first window's: where the menu's commands and a notification's click go.
    var current: WebPage? {
        windows.lazy.map(\.page).first { $0.webView.window?.isKeyWindow == true } ?? windows.first?.page
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        if headless, env["PILOT_SETTINGS"] == "1" {  // the settings the app read from its Info.plist, then quit
            print("PILOT_SETTINGS \(settings.json)"); fflush(stdout)
            return NSApp.terminate(nil)
        }
        buildMenu()
        let first = openWindow(autosaveName: "PilotMainWindow")
        // The page starts with the notification permission it already has: the script goes in before the first load.
        Task {
            await notifications.install(into: content)
            first.page.load(startURL)
        }
        let shownByModes = Modes.start(self)
        if !headless, !shownByModes {  // test runs never put a window on screen, where a tiler would place it
            first.show()
            NSApp.activate()
        }
        if headless {  // a page that never loads still ends the run
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { NSApp.terminate(nil) }
        }
    }

    /// A new window with a new page, not loaded yet.
    @discardableResult func openWindow(autosaveName: String? = nil) -> WebWindow {
        let window = WebWindow(page: WebPage(configuration: makeConfiguration()), autosaveName: autosaveName)
        windows.append(window)
        Power.opened(window)
        return window
    }

    func makeConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        if let dataStore { config.websiteDataStore = dataStore }
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsAirPlayForMediaPlayback = true
        config.preferences.isElementFullscreenEnabled = true
        config.applicationNameForUserAgent = "Version/27.0.1 Safari/605.1.15"
        config.userContentController = content
        Power.configure(config)
        return config
    }

    // Dock click with the window closed brings it back, page state intact.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if Modes.reopen(self, hasVisibleWindows: hasVisibleWindows) { return true }
        if !hasVisibleWindows { windows.first?.show() }
        return true
    }
}
