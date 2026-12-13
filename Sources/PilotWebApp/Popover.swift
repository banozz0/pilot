import AppKit
import WebApps

/// Menu-bar popover mode (spec pilot-web-apps T5): no Dock icon, a menu-bar item with the app's icon, and the first
/// window's page in a 420×640 popover under it. A click on the item, or a reopen (Pilot's apps.web bind opens the running
/// app, which macOS sends as a reopen: ADR 0001, no key posted), shows or hides it. Right-click: Open as Window, Quit.
/// Open as Window puts the page back in its window, with a Dock icon, until that window closes. A headless run has no
/// menu-bar item and shows nothing; it keeps the state alone.
@MainActor final class Popover: NSObject, NSPopoverDelegate {
    static let size = NSSize(width: 420, height: 640)
    /// Posted on each show and hide, a transient close included (Sleep).
    static let changed = Notification.Name("PilotPopoverChanged")

    private let window: WebWindow
    private let popover = NSPopover()
    /// Nil in a headless run: nothing goes in Sven's menu bar.
    private let item: NSStatusItem?
    private(set) var isShown = false
    /// While the page sits in its window (Open as Window).
    private var inWindow = false

    init(window: WebWindow) {
        self.window = window
        item = headless ? nil : NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        let holder = NSViewController()
        holder.view = NSView(frame: NSRect(origin: .zero, size: Self.size))
        popover.contentViewController = holder
        popover.contentSize = Self.size
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        holdPage()
        guard let button = item?.button else { return }
        let icon = NSApp.applicationIconImage.copy() as? NSImage
        icon?.size = NSSize(width: 18, height: 18)
        button.image = icon
        button.toolTip = appName
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    /// The page fills the popover.
    private func holdPage() {
        let view = window.page.view, host = popover.contentViewController!.view
        view.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: host.topAnchor), view.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor), view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])
    }

    /// A reopen or a click: shown hides, hidden shows. In its window, the window comes forward instead.
    func toggle() {
        if inWindow { window.show(); NSApp.activate(); return }
        isShown ? hide() : show()
    }

    func show() {
        guard !isShown else { return }
        if let button = item?.button {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate()
            popover.contentViewController?.view.window?.makeKey()
        }
        changed(to: true)
    }

    func hide() {
        guard isShown else { return }
        changed(to: false)  // first, so the close it sets off finds it hidden
        popover.performClose(nil)
    }

    /// A transient popover closes itself on a click elsewhere.
    func popoverDidClose(_ note: Notification) {
        if isShown { changed(to: false) }
    }

    private func changed(to shown: Bool) {
        isShown = shown
        say("PILOT_POPOVER \(shown ? "shown" : "hidden")")
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    @objc private func clicked() {
        guard NSApp.currentEvent?.type == .rightMouseUp else { return toggle() }
        let menu = NSMenu()
        let open = NSMenuItem(title: "Open as Window", action: #selector(openAsWindow), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
        item?.menu = menu
        item?.button?.performClick(nil)  // the menu opens under the item, as a status item's menu does
        item?.menu = nil
    }

    /// The page in its window, with a Dock icon and the app's menus, until that window closes.
    @objc func openAsWindow() {
        hide()
        inWindow = true
        window.window.contentView = window.chrome.host(window.page.view)
        NSApp.setActivationPolicy(.regular)
        window.show()
        NSApp.activate()
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosed), name: NSWindow.willCloseNotification, object: window.window)
    }

    @objc private func windowClosed(_ note: Notification) {
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window.window)
        inWindow = false
        // On the next pass, once AppKit is done closing it.
        DispatchQueue.main.async { [self] in
            holdPage()
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
