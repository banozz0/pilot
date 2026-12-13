import AppKit
import WebKit
import WebApps

/// The app: its windows, the configuration every page is made from, launch and reopen. Every page shares one website
/// data store and one content controller, so a new window has the same logins and page scripts.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Every window, the first first. The first stays once closed: a Dock click brings it back, page intact. A ⌘N window
    /// leaves when it closes, and its page with it.
    var windows: [WebWindow] = []
    let content = WKUserContentController()
    /// The app's own store, derived from its bundle id, so a re-stamp keeps its logins; nil uses WebKit's default.
    lazy var dataStore: WKWebsiteDataStore? = (info[WebAppKey.dataStoreID] as? String).flatMap(UUID.init(uuidString:))
        .map { WKWebsiteDataStore(forIdentifier: $0) }
    /// The page's Notification API (card agent-bo-95422812); a headless run prints instead of asking anyone.
    lazy var notifications = WebNotifications(notifier: headless ? PrintingNotifier() : MacNotifier(),
                                              front: { [weak self] in self?.current },
                                              pages: { [weak self] in self?.windows.map(\.page) ?? [] })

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
            first.page.load(LastPage.opening)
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

    /// File › New Window (⌘N, spec pilot-web-apps T4), only while multiple windows are on: another window on the start
    /// page, its own page process, the same logins. It opens a little down and right of the one in front.
    @objc func newWindow() {
        guard settings.multipleWindows else { return }
        let front = current?.webView.window
        let window = openWindow()
        if let front { window.window.setFrameTopLeftPoint(NSPoint(x: front.frame.minX + 24, y: front.frame.maxY - 24)) }
        window.page.load(startURL)
        if !headless { window.show() }
    }

    /// A window closed: a ⌘N one goes, its page process with it; the first stays for the Dock to bring back.
    func closed(_ window: WebWindow) {
        guard window !== windows.first else { return }
        windows.removeAll { $0 === window }
        window.page.close()
        updateBadge()
    }

    /// The Dock badge for the whole app (story 187): the largest unread count of any window, never their sum, as every
    /// window shares one data store and so one account's count; a second window never hides the first's.
    func updateBadge() {
        let labels = windows.compactMap { DockBadge.label(fromTitle: $0.page.webView.title) }
        // The label with the largest count, its own "+" kept: "5+" and "9" badge 9. A label is never 0.
        let badge = labels.max { Int($0.filter(\.isNumber)) ?? 0 < Int($1.filter(\.isNumber)) ?? 0 }
        if headless { print("PILOT_BADGE \(badge ?? "none")"); fflush(stdout) }
        if NSApp.dockTile.badgeLabel != badge { NSApp.dockTile.badgeLabel = badge }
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

/// Reopen the last page (spec pilot-web-apps T4): the address the app showed last, on its own site, kept in the app's own
/// defaults, never Pilot's. Followed as the page's URL changes, so a site that moves with pushState (Gmail, ChatGPT) is
/// kept too.
@MainActor enum LastPage {
    static let key = "pilot.lastPage"

    /// Where the first window opens: the last page while the setting is on and it is on the app's site, else the start.
    static var opening: URL {
        guard settings.reopenLastPage, let saved = UserDefaults.standard.string(forKey: key).flatMap(URL.init(string:)),
              stampedSite.contains(saved) else { return startURL }
        return saved
    }

    /// The address last written, so a page that keeps setting the same one writes nothing.
    private static var written: String?

    /// A page's new address: kept when it is the site's own, never a sign-in page elsewhere.
    static func visited(_ url: URL?) {
        guard settings.reopenLastPage, let url, stampedSite.contains(url), url.absoluteString != written else { return }
        written = url.absoluteString
        UserDefaults.standard.set(url.absoluteString, forKey: key)
    }
}
