import AppKit
import Testing
@testable import WebApps

/// SPEC.md, Testing Decisions: stamp https://example.com into a temporary folder, check the bundle id in
/// Info.plist, codesign --verify, launch it, and read back a cookie after a relaunch. Needs the network.
@Suite("Web app stamper", .serialized)
struct WebAppStamperTests {
    /// The PilotWebApp binary SwiftPM built next to this test bundle.
    static let template = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appending(path: "PilotWebApp")
    final class Marker {}

    /// Live only: it launches the stamped app, and one run left a macOS SecurityAgent password prompt over Sven's screen
    /// (2026-10-05, lane 1); PILOT_LIVE=1 swift test --filter WebAppStamper runs it.
    @Test("A stamped example.com is signed, launches, and keeps a cookie across a relaunch",
          .enabled(if: ProcessInfo.processInfo.environment["PILOT_LIVE"] == "1"))
    func stampLaunchRelaunch() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pilot-webapp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let spec = try WebAppSpec(name: "Example", url: "https://example.com")
        defer {
            try? FileManager.default.removeItem(at: folder)
            Self.removeLeftovers(of: spec.bundleID)
        }

        let app = try WebAppStamper.stamp(spec, template: Self.template, into: folder,
                                          icon: nil, signingIdentity: SigningIdentity.resolve())

        #expect(app.lastPathComponent == "Example.app")
        let plist = try #require(NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist")))
        #expect(plist["CFBundleIdentifier"] as? String == "dev.banozz.pilot.webapp.example-com")
        #expect(try run("/usr/bin/codesign", ["--verify", "--strict", app.path]).status == 0)

        let binary = app.appending(path: "Contents/MacOS/PilotWebApp").path
        let set = try run(binary, [], env: [
            "PILOT_HEADLESS": "1",
            "PILOT_EVAL": "document.cookie = 'pilot_probe=42; max-age=86400'; document.cookie",
        ])
        #expect(set.output.contains("PILOT_EVAL result=Optional(pilot_probe=42)"), "first run: \(set.output)")
        // The site's own store, not WebKit's default one: the stamped data store id was read.
        let store = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/WebKit/\(spec.bundleID)/WebsiteDataStore/\(spec.dataStoreID.uuidString)")
        #expect(FileManager.default.fileExists(atPath: store.path), "no store at \(store.path)")
        let read = try run(binary, [], env: ["PILOT_HEADLESS": "1", "PILOT_EVAL": "document.cookie"])
        #expect(read.output.contains("pilot_probe=42"), "relaunch: \(read.output)")

        // example.com's one link goes to iana.org, another site, so it leaves for the browser.
        let click = try run(binary, [], env: ["PILOT_HEADLESS": "1",
                                                   "PILOT_EVAL": "document.querySelector('a').click(); 'clicked'"])
        #expect(click.output.contains("PILOT_EXTERNAL https://iana.org/"), "link: \(click.output)")
    }

    @Test("A stamp replaces an earlier web app of its name, and refuses and keeps any other app there")
    func stampKeepsOtherApps() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pilot-webapp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let spec = try WebAppSpec(name: "Example", url: "https://example.com")
        // Any Mach-O as the template and an ad hoc signature: no Keychain, nothing launched.
        func stamp() throws -> URL { try WebAppStamper.stamp(spec, template: URL(filePath: "/usr/bin/true"), into: folder, icon: nil, signingIdentity: "-") }
        let app = try stamp()
        #expect(try stamp() == app && WebAppDirectory.read(app)?.bundleID == spec.bundleID, "an earlier web app is replaced")

        try FileManager.default.removeItem(at: app)
        try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
        let other = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.example.desktop"], format: .xml, options: 0)
        try other.write(to: app.appending(path: "Contents/Info.plist"))
        #expect(throws: WebAppError.self) { try stamp() }
        #expect(try Data(contentsOf: app.appending(path: "Contents/Info.plist")) == other, "the other app is kept as it was")
    }

    @Test("Install fetches the site's own icon (live, x.com)",
          .enabled(if: ProcessInfo.processInfo.environment["PILOT_LIVE"] == "1"))
    func installFetchesIcon() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pilot-webapp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = try await WebAppStamper.install(try WebAppSpec(name: "X", url: "https://x.com"),
                                                  template: Self.template, into: folder)
        let icon = try #require(NSImage(contentsOf: app.appending(path: "Contents/Resources/AppIcon.icns")))
        #expect(icon.representations.contains { $0.pixelsWide == 1024 })
        #expect(try run("/usr/bin/codesign", ["--verify", "--strict", app.path]).status == 0)
    }

    /// Everything a stamped test web app leaves in ~/Library once it ran: its defaults (through cfprefsd, which would
    /// write its copy back, then the file), its WebKit store, HTTP storage, caches and saved state. In the run's home and
    /// in the account's own: cfprefsd writes defaults there whatever HOME or CFFIXED_USER_HOME say. Only a test's own
    /// ids (`isTestID`); any other is left alone.
    static func removeLeftovers(of bundleID: String) {
        guard isTestID(bundleID) else { Issue.record("\(bundleID) is not a test web app's; left alone"); return }
        _ = try? run("/usr/bin/defaults", ["delete", bundleID])
        let account = URL(filePath: String(cString: getpwuid(getuid())!.pointee.pw_dir), directoryHint: .isDirectory)
        for home in [FileManager.default.homeDirectoryForCurrentUser, account] {
            let library = home.appending(path: "Library")
            ["Preferences/\(bundleID).plist", "WebKit/\(bundleID)", "HTTPStorages/\(bundleID)",
             "HTTPStorages/\(bundleID).binarycookies", "Caches/\(bundleID)", "Saved Application State/\(bundleID).savedState"]
                .forEach { try? FileManager.default.removeItem(at: library.appending(path: $0)) }
        }
    }

    /// A test web app's bundle id: an example, .invalid or loopback site, or an account a run tagged with eight hex
    /// characters (`lane-a-1f2e3d4c`). Never a site someone stamps for real without one (github.com, x.com).
    static func isTestID(_ id: String) -> Bool {
        let prefix = "dev.banozz.pilot.webapp."
        guard id.hasPrefix(prefix) else { return false }
        let parts = id.dropFirst(prefix.count).split(separator: ".", maxSplits: 1).map(String.init)
        guard let host = parts.first else { return false }
        if host.hasPrefix("example-") || host.hasSuffix("-example") || host.hasSuffix("-invalid") || host == "127-0-0-1" { return true }
        return parts.count == 2 && parts[1].wholeMatch(of: /[a-z]+(-[a-z]+)*-[0-9a-f]{8}/) != nil
    }
}
