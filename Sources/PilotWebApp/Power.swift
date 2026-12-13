import AppKit
import WebKit
import WebApps

/// Lane C of spec pilot-web-apps (T8–T12): Pilot's recipe for the site, the app's own CSS and JS, blocking and
/// extensions. Lane C owns this file; AppDelegate, WebWindow and WebPage call each hook at its one place.
@MainActor enum Power {
    /// The app's own folder for downloaded lists and extensions: Application Support/<bundle id>. A headless run takes
    /// PILOT_POWER_DIR, so a test never writes into the Mac's folders.
    static let folder: URL = {
        if headless, let dir = env["PILOT_POWER_DIR"] { return URL(filePath: dir, directoryHint: .isDirectory) }
        return WebExtensionCatalogue.power(bundleID: Bundle.main.bundleIdentifier ?? "PilotWebApp")
    }()

    /// Set up once, with the first page's configuration: every page shares one content controller
    /// (AppDelegate.content), so what goes in reaches every window after it.
    private static var started = false
    /// Parts still on their way in at launch (blocking lists, extensions); the pages wait for none of them.
    private static var pending = 0
    /// Something went in after a page had started loading: those pages reload to take it.
    private static var addedLate = false
    /// Every page made, to reload once the parts are in.
    private static var pages: [WeakPage] = []
    /// Headless pages whose test hooks wait until every part is in.
    private static var waiting: [WebPage] = []

    /// Every page's configuration, before its web view is made. A user script or rule list added to the shared controller
    /// reaches every page, and the notification script's replacement keeps it.
    static func configure(_ config: WKWebViewConfiguration) {
        Extensions.shared.configure(config)  // each page's configuration takes the app's one controller
        guard !started else { return }
        started = true
        addScripts(to: config.userContentController)
        pending += 2
        Blocking.start(into: config.userContentController, folder: folder) { partIn($0) }
        Extensions.shared.start(folder: folder) { partIn($0) }
    }

    /// The recipe, then the app's own CSS and JS (Inject), main frame only. Their text is never logged: it is Sven's.
    private static func addScripts(to content: WKUserContentController) {
        for script in Inject.scripts(host: startURL.host ?? "", settings: settings) {
            content.addUserScript(WKUserScript(source: script.source,
                                               injectionTime: script.time == .documentStart ? .atDocumentStart : .atDocumentEnd,
                                               forMainFrameOnly: true))
        }
    }

    /// A part is in (or failed). Once none is left, a page that started loading before a part went in reloads, so its
    /// first page is blocked and extended too; a headless page then runs its test hooks.
    private static func partIn(_ added: Bool) {
        pending -= 1
        addedLate = addedLate || added
        guard pending == 0 else { return }
        let reload = addedLate ? pages.compactMap(\.page).filter { $0.webView.url != nil } : waiting
        waiting.forEach { $0.didRunTestHooks = false }
        waiting = []
        reload.forEach { $0.webView.reload() }
    }

    /// A window opened (AppDelegate.openWindow), became key, or closed: the extension controller's windows and tabs.
    static func opened(_ window: WebWindow) {
        pages.append(WeakPage(page: window.page))
        Extensions.shared.opened(window)
    }
    static func focused(_ window: WebWindow) { Extensions.shared.focused(window) }
    static func closed(_ window: WebWindow) {}

    /// Headless runs, once a page loads: true when a test hook of Power's took the run over (it ends the run itself).
    /// While a part is still on its way the page's hooks wait for it; the reload when it is in runs them.
    /// PILOT_WAIT (a JavaScript expression) holds the hooks until it is true in the page, at most 20 s: an extension
    /// such as Dark Reader paints a while after the page has loaded.
    static func loaded(_ page: WebPage) -> Bool {
        if pending > 0 {
            waiting.append(page)
            return true
        }
        guard let condition = env["PILOT_WAIT"], !waited.contains(ObjectIdentifier(page)) else { return false }
        waited.insert(ObjectIdentifier(page))
        poll(condition, in: page, until: Date().addingTimeInterval(20))
        return true
    }

    private static var waited: Set<ObjectIdentifier> = []

    private static func poll(_ condition: String, in page: WebPage, until deadline: Date) {
        page.webView.evaluateJavaScript("Boolean(\(condition))") { result, _ in
            guard result as? Bool == true || Date() > deadline else {
                return DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { poll(condition, in: page, until: deadline) }
            }
            say("PILOT_WAIT \(result as? Bool == true ? "met" : "timed out")")
            page.didRunTestHooks = false
            page.webView(page.webView, didFinish: nil)  // the page's own hooks, now
        }
    }

    private struct WeakPage { weak var page: WebPage? }
}

/// A headless run's protocol line (PILOT_BLOCK, PILOT_EXTENSION, PILOT_WAIT), flushed at once; nothing otherwise.
func say(_ line: String) {
    if headless { print(line); fflush(stdout) }
}

/// Why a list or an extension did not go in, in words the Power section shows.
struct PowerError: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}

/// A list's or an extension's download: HTTPS only (a headless run's file URL too), status 200, at most `maxBytes`.
func download(_ url: URL, maxBytes: Int) async throws -> Data {
    let data: Data
    switch url.scheme {
    case "https":
        let (body, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw PowerError("\(url.host() ?? "") did not send it") }
        data = body
    case "file" where headless:
        data = try Data(contentsOf: url)
    default:
        throw PowerError("not an HTTPS address")
    }
    guard data.count <= maxBytes else { throw PowerError("the download is over \(maxBytes / 1_000_000) MB") }
    return data
}
