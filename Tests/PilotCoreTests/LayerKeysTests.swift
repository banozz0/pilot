import Testing
@testable import PilotCore

/// Hyper+K is bound; no plain combo is, so a plain Cmd+K passes.
private func bound(_ key: Key) -> Bool { key.hyper && key.keyCode == KeyCode.k }

/// More than one layer key at once (Sven 2026-10-12): each alone is Hyper, all binds the same; right-hand keys only, so
/// left Command and Option stay plain.
@Suite("Layer keys")
struct LayerKeysTests {
    private let rightCmd = KeyCode.rightCommand, rightCmdDown = KeyEvent.cmdMask | 0x10

    @Test("Caps Lock and right Command: each alone turns the layer on and fires the bind")
    func eachAloneFires() {
        var layer = HyperLayer(layerKeys: [.rightCommand, .capsLock])
        #expect(layer.layerKeys == [.capsLock, .rightCommand])
        #expect(layer.handle(.init(kind: .keyDown, keyCode: KeyCode.f18), isBound: bound) == .layerOn)
        #expect(layer.handle(.init(kind: .keyDown, keyCode: KeyCode.k), isBound: bound) == .run(Key(keyCode: KeyCode.k), autorepeat: false))
        _ = layer.handle(.init(kind: .keyUp, keyCode: KeyCode.k), isBound: bound)
        #expect(layer.handle(.init(kind: .keyUp, keyCode: KeyCode.f18), isBound: bound) == .layerOff(quickTap: false))

        #expect(layer.handle(.init(kind: .flagsChanged, keyCode: rightCmd, flags: rightCmdDown), isBound: bound) == .layerOn)
        // Right Command is the layer key, so its Cmd flag on the keyDown is no Cmd sublayer: the same bind runs.
        #expect(layer.handle(.init(kind: .keyDown, keyCode: KeyCode.k, flags: rightCmdDown), isBound: bound)
                == .run(Key(keyCode: KeyCode.k), autorepeat: false))
        #expect(layer.handle(.init(kind: .flagsChanged, keyCode: rightCmd, flags: 0), isBound: bound) == .layerOff(quickTap: false))
        #expect(!layer.isDown)
    }

    @Test("Only Caps Lock on: a right Command shortcut stays a normal shortcut")
    func rightCommandPlainWhenOff() {
        var layer = HyperLayer(layerKeys: [.capsLock])
        #expect(layer.handle(.init(kind: .flagsChanged, keyCode: rightCmd, flags: rightCmdDown), isBound: bound) == .pass)
        #expect(!layer.isDown)
        #expect(layer.handle(.init(kind: .keyDown, keyCode: KeyCode.k, flags: rightCmdDown), isBound: bound) == .pass)
        #expect(layer.handle(.init(kind: .keyUp, keyCode: KeyCode.k, flags: rightCmdDown), isBound: bound) == .pass)
    }

    @Test("Left Command never counts as a layer key, and with the layer held it is the Cmd sublayer")
    func leftCommandNeverCounts() {
        var layer = HyperLayer(layerKeys: [.capsLock, .rightCommand])
        let leftCmdDown = KeyEvent.cmdMask | KeyEvent.leftCmdDeviceMask
        #expect(layer.handle(.init(kind: .flagsChanged, keyCode: 55, flags: leftCmdDown), isBound: bound) == .pass)
        #expect(!layer.isDown)
        #expect(layer.handle(.init(kind: .keyDown, keyCode: KeyCode.c, flags: leftCmdDown), isBound: bound) == .pass, "Cmd+C still copies")
        _ = layer.handle(.init(kind: .keyUp, keyCode: KeyCode.c, flags: leftCmdDown), isBound: bound)
        _ = layer.handle(.init(kind: .keyDown, keyCode: KeyCode.f18), isBound: bound)
        #expect(layer.sublayer(flags: leftCmdDown) == .cmd)
        #expect(layer.sublayer(flags: rightCmdDown).isEmpty)
    }

    @Test("A second layer key while the first holds is swallowed; the first's release ends the layer, never as a tap")
    func secondKeyWhileHeld() {
        var layer = HyperLayer(layerKeys: [.capsLock, .rightCommand], quickTapEscape: true)
        #expect(layer.handle(.init(kind: .keyDown, keyCode: KeyCode.f18, time: 0), isBound: bound) == .layerOn)
        #expect(layer.handle(.init(kind: .flagsChanged, keyCode: rightCmd, flags: rightCmdDown, time: 0.05), isBound: bound) == .swallow)
        #expect(layer.handle(.init(kind: .flagsChanged, keyCode: rightCmd, flags: 0, time: 0.1), isBound: bound) == .swallow)
        #expect(layer.isDown)
        #expect(layer.handle(.init(kind: .keyUp, keyCode: KeyCode.f18, time: 0.15), isBound: bound) == .layerOff(quickTap: false))
    }

    @Test("Hyper off: Caps Lock flips Caps Lock, right Command passes")
    func off() {
        var layer = HyperLayer(layerKeys: [.capsLock, .rightCommand], isOn: false)
        #expect(layer.handle(.init(kind: .keyDown, keyCode: KeyCode.f18), isBound: bound) == .toggleCapsLock)
        #expect(layer.handle(.init(kind: .flagsChanged, keyCode: rightCmd, flags: rightCmdDown), isBound: bound) == .pass)
    }

    /// GitHub #3: Choose your Hyper.
    @Test("Every word an older Pilot stored loads unchanged; a custom key round-trips by its code, and a typing key never loads")
    func customStored() {
        let old = ["capsLock", "leftControl", "rightControl", "leftOption", "rightOption", "leftCommand", "rightCommand"]
        #expect(old.map { LayerKey(rawValue: $0)?.rawValue } == old && LayerKey.parse(old) == LayerKey.allCases)
        #expect(LayerKey.parse(["key80", "capsLock"]) == [.capsLock, .custom(80)] && [LayerKey.capsLock, .custom(80)].rawValues == "capsLock,key80")
        #expect([LayerKey.capsLock, .custom(80)].label == "Caps Lock or F19" && LayerKey(pressWord: "key80") == .custom(80))
        #expect(LayerKey(rawValue: "key62") == .rightControl, "a listed key by its code is the listed key")
        // A, 1, Space, Return, Tab, Escape, Delete, an arrow, left Shift, Fn.
        #expect([0, 18, 49, 36, 48, 53, 51, 123, 56, 63].allSatisfy { LayerKey(rawValue: "key\($0)") == nil })
    }

    @Test("F19 and right Shift hold the layer as a listed key does; right Shift as Hyper is no Shift sublayer, left Shift with it is")
    func customHolds() {
        var layer = HyperLayer(layerKeys: [.custom(80), .custom(60)], quickTapEscape: true)
        #expect(layer.handle(.init(kind: .keyDown, keyCode: 80, time: 0), isBound: bound) == .layerOn)
        #expect(layer.handle(.init(kind: .keyDown, keyCode: 80, autorepeat: true, time: 0.05), isBound: bound) == .swallow)
        #expect(layer.handle(.init(kind: .keyUp, keyCode: 80, time: 0.1), isBound: bound) == .layerOff(quickTap: true))
        let right = KeyEvent.shiftMask | 0x4
        #expect(layer.handle(.init(kind: .flagsChanged, keyCode: 60, flags: right, time: 1), isBound: bound) == .layerOn)
        #expect(layer.handle(.init(kind: .keyDown, keyCode: KeyCode.k, flags: right), isBound: bound) == .run(Key(keyCode: KeyCode.k), autorepeat: false))
        #expect(layer.sublayer(flags: right | 0x2) == .shift)
    }

    @Test("Choose your Hyper: F19 at once, a lone modifier as it comes up, Escape cancels, a letter and a ⌃⌥⇧⌘ key are refused")
    func pressed() {
        var press = LayerKeyPress()
        #expect(press.hear(.init(kind: .keyDown, keyCode: 80)) == .picked(.custom(80)))
        #expect(press.hear(.init(kind: .flagsChanged, keyCode: 61, flags: KeyEvent.altMask | 0x40)) == .waiting)
        #expect(press.hear(.init(kind: .flagsChanged, keyCode: 61)) == .picked(.rightOption))
        #expect(press.hear(.init(kind: .keyDown, keyCode: KeyCode.escape)) == .cancelled)
        if case .refused = press.hear(.init(kind: .keyDown, keyCode: KeyCode.k)) {} else { Issue.record("K was taken") }
        // The board's key: four modifiers down, then up, never its first one.
        let masks = [KeyEvent.ctrlMask, KeyEvent.altMask, KeyEvent.cmdMask, KeyEvent.shiftMask], codes: [Int64] = [59, 58, 55, 56]
        var held: UInt64 = 0, heard: [LayerKeyPress.Heard] = []
        for (mask, code) in zip(masks, codes) { held |= mask; heard.append(press.hear(.init(kind: .flagsChanged, keyCode: code, flags: held))) }
        for (mask, code) in zip(masks, codes).reversed() { held &= ~mask; heard.append(press.hear(.init(kind: .flagsChanged, keyCode: code, flags: held))) }
        #expect(heard[3] == .refused(LayerKeyPress.fullChord) && heard[4] == heard[3] && heard.last == .waiting)
        #expect(!heard.contains { if case .picked = $0 { true } else { false } })
    }

    @Test("Labels name every key, Caps Lock first; a key cap shows the first's sign")
    func labels() {
        #expect([LayerKey.capsLock, .rightCommand].label == "Caps Lock or right Command")
        #expect([LayerKey.capsLock, .rightOption, .rightCommand].label == "Caps Lock, right Option or right Command")
        #expect([LayerKey.rightCommand].label == "Right Command")
        #expect([LayerKey.capsLock, .rightCommand].symbol == "⇪")
        #expect(LayerKey.parse(["rightCommand", "fn", "capsLock"]) == [.capsLock, .rightCommand])
        #expect(LayerKey.parse(["fn"]) == nil && LayerKey.ordered([]) == nil)
        // P68: both sides of Control, Option and Command; Caps Lock still first.
        #expect(LayerKey.allCases == [.capsLock, .leftControl, .rightControl, .leftOption, .rightOption, .leftCommand, .rightCommand])
        #expect(LayerKey.parse(["rightCommand", "leftOption", "rightControl", "fn"]) == [.rightControl, .leftOption, .rightCommand])
        #expect([LayerKey.capsLock, .leftCommand].label == "Caps Lock or left Command" && LayerKey.leftCommand.note.contains("right Command"))
        #expect([LayerKey.capsLock, .leftControl, .leftOption].label == "Caps Lock, left Control or left Option")
        #expect(LayerKey.ordered([.leftControl, .capsLock])?.symbol == "⇪" && [LayerKey.rightControl].symbol == "⌃")
        #expect(LayerKey.allCases.allSatisfy { ($0.deviceFlag == nil) == ($0.modifierMask == nil) && !$0.note.isEmpty })
        #expect(Set(LayerKey.allCases.map(\.pressWord)).count == LayerKey.allCases.count)
        #expect(LayerKey.hasTwins([.leftControl, .rightControl]) && !LayerKey.hasTwins([.leftControl, .rightOption, .rightCommand]))
        #expect(LayerKey.hasTwins([.leftCommand, .rightCommand]))
        // General's switches: the last key and a twin's other side are greyed; both twins stored, neither is.
        #expect(LayerKey.isLocked(.capsLock, in: [.capsLock]) && LayerKey.isLocked(.rightOption, in: [.capsLock, .leftOption]))
        #expect(!LayerKey.isLocked(.leftOption, in: [.capsLock, .leftOption]) && !LayerKey.isLocked(.rightControl, in: [.capsLock]))
        #expect(!LayerKey.isLocked(.leftOption, in: [.leftOption, .rightOption]) && !LayerKey.isLocked(.rightOption, in: [.leftOption, .rightOption]))
    }
}
