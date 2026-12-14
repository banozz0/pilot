import AppKit
import WebApps

/// One web app window: a page in it and the window top around it (Q355). Lane A of spec pilot-web-apps owns this file.
/// The app's settings pick its first size, its own window top, on top and a dark frame (T3).
@MainActor final class WebWindow: NSObject, NSWindowDelegate {
    let page: WebPage
    let window: NSWindow
    /// The window top Pilot set (Q355), and the page colour Slim strip takes.
    let chrome: WindowChrome
    /// The page follows macOS's appearance while a dark frame darkens the window around it.
    private var appearance: NSKeyValueObservation?

    /// The size choice the first window's saved frame was made from, in the app's own defaults: a new choice opens at its
    /// size once, then the window keeps where Sven puts it again. Missing reads as standard, every app's size before.
    static let sizeKey = "pilot.window.size"

    /// The first window keeps the autosave name every web app had, so it opens where Sven left it.
    init(page: WebPage, autosaveName: String?) {
        self.page = page
        window = NSWindow(contentRect: NSRect(origin: .zero, size: WindowSize.opening(settings.windowSize)),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        chrome = WindowChrome(window: window)
        super.init()
        window.contentView = chrome.host(page.view)
        chrome.apply(Self.top)
        // Sven's next pick in Pilot reaches an open web app at once, unless this app has its own.
        if !headless, settings.windowTop == "pilot" { chrome.followPilot() }
        // The page's size, whatever the top: a full-size content view takes the title bar's height too.
        window.setContentSize(WindowSize.opening(settings.windowSize))
        if settings.windowOnTop { window.level = .floating }
        if settings.windowDark { darkFrame() }
        page.onColour = { [weak self] in self?.chrome.pageColour = $0 }
        window.title = appName
        window.tabbingMode = .disallowed
        window.center()
        if let autosaveName { restoreFrame(autosaveName) }
        window.delegate = self
        if headless {
            let size = window.contentRect(forFrameRect: window.frame).size
            print("PILOT_WINDOW \(Int(size.width))x\(Int(size.height)) onTop=\(settings.windowOnTop) dark=\(settings.windowDark)")
            print("PILOT_WINDOW_TOP \(chrome.top.rawValue)"); fflush(stdout)
        }
    }

    /// The app's own window top, else Pilot's: in a headless run PILOT_WINDOW_TOP stands for Pilot's (else Standard), so a
    /// run never reads Sven's setting.
    static var top: WindowTop {
        if let own = WindowTop(rawValue: settings.windowTop) { return own }
        return headless ? env["PILOT_WINDOW_TOP"].flatMap(WindowTop.init) ?? .standard : WindowTop.saved()
    }

    /// The frame saved under `name`, unless the size choice changed since it was saved: then the new size, saved from now.
    private func restoreFrame(_ name: String) {
        let defaults = UserDefaults.standard
        if (defaults.string(forKey: Self.sizeKey) ?? "standard") != settings.windowSize {
            defaults.removeObject(forKey: "NSWindow Frame \(name)")
            defaults.set(settings.windowSize, forKey: Self.sizeKey)
        }
        window.setFrameAutosaveName(name)
    }

    /// A dark title bar and buttons around a page that keeps macOS's own appearance (spec pilot-web-apps T3: the window,
    /// never the page).
    private func darkFrame() {
        window.appearance = NSAppearance(named: .darkAqua)
        appearance = NSApp.observe(\.effectiveAppearance, options: [.initial]) { [weak self] app, _ in
            MainActor.assumeIsolated {
                let name = app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) ?? .aqua
                self?.page.view.appearance = NSAppearance(named: name)
            }
        }
    }

    func show() { window.makeKeyAndOrderFront(nil) }

    func windowDidBecomeKey(_ note: Notification) { Power.focused(self) }

    func windowWillClose(_ note: Notification) {
        Power.closed(self)
        delegate.closed(self)
    }
}
