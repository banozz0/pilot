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
        let look: Look, cursor: CursorEffects, disk: DMGInstallSwitch, pilot: PilotSettings, tools: SmallToolSettings
        final class Bound { var ids: Set<String> = [] }
        let bound: Bound

        init() {
            bound = Bound()
            cursor = CursorEffects(defaults: defaults)
            disk = DMGInstallSwitch(defaults: defaults)
            pilot = PilotSettings(defaults: defaults)
            tools = SmallToolSettings(defaults: defaults)
            look = Look()
            look.defocusShake = false
            tools.look = { [look] in look }
            tools.cursor = { [cursor] in cursor }
            tools.disk = { [disk] in disk }
            tools.pilot = { [pilot] in pilot }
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

    @Test("Each switch flips the setting its tool has, and the four that only open are kept in the list")
    func switches() {
        let rig = Rig(), tools = rig.tools
        for tool in SmallTool.allCases {
            tools.set(tool, on: true)
            #expect(tools.isOn(tool), "\(tool.id) on")
        }
        #expect(rig.look.defocusShake && rig.cursor.ring && rig.disk.isOn && rig.pilot.dictationKey != .off && tools.hidden.isEmpty)
        for tool in SmallTool.allCases {
            tools.set(tool, on: false)
            #expect(!tools.isOn(tool), "\(tool.id) off")
        }
        #expect(!rig.look.defocusShake && !rig.cursor.ring && !rig.disk.isOn && rig.pilot.dictationKey == .off)
        #expect(SmallToolSettings(defaults: rig.defaults).hidden == [.rings, .dictation, .readAloud, .canvas, .terminalDrop])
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

    @Test("A new Mac starts with the tools that only open hidden; a list saved before stays, an empty one too")
    func startLight() {
        let new = UserDefaults(suiteName: testSuite())!
        DefaultsSnapshot.startLight(new)
        #expect(SmallToolSettings(defaults: new).hidden == [.rings, .readAloud, .canvas, .terminalDrop])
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
        let four: [SmallTool] = [.canvas, .rings, .terminalDrop, .readAloud]
        defer { HUD.dismissTip(); for tool in four { tools.set(tool, on: !had.contains(tool)) } }
        for tool in four { tools.set(tool, on: false) }
        let ring = try #require(engine.allBindActions.first { SmallTool.rings.owns(action: $0.id) })
        let asks: [(SmallTool, String, () -> Void)] = [
            (.canvas, "Canvas is off", { engine.action("canvas.new")?.run() }),
            (.rings, "Rings are off", { engine.action(ring.id)?.run() }),
            (.terminalDrop, "Terminal drop is off", { BarDropLights.toggleDrop(.terminal) }),
            (.readAloud, "Read aloud is off", { ReadAloud.shared.read(service: "Two words") })]
        for (tool, says, ask) in asks {
            HUD.dismissTip()
            ask()
            #expect(HUD.tipModel?.text == says && HUD.tipModel?.action?.title == "Turn on")
            HUD.tipModel?.action?.run()
            #expect(tools.isOn(tool), "\(tool.id)")
            tools.set(tool, on: false)
        }
        #expect(!ReadAloud.shared.isBusy && !TerminalDrop.shared.isShown)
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
