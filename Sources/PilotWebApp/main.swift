// The web-app template: one binary, stamped per site by the WebApps module; the site lives in Info.plist
// (WebAppKey). Test-only env, honoured only with PILOT_HEADLESS=1 (no window, no Dock icon): PILOT_EVAL runs
// JavaScript after the page loads, prints the result and the page's share of the window and quits a second later, once no
// popup is open (each prints as PILOT_POPUP, and PILOT_POPUP_DONE when it closes itself back on the site);
// PILOT_DOWNLOADS puts downloads in that folder instead of ~/Downloads; PILOT_FIND searches the page for its text as the
// find bar does, prints the bar's label and quits; the Dock badge prints as PILOT_BADGE; PILOT_WINDOW_TOP picks the window
// top (a WindowTop raw value, else Standard), so a run never reads Sven's setting, and Slim strip's page colour prints as
// PILOT_PAGE_COLOUR; PILOT_SETTINGS=1 prints the app's settings (WebAppSettings) as PILOT_SETTINGS and quits. A headless
// run never asks macOS
// or anyone about notifications: a request is answered as Sven's Don't Allow, which that app's defaults keep (fine on a
// throwaway stamp only).
import AppKit
import WebApps

let info = Bundle.main.infoDictionary ?? [:]
let env = ProcessInfo.processInfo.environment
let appName = info["CFBundleName"] as? String ?? "Web App"
let startURL: URL = {
    guard let url = (info[WebAppKey.url] as? String).flatMap(URL.init(string:)) else {
        FileHandle.standardError.write(Data("PilotWebApp: no \(WebAppKey.url) in Info.plist; Pilot stamps it per site\n".utf8))
        exit(1)
    }
    return url
}()
let stampedSite = SameSite(siteURL: startURL, extraHosts: info[WebAppKey.sameSiteHosts] as? [String] ?? [])
let sameSite = SameSite.forWebApp(siteURL: startURL, extraHosts: info[WebAppKey.sameSiteHosts] as? [String] ?? [])
let headless = env["PILOT_HEADLESS"] == "1"
/// The app's own settings, stamped into its Info.plist (spec pilot-web-apps).
let settings = WebAppSettings(infoPlist: info)
let downloadsFolder = headless ? env["PILOT_DOWNLOADS"].map { URL(fileURLWithPath: $0) } ?? Downloads.folder : Downloads.folder

@MainActor func openExternally(_ url: URL) {
    let ws = NSWorkspace.shared
    let browser = (info[WebAppKey.externalBrowser] as? String).flatMap(ws.urlForApplication(withBundleIdentifier:))
    if headless {  // test runs never touch Sven's browser
        print("PILOT_EXTERNAL \(url) -> \(browser?.path ?? "default browser")"); fflush(stdout); return
    }
    if let app = browser {
        ws.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    } else {
        ws.open(url)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(headless ? .prohibited : Modes.activationPolicy)
app.run()
