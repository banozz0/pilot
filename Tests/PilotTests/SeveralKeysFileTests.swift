import Foundation
import Testing
@testable import Pilot
@testable import PilotCore

/// Several keys for one action (W16), on the file itself: opening it writes nothing until something is changed.
@Suite("Several keys: the file") @MainActor
struct SeveralKeysFileTests {
    @Test("Opening a file with a key for one app, a mouse button, a hold and a second key leaves its bytes and its date alone; a change writes it")
    func opening() throws {
        let menu = "apps.launcher", editor = "com.example.editor"
        let tables: [BindStore.Base: [String: Key]] = [.easy: [menu: Key("space"), "windows.close": Key("w")], .complex: [menu: Key("space")]]
        let actions = [menu, "windows.close", "apps.terminal"]
        var plain = BindStore(presets: tables, actions: actions)
        try plain.set("apps.terminal", to: Key("return"))
        plain.setMouse(Key("Mouse 4", hyper: false), to: menu)
        plain.setMouse(MouseKeys.hold(Key("Mouse 5", hyper: false)), to: "windows.close")
        try plain.set(Key("e"), in: editor, to: menu)
        var several = plain
        try several.add(menu, Key("l"))

        for (store, keys) in [(plain, [Key("space")]), (several, [Key("space"), Key("l")])] {
            let binds = Binds(), data = store.json(), then = Date(timeIntervalSince1970: 1_700_000_000)
            try FileManager.default.createDirectory(at: binds.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: binds.fileURL)
            try FileManager.default.setAttributes([.modificationDate: then], ofItemAtPath: binds.fileURL.path)
            binds.load(presets: tables, actions: actions)
            binds.load()
            #expect(try Data(contentsOf: binds.fileURL) == data)
            #expect(try FileManager.default.attributesOfItem(atPath: binds.fileURL.path)[.modificationDate] as? Date == then)
            #expect(binds.store.triggers(for: menu) == keys && binds.store.appBinds.map(\.app) == [editor] && binds.store.mouseBinds.count == 2)

            try binds.add(menu, Key("k"))
            #expect(try Data(contentsOf: binds.fileURL) != data)
        }
    }
}
