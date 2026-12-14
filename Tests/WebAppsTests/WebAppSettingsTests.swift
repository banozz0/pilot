import Foundation
import Testing
@testable import WebApps

/// A web app's own settings (spec pilot-web-apps T1): stamped into Info.plist, read back by Rebuild, and an account that
/// gives the copy a bundle id, and so logins, of its own while every existing app keeps its id.
@Suite("Web app settings")
struct WebAppSettingsTests {
    @Test("An app stamped before settings reads every default; a stamp writes them all")
    func defaults() throws {
        let spec = try WebAppSpec(name: "Example", url: "https://example.com")
        #expect(WebAppSettings(infoPlist: [:]) == WebAppSettings())
        let stamped = try #require(spec.infoPlist(hasIcon: false)[WebAppKey.settings] as? [String: Any])
        #expect(Set(stamped.keys) == Set(WebAppSettings.keys))
    }

    @Test("Settings and account survive the Info.plist round trip Rebuild takes, and a bad value reads as its default")
    func roundTrip() throws {
        var spec = try WebAppSpec(name: "Gmail", url: "https://mail.google.com")
        spec.account = "Work"
        spec.settings.mode = "popover"
        spec.settings.sleepAfter = 0
        spec.settings.extensions = ["dark-reader"]
        let back = try #require(WebAppSpec(infoPlist: spec.infoPlist(hasIcon: false)))
        #expect(back == spec)
        let odd = WebAppSettings(infoPlist: [WebAppKey.settings: ["mode": 3, "window.onTop": true]])
        #expect(odd.mode == "window" && odd.windowOnTop)
    }

    @Test("No account keeps the bundle id every app had; an account gives its own id and data store")
    func account() throws {
        var spec = try WebAppSpec(name: "Gmail", url: "https://mail.google.com")
        #expect(spec.bundleID == "dev.banozz.pilot.webapp.mail-google-com")
        let first = spec.dataStoreID
        spec.account = "Work Mail"
        #expect(spec.bundleID == "dev.banozz.pilot.webapp.mail-google-com.work-mail")
        #expect(spec.dataStoreID != first)
        spec.account = "仕事"
        #expect(spec.bundleID.hasPrefix("dev.banozz.pilot.webapp.mail-google-com.") && spec.bundleID.count > "dev.banozz.pilot.webapp.mail-google-com.".count)
    }
}
