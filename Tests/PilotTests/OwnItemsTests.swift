import Foundation
import Testing
@testable import Pilot
@testable import PilotCore

/// Sven's rule for the user's own items (Q519, 2026-12-08; OwnItems): one made in Pilot's maker folder installs with no
/// Allow; one with a catalogue id, one made anywhere else, one landing on a removed one's data and a Pilot setting still ask.
@MainActor
@Suite("Own items")
struct OwnItemsTests {
    @Test("An extension made in the maker's folder installs unasked; a catalogue id, a folder elsewhere and a setting ask")
    func ownInstallsUnasked() async throws {
        let rig = try ExtensionToolingTests.Rig()
        defer { rig.clean() }
        try rig.offer(version: "1.0.0")
        let maker = try ExtensionMaker.folder()
        defer { try? FileManager.default.removeItem(at: maker) }
        func ext(_ args: String...) async -> ControlAnswer {
            await rig.verbs.answer(ControlRequest(verb: "ext", args: args, cwd: maker.path), peer: nil)
        }

        #expect(await ext("new", "mine").ok)
        let own = await ext("install", maker.appending(path: "mine").path)
        #expect(own.ok, "\(own.error?.message ?? "")")
        #expect(rig.asked.isEmpty && rig.installedIDs() == ["mine"], "\(rig.asked.map(\.title))")

        #expect(await ext("new", "cat").ok)
        #expect(await ext("install", maker.appending(path: "cat").path).error?.code == .denied, "the catalogue's id asks")
        #expect(rig.asked.map(\.title) == ["Install extension"])

        #expect(await rig.ask("ext", "new", "elsewhere").ok)
        #expect(await rig.ask("ext", "install", "elsewhere").error?.code == .denied, "made outside the maker's folder asks")
        #expect(rig.asked.count == 2)

        try FileManager.default.createDirectory(at: rig.tools.data.appending(path: "kept"), withIntermediateDirectories: true)
        #expect(await ext("new", "kept").ok)
        #expect(await ext("install", maker.appending(path: "kept").path).error?.code == .denied, "a removed one's data asks")
        #expect(rig.asked.count == 3)

        let settings = SettingsSchemaTests.Rig(allow: false)
        #expect(await settings.ask("set", "layerKey", "rightOption").error?.code == .denied)
        #expect(settings.asked == ["layerKey=rightOption"])
    }
}
