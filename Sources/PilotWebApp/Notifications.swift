import AppKit
import UserNotifications
import WebKit
import WebApps

/// What the page's notifications reach outside the app: macOS and Sven, or, in a headless run, standard output.
@MainActor protocol Notifier {
    /// The web app's own ask, once per web app.
    func askSven(over window: NSWindow?) async -> Bool
    func askMacOS() async -> Bool
    func macOSAllows() async -> Bool
    /// `page` is the posting page's number (WebPage.number), which a click goes back to.
    func post(id: Int, page: Int, title: String, body: String, identifier: String)
    func remove(identifier: String)
    func tell(_ text: String, over window: NSWindow?)
}

struct MacNotifier: Notifier {
    private var center: UNUserNotificationCenter { .current() }

    func askSven(over window: NSWindow?) async -> Bool {
        guard let window else { return false }
        let alert = NSAlert()
        alert.messageText = "\(appName) wants to show notifications"
        alert.informativeText = "\(startURL.host ?? appName) can show macOS notifications while \(appName) is running."
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don’t Allow")
        window.makeKeyAndOrderFront(nil)
        return await withCheckedContinuation { done in
            alert.beginSheetModal(for: window) { done.resume(returning: $0 == .alertFirstButtonReturn) }
        }
    }

    func askMacOS() async -> Bool { (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false }

    func macOSAllows() async -> Bool { [.authorized, .provisional].contains(await center.notificationSettings().authorizationStatus) }

    func post(id: Int, page: Int, title: String, body: String, identifier: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["id": id, "page": page]
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    func remove(identifier: String) { center.removeDeliveredNotifications(withIdentifiers: [identifier]) }

    func tell(_ text: String, over window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = text
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}

/// Test runs: nobody is asked, Sven's answer is no, and what would show is printed.
struct PrintingNotifier: Notifier {
    func askSven(over window: NSWindow?) async -> Bool { false }
    func askMacOS() async -> Bool { false }
    func macOSAllows() async -> Bool { false }
    func post(id: Int, page: Int, title: String, body: String, identifier: String) {
        print("PILOT_NOTIFY \(title) page=\(page) identifier=\(identifier)"); fflush(stdout)
    }
    func remove(identifier: String) {}
    func tell(_ text: String, over window: NSWindow?) { print("PILOT_SAID \(text)"); fflush(stdout) }
}

/// The page's notifications (card agent-bo-95422812): the script every page starts with, its messages, Sven's and
/// macOS's answers kept per web app, and a click that brings the web app forward and runs the page's onclick. One per
/// app: every page shares the app's content controller (AppDelegate.content), so one script reaches every window. With
/// several windows (spec pilot-web-apps T4) a notification carries the page that posted it, Sven is asked over that
/// page's window, and an answer reaches every page.
@MainActor final class WebNotifications: NSObject, WKScriptMessageHandler {
    private let notifier: any Notifier
    private let decisions = NotificationDecisions()
    private weak var controller: WKUserContentController?
    /// The script this puts in the controller, so a new answer replaces it alone and keeps every other page script.
    private var installed: WKUserScript?
    /// The page in front, for a click whose page has closed and a message said with no page.
    private let front: @MainActor () -> WebPage?
    /// Every open page.
    private let pages: @MainActor () -> [WebPage]

    init(notifier: any Notifier, front: @escaping @MainActor () -> WebPage?, pages: @escaping @MainActor () -> [WebPage]) {
        self.notifier = notifier
        self.front = front
        self.pages = pages
    }

    /// The open page showing `webView`, else the page in front.
    private func page(showing webView: WKWebView?) -> WebPage? { pages().first { $0.webView === webView } ?? front() }

    /// The page with `number`, else the page in front.
    private func page(numbered number: Int?) -> WebPage? { pages().first { $0.number == number } ?? front() }

    /// At launch, before the first page loads: the page starts with the permission it already has.
    func install(into controller: WKUserContentController) async {
        self.controller = controller
        if notifier is MacNotifier { UNUserNotificationCenter.current().delegate = self }
        controller.add(self, name: NotificationBridge.handler)
        replaceScript(with: await script())
    }

    /// macOS is asked what it allows only when Sven allowed this web app; otherwise the answer is already known.
    func script() async -> WKUserScript {
        let allows = decisions.decision == .allowed ? await notifier.macOSAllows() : false
        return script(permission: decisions.pagePermission(macOSAllows: allows))
    }

    private func script(permission: PagePermission) -> WKUserScript {
        WKUserScript(source: NotificationBridge.script(permission: permission), injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }

    /// After an answer the next page load must start with it, not with the permission the app launched with.
    private func restart(with permission: PagePermission) { replaceScript(with: script(permission: permission)) }

    /// WebKit removes user scripts only all at once: every other one (the power layer's) goes back after it, in its order.
    private func replaceScript(with new: WKUserScript) {
        guard let controller else { return }
        let kept = controller.userScripts.filter { $0 !== installed }
        controller.removeAllUserScripts()
        installed = new
        controller.addUserScript(new)
        kept.forEach(controller.addUserScript)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        // Only the site's own page: never an embedded frame (an ad), nor a page of another site the main frame was sent to.
        guard message.frameInfo.isMainFrame, let url = message.frameInfo.request.url, sameSite.contains(url) else { return }
        switch WebNotificationMessage(message.body) {
        case .request(let id)?:
            let asking = message.webView
            let window = { [weak self] in self?.page(showing: asking)?.webView.window }
            let gate = NotificationGate(decisions: decisions, askUser: { [weak self] in await self?.notifier.askSven(over: window()) ?? false },
                                        askMacOS: { [notifier] in await notifier.askMacOS() })
            Task {
                let answer = await gate.request()
                restart(with: answer.permission)
                let p = answer.permission.rawValue
                _ = try? await asking?.evaluateJavaScript("window.__pilotNotification.resolve(\(id), '\(p)')")
                // Every other page takes the answer too, with no request of its own to resolve.
                // Sent at once, none waiting on another's page process.
                for other in pages() where other.webView !== asking {
                    other.webView.callAsyncJavaScript("window.__pilotNotification?.resolve(-1, '\(p)')", in: nil, in: .page, completionHandler: nil)
                }
                if let said = answer.message { notifier.tell(said, over: window()) }
            }
        case .show(let id, let title, let body, let tag)?:
            guard let page = page(showing: message.webView) else { return }
            notifier.post(id: id, page: page.number, title: title, body: body, identifier: Self.identifier(id: id, tag: tag, page: page.number))
        case .close(let id, let tag)?:
            guard let page = page(showing: message.webView) else { return }
            notifier.remove(identifier: Self.identifier(id: id, tag: tag, page: page.number))
        case nil:
            return
        }
    }
}

/// One shown while the web app is in front still shows; a click brings it forward and runs the page's onclick.
/// macOS calls these on its own queue, so they are nonisolated and hop to the main actor.
extension WebNotifications: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let id = info["id"] as? Int, number = info["page"] as? Int
        await MainActor.run {
            NSApp.activate()
            let page = page(numbered: number)
            page?.webView.window?.makeKeyAndOrderFront(nil)
            if let id, page?.number == number { page?.webView.evaluateJavaScript("window.__pilotNotification.click(\(id))") }
        }
    }
}

extension WebNotifications {
    /// A notification's macOS identifier: a tag replaces the earlier one with that tag app-wide, as a browser does per
    /// site; an untagged one is the page's own, since two pages can number theirs alike.
    static func identifier(id: Int, tag: String, page: Int) -> String {
        tag.isEmpty ? "page-\(page)-" + WebNotificationMessage.identifier(id: id, tag: tag) : WebNotificationMessage.identifier(id: id, tag: tag)
    }
}
