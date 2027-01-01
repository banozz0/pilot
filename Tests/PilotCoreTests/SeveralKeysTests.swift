import Foundation
import Testing
@testable import PilotCore

/// Several keys for one action (W16): a second key is a row in binds.json's `apps` list under `preset:<id>`, which every
/// Pilot since 1.0 keeps and none before this one runs, so going back to an older Pilot and forward again loses no key.
@Suite("Several keys for one action")
struct SeveralKeysTests {
    static let tables: [BindStore.Base: [String: Key]] = [
        .easy: ["apps.launcher": Key("space"), "windows.close": Key("w"), "apps.browser": Key("b")],
        .complex: ["apps.launcher": Key("space"), "windows.close": Key("w"), "apps.browser": Key("b"), "apps.terminal": Key("t")],
        .empty: ["apps.launcher": Key("space")],
    ]
    static let actions = ["apps.launcher", "windows.close", "apps.browser", "apps.terminal"]
    static let shell = "drive.shell:echo hi"

    /// An `apps` row as the file has it.
    static func row(_ app: String, _ action: String, _ key: String, off: Bool = false) -> [String: Any] {
        var row: [String: Any] = ["app": app, "action": action, "custom": true]
        row["trigger"] = ["hyper": true, "key": key, "modifiers": [String]()] as [String: Any]
        if off { row["disabled"] = true }
        return row
    }

    /// A made-up file: an own key, a mouse button, a hold and a key for one app, with `rows` beside that app's.
    static func file(_ rows: [[String: Any]], edit: (inout BindStore) throws -> Void = { _ in }) throws -> Data {
        var store = BindStore(presets: tables, actions: actions)
        try store.set("apps.terminal", to: Key("return"))
        store.setMouse(Key("Mouse 4", hyper: false), to: "apps.launcher")
        store.setMouse(MouseKeys.hold(Key("Mouse 5", hyper: false)), to: "windows.close")
        try store.set(Key("e"), in: "com.example.editor", to: "apps.browser")
        try edit(&store)
        var json = try #require(try JSONSerialization.jsonObject(with: store.json()) as? [String: Any])
        json["apps"] = try #require(json["apps"] as? [[String: Any]]) + rows
        return try JSONSerialization.data(withJSONObject: json)
    }

    static func open(_ data: Data) throws -> BindStore { try BindStore(json: data, presets: tables, actions: actions) }

    /// The file's `apps` rows, as "app action key".
    static func rows(_ store: BindStore) throws -> [String] {
        let json = try #require(try JSONSerialization.jsonObject(with: store.json()) as? [String: Any])
        return try #require(json["apps"] as? [[String: Any]]).map { row in
            let trigger = try #require(row["trigger"] as? [String: Any])
            return "\(row["app"] ?? "") \(row["action"] ?? "") \(trigger["key"] ?? "")"
        }
    }

    // MARK: reading

    @Test("Both keys run the action, the first stays its key, and the row is no app's bind")
    func bothRun() throws {
        let store = try Self.open(Self.file([Self.row("preset:easy", "apps.launcher", "L")]))
        #expect(store.action(for: Key("space")) == "apps.launcher" && store.action(for: Key("l")) == "apps.launcher")
        #expect(store.trigger(for: "apps.launcher") == Key("space"))
        #expect(store.appBinds.map(\.app) == ["com.example.editor"])
        #expect(store.mouseBinds.count == 2 && store.refused.isEmpty)
    }

    @Test("A key another action holds stays in the file, runs what holds it and says so")
    func taken() throws {
        let store = try Self.open(Self.file([Self.row("preset:easy", "apps.launcher", "L")]) { try $0.set("apps.terminal", to: Key("l")) })
        #expect(store.action(for: Key("l")) == "apps.terminal" && store.action(for: Key("space")) == "apps.launcher")
        #expect(store.refused == [BindStore.Refusal(action: "apps.launcher", trigger: Key("l"), takenBy: "apps.terminal")])
        #expect(try Self.rows(store).contains("preset:easy apps.launcher L"))
    }

    @Test("A key goes with its preset: nothing in another one, kept for one the file has no row for, and gone with a preset that is gone")
    func byPreset() throws {
        var store = try Self.open(Self.file([Self.row("preset:easy", "apps.launcher", "L"), Self.row("preset:complex", "apps.browser", "J"),
                                             Self.row("preset:gone", "apps.browser", "K")]))
        #expect(store.action(for: Key("j")) == nil && store.action(for: Key("k")) == nil)
        #expect(try Self.rows(store) == ["com.example.editor apps.browser E", "preset:complex apps.browser J", "preset:easy apps.launcher L"])
        store.use(.complex)
        #expect(store.action(for: Key("j")) == "apps.browser" && store.action(for: Key("b")) == "apps.browser" && store.action(for: Key("l")) == nil)
    }

    @Test("A key switched off in a setup from another Mac holds its key, and its action is off until it is turned on")
    func off() throws {
        var store = try Self.open(Self.file([Self.row("preset:easy", Self.shell, "L", off: true)]))
        #expect(store.action(for: Key("l")) == Self.shell && store.isDisabled(Self.shell))
        #expect(store.switchedOff == [Self.shell])
        store.enable(Self.shell)
        #expect(!store.isDisabled(Self.shell) && !String(decoding: store.json(), as: UTF8.self).contains("disabled"))
    }

    @Test("A file with a second key, without one, or with one on a preset that is not on reads back byte for byte: opening it writes nothing")
    func bytes() throws {
        for rows in [[], [Self.row("preset:easy", "apps.launcher", "L")], [Self.row("preset:complex", "apps.launcher", "L")]] {
            let saved = try Self.open(Self.file(rows)).json()
            #expect(try Self.open(saved).json() == saved)
            #expect(try Self.open(saved) == Self.open(Self.file(rows)))
        }
        // No list of its own and no other version: what an older Pilot reads is what it read before.
        let json = try #require(try JSONSerialization.jsonObject(with: Self.open(Self.file([Self.row("preset:easy", "apps.launcher", "L")])).json()) as? [String: Any])
        #expect(Set(json.keys) == ["version", "preset", "presets", "binds", "apps", "mouse", "holds"] && json["version"] as? Int == 3)
    }

    // MARK: changing

    @Test("Adding keeps the keys it has; taking the first away makes the next one first, so an older Pilot runs it")
    func addAndRemove() throws {
        var store = BindStore(presets: Self.tables, actions: Self.actions)
        try store.add("apps.launcher", Key("l"))
        try store.add("apps.launcher", Key("k"))
        #expect(store.triggers(for: "apps.launcher") == [Key("space"), Key("k"), Key("l")])
        #expect(!store.isCustom("apps.launcher") && store.isChanged("apps.launcher"))
        #expect(throws: BindStore.BindError.triggerTaken(Key("w"), by: "windows.close")) { try store.add("apps.launcher", Key("w")) }
        let space = store.remove(Key("space"), of: "apps.launcher")
        #expect(space)
        #expect(store.triggers(for: "apps.launcher") == [Key("k"), Key("l")])
        #expect(store.isCustom("apps.launcher") && store.action(for: Key("space")) == nil)
        let once = store.remove(Key("l"), of: "apps.launcher"), twice = store.remove(Key("l"), of: "apps.launcher")
        #expect(once && !twice)
        #expect(try Self.rows(store).isEmpty && store.triggers(for: "apps.launcher") == [Key("k")])
        // With no key at all, the added one is its first.
        let last = store.remove(Key("k"), of: "apps.launcher")
        #expect(last && store.trigger(for: "apps.launcher") == nil)
        try store.add("apps.launcher", Key("j"))
        #expect(try Self.rows(store).isEmpty && store.trigger(for: "apps.launcher") == Key("j"))
    }

    @Test("A move takes one key along: the first, or the one said, and never the others")
    func move() throws {
        var store = BindStore(presets: Self.tables, actions: Self.actions)
        try store.add("apps.launcher", Key("l"))
        try store.set("apps.launcher", to: Key("p"))
        #expect(store.triggers(for: "apps.launcher") == [Key("p"), Key("l")] && store.action(for: Key("space")) == nil)
        try store.set("apps.launcher", to: Key("m"), from: "apps.launcher", on: Key("l"))
        #expect(store.triggers(for: "apps.launcher") == [Key("p"), Key("m")] && store.action(for: Key("l")) == nil)
        // Onto its own other key: one key, said once.
        try store.set("apps.launcher", to: Key("m"))
        #expect(store.triggers(for: "apps.launcher") == [Key("m")])
        #expect(try Self.rows(store).isEmpty)
        // No key at all.
        try store.add("apps.launcher", Key("l"))
        try store.set("apps.launcher", to: nil)
        #expect(store.triggers(for: "apps.launcher").isEmpty && store.action(for: Key("l")) == nil)
    }

    @Test("Replace takes the one key asked for: the action that had it keeps its others")
    func replace() throws {
        var store = BindStore(presets: Self.tables, actions: Self.actions)
        try store.add("apps.launcher", Key("l"))
        let had = store.replace("windows.close", with: Key("l"))
        #expect(had == "apps.launcher")
        #expect(store.triggers(for: "apps.launcher") == [Key("space")] && store.triggers(for: "windows.close") == [Key("l")])
        try store.add("windows.close", Key("k"))
        let hadNext = try store.add("apps.browser", Key("l"), replacing: true)
        #expect(hadNext == "windows.close")
        #expect(store.triggers(for: "windows.close") == [Key("k")] && store.triggers(for: "apps.browser") == [Key("b"), Key("l")])
        // The editor gave a key another action: the one it ran keeps its others.
        try store.set("apps.terminal", to: Key("l"), from: "apps.browser", on: Key("l"))
        #expect(store.triggers(for: "apps.browser") == [Key("b")] && store.triggers(for: "apps.terminal") == [Key("l")])
    }

    @Test("Reset puts the preset's key back and takes the action's others; Reset all takes every one in this preset")
    func reset() throws {
        var store = BindStore(presets: Self.tables, actions: Self.actions)
        try store.add("apps.launcher", Key("l"))
        try store.add("apps.browser", Key("j"))
        try store.reset("apps.launcher")
        #expect(store.triggers(for: "apps.launcher") == [Key("space")] && store.triggers(for: "apps.browser").count == 2)
        store.use(.complex)
        try store.add("apps.terminal", Key("j"))
        store.resetAll()
        #expect(store == { var s = $0; s.use(.complex); return s }(try Self.open(store.json())))
        store.use(.easy)
        #expect(store.triggers(for: "apps.browser") == [Key("b"), Key("j")])
    }

    @Test("A copy of a preset has its keys, a deleted one takes them along, and an import brings them")
    func presets() throws {
        var store = BindStore(presets: Self.tables, actions: Self.actions)
        try store.add("apps.launcher", Key("l"))
        let copy = store.addPreset(named: "Mine", copying: true)
        #expect(store.triggers(for: "apps.launcher") == [Key("space"), Key("l")])
        var other = BindStore(presets: Self.tables, actions: Self.actions)
        try other.importPreset(store.json(), name: "file")
        #expect(other.triggers(for: "apps.launcher") == [Key("space"), Key("l")])
        store.deletePreset(copy)
        #expect(try Self.rows(store) == ["preset:easy apps.launcher L"])
    }

    @Test("Import counts a second key as a bind, leaves one set by hand here alone, and a command on it arrives off")
    func importing() throws {
        var file = BindStore(presets: Self.tables, actions: Self.actions), here = file
        try file.add("apps.launcher", Key("l"))
        try file.add("apps.launcher", Key("k"))
        try file.set(Self.shell, to: Key("e"))
        try file.add(Self.shell, Key("r"))
        try here.set("apps.terminal", to: Key("k"))
        let plan = try here.plan(importing: file.json())
        #expect(plan.apps.isEmpty && plan.keys.map(\.trigger) == [Key("l"), Key("r")])
        #expect(plan.clashes == [BindStore.Refusal(action: "apps.launcher", trigger: Key("k"), takenBy: "apps.terminal")])
        #expect(plan.summary(name: "f").hasPrefix("f: 3 new binds, 0 changed, 1 clash"))
        here.apply(plan)
        #expect(here.triggers(for: "apps.launcher") == [Key("space"), Key("l")] && here.triggers(for: Self.shell) == [Key("e"), Key("r")])
        #expect(here.isDisabled(Self.shell))
        #expect(try Self.open(here.json()).isDisabled(Self.shell))
        #expect(try here.plan(importing: file.json()).keys.isEmpty)
    }

    @Test("Import of several keys for an action that has none that works here keeps every one of them")
    func importingWithoutFirst() throws {
        var file = BindStore(presets: Self.tables, actions: Self.actions)
        for key in ["j", "k", "l"] { try file.add(Self.shell, Key(key)) }
        try file.add("windows.close", Key("x"))
        try file.add("windows.close", Key("y"))
        // The file's first key for the shell command is taken here, and so is Close window's own.
        var here = BindStore(presets: Self.tables, actions: Self.actions)
        try here.set("apps.terminal", to: Key("j"))
        here.replace("apps.browser", with: Key("w"))
        let plan = try here.plan(importing: file.json())
        #expect(plan.keys.count == 4)
        here.apply(plan)
        #expect(here.triggers(for: Self.shell) == [Key("k"), Key("l")] && here.isDisabled(Self.shell))
        #expect(here.triggers(for: "windows.close") == [Key("x"), Key("y")] && here.trigger(for: "apps.terminal") == Key("j"))
        let back = try Self.open(here.json())
        #expect(back.triggers(for: Self.shell).count == 2 && back.triggers(for: "windows.close").count == 2)
    }

    @Test("Import that brings another first key keeps this Mac's first one where the file has it too, and does not count it as new")
    func importingOverFirst() throws {
        var file = BindStore(presets: Self.tables, actions: Self.actions)
        try file.set("apps.launcher", to: Key("f"))
        try file.add("apps.launcher", Key("space"))
        try file.set("apps.terminal", to: Key("g"))
        try file.add("apps.terminal", Key("h"))
        for byHand in [false, true] {
            var here = BindStore(presets: Self.tables, actions: Self.actions)
            if byHand { try here.set("apps.terminal", to: Key("h")) }
            let plan = try here.plan(importing: file.json())
            #expect(plan.summary(name: "f") == (byHand ? "f: 1 new bind, 1 changed, 0 clashes." : "f: 3 new binds, 0 changed, 0 clashes."))
            here.apply(plan)
            #expect(here.triggers(for: "apps.launcher") == [Key("f"), Key("space")] && here.triggers(for: "apps.terminal") == [Key("g"), Key("h")])
        }
    }

    @Test("Replace by the editor takes both keys of an app bound by hand, and the app stays listed")
    func replacingBothKeys() throws {
        let app = "apps.open:com.example.notes"
        for moves in [false, true] {
            var store = BindStore(presets: Self.tables, actions: Self.actions)
            try store.add(app, Key("j"))
            try store.add(app, Key("l"))
            if moves { store.replace("apps.terminal", with: Key("j"), from: app, on: Key("l")) } else { try store.add("apps.terminal", Key("j"), from: app, on: Key("l"), replacing: true) }
            #expect(store.triggers(for: app).isEmpty && store.actions.contains(app) && store.triggers(for: "apps.terminal") == [Key("j")])
        }
    }

    @Test("Reset's tooltip says what becomes of the keys: the preset's comes back, added ones go, and one the preset has none for loses its own")
    func resetTip() throws {
        var store = BindStore(presets: Self.tables, actions: Self.actions)
        try store.set("windows.close", to: Key("x"))
        #expect(BindsPage.resetTip(store: store, action: "windows.close") == "Brings back the key from Easy.")
        try store.add("windows.close", Key("y"))
        #expect(BindsPage.resetTip(store: store, action: "windows.close") == "Brings back the key from Easy. The keys you added go away.")
        try store.set("apps.terminal", to: Key("j"))
        #expect(BindsPage.resetTip(store: store, action: "apps.terminal") == "Easy has no key for it, so its key goes away.")
        try store.add("apps.terminal", Key("k"))
        #expect(BindsPage.resetTip(store: store, action: "apps.terminal") == "Easy has no key for it, so its keys go away.")
    }

    @Test("A key switched off stays off when it moves, and when its action's other key goes")
    func offStays() throws {
        var store = try Self.open(Self.file([Self.row("preset:easy", Self.shell, "L", off: true), Self.row("preset:easy", Self.shell, "K", off: true)]))
        try store.set(Self.shell, to: Key("j"), from: Self.shell, on: Key("l"))
        #expect(store.isDisabled(Self.shell))
        store.remove(Key("k"), of: Self.shell)
        #expect(store.triggers(for: Self.shell) == [Key("j")] && store.isDisabled(Self.shell))
        #expect(try Self.open(store.json()).isDisabled(Self.shell))
    }

    @Test("The log names the key a move freed: the one that moved, not the action's first")
    func freedKey() throws {
        var store = BindStore(presets: Self.tables, actions: Self.actions)
        try store.add("apps.launcher", Key("l"))
        let had = store.triggers(for: "apps.launcher")
        try store.set("apps.launcher", to: Key("m"), from: "apps.launcher", on: Key("l"))
        #expect(had == [Key("space"), Key("l")])
        #expect(BindsPage.freed(store: store, action: "apps.launcher", on: Key("m"), had: had) == Key("l"))
        try store.set("apps.launcher", to: nil)
        #expect(BindsPage.freed(store: store, action: "apps.launcher", on: nil, had: had) == nil)
    }

    @Test("A key set by hand is told from the preset's own, whichever is the action's first")
    func byHand() throws {
        var store = BindStore(presets: Self.tables, actions: Self.actions)
        try store.add("apps.launcher", Key("l"))
        #expect(!store.isByHand(Key("space")) && store.isByHand(Key("l")) && !store.isByHand(Key("z")))
        // Space given away: the added key is its first then, and still set by hand.
        store.replace("apps.terminal", with: Key("space"))
        #expect(store.trigger(for: "apps.launcher") == Key("l") && store.isByHand(Key("l")) && store.isByHand(Key("space")))
    }

    @Test("A renamed action keeps every key, and one that is gone leaves none")
    func rename() throws {
        var store = BindStore(presets: Self.tables, actions: Self.actions)
        try store.set("focus.session:Deep", to: Key("d"))
        try store.add("focus.session:Deep", Key("f"))
        store.rename("focus.session:Deep", to: "focus.session:Work")
        #expect(store.triggers(for: "focus.session:Work") == [Key("d"), Key("f")])
        store.remove("focus.session:Work")
        #expect(store.action(for: Key("d")) == nil && store.action(for: Key("f")) == nil)
    }

    @Test("All actions: one row with every key and mouse button; a layer's rows the keys it has there; the overlay's list one switch")
    func listed() throws {
        let menu = "apps.launcher", plain = Key("k", [.ctrl, .alt], hyper: false), shifted = Key("p", .shift)
        var store = BindStore(defaults: [menu: Key("space"), "apps.files": Key("f")], actions: [menu, "apps.files", "apps.emoji"])
        for key in [Key("l"), plain, shifted] { try store.add(menu, key) }
        store.setMouse(Key("Mouse 4", hyper: false), to: menu)
        store.setMouse(Key("Mouse 5", hyper: false), to: "apps.emoji")
        let actions = [(menu, "Pilot menu"), ("apps.files", "Files"), ("apps.emoji", "Emoji picker")].map { BindsPage.ActionInfo(id: $0.0, label: $0.1, module: "apps") }

        let groups = BindsPage.groups(store: store, actions: actions)
        #expect(groups.count == 1 && groups[0].rows.map(\.label) == ["Emoji picker", "Files", "Pilot menu"])
        let row = groups[0].rows[2]
        #expect(row.key == "Hyper+Space" && Set(row.also) == ["Hyper+L", "Hyper+Shift+P", plain.label, "Mouse 4"] && row.also.last == "Mouse 4" && row.custom)
        #expect(groups[0].rows[0].key == "Mouse 5" && !groups[0].rows[1].custom)
        #expect(BindsPage.groups(store: store, actions: actions, search: "hyper+l").flatMap(\.rows).map(\.id) == [menu])

        func rows(_ tab: BindsPage.Tab) -> [String] { BindsPage.rows(store: store, actions: actions, tab: tab).map { ([$0.key ?? "none"] + $0.also).joined(separator: " ") } }
        #expect(rows(.layer(.hyper)) == ["F", "Space L"] && rows(.layer(.shift)) == ["P"] && rows(.plain) == [plain.label] && rows(.unbound) == ["none"])
        let choices = OverlayPage.choices(store: store, actions: actions, shown: [menu]).flatMap(\.choices)
        #expect(choices.map(\.id) == ["apps.files", menu] && choices.last?.key == "Hyper+Space")
    }
}
