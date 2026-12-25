import Foundation
import PilotCore
import Testing
@testable import Pilot

/// Tools › Extras (spec extras-page): one switch per small tool, on the setting it already has or the hidden list, and what
/// an off tool's actions and rows do.
@MainActor
@Suite("Small tools")
struct SmallToolsTests {
    /// The switches over stores of their own, never the shared ones.
    @MainActor struct Rig {
        let defaults = UserDefaults(suiteName: testSuite())!
        let look: Look, cursor: CursorEffects, disk: DMGInstallSwitch, pilot: PilotSettings, abilities: AbilitySettings, tools: SmallToolSettings
        final class Bound { var ids: Set<String> = [] }
        let bound: Bound

        init() {
            bound = Bound()
            cursor = CursorEffects(defaults: defaults)
            disk = DMGInstallSwitch(defaults: defaults)
            pilot = PilotSettings(defaults: defaults)
            abilities = AbilitySettings(defaults: defaults)
            tools = SmallToolSettings(defaults: defaults)
            look = Look()
            look.defocusShake = false
            tools.look = { [look] in look }
            tools.cursor = { [cursor] in cursor }
            tools.disk = { [disk] in disk }
            tools.pilot = { [pilot] in pilot }
            tools.abilities = { [abilities] in abilities }
            tools.isBound = { [bound] in bound.ids.contains($0) }
        }
    }

    @Test("With no list, or one of another shape, nothing is hidden; a stale or a setting tool's id is ignored")
    func absent() {
        let defaults = UserDefaults(suiteName: testSuite())!
        #expect(SmallToolSettings(defaults: defaults).hidden.isEmpty)
        defaults.set(7, forKey: SmallToolSettings.hiddenKey)
        #expect(SmallToolSettings(defaults: defaults).hidden.isEmpty)
        defaults.set(["canvas", "gone", "disk-images"], forKey: SmallToolSettings.hiddenKey)
        #expect(SmallToolSettings(defaults: defaults).hidden == [.canvas])
    }

    @Test("Each switch flips the setting its tool has, and the ones that only open are kept in the list")
    func switches() {
        let rig = Rig(), tools = rig.tools
        for tool in SmallTool.allCases {
            tools.set(tool, on: true)
            #expect(tools.isOn(tool), "\(tool.id) on")
        }
        #expect(rig.look.defocusShake && rig.cursor.ring && rig.disk.isOn && rig.pilot.dictationKey != .off && rig.pilot.zoomModifier != .off && tools.hidden.isEmpty)
        for tool in SmallTool.allCases {
            tools.set(tool, on: false)
            #expect(!tools.isOn(tool), "\(tool.id) off")
        }
        #expect(!rig.look.defocusShake && !rig.cursor.ring && !rig.disk.isOn && rig.pilot.dictationKey == .off && rig.pilot.zoomModifier == .off)
        #expect(SmallToolSettings(defaults: rig.defaults).hidden == Set(SmallTool.allCases.filter(\.hides)))
    }

    @Test("Cursor effects and Dictation come back as they were, off twice or not")
    func remembered() {
        let rig = Rig(), tools = rig.tools
        (rig.cursor.trail, rig.cursor.ripple) = (.comet, true)
        let key = DictationKey.offered(layerKeys: rig.pilot.layerKeys).filter { $0 != .off }.last ?? .off
        rig.pilot.dictationKey = key
        for tool in [SmallTool.cursorEffects, .dictation] {
            tools.set(tool, on: false)
            tools.set(tool, on: false)
            #expect(!tools.isOn(tool))
            tools.set(tool, on: true)
        }
        #expect(rig.cursor.trail == .comet && rig.cursor.ripple && !rig.cursor.ring && !rig.cursor.spotlight)
        #expect(rig.pilot.dictationKey == key)
    }

    @Test("Dictation on a bind alone is on, and off and on again gives it no key of its own")
    func dictationBind() {
        let rig = Rig()
        rig.bound.ids = ["dictation.hold"]
        #expect(rig.tools.isOn(.dictation))
        rig.tools.set(.dictation, on: false)
        #expect(!rig.tools.isOn(.dictation))
        rig.tools.set(.dictation, on: true)
        #expect(rig.tools.isOn(.dictation) && rig.pilot.dictationKey == .off)
    }

    @Test("Dictation's two actions on the last take are off with it, and a key on one alone neither turns it on nor makes it read on",
          arguments: ["dictation.asSpoken", "dictation.pasteLast"])
    func dictationLastTake(id: String) {
        let rig = Rig()
        rig.bound.ids = [id]
        #expect(!rig.tools.isOn(.dictation))
        rig.tools.set(.dictation, on: false)
        #expect(rig.tools.hiding(id) == .dictation)
        rig.tools.keyed([id])
        #expect(rig.tools.hidden == [.dictation])
        rig.tools.keyed(["dictation.hold"])
        #expect(rig.tools.hidden.isEmpty)
    }

    @Test("A key set on an off tool's action offers the tool again; another action's key does nothing")
    func keyed() {
        let rig = Rig()
        rig.tools.set(.canvas, on: false)
        rig.tools.set(.rings, on: false)
        rig.tools.keyed(["notes.toggle"])
        #expect(rig.tools.hidden == [.canvas, .rings])
        rig.tools.keyed(["canvas.new"])
        #expect(rig.tools.hidden == [.rings])
        rig.tools.keyed([Rings.openPrefix + "mine"])
        #expect(rig.tools.hidden.isEmpty)
    }

    @Test("The zoom box's key comes back as it was, unless moving windows took it; the first time on it takes a free one")
    func zoomBox() {
        let rig = Rig(), tools = rig.tools
        rig.pilot.dragModifier = .alt
        tools.set(.zoomBox, on: true)
        let first = rig.pilot.zoomModifier
        #expect(first != .off && first != .alt)
        rig.pilot.zoomModifier = .cmd
        tools.set(.zoomBox, on: false)
        #expect(!tools.isOn(.zoomBox) && rig.pilot.zoomModifier == .off)
        tools.set(.zoomBox, on: true)
        #expect(rig.pilot.zoomModifier == .cmd)
        tools.set(.zoomBox, on: false)
        rig.pilot.dragModifier = .cmd
        tools.set(.zoomBox, on: true)
        #expect(tools.isOn(.zoomBox) && rig.pilot.zoomModifier != .cmd)
    }

    @Test("Bitwarden and lazygit are on once one of their abilities is added or has a key; off and on again keeps the ones added",
          arguments: [SmallTool.bitwarden, .lazygit])
    func added(tool: SmallTool) throws {
        let rig = Rig(), tools = rig.tools, one = try #require(tool.actions.last)
        #expect(!tools.isOn(tool))
        rig.bound.ids = [one]
        #expect(tools.isOn(tool))
        rig.bound.ids = []
        rig.abilities.add(one)
        tools.set(tool, on: false)
        #expect(!tools.isOn(tool) && rig.abilities.added == [one] && tools.hiding(one) == tool)
        tools.set(tool, on: true)
        #expect(tools.isOn(tool) && rig.abilities.added == [one])
        // The first time on, with nothing added, takes them all.
        rig.abilities.remove(one)
        tools.set(tool, on: true)
        #expect(tools.isOn(tool) && rig.abilities.added == Set(tool.actions))
    }

    @Test("Adding one ability of a tool that is off adds that one alone, and turns the tool on")
    func addsOne() {
        let rig = Rig()
        rig.tools.set(.bitwarden, on: false)
        rig.tools.add(ability: "apps.bitwardenFill")
        #expect(rig.tools.isOn(.bitwarden) && rig.abilities.added == ["apps.bitwardenFill"])
        rig.tools.set(.bitwarden, on: false)
        rig.tools.add(ability: "apps.generatePassword")
        #expect(rig.tools.isOn(.bitwarden) && rig.abilities.added == ["apps.bitwardenFill", "apps.generatePassword"])
    }

    @Test("Each tool that goes off or comes back is told once, however it moved, so it can stop and start")
    func moved() {
        let rig = Rig()
        var told: [String] = []
        rig.tools.moved = { told.append("\($0.id) \($1)") }
        rig.tools.set(.keepAwake, on: false)
        rig.tools.set(.keepAwake, on: false)
        rig.tools.keyed(["system.keepAwake"])
        rig.tools.set(.desktopWidgets, on: false)
        rig.tools.offer(.desktopWidgets)
        #expect(told == ["keep-awake false", "keep-awake true", "desktop-widgets false", "desktop-widgets true"])
    }

    /// The lists an older Pilot left: the 1.9.0 defaults (the release's own upgrade fixture), one from before Extras, and a
    /// Mac that first ran 1.9.0, which started with the first set's four hidden and no ability added.
    enum Before: String, CaseIterable { case fixture, beforeExtras, firstRan190 }

    @Test("After an update from 1.9.0 every tool is on as it was: nothing of the new set is hidden, and its settings and abilities stay",
          arguments: Before.allCases)
    func upgrade(from before: Before) throws {
        let defaults = UserDefaults(suiteName: testSuite())!
        if before == .fixture {
            let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Fixtures/upgrade/defaults.plist")
            let saved = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
            for (key, value) in saved { defaults.set(value, forKey: key) }
        }
        if before == .firstRan190 {
            defaults.set(["canvas", "read-aloud", "rings", "terminal-drop"], forKey: SmallToolSettings.hiddenKey)
            defaults.set([String](), forKey: "abilities.added")
        }
        let had = defaults.stringArray(forKey: SmallToolSettings.hiddenKey) ?? []
        defaults.set(DragModifier.ctrl.rawValue, forKey: ZoomBoxKey.modifierKey)
        defaults.set(33, forKey: "passwords.length")
        let kept = NSDictionary(dictionary: defaults.dictionaryRepresentation())

        let abilities = AbilitySettings(defaults: defaults)
        abilities.seed(existingUser: true)
        let pilot = PilotSettings(defaults: defaults), tools = SmallToolSettings(defaults: defaults)
        tools.pilot = { pilot }
        tools.abilities = { abilities }
        tools.isBound = { _ in false }

        #expect(Set(tools.hidden.map(\.id)) == Set(had))
        let new: [SmallTool] = [.keepAwake, .zoomBox, .keyboardLock, .desktopWidgets, .webApps, .folderDesigns]
        for tool in new { #expect(tools.isOn(tool), "\(tool.id)") }
        // The two that were a choice under More abilities stay as that choice was.
        for tool in [SmallTool.bitwarden, .lazygit] { #expect(tools.isOn(tool) == !abilities.added.isDisjoint(with: tool.actions), "\(tool.id)") }
        #expect(pilot.zoomModifier == .ctrl)
        for (key, value) in kept where key as? String != "abilities.added" || before == .firstRan190 {
            #expect((defaults.object(forKey: key as! String) as? NSObject) == value as? NSObject, "\(key)")
        }
    }

    @Test("A new Mac starts with the tools that only open hidden; a list saved before stays, an empty one too")
    func startLight() {
        let new = UserDefaults(suiteName: testSuite())!
        DefaultsSnapshot.startLight(new)
        #expect(SmallToolSettings(defaults: new).hidden == Set(SmallTool.allCases.filter { $0.kind == .hidden }))
        let saved = UserDefaults(suiteName: testSuite())!
        saved.set([String](), forKey: SmallToolSettings.hiddenKey)
        DefaultsSnapshot.startLight(saved)
        #expect(SmallToolSettings(defaults: saved).hidden.isEmpty)
    }

    @Test("Every action a tool owns is registered, no two tools own the same, and every setting it names exists")
    func owned() {
        let engine = Engine()
        let ids = Set(engine.registry.actions.keys)
        let all = SmallTool.allCases.flatMap(\.actions)
        #expect(Set(all).isSubset(of: ids) && all.count == Set(all).count)
        // A ring is an action once something asks for the rings (extras-page T3), as every list of actions does.
        #expect(engine.allBindActions.contains { SmallTool.rings.owns(action: $0.id) })
        let schema = SettingsSchema.live
        for key in SmallTool.allCases.flatMap(\.settings) { #expect((try? schema.setting(key)) != nil, "\(key)") }
    }

    @Test("Off, whatever asks for a tool says that it is off and offers it: its key, a ring's key, the top bar, a file's Read aloud; Binds still lists it")
    func offTip() throws {
        let tools = SmallToolSettings.shared, engine = Engine(), had = tools.hidden
        let off: [SmallTool] = [.canvas, .rings, .terminalDrop, .readAloud, .keepAwake, .keyboardLock, .webApps, .bitwarden, .lazygit]
        defer { HUD.dismissTip(); for tool in off { tools.set(tool, on: !had.contains(tool)) } }
        for tool in off { tools.set(tool, on: false) }
        let ring = try #require(engine.allBindActions.first { SmallTool.rings.owns(action: $0.id) })
        let asks: [(SmallTool, String, () -> Void)] = [
            (.canvas, "Canvas is off", { engine.action("canvas.new")?.run() }),
            (.rings, "Rings are off", { engine.action(ring.id)?.run() }),
            (.terminalDrop, "Terminal drop is off", { BarDropLights.toggleDrop(.terminal) }),
            (.readAloud, "Read aloud is off", { ReadAloud.shared.read(service: "Two words") }),
            (.keepAwake, "Keep awake is off", { engine.action("system.keepAwake")?.run() }),
            (.keepAwake, "Keep awake is off", { KeepAwake.shared.turnOn(.hour) }),
            (.keyboardLock, "Keyboard lock is off", { engine.action("system.lockKeyboard")?.run() }),
            (.webApps, "Web apps are off", { engine.action("apps.webApp")?.run() }),
            (.bitwarden, "Bitwarden is off", { engine.action("apps.bitwardenSearch")?.run() }),
            (.lazygit, "lazygit is off", { engine.action("apps.lazygit")?.run() })]
        for (tool, says, ask) in asks {
            HUD.dismissTip()
            ask()
            #expect(HUD.tipModel?.text == says && HUD.tipModel?.action?.title == "Turn on")
            HUD.tipModel?.action?.run()
            #expect(tools.isOn(tool), "\(tool.id)")
            tools.set(tool, on: false)
        }
        #expect(!ReadAloud.shared.isBusy && !TerminalDrop.shared.isShown && !KeepAwake.shared.isOn && !engine.keyboardLock.isLocked)
        // A key kept from before stays in Binds, and pressing it asks the same.
        try engine.binds.set("canvas.new", to: Key("y"))
        tools.set(.canvas, on: false)
        #expect(engine.bindActions.contains { $0.id == "canvas.new" } && tools.hiding("canvas.new") == .canvas)
    }

    @Test("Dictation's older key is forgotten when it goes off on a bind alone")
    func dictationForgets() {
        let rig = Rig()
        rig.pilot.dictationKey = DictationKey.offered(layerKeys: rig.pilot.layerKeys).filter { $0 != .off }.last ?? .off
        rig.tools.set(.dictation, on: false)
        rig.tools.set(.dictation, on: true)
        rig.pilot.dictationKey = .off
        rig.bound.ids = ["dictation.hold"]
        rig.tools.set(.dictation, on: false)
        rig.tools.set(.dictation, on: true)
        #expect(rig.pilot.dictationKey == .off && rig.tools.isOn(.dictation))
    }

    @Test("Off, an action is listed only while it holds a key, waits under More abilities without one, and its rows leave the root")
    func listed() {
        let any = { (_: InstallCheck) in true }
        #expect(!Abilities.isListed("canvas.new", bound: false, added: [], has: any, hidden: true))
        #expect(Abilities.isListed("canvas.new", bound: true, added: [], has: any, hidden: true))
        let actions = Engine().allBindActions
        let more = Abilities.addable(actions: actions, listed: { $0 == "canvas.list" }, has: { _ in false }, hidden: [.canvas])
        #expect(more.map(\.id) == ["canvas.new"])
        let root = MenuRoot(extras: ["canvases", "dictation", "notes"])
        #expect(root.offered(hiding: [.canvas, .dictation]).extras == ["notes"])
        #expect(root.offered(hiding: []) == root)
    }
}
