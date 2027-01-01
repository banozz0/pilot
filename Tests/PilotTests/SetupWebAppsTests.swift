import Foundation
@testable import Pilot
import PilotCore
import Testing
@testable import WebApps

/// The web apps a setup brings are made outside what "Put it back" covers, so they never change what one here has.
@Suite("Web apps from another Mac's setup") struct SetupWebAppsTests {
    private func app(_ more: [String: JSONValue] = [:]) -> JSONValue {
        .object(["name": .string("Mail"), "url": .string("https://mail.example")].merging(more) { $1 })
    }
    private func made(_ apps: [JSONValue], here: [InstalledWebApp] = [], taken: Set<String> = []) -> [WebAppSpec] {
        SetupChange.webAppsToMake(["webApps": .array(apps)], here: here) { taken.contains($0) }
    }
    private func installed() throws -> InstalledWebApp {
        let spec = try WebAppSpec(name: "Mail", url: "https://mail.example")
        return InstalledWebApp(spec: spec, bundleID: spec.bundleID, location: URL(filePath: "/nowhere/Mail.app"))
    }

    /// Whatever the file says: nothing of its own comes with it, even where pilot-setup would let it through.
    @Test func oneComesWithItsNameAddressAndAccountAlone() throws {
        let one = try #require(made([app(["account": .string("Work"), "externalBrowser": .string("com.apple.Safari"), "sameSiteHosts": .array([.string("other.example")]),
                                          "settings": .object(["window.size": .string("phone"), "css": .string("a{}"), "js": .string("theirs()"), "sleep.after": .number(1e300)])])]).first)
        var bare = try WebAppSpec(name: "Mail", url: "https://mail.example")
        bare.account = "Work"
        #expect(one == bare)
    }

    @Test func twoAccountsComeAndOneNameIsNeverTwo() throws {
        #expect(made([app(), app(["name": .string("Mail Work"), "account": .string("Work")])]).count == 2)
        #expect(made([app(), app(["account": .string("Work")])]).count == 1)
        #expect(made([app()], taken: ["Mail.app"]).isEmpty)
    }

    @Test func oneThatIsHereIsLeft() throws {
        #expect(made([app(["settings": .object(["js": .string("theirs()")])])], here: [try installed()]).isEmpty)
    }
}
