import AppKit
import WebKit
import WebApps

/// One page of the web app: its web view with the find bar over it and the download rows under it, every delegate
/// the page needs, and the popups it opens. A WebWindow hosts its `view`; it never holds its window, which it reads from
/// the web view, so a popover can host it too (spec pilot-web-apps T5).
@MainActor final class WebPage: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    private(set) var webView: WKWebView
    /// Over the page, hidden until Cmd+F (card agent-bo-95422811).
    let findBar: FindBar
    /// Under the page: one row per download (card agent-bo-95422810).
    let downloads = NSStackView()
    var downloadRows: [ObjectIdentifier: DownloadRow] = [:]
    /// Each popup window with its web view, which a video's fullscreen takes out of the window for a while.
    var popups: [(window: NSWindow, page: WKWebView)] = []
    /// Each popup's sign-in trip, by its web view, and the page this window showed when it opened: one back on the site
    /// after a sign-in page closes itself. Judged by the stamped site alone, so Messenger's popup is not home on Facebook.
    var trips: [ObjectIdentifier: (trip: SignInTrip, opener: URL?)] = [:]
    var didRunTestHooks = false
    /// What a window or a popover hosts: the find bar, the page and the download rows.
    let view: NSStackView
    /// A video's fullscreen lifts the web view out of its superview and puts it back with addSubview, which a stack
    /// view does not take as arranged: the page came back 0 points tall, a blank window after Esc (build 2300). In a
    /// plain holder it fills by autoresizing, it comes back whole.
    private let holder = NSView()
    private let configuration: WKWebViewConfiguration
    private var observations: [NSKeyValueObservation] = []
    /// Where an unloaded page goes back to (restore); nil while it is loaded.
    private(set) var asleepAt: URL?
    /// Told each new page colour (pageColourChanged).
    var onColour: ((NSColor?) -> Void)?

    /// This page's number in the app, which its notifications carry, so a click goes back to the page that posted it.
    let number: Int
    private static var made = 0

    init(configuration: WKWebViewConfiguration) {
        Self.made += 1
        number = Self.made
        self.configuration = configuration
        let webView = WKWebView(frame: .zero, configuration: configuration)
        self.webView = webView
        findBar = FindBar(webView: webView)
        downloads.orientation = .vertical
        downloads.spacing = 0
        // The page takes every point the download rows leave; with no download it fills the window.
        view = NSStackView(views: [findBar, holder, downloads])
        view.orientation = .vertical
        view.spacing = 0
        view.distribution = .fill
        holder.setContentHuggingPriority(.defaultLow, for: .vertical)
        downloads.setContentHuggingPriority(.required, for: .vertical)
        super.init()
        attach(webView)
    }

    /// Wires a web view into the page: its delegates, the holder, the find bar, and the title and colour it follows.
    private func attach(_ webView: WKWebView) {
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.autoresizingMask = [.width, .height]
        webView.frame = holder.bounds
        holder.addSubview(webView)
        findBar.webView = webView
        func follow<Value>(_ colour: KeyPath<WKWebView, Value>) -> NSKeyValueObservation {
            webView.observe(colour) { [weak self] _, _ in MainActor.assumeIsolated { self?.pageColourChanged() } }
        }
        observations = [follow(\.themeColor), follow(\.underPageBackgroundColor),
                        webView.observe(\.title) { wv, _ in
                            MainActor.assumeIsolated {
                                if let t = wv.title, !t.isEmpty { wv.window?.title = t }
                                // The unread count the site puts in its title badges the Dock icon (story 187), app-wide.
                                delegate.updateBadge()
                            }
                        }]
        // Every address, pushState's too, for Reopen the last page (spec pilot-web-apps T4); only while it is on.
        if settings.reopenLastPage {
            observations.append(webView.observe(\.url) { wv, _ in MainActor.assumeIsolated { LastPage.visited(wv.url) } })
        }
    }

    func load(_ url: URL) { webView.load(URLRequest(url: url)) }

    /// File › Print (⌘P, spec pilot-web-apps T4): the page as WebKit prints it, sized to the page, or nil.
    func printOperation() -> NSPrintOperation? {
        let operation = webView.printOperation(with: NSPrintInfo.shared)
        // WebKit's print view starts with no size and prints blank pages until it has one.
        operation.view?.frame = webView.bounds
        return operation.view == nil ? nil : operation
    }

    /// Sleep (spec pilot-web-apps T6): the web view goes, so its page stops and its memory can go; the page keeps its
    /// address. The new web view is never loaded until restore; whether WebKit starts a page process for it before a
    /// load is unverified (T6 measures it).
    func unload() {
        guard asleepAt == nil else { return }
        asleepAt = webView.url ?? startURL
        observations = []
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
        webView = WKWebView(frame: .zero, configuration: configuration)
        attach(webView)
    }

    /// A ⌘N window's page, gone for good: stopped and let go, with no fresh view made as unload's is.
    func close() {
        observations = []
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
    }

    /// Loads the address an unloaded page kept.
    func restore() {
        guard let url = asleepAt else { return }
        asleepAt = nil
        load(url)
    }

    /// Slim strip's colour: the site's theme-color, else what it draws behind its page.
    func pageColourChanged() {
        let colour: NSColor? = webView.themeColor ?? webView.underPageBackgroundColor
        onColour?(colour)
        if headless, let colour = colour?.usingColorSpace(.sRGB) {
            print(String(format: "PILOT_PAGE_COLOUR %.2f %.2f %.2f", colour.redComponent, colour.greenComponent, colour.blueComponent)); fflush(stdout)
        }
    }

    // MARK: navigation — a clicked link to another site leaves the app; redirects (OAuth) and sign-in pages stay.

    func webView(_ wv: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        let mainFrame = action.targetFrame?.isMainFrame ?? true
        if let url = action.request.url, mainFrame, sameSite.route(url, click: action.navigationType == .linkActivated) == .browser {
            openExternally(url); decisionHandler(.cancel); return
        }
        if let url = action.request.url, mainFrame { trips[ObjectIdentifier(wv)]?.trip.visit(url) }  // redirects too
        if let url = action.request.url, !["http", "https", "about", "data", "blob"].contains(url.scheme ?? "") {
            NSWorkspace.shared.open(url); decisionHandler(.cancel); return  // mailto:, tel:, app links
        }
        decisionHandler(action.shouldPerformDownload ? .download : .allow)  // <a download>
    }

    /// Test runs only: how much of the window the page has, beside the download rows.
    var layoutLine: String {
        "layout page=\(Int(webView.frame.height)) rows=\(Int(downloads.frame.height)) window=\(Int(webView.window?.contentView?.frame.height ?? 0))"
    }

    // MARK: downloads (card agent-bo-95422810) — what the page cannot show, or the site sends as an attachment

    func webView(_ wv: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.isForMainFrame && (!response.canShowMIMEType || Downloads.isAttachment(response.response)) ? .download : .allow)
    }

    func webView(_ wv: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ wv: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        let destination = Downloads.destination(for: suggestedFilename, in: downloadsFolder)
        let row = DownloadRow(file: destination, progress: download.progress)
        downloadRows[ObjectIdentifier(download)] = row
        downloads.addArrangedSubview(row)
        if headless { print("PILOT_DOWNLOAD \(destination.path)"); fflush(stdout) }
        completionHandler(destination)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let row = downloadRows.removeValue(forKey: ObjectIdentifier(download)) else { return }
        // The Dock's Downloads stack bounces, as it does for Safari's.
        DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"), object: row.file.path)
        do {
            try Downloads.mark(row.file, with: Downloads.quarantine(agent: appName, source: download.originalRequest?.url, page: download.webView?.url))
            row.show(.done)
        } catch {
            row.show(.unmarked(error.localizedDescription))  // said, never hidden: Gatekeeper will not ask about it
        }
        if headless {
            webView.window?.contentView?.layoutSubtreeIfNeeded()
            print("PILOT_DOWNLOADED \(row.file.path) \(layoutLine)"); fflush(stdout)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        // A download that failed before the site answered has no row yet: it gets one, so the failure is never silent.
        let row = downloadRows.removeValue(forKey: ObjectIdentifier(download)) ?? {
            let row = DownloadRow(file: downloadsFolder.appending(path: Downloads.unansweredName(download.originalRequest?.url)),
                                  progress: download.progress)
            downloads.addArrangedSubview(row)
            return row
        }()
        row.show(.failed(error.localizedDescription))
        if headless { print("PILOT_DOWNLOAD_FAILED \(row.file.lastPathComponent) \(error.localizedDescription)"); fflush(stdout) }
    }

    func webView(_ wv: WKWebView, didFinish nav: WKNavigation!) {
        if wv !== webView { return popupFinished(wv) }
        guard headless, !didRunTestHooks else { return }
        // The first window's page alone: a window a hook opens loads too, and must not run them again.
        guard delegate.windows.first?.page === self else { return }
        if Modes.loaded(self) || Power.loaded(self) || windowHooks() { didRunTestHooks = true; return }
        if let query = env["PILOT_FIND"] {
            didRunTestHooks = true
            return findBar.search(query) { label, found in
                print("PILOT_FIND label=\(label) found=\(found)"); fflush(stdout)
                NSApp.terminate(nil)
            }
        }
        guard let js = env["PILOT_EVAL"] else { return }
        didRunTestHooks = true
        wv.evaluateJavaScript(js) { result, error in
            print("PILOT_EVAL result=\(String(describing: result)) error=\(String(describing: error)) \(self.layoutLine)")
            fflush(stdout)
            self.quitOncePopupsClose()
        }
    }

    /// Spec pilot-web-apps T4's headless hooks: PILOT_NEW_WINDOW=1 opens a window as ⌘N does (only while multiple windows
    /// are on) and prints how many there are; PILOT_PRINT=1 builds the print operation ⌘P runs, never runs it. Each quits.
    private func windowHooks() -> Bool {
        if env["PILOT_NEW_WINDOW"] == "1" {
            delegate.newWindow()
            print("PILOT_WINDOWS \(delegate.windows.count)"); fflush(stdout)
        } else if env["PILOT_PRINT"] == "1" {
            print("PILOT_PRINT \(printOperation() == nil ? "none" : "ok")"); fflush(stdout)
        } else {
            return false
        }
        DispatchQueue.main.async { NSApp.terminate(nil) }
        return true
    }

    /// A second after PILOT_EVAL, or later while a popup it opened is still on its way back (the 30 second cap still holds).
    func quitOncePopupsClose() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.popups.isEmpty ? NSApp.terminate(nil) : self.quitOncePopupsClose() }
    }

    // MARK: UI delegate — target=_blank, window.open popups, alerts, file upload

    func webView(_ wv: WKWebView, createWebViewWith config: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = action.request.url else { return nil }
        // target=_blank links stay in this window or leave for the browser; script and sized windows (OAuth sign-in and
        // the like) are a real child window sharing the session.
        switch sameSite.route(url, click: action.navigationType == .linkActivated, newWindow: true,
                              sized: windowFeatures.width != nil || windowFeatures.height != nil) {
        case .here: webView.load(action.request); return nil
        case .browser: openExternally(url); return nil
        case .popup: break
        }
        if headless { print("PILOT_POPUP \(url)"); fflush(stdout) }
        let popup = WKWebView(frame: .zero, configuration: config)
        popup.uiDelegate = self
        popup.navigationDelegate = self
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: windowFeatures.width?.doubleValue ?? 500,
                                             height: windowFeatures.height?.doubleValue ?? 650),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        // In a holder it fills, as the main window's page: a video's fullscreen puts it back as a plain subview, never
        // as the window's content view, which then neither held it nor sized it.
        let holder = NSView()
        popup.autoresizingMask = [.width, .height]
        holder.addSubview(popup)
        w.contentView = holder
        w.center()
        if !headless { w.makeKeyAndOrderFront(nil) }
        popups.append((w, popup))
        var trip = SignInTrip(site: stampedSite)
        trip.visit(url)
        trips[ObjectIdentifier(popup)] = (trip, webView.url)
        // Closed with its close button too, not only by the page's window.close(): the window, its web view and the page's
        // scripts went on running until the app quit.
        NotificationCenter.default.addObserver(self, selector: #selector(popupClosed(_:)), name: NSWindow.willCloseNotification, object: w)
        return popup
    }

    func webViewDidClose(_ wv: WKWebView) {
        popups.first { $0.page === wv }?.window.close()
    }

    /// A sign-in popup back on the site closes a moment later, once the page there has handed its result to the opener,
    /// unless it moved on or closed itself first. Still open then, the site meant a new tab: this window, still on the
    /// page that opened it, reloads with the sign-in's cookies (the landing URL may hold a one-time token).
    func popupFinished(_ wv: WKWebView) {
        guard let url = wv.url, let opened = trips[ObjectIdentifier(wv)], opened.trip.isOver(at: url) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak wv] in
            guard let self, let wv, !wv.isLoading, wv.url == url, popups.contains(where: { $0.page === wv }) else { return }
            if headless { print("PILOT_POPUP_DONE \(url)"); fflush(stdout) }
            webViewDidClose(wv)
            if webView.url == opened.opener { webView.reload() }
        }
    }

    @objc func popupClosed(_ note: Notification) {
        guard let w = note.object as? NSWindow else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: w)
        if let popup = popups.first(where: { $0.window === w })?.page {
            popup.stopLoading()
            trips[ObjectIdentifier(popup)] = nil
        }
        popups.removeAll { $0.window === w }
        // On the next pass, once the close is done with it: the web view goes with the window.
        DispatchQueue.main.async { w.contentView = nil }
    }

    func webView(_ wv: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void) {
        let a = NSAlert(); a.messageText = message; a.runModal(); completionHandler()
    }

    func webView(_ wv: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
        let a = NSAlert(); a.messageText = message
        a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        completionHandler(a.runModal() == .alertFirstButtonReturn)
    }

    func webView(_ wv: WKWebView, runOpenPanelWith params: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = params.allowsMultipleSelection
        p.canChooseDirectories = params.allowsDirectories
        guard let window = webView.window else { return completionHandler(p.runModal() == .OK ? p.urls : nil) }
        p.beginSheetModal(for: window) { completionHandler($0 == .OK ? p.urls : nil) }
    }
}

