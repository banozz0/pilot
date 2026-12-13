import AppKit
import WebKit
import WebApps

/// Lane C's hooks (spec pilot-web-apps T8–T12: recipes, own CSS and JS, blocking, extensions), stubs until it fills
/// them. Lane C owns this file; AppDelegate, WebWindow and WebPage call each hook at its one place.
@MainActor enum Power {
    /// Every page's configuration, before its web view is made. Every page shares one content controller
    /// (AppDelegate.content): a user script added to it reaches every page, and the notification script's
    /// replacement keeps it.
    static func configure(_ config: WKWebViewConfiguration) {}

    /// A window opened (AppDelegate.openWindow), became key, or closed: the extension controller's windows and tabs.
    static func opened(_ window: WebWindow) {}
    static func focused(_ window: WebWindow) {}
    static func closed(_ window: WebWindow) {}

    /// Headless runs, once a page loads: true when a test hook of Power's took the run over (it ends the run itself).
    static func loaded(_ page: WebPage) -> Bool { false }
}
