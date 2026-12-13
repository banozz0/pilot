import AppKit
import WebApps

/// One web app window: a page in it and the window top around it (Q355). Lane A of spec pilot-web-apps owns this file.
@MainActor final class WebWindow: NSObject, NSWindowDelegate {
    let page: WebPage
    let window: NSWindow
    /// The window top Pilot set (Q355), and the page colour Slim strip takes.
    let chrome: WindowChrome

    /// The first window keeps the autosave name every web app had, so it opens where Sven left it.
    init(page: WebPage, autosaveName: String?) {
        self.page = page
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 800),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        chrome = WindowChrome(window: window)
        super.init()
        window.contentView = chrome.host(page.view)
        chrome.apply(headless ? env["PILOT_WINDOW_TOP"].flatMap(WindowTop.init) ?? .standard : WindowTop.saved())
        if !headless { chrome.followPilot() }  // Sven's next pick reaches an open web app at once
        page.onColour = { [weak self] in self?.chrome.pageColour = $0 }
        window.title = appName
        window.tabbingMode = .disallowed
        window.center()
        if let autosaveName { window.setFrameAutosaveName(autosaveName) }
        window.delegate = self
    }

    func show() { window.makeKeyAndOrderFront(nil) }

    func windowDidBecomeKey(_ note: Notification) { Power.focused(self) }
    func windowWillClose(_ note: Notification) { Power.closed(self) }
}
