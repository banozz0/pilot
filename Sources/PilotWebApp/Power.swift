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
        content = config.userContentController
        inset(windowTop)
        addScripts(to: config.userContentController)
        if !headless, WindowTop(rawValue: settings.windowTop) == nil {
            // The app follows Pilot's window top: a change in Pilot reaches open pages at once.
            DistributedNotificationCenter.default().addObserver(forName: WindowTop.changed, object: nil, queue: .main) { note in
                let top = (note.object as? String).flatMap(WindowTop.init) ?? WindowTop.saved()
                MainActor.assumeIsolated { inset(top) }
            }
        }
        pending += 2
        Blocking.start(into: config.userContentController, folder: folder) { partIn($0) }
        Extensions.shared.start(folder: folder) { partIn($0) }
    }

    /// The window top the app's window shows: its own, else Pilot's (in a headless run PILOT_WINDOW_TOP, else Standard).
    static var windowTop: WindowTop {
        if let own = WindowTop(rawValue: settings.windowTop) { return own }
        return headless ? env["PILOT_WINDOW_TOP"].flatMap(WindowTop.init) ?? .standard : WindowTop.saved()
    }

    private static var content: WKUserContentController?
    private static var insetScript: WKUserScript?

    /// The window buttons' corner as CSS variables (Recipes.insetScript, T9): clear room under Buttons on hover, none
    /// under the other tops, so a recipe never leaves a gap under a title bar. A document-start script for each page to
    /// come, swapped alone when the top changes (the other scripts stay, in order), and run again on the open pages.
    private static func inset(_ top: WindowTop) {
        guard let content else { return }
        let source = Recipes.insetScript(top)
        if let old = insetScript {
            let others = content.userScripts.filter { $0 !== old }
            content.removeAllUserScripts()
            others.forEach(content.addUserScript)
        }
        let script = WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        content.addUserScript(script)
        insetScript = script
        for page in pages.compactMap(\.page) { page.webView.evaluateJavaScript(source) }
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

/// A list's or an extension's download: HTTPS only (a headless run's file URL too), status 200, at most `maxBytes`. The
/// body is read as it comes and dropped the moment it passes the cap, so a server sending more is never held whole.
@concurrent func download(_ url: URL, maxBytes: Int) async throws -> Data {
    let tooBig = PowerError("the download is over \(maxBytes / 1_000_000) MB")
    switch url.scheme {
    case "https":
        let (bytes, response) = try await URLSession.shared.bytes(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw PowerError("\(url.host() ?? "") did not send it") }
        guard response.expectedContentLength <= Int64(maxBytes) else { throw tooBig }
        var data = Data()
        data.reserveCapacity(max(0, Int(response.expectedContentLength)))
        for try await byte in bytes {
            guard data.count < maxBytes else { bytes.task.cancel(); throw tooBig }
            data.append(byte)
        }
        return data
    case "file" where headless:
        let data = try Data(contentsOf: url)
        guard data.count <= maxBytes else { throw tooBig }
        return data
    default:
        throw PowerError("not an HTTPS address")
    }
}
