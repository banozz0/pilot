import Foundation
import Testing
@testable import PilotCore

/// An action Pilot no longer has (RetiredActions.removed: lazygit's) and what an older Pilot saved for it.
@Suite("Removed action")
struct RemovedActionTests {
    private func file(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "removed-\(UUID().uuidString).json")
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test("A saved key on a removed action goes as the file is read: no error, no refusal, no row anywhere, and its key is free")
    func binds() throws {
        func trigger(_ key: String) -> String { #"{"hyper": true, "key": "\#(key)", "modifiers": ["shift"]}"# }
        func row(_ key: String) -> String { #"{"action": "apps.lazygit", "custom": true, "trigger": \#(trigger(key))}"# }
        let json = """
        {"version": 3, "preset": "mine",
         "presets": [{"id": "mine", "name": "Mine", "base": "pilot", "binds": [\(row("J"))]}],
         "binds": [\(row("J"))],
         "apps": [{"app": "com.apple.finder", "action": "apps.lazygit", "custom": true, "trigger": \(trigger("K"))}],
         "mouse": [{"action": "apps.lazygit", "trigger": {"hyper": false, "key": "Mouse 4", "modifiers": []}}],
         "holds": [{"action": "apps.lazygit", "trigger": {"hyper": false, "key": "Mouse 5", "modifiers": []}}]}
        """
        var store = try BindStore(json: Data(json.utf8), presets: [.pilot: ["apps.terminal": Key("t")]], actions: ["apps.terminal", "notes.toggle"])
        #expect(store.preset.id == "mine" && store.refused.isEmpty && store.notice == nil)
        #expect(store.binds == [Key("t"): "apps.terminal"] && store.appBinds.isEmpty && store.mouseBinds.isEmpty)
        try store.set("notes.toggle", to: Key("j", .shift))
        #expect(store.binds[Key("j", .shift)] == "notes.toggle")
        #expect(!String(decoding: store.json(), as: UTF8.self).contains("lazygit"))
    }

    @Test("Its alias, favourite, picks and ring wedge go too, the ones beside them stay")
    func lists() throws {
        let aliases = try AliasesStore(url: file(#"[{"key": "action:apps.lazygit", "alias": "lg", "title": "lazygit"}, {"key": "action:notes.toggle", "alias": "n", "title": "Notes"}]"#)).load()
        #expect(aliases.all.map(\.alias) == ["n"])
        #expect(try FavouritesStore(url: file(#"["action:apps.lazygit", "action:notes.toggle"]"#)).load() == ["action:notes.toggle"])
        let picks = try FrecencyStore(url: file(#"{"action:apps.lazygit": ["2026-12-01T10:00:00Z"], "action:notes.toggle": ["2026-12-02T10:00:00Z"]}"#)).load().picks
        #expect(picks.keys.sorted() == ["action:notes.toggle"])
        let rings = try Rings(json: Data(#"{"version": 5, "rings": [{"id": "a", "name": "A", "slices": [{"action": "apps.lazygit"}, {"action": "notes.toggle"}]}]}"#.utf8))
        #expect(rings.rings.first?.slices.compactMap { $0?.action } == ["notes.toggle"])
    }
}
