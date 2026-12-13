import Foundation
import Testing
@testable import WebApps

/// A web app's page (spec pilot-web-apps T2–T4, lane A): an edit after it was made keeps its logins, and the window and
/// behaviour settings, checked on the template run headless. Live only (PILOT_LIVE=1: each runs the stamped app and loads
/// example.com). Each stamp is signed ad hoc under an account label of its own, so it has its own bundle id, defaults and
/// WebKit store, none of them another test's or Sven's, and each is deleted after.
@Suite("Web app page", .serialized, .enabled(if: ProcessInfo.processInfo.environment["PILOT_LIVE"] == "1"))
struct WebAppPageTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "pilot-webapp-page-\(UUID().uuidString)")
    let tag = String(UUID().uuidString.prefix(8)).lowercased()

    /// example.com stamped with `settings`, under this run's own label.
    func stamp(_ change: (inout WebAppSettings) -> Void = { _ in }) throws -> (app: InstalledWebApp, cleanUp: () -> Void) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var spec = try WebAppSpec(name: "Example", url: "https://example.com")
        spec.account = "lane-a-\(tag)"
        change(&spec.settings)
        let made = try WebAppStamper.stamp(spec, template: RebuildTests.newTemplate, into: folder, icon: nil, signingIdentity: "-")
        let library = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library")
        let left = WebAppStamperTests.webKitFolders(for: spec.bundleID) + [library.appending(path: "Preferences/\(spec.bundleID).plist")]
        return (try #require(WebAppDirectory.read(made)), {
            try? FileManager.default.removeItem(at: folder)
            _ = try? run("/usr/bin/defaults", ["delete", spec.bundleID])  // through cfprefsd, which would write its copy back
            left.forEach { try? FileManager.default.removeItem(at: $0) }
        })
    }

    func launch(_ app: InstalledWebApp, _ env: [String: String]) throws -> String {
        try run(app.location.appending(path: "Contents/MacOS/PilotWebApp").path, [], env: env.merging(["PILOT_HEADLESS": "1"]) { $1 }).output
    }

    @Test("T2: a name edit renames and stamps the app again, and a cookie set before it still reads")
    func editKeepsLogins() async throws {
        let (app, cleanUp) = try stamp()
        defer { cleanUp() }
        let set = try launch(app, ["PILOT_EVAL": "document.cookie = 'pilot_edit=\(tag); max-age=600'; document.cookie"])
        #expect(set.contains("pilot_edit=\(tag)"), "before: \(set)")
        let renamed = try WebAppEdit.set("name", "Renamed", in: app.spec)
        let back = try await WebAppEdit.save(app, as: renamed, running: RebuildTests.FakeApps(running: [], quits: true),
                                             template: RebuildTests.newTemplate, identity: { "-" })
        #expect(back.name == "Renamed" && back.bundleID == app.bundleID && back.location.lastPathComponent == "Renamed.app")
        #expect(!FileManager.default.fileExists(atPath: app.location.path), "no copy is left under the old name")
        let read = try launch(back, ["PILOT_EVAL": "document.cookie"])
        #expect(read.contains("pilot_edit=\(tag)"), "after: \(read)")
        #expect(throws: WebAppEdit.Refused.self) { try WebAppEdit.set("url", "https://example.org", in: back.spec) }
    }

    @Test("T2: a name edit that changes only its case renames the app's own file, never refused as another app's")
    func caseOnlyRename() async throws {
        let (app, cleanUp) = try stamp()
        defer { cleanUp() }
        let renamed = try WebAppEdit.set("name", "EXAMPLE", in: app.spec)
        let back = try await WebAppEdit.save(app, as: renamed, running: RebuildTests.FakeApps(running: [], quits: true),
                                             template: RebuildTests.newTemplate, identity: { "-" })
        #expect(back.name == "EXAMPLE" && back.bundleID == app.bundleID)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["EXAMPLE.app"])
    }

    @Test("T3: a phone-sized app opens 390x844, and its own window top beats Pilot's")
    func window() throws {
        let (app, cleanUp) = try stamp { $0.windowSize = "phone"; $0.windowTop = "strip"; $0.windowOnTop = true }
        defer { cleanUp() }
        let out = try launch(app, ["PILOT_EVAL": "1", "PILOT_WINDOW_TOP": "hover"])
        #expect(out.contains("PILOT_WINDOW 390x844 onTop=true"), "\(out)")
        #expect(out.contains("PILOT_WINDOW_TOP strip"), "\(out)")
    }

    @Test("T3: a dark frame leaves the page's own colour scheme as it was")
    func darkFrame() throws {
        let scheme = ["PILOT_EVAL": "matchMedia('(prefers-color-scheme: dark)').matches"]
        let (plain, cleanPlain) = try stamp()
        let light = try launch(plain, scheme)
        cleanPlain()
        let (dark, cleanDark) = try stamp { $0.windowDark = true }
        defer { cleanDark() }
        let framed = try launch(dark, scheme)
        #expect(framed.contains("dark=true"), "\(framed)")
        let result = { (out: String) in out.firstMatch(of: /PILOT_EVAL result=(\S+)/).map { String($0.1) } }
        #expect(result(light) != nil && result(light) == result(framed), "plain: \(light)\ndark frame: \(framed)")
    }

    @Test("T4: with Reopen the last page on, run 2 opens where run 1 left off")
    func reopenLastPage() throws {
        let (app, cleanUp) = try stamp { $0.reopenLastPage = true }
        defer { cleanUp() }
        let first = try launch(app, ["PILOT_EVAL": "history.pushState(null, '', '/about?run=\(tag)'); location.href"])
        #expect(first.contains("/about?run=\(tag)"), "run 1: \(first)")
        let second = try launch(app, ["PILOT_EVAL": "location.href"])
        #expect(second.contains("PILOT_EVAL result=Optional(https://example.com/about?run=\(tag))"), "run 2: \(second)")
    }

    @Test("T4: ⌘N opens a second window only while multiple windows are on, and a print operation is built")
    func windowsAndPrint() throws {
        let (one, cleanOne) = try stamp()
        #expect(try launch(one, ["PILOT_NEW_WINDOW": "1"]).contains("PILOT_WINDOWS 1"))
        cleanOne()
        let (app, cleanUp) = try stamp { $0.multipleWindows = true }
        defer { cleanUp() }
        let windows = try launch(app, ["PILOT_NEW_WINDOW": "1"])
        #expect(windows.contains("PILOT_WINDOWS 2"), "\(windows)")
        let printed = try launch(app, ["PILOT_PRINT": "1"])
        #expect(printed.contains("PILOT_PRINT ok"), "\(printed)")
    }
}
