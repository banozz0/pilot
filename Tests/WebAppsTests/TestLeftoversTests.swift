import Foundation
import Testing
@testable import WebApps

/// A stamped web app a test ran leaves its defaults in the account's own ~/Library/Preferences: cfprefsd writes there
/// whatever HOME or CFFIXED_USER_HOME say. The tests' cleanup removes them there too, and only a test's own ids.
@Suite("Test web apps' leftovers")
struct TestLeftoversTests {
    /// The account's own home, as getpwuid has it.
    static let accountHome = URL(filePath: String(cString: getpwuid(getuid())!.pointee.pw_dir), directoryHint: .isDirectory)

    @Test("A test web app's defaults leave the account's ~/Library/Preferences, whatever the run's home")
    func defaultsGo() throws {
        let id = "dev.banozz.pilot.webapp.example-com.leftovers-\(UUID().uuidString.prefix(8).lowercased())"
        let plist = Self.accountHome.appending(path: "Library/Preferences/\(id).plist").path(percentEncoded: false)
        _ = try run("/usr/bin/defaults", ["write", id, "probe", "1"])
        #expect(FileManager.default.fileExists(atPath: plist), "cfprefsd wrote it into the account's home")
        WebAppStamperTests.removeLeftovers(of: id)
        #expect(!FileManager.default.fileExists(atPath: plist), "\(plist) is left")
        try? FileManager.default.removeItem(atPath: plist)
    }

    @Test("Only a test's own ids are swept, never a real web app's")
    func onlyTestIDs() {
        #expect(WebAppStamperTests.isTestID("dev.banozz.pilot.webapp.example-com"))
        #expect(WebAppStamperTests.isTestID("dev.banozz.pilot.webapp.github-com.power-1f2e3d4c"))
        #expect(WebAppStamperTests.isTestID("dev.banozz.pilot.webapp.example-com.lane-a-1f2e3d4c"))
        #expect(!WebAppStamperTests.isTestID("dev.banozz.pilot.webapp.github-com"))
        #expect(!WebAppStamperTests.isTestID("dev.banozz.pilot.webapp.mail-google-com.work"))
        #expect(!WebAppStamperTests.isTestID("dev.banozz.pilot"))
    }
}
