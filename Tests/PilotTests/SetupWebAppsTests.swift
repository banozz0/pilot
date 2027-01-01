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
    private func made(_ apps: [JSONValue], here: [InstalledWebApp] = [], taken: Set<String> = []) -> [(spec: WebAppSpec, there: InstalledWebApp?)] {
        SetupChange.webAppsToMake(["webApps": .array(apps)], here: here) { taken.contains($0) }
    }
    private func installed(_ change: (inout WebAppSpec) -> Void) throws -> InstalledWebApp {
        var spec = try WebAppSpec(name: "Mail", url: "https://mail.example")
        change(&spec)
        return InstalledWebApp(spec: spec, bundleID: spec.bundleID, location: URL(filePath: "/nowhere/Mail.app"))
    }

    @Test func oneWithItsCodeOffKeepsItsWindow() throws {
        let one = try #require(made([app(["account": .string("Work"), "settings": .object(["window.size": .string("phone"), "css": .string("a{}")])])]).first)
        #expect(one.there == nil && one.spec.account == "Work" && one.spec.settings.windowSize == "phone" && one.spec.settings.css == "a{}" && one.spec.settings.js.isEmpty)
    }

    @Test func twoAccountsComeAndOneNameIsNeverTwo() throws {
        #expect(made([app(), app(["name": .string("Mail Work"), "account": .string("Work")])]).count == 2)
        #expect(made([app(), app(["account": .string("Work")])]).count == 1)
        #expect(made([app()], taken: ["Mail.app"]).isEmpty)
    }

    @Test func whatOneHereHasStays() throws {
        let whole = app(["sameSiteHosts": .array([.string("other.example")]), "settings": .object(["js": .string("theirs()"), "window.size": .string("phone")])])
        let mine = try installed { $0.settings.js = "mine()"; $0.sameSiteHosts = ["mine.example"]; $0.settings.windowSize = "tablet" }
        #expect(made([whole], here: [mine]).isEmpty)
        let bare = try installed { $0.settings.windowSize = "tablet" }
        let one = try #require(made([whole], here: [bare]).first)
        #expect(one.there == bare && one.spec.settings.js == "theirs()" && one.spec.sameSiteHosts == ["other.example"] && one.spec.settings.windowSize == "tablet")
        // The plain one that comes first changes nothing here.
        #expect(made([app(["settings": .object(["window.size": .string("phone")])])], here: [mine]).isEmpty)
    }
}
