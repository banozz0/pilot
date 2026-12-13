import AppKit
import WebKit
import WebApps

/// Lane C of spec pilot-web-apps (T8–T12): Pilot's recipe for the site, the app's own CSS and JS, blocking and
/// extensions. Lane C owns this file; AppDelegate, WebWindow and WebPage call each hook at its one place.
@MainActor enum Power {
    /// The page scripts went in: every page shares one content controller (AppDelegate.content), so they go in once,
    /// with the first page's configuration, and reach every window after it.
    private static var scriptsAdded = false

    /// Every page's configuration, before its web view is made. A user script added to the shared controller reaches
    /// every page, and the notification script's replacement keeps it.
    static func configure(_ config: WKWebViewConfiguration) {
        if !scriptsAdded {
            scriptsAdded = true
            addScripts(to: config.userContentController)
        }
    }

    /// The recipe, then the app's own CSS and JS (Inject), main frame only. Their text is never logged: it is Sven's.
    private static func addScripts(to content: WKUserContentController) {
        for script in Inject.scripts(host: startURL.host ?? "", settings: settings) {
            content.addUserScript(WKUserScript(source: script.source,
                                               injectionTime: script.time == .documentStart ? .atDocumentStart : .atDocumentEnd,
                                               forMainFrameOnly: true))
        }
    }

    /// A window opened (AppDelegate.openWindow), became key, or closed: the extension controller's windows and tabs.
    static func opened(_ window: WebWindow) {}
    static func focused(_ window: WebWindow) {}
    static func closed(_ window: WebWindow) {}

    /// Headless runs, once a page loads: true when a test hook of Power's took the run over (it ends the run itself).
    static func loaded(_ page: WebPage) -> Bool { false }
}
