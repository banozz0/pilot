import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// C8: Tiling's Always float apps are a switch per app, by bundle id; names from before move to their app's id once, and a
/// name no app answers to stays as a row of its own.
@MainActor
@Suite("Tiling float apps")
struct TilingFloatAppsTests {
    static let apps = [(name: "Finder", bundle: "com.apple.finder"), (name: "Ghostty", bundle: "com.mitchellh.ghostty"),
                       (name: "Zen", bundle: "app.zen-browser.zen")]
    static let block = PilotBlock(floatAppIds: ["app.zen-browser.zen", "com.example.gone"], floatApps: ["Old Name"])

    @Test("By name: an id this Mac lacks and a name from before C8 are rows too")
    func rows() {
        let rows = FloatApps.rows(apps: Self.apps, block: Self.block, query: "")
        #expect(rows.map(\.name) == ["Finder", "Ghostty", "Gone", "Old Name", "Zen"])
        #expect(rows.map(\.floats) == [false, false, true, true, true])
        #expect(rows[3].bundle == nil && rows[2].bundle == "com.example.gone")
    }

    @Test("Search matches the name or the bundle id, case ignored")
    func search() {
        #expect(FloatApps.rows(apps: Self.apps, block: Self.block, query: "GH").map(\.name) == ["Ghostty"])
        #expect(FloatApps.rows(apps: Self.apps, block: Self.block, query: "zen-browser").map(\.name) == ["Zen"])
        #expect(FloatApps.rows(apps: Self.apps, block: Self.block, query: "nothing like it").isEmpty)
    }

    @Test("A switch writes the app's bundle id, or for a name from before C8 drops that name")
    func set() {
        var block = Self.block
        let rows = FloatApps.rows(apps: Self.apps, block: block, query: "")
        let row = { (name: String) in rows.first { $0.name == name }! }
        FloatApps.set(row("Ghostty"), on: true, in: &block)
        FloatApps.set(row("Zen"), on: false, in: &block)
        FloatApps.set(row("Old Name"), on: false, in: &block)
        #expect(block.floatAppIds == ["com.example.gone", "com.mitchellh.ghostty"])
        #expect(block.floatApps.isEmpty)
        #expect(FloatApps.rows(apps: Self.apps, block: block, query: "").map(\.name) == ["Finder", "Ghostty", "Gone", "Zen"])
    }

    @Test("Saved float names move to bundle ids at the first launch and are saved; a name no app answers to is kept, never looked up again")
    func migratesAtLaunch() throws {
        let defaults = try #require(UserDefaults(suiteName: testSuite()))
        defaults.set(try JSONEncoder().encode(PilotBlock(floatApps: ["Finder", "Code", "Gone App"])), forKey: "pilotBlock")
        let store = PilotBlockStore(tiler: EngineObservers().tiler, defaults: defaults) { names in
            ["Finder": "com.apple.finder", "Code": "com.microsoft.VSCode"].filter { names.contains($0.key) }
        }
        #expect(store.block.floatAppIds == ["com.apple.finder", "com.microsoft.VSCode"])
        #expect(store.block.floatApps == ["Gone App"])
        let saved = try JSONDecoder().decode(PilotBlock.self, from: try #require(defaults.data(forKey: "pilotBlock")))
        #expect(saved == store.block)
        _ = PilotBlockStore(tiler: EngineObservers().tiler, defaults: defaults) { names in
            Issue.record("looked up \(names) again"); return [:]
        }
    }
}
