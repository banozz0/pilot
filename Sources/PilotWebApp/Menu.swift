import AppKit
import WebKit
import WebApps

/// The menu bar, and its commands: each goes to the page in front (AppDelegate.current).
extension AppDelegate {
    func buildMenu() {
        let main = NSMenu()
        func sub(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let item = NSMenuItem(); let menu = NSMenu(title: title)
            items.forEach(menu.addItem); item.submenu = menu; main.addItem(item); return menu
        }
        func mi(_ t: String, _ a: Selector?, _ k: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k); i.keyEquivalentModifierMask = mods; return i
        }
        _ = sub(appName, [mi("Hide \(appName)", #selector(NSApplication.hide(_:)), "h"),
                       mi("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                       .separator(),
                       mi("Quit \(appName)", #selector(NSApplication.terminate(_:)), "q")])
        // New Window only while multiple windows are on (spec pilot-web-apps T4); every other app has one window.
        _ = sub("File", (settings.multipleWindows ? [mi("New Window", #selector(newWindow), "n")] : [])
                + [mi("Close Window", #selector(NSWindow.performClose(_:)), "w"), .separator(), mi("Print…", #selector(printPage), "p")])
        let find = FindInPage.menuItems.map { item in
            let action = switch item.step {
            case .next: #selector(findNext)
            case .previous: #selector(findPrevious)
            case .show, .close: #selector(showFind)
            }
            return mi(item.title, action, item.key, item.shift ? [.command, .shift] : .command)
        }
        _ = sub("Edit", [mi("Undo", Selector(("undo:")), "z"), mi("Redo", Selector(("redo:")), "z", [.command, .shift]),
                         .separator(),
                         mi("Cut", #selector(NSText.cut(_:)), "x"), mi("Copy", #selector(NSText.copy(_:)), "c"),
                         mi("Paste", #selector(NSText.paste(_:)), "v"), mi("Select All", #selector(NSText.selectAll(_:)), "a"),
                         .separator()] + find)
        _ = sub("View", [mi("Reload", #selector(reload), "r"),
                         mi("Back", #selector(goBack), "["), mi("Forward", #selector(goForward), "]"),
                         mi("Home", #selector(goHome), "h", [.command, .shift]),
                         .separator(),
                         mi("Copy Page URL", #selector(copyURL), "l"),
                         mi("Open in Browser", #selector(openInBrowser), "o", [.command, .shift]),
                         .separator(),
                         mi("Actual Size", #selector(zoomReset), "0"), mi("Zoom In", #selector(zoomIn), "="),
                         mi("Zoom Out", #selector(zoomOut), "-")])
        let win = sub("Window", [mi("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")])
        NSApp.mainMenu = main
        NSApp.windowsMenu = win
    }

    @objc func reload() { current?.webView.reload() }
    @objc func goBack() { current?.webView.goBack() }
    @objc func goForward() { current?.webView.goForward() }
    /// The page the app was made for (⇧⌘H).
    @objc func goHome() { current?.load(startURL) }
    @objc func printPage() {
        guard let page = current, let window = page.webView.window, let operation = page.printOperation() else { return }
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }
    @objc func zoomReset() { current?.webView.pageZoom = 1 }
    @objc func zoomIn() { current?.webView.pageZoom += 0.1 }
    @objc func zoomOut() { current?.webView.pageZoom -= 0.1 }
    @objc func copyURL() {
        guard let url = current?.webView.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }
    @objc func openInBrowser() { if let url = current?.webView.url { openExternally(url) } }

    // Find in page (card agent-bo-95422811): the bar does the work.
    @objc func showFind() { current?.findBar.toggle() }
    @objc func findNext() { current?.findBar.step(.next) }
    @objc func findPrevious() { current?.findBar.step(.previous) }
}
