import Foundation
import PilotCore
import Testing
@testable import Pilot

/// Sven, 2026-12-16: "a hyper bind set to bitwarden command 'generate password' never works", and a web password field
/// stopped ⌘Space until the page was refreshed. The hot keys macOS still delivers run the binds, and the letters are let
/// go on every way out of a hold. No real shortcut is registered here: `Keys` stands in for macOS.
@MainActor
@Suite("Hot keys in a password field")
struct SecureHotKeysTests {
    /// macOS's part: which shortcuts are registered, and a key pressed as it would deliver it, only to a registered one.
    @MainActor final class Keys: HotKeyRegistrar {
        var onKey: (HotKey, Bool) -> Void = { _, _ in }
        var registered: Set<HotKey> = []
        func register(_ key: HotKey) -> Bool { registered.insert(key).inserted }
        func unregister(_ key: HotKey) { registered.remove(key) }
        /// True when Pilot was told of the key; false leaves it to the password field.
        @discardableResult func send(_ key: HotKey, down: Bool = true) -> Bool {
            guard registered.contains(key) else { return false }
            onKey(key, down)
            return true
        }
    }

    @MainActor final class Rig {
        let keys = Keys(), tap: HyperTap, hot: SecureHotKeys
        var secure = true, locked = false, running = true, clock: TimeInterval = 100, keyDown = true
        var runs: [Key] = [], releases: [Key] = []
        var binds: [Key: String] = [Key("j"): "apps.generatePassword", Key("j", .shift): "apps.passwords", Key("space"): "apps.launcher",
                                    Key("space", .leftCmd, hyper: false): "apps.launcher", Key("v", .alt, hyper: false): "apps.clipboardOptionV"]

        init(_ layerKey: LayerKey = .capsLock) {
            tap = HyperTap(layer: HyperLayer(layerKey: layerKey))
            hot = SecureHotKeys(tap: tap, registrar: keys)
            tap.isBound = { [unowned self] in binds[$0] != nil }
            tap.onRun = { [unowned self] key, _ in runs.append(key) }
            tap.onRelease = { [unowned self] in releases.append($0) }
            hot.binds = { [unowned self] in binds }
            hot.isSecure = { [unowned self] in secure }
            hot.isLocked = { [unowned self] in locked }
            hot.isRunning = { [unowned self] in running }
            hot.isKeyDown = { [unowned self] _ in keyDown }
            hot.now = { [unowned self] in clock }
            hot.sync()
        }

        static let hyper = HotKey(KeyCode.f18), j = HotKey(Key("j").keyCode), shiftJ = HotKey(Key("j").keyCode, .shift)
        func hold() { keys.send(Self.hyper) }
    }

    @Test("With a password field focused, Hyper+J and Hyper+Shift+J run their binds, and typing reaches Pilot only with Hyper held")
    func runsBinds() {
        let rig = Rig()
        #expect(!rig.keys.send(Rig.j) && !rig.keys.send(Rig.shiftJ), "typed into the field: Pilot is not told")
        rig.hold()
        #expect(!rig.keys.send(HotKey(Key("k").keyCode)), "a key with no bind stays the field's")
        rig.keys.send(Rig.j); rig.keys.send(Rig.j, down: false)
        rig.keys.send(Rig.shiftJ); rig.keys.send(Rig.shiftJ, down: false)
        rig.keys.send(Rig.hyper, down: false)
        #expect(rig.runs == [Key("j"), Key("j", .shift)] && rig.releases == rig.runs)
        #expect(!rig.keys.send(Rig.j) && !rig.keys.send(Rig.shiftJ) && rig.runs.count == 2)
    }

    @Test("The launcher's ⌘Space and a keyboard's ⌃⌥⌘ chord run; Option+V, which types √, is never claimed")
    func opensLauncher() {
        let rig = Rig()
        rig.keys.send(HotKey(Key("space").keyCode, .cmd))
        rig.keys.send(HotKey(Key("j").keyCode, SecureHotKeys.chord))
        #expect(rig.runs == [Key("space", .leftCmd, hyper: false), Key("j")])
        #expect(!rig.keys.registered.contains(HotKey(Key("v").keyCode, .alt)))
        #expect(rig.keys.registered.allSatisfy { $0.keyCode == KeyCode.f18 || !$0.modifiers.isDisjoint(with: [.cmd, .ctrl]) },
                "nothing that types a character stands registered")
    }

    @Test("Secure input off, the hot keys run nothing: the tap takes the press, so no bind runs twice")
    func tapAloneWhenNotSecure() {
        let rig = Rig()
        rig.secure = false
        rig.hold()
        rig.keys.send(HotKey(Key("space").keyCode, .cmd))
        #expect(rig.runs.isEmpty && !rig.keys.registered.contains(Rig.j))
    }

    enum Exit: CaseIterable { case release, readUp, neverReleased, fieldClosed, appSwitch, screenLocked, tapOff, bindsChanged }

    @Test("Every way out of a hold lets the letters go and ends the bind held, the layer up but where the tap takes over", arguments: Exit.allCases)
    func everyExitLetsGo(_ exit: Exit) {
        let rig = Rig()
        rig.hold()
        rig.keys.send(Rig.j)
        rig.hot.check()
        #expect(rig.keys.registered.isSuperset(of: [Rig.j, Rig.shiftJ]) && rig.runs == [Key("j")], "held")
        switch exit {
        case .release: rig.keys.send(Rig.hyper, down: false)
        case .readUp: rig.keyDown = false; rig.hot.check()
        case .neverReleased: rig.clock += SecureHotKeys.longest; rig.hot.check()
        case .fieldClosed: rig.secure = false; rig.hot.check()
        case .appSwitch: rig.keyDown = false; rig.hot.appSwitched()
        case .screenLocked: rig.locked = true; rig.hot.pause()
        case .tapOff: rig.running = false; rig.hot.sync()
        case .bindsChanged: rig.hot.sync()
        }
        #expect(rig.keys.registered.isDisjoint(with: [Rig.j, Rig.shiftJ]) && rig.hot.claimed.isEmpty)
        #expect(rig.releases == [Key("j")], "a held action ends")
        #expect(rig.tap.layer.isDown == (exit == .fieldClosed))
        if exit == .screenLocked || exit == .tapOff { #expect(rig.keys.registered.isEmpty) }
    }

    @Test("A letter that comes once the hold ran out runs nothing, the timer late or not")
    func lateLetter() {
        let rig = Rig()
        rig.hold()
        rig.clock += SecureHotKeys.longest
        rig.keys.send(Rig.j)
        #expect(rig.runs.isEmpty && rig.hot.claimed.isEmpty)
    }

    @Test("At the lock screen Hyper claims nothing")
    func lockedScreen() {
        let rig = Rig()
        rig.locked = true
        rig.hold()
        #expect(rig.hot.claimed.isEmpty && !rig.tap.layer.isDown)
    }

    @Test("Right Command as Hyper: its own hold claims ⌘J, left ⌘V stays the field's; right Option claims nothing")
    func modifierHyper() throws {
        for (key, works) in [(LayerKey.rightCommand, true), (.rightOption, false)] {
            let rig = Rig(key), flag = try #require(key.deviceFlag), mask = try #require(key.modifierMask)
            let cmdJ = HotKey(Key("j").keyCode, .cmd)
            #expect(!rig.keys.registered.contains(cmdJ))
            _ = rig.tap.route(KeyEvent(kind: .flagsChanged, keyCode: key.keyCode, flags: flag | mask))
            rig.hot.layer(down: true)
            #expect(rig.keys.send(cmdJ) == works && rig.runs == (works ? [Key("j")] : []))
            #expect(!rig.keys.registered.contains(HotKey(KeyCode.v, .cmd)))
            _ = rig.tap.route(KeyEvent(kind: .flagsChanged, keyCode: key.keyCode))
            rig.hot.layer(down: false)
            #expect(rig.hot.claimed.isEmpty && !rig.keys.registered.contains(cmdJ))
        }
    }
}
