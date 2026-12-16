import CoreGraphics
import Foundation
import PilotCore
import Testing
@testable import Pilot

/// Sven, 2026-12-16: "if this guy is using command as his hyperkey, would it still work for him?" Every Hyper key in a
/// password field, through the code the engine runs. The Mac here is made up: no mapping is read or set, no shortcut
/// registered, no key pressed.
@MainActor
@Suite("Any Hyper key in a password field")
struct HyperInFieldsTests {
    /// The one key mapping every program on a Mac shares.
    @MainActor final class Mac {
        var mapping: [KeyMappingEntry] = []
        var writes = 0
        var isReadable = true
    }

    /// The process that gives the keys back, ready at once unless `isSlow`.
    @MainActor final class Watch: KeyReturning {
        var isReady = false, isSlow = false, starts = 0
        private var changed: ((Bool) -> Void)?
        func start(_ changed: @escaping @MainActor (Bool) -> Void) {
            guard self.changed == nil else { return }
            starts += 1
            self.changed = changed
            if !isSlow { isReady = true }
        }
        func says(_ ready: Bool) { isReady = ready; let told = changed; if !ready { changed = nil }; told?(ready) }
        func end() { isReady = false; changed = nil }
        var isRunning: Bool { changed != nil }
    }

    /// One Pilot on it, or the key test.
    @MainActor final class Program {
        let mac: Mac, watch = Watch(), keys = SecureHotKeysTests.Keys(), tap: HyperTap, hot: SecureHotKeys, fields: HyperInFields
        let note: URL
        var isOn = true, secure = false, layerKeys: [LayerKey], runs: [Key] = [], down: Modifiers = []

        init(_ mac: Mac, _ layerKeys: [LayerKey], left: [KeyMappingEntry] = [.pilotCapsLockToF18],
             note: URL = FileManager.default.temporaryDirectory.appending(path: "hyper-\(UUID().uuidString).json")) {
            self.mac = mac
            self.layerKeys = layerKeys
            self.note = note
            tap = HyperTap(layer: HyperLayer(layerKeys: layerKeys))
            hot = SecureHotKeys(tap: tap, registrar: keys)
            fields = HyperInFields(tap: tap, hotKeys: hot, note: note, left: left, keysBack: watch)
            tap.isBound = { $0 == Key("j") }
            tap.onRun = { [unowned self] key, _ in runs.append(key) }
            tap.modifiersNow = { [unowned self] in KeyEvent.flags(for: down) }
            tap.onLayerChange = { [unowned self] in hot.follow(); if !$0 { fields.follow() } }
            tap.onOtherControl = { [unowned self] in hot.follow() }
            hot.binds = { [Key("j"): "apps.generatePassword"] }
            hot.isSecure = { [unowned self] in secure }
            hot.isFull = { [unowned self] in isOn }
            hot.isLocked = { false }
            hot.isRunning = { true }
            fields.isRunning = { true }
            fields.isOn = { [unowned self] in isOn }
            fields.isSecure = { [unowned self] in secure }
            fields.layerKeys = { [unowned self] in self.layerKeys }
            fields.current = { mac.isReadable ? mac.mapping : nil }
            fields.set = { mac.mapping = $0; mac.writes += 1; return true }
            hot.sync()
            fields.write()
        }

        func field(_ on: Bool) {
            secure = on
            hot.secureInputChanged()
            fields.follow()
        }

        /// The key on the keyboard, sent through the mapping as macOS would; true when it goes on to the app.
        @discardableResult func press(_ key: LayerKey, _ isDown: Bool = true) -> Bool {
            let usage = mac.mapping.first { $0.src == key.hidUsage }?.dst ?? key.hidUsage
            let sent = LayerKey.allCases.first { $0.hidUsage == usage } ?? (usage == LayerKey.f18Usage ? .capsLock : key)
            if let side = sent.side { if isDown { down.insert(side) } else { down.remove(side) } }
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(sent.keyCode), keyDown: isDown)!
            if sent.side != nil { event.type = .flagsChanged }
            event.flags = CGEventFlags(rawValue: KeyEvent.flags(for: down))
            return tap.handle(type: event.type, event: event) != nil
        }

        /// The process is gone with no time to clean up, and its watcher puts its keys back.
        func crash() { _ = CapsLockRemap.putBack(from: getpid(), note: note, current: { self.mac.mapping }, set: { self.mac.mapping = $0; return true }, wait: { _ in }) }
    }

    nonisolated static let shift = LayerKey.custom(KeyCode.rightShift), controlJ = HotKey(Key("j").keyCode, .ctrl), controlC = HotKey(Key("c").keyCode, .ctrl)
    nonisolated static let all: [LayerKey] = LayerKey.allCases + [shift, .custom(80)]
    static func entry(_ key: LayerKey, _ to: LayerKey = .rightControl) -> KeyMappingEntry { KeyMappingEntry(src: key.hidUsage, dst: to.hidUsage) }
    static let othersEntry = KeyMappingEntry(src: SwapKey.escape.hidUsage, dst: SwapKey.tab.hidUsage)

    @Test("Each Hyper key runs its binds there as a Control key, leaves every other key itself, and is itself again after", arguments: all)
    func eachKey(_ key: LayerKey) {
        let mac = Mac()
        mac.mapping = [Self.othersEntry]
        let me = Program(mac, [key]), before = mac.mapping
        me.field(true)
        let isControl = key == .leftControl || key == .rightControl
        #expect(Set(mac.mapping) == Set([Self.othersEntry] + (isControl ? [] : [Self.entry(key)])))

        #expect(me.press(key), "its Control goes on to macOS, which matches the shortcuts on it")
        #expect(me.keys.send(Self.controlJ) && me.runs == [Key("j")])
        #expect(me.keys.send(Self.controlC), "no bind: taken all the same, so no ⌃C reaches a terminal")
        me.press(key, false)
        #expect(!me.tap.layer.isDown && me.hot.claimed.allSatisfy { $0.modifiers.contains(.ctrl) }, "no key that types alone is taken")

        // The same modifier's other side, and the Control Hyper does not use.
        let otherControl: LayerKey = key == .leftControl ? .rightControl : .leftControl
        for other in [key.twin, otherControl].compactMap(\.self) {
            #expect(me.press(other) && !me.tap.layer.isDown)
            if other == otherControl { #expect(!me.keys.send(Self.controlC), "its ⌃C is the app's") }
            me.press(other, false)
        }
        #expect(me.keys.send(Self.controlC), "taken again")

        me.field(false)
        #expect(mac.mapping == before && me.hot.claimed.isEmpty && !FileManager.default.fileExists(atPath: me.note.path))
        #expect(!me.press(key) && me.tap.layer.isDown, "Hyper as ever outside")
    }

    @Test("A modifier held as the field takes the keyboard is sent as Control only once it is up, so no letter under it is typed bare; a Control changes at once and keeps its hold", arguments: all)
    func heldOnEntry(_ key: LayerKey) {
        let mac = Mac(), me = Program(mac, [key]), before = mac.mapping
        me.press(key)
        me.field(true)
        switch key {
        case .leftControl, .rightControl: #expect(me.tap.layer.isDown && me.keys.send(Self.controlJ) && me.runs == [Key("j")])
        // Their release is hidden there, and a key under them types bare already.
        case .capsLock, .custom(80): #expect(mac.mapping != before)
        default:
            #expect(mac.mapping == before && me.hot.claimed.isEmpty)
            me.press(key, false)
            #expect(mac.mapping == [Self.entry(key)])
        }
    }

    @Test("Held as the field lets go, the key comes up before it is itself again")
    func heldOnExit() {
        let mac = Mac(), me = Program(mac, [.leftCommand])
        me.field(true)
        me.press(.leftCommand)
        me.field(false)
        #expect(mac.mapping == [Self.entry(.leftCommand)])
        me.press(.leftCommand, false)
        #expect(mac.mapping.isEmpty && me.tap.controlIsHyper == nil)
    }

    @Test("Several Hyper keys at once each work; with left Control one of them the rest come as left Control, so right Control stays itself")
    func severalKeys() {
        for keys in [[LayerKey.capsLock, .leftOption, .rightCommand], [.capsLock, .rightControl, .leftCommand], [.capsLock, .leftControl, .rightOption, Self.shift]] {
            let mac = Mac(), me = Program(mac, keys)
            me.field(true)
            for key in keys {
                me.press(key)
                #expect(me.keys.send(Self.controlJ))
                me.keys.send(Self.controlJ, down: false)
                me.press(key, false)
            }
            #expect(me.runs.count == keys.count && !me.tap.layer.isDown, "\(keys.label)")
            me.press(keys.contains(.leftControl) ? .rightControl : .leftControl)
            #expect(!me.tap.layer.isDown && !me.keys.send(Self.controlC))
        }
        #expect(HyperAsControl(layerKeys: [.capsLock, .leftControl, .rightControl]) == nil, "no Control would be left")
    }

    @Test("Another Hyper key picked while in a field: the old one is itself again, the new one works")
    func keyChanged() {
        let mac = Mac(), me = Program(mac, [.leftCommand])
        me.field(true)
        me.layerKeys = [.rightOption]
        me.tap.update(layerKeys: me.layerKeys, quickTapEscape: false)
        me.hot.sync()
        me.fields.write()
        #expect(mac.mapping == [Self.entry(.rightOption)])
        me.press(.rightOption)
        #expect(me.keys.send(Self.controlJ) && me.runs == [Key("j")])
    }

    @Test("A key another tool remaps, or makes of another key, waits, so the tip still shows; its mapping is never changed")
    func anotherTools() {
        let capsToCommand = Self.entry(.capsLock, .leftCommand)
        #expect(HyperAsControl(layerKeys: [.capsLock], foreign: [Self.entry(.capsLock, .leftControl)]) == nil)
        #expect(HyperAsControl(layerKeys: [.leftCommand], foreign: [capsToCommand]) == nil)
        #expect(HyperAsControl(layerKeys: [.leftCommand, .rightOption], foreign: [capsToCommand])?.keys == [.rightOption])
        let mac = Mac()
        mac.mapping = [capsToCommand]
        let me = Program(mac, [.leftCommand])
        me.field(true)
        #expect(mac.mapping == [capsToCommand] && me.hot.claimed.isEmpty && me.fields.control == nil)
    }

    @Test("The switch off, a password field changes no key and takes no Control shortcut", arguments: all)
    func switchOff(_ key: LayerKey) {
        let mac = Mac(), me = Program(mac, [key]), before = mac.mapping, writes = mac.writes
        me.isOn = false
        me.hot.sync()
        me.field(true)
        #expect(mac.mapping == before && mac.writes == writes && me.hot.claimed.isEmpty && me.tap.controlIsHyper == nil && !me.hot.takesHyper)
    }

    @Test("The screen locked, every key is itself for the login password, and Hyper's Control comes back after")
    func lockedScreen() {
        let mac = Mac(), me = Program(mac, [Self.shift])
        me.field(true)
        me.hot.pause(); me.fields.pause()
        #expect(mac.mapping.isEmpty && me.tap.controlIsHyper == nil)
        me.hot.resume(); me.fields.resume()
        #expect(mac.mapping == [Self.entry(Self.shift)] && me.keys.send(Self.controlC))
    }

    @Test("No key is sent as Control before the process that gives it back says it is ready; it goes with the mapping, and a Control, in no mapping, needs none", arguments: all)
    func watchedFirst(_ key: LayerKey) {
        let mac = Mac(), me = Program(mac, [key]), before = mac.mapping
        me.watch.isSlow = true
        me.field(true)
        let isControl = key == .leftControl || key == .rightControl
        #expect(mac.mapping == before && me.watch.isRunning == !isControl && me.hot.claimed.isEmpty == !isControl)
        guard !isControl else { return }
        #expect(!FileManager.default.fileExists(atPath: me.note.path))
        me.watch.says(true)
        #expect(mac.mapping == [Self.entry(key)] && me.watch.isRunning)
        me.field(false)
        #expect(mac.mapping == before && !me.watch.isRunning)

        // A field gone before its word: it goes, and its late word maps nothing.
        me.field(true)
        me.field(false)
        #expect(!me.watch.isRunning && mac.mapping == before)
    }

    @Test("That process not started, or ended: no key is sent as Control, one that is comes back, and the tip shows; the next field tries again")
    func unwatched() {
        let mac = Mac(), me = Program(mac, [.leftCommand])
        me.watch.isSlow = true
        me.field(true)
        me.watch.says(false)
        #expect(mac.mapping.isEmpty && me.fields.control == nil && me.hot.claimed.isEmpty)
        me.fields.follow(); me.fields.write()
        #expect(me.watch.starts == 1, "not over and over in one field")
        me.field(false)
        me.field(true)
        me.watch.says(true)
        #expect(mac.mapping == [Self.entry(.leftCommand)] && me.fields.control != nil)
        me.watch.says(false)
        #expect(mac.mapping.isEmpty && me.tap.controlIsHyper == nil)
    }

    @Test("Hyper pressed as the mapping is about to be written: nothing is written, the hold is kept, and it is sent as Control once the key is up")
    func pressedAtTheLastMoment() {
        let mac = Mac(), me = Program(mac, [.leftCommand])
        // The tap is told of Hyper's Control and the shortcuts are taken, just before the mapping.
        me.tap.modifiersNow = {
            if me.tap.controlIsHyper != nil, !me.tap.layer.isDown { me.press(.leftCommand) }
            return KeyEvent.flags(for: me.down)
        }
        me.field(true)
        me.tap.modifiersNow = { KeyEvent.flags(for: me.down) }
        #expect(mac.mapping.isEmpty && me.tap.layer.isDown && me.tap.controlIsHyper == nil && me.hot.claimed.isEmpty)
        me.press(.leftCommand, false)
        #expect(mac.mapping == [Self.entry(.leftCommand)])
    }

    @Test("A Control that is Hyper, pressed as the field lets go: its release reaches the app as its press did", arguments: [LayerKey.leftControl, .rightControl])
    func releasePasses(_ key: LayerKey) {
        let me = Program(Mac(), [key])
        me.field(true)
        #expect(me.press(key))
        me.secure = false
        me.tap.setControl(nil)
        #expect(me.press(key, false), "or Control stays down for the app")
        #expect(!me.press(key) && !me.press(key, false), "Hyper as ever after")
    }

    @Test("The note names the old and the new keys before a change; not written, nothing is mapped")
    func noteFirst() {
        let mac = Mac(), me = Program(mac, [.leftCommand])
        me.field(true)
        me.layerKeys = [.leftControl, .rightOption]
        me.tap.update(layerKeys: me.layerKeys, quickTapEscape: false)
        me.fields.write()
        #expect(mac.mapping == [Self.entry(.rightOption, .leftControl)])
        #expect(Set(CapsLockRemap.sentAsControl(me.note)) == [Self.entry(.leftCommand), Self.entry(.rightOption, .leftControl)])

        let blocked = Program(Mac(), [.leftCommand], note: URL(filePath: "/nowhere/note.json"))
        blocked.field(true)
        #expect(blocked.mac.mapping.isEmpty && blocked.tap.controlIsHyper == nil)
    }

    @Test("macOS not saying what is mapped is never taken for nothing mapped: nothing is written, and a key sent as Control keeps its note and its watch")
    func unreadable() {
        let mac = Mac()
        mac.mapping = [Self.othersEntry]
        let me = Program(mac, [.leftCommand])
        mac.isReadable = false
        me.field(true)
        #expect(mac.mapping == [Self.othersEntry])
        mac.isReadable = true
        me.fields.follow()
        #expect(Set(mac.mapping) == [Self.othersEntry, Self.entry(.leftCommand)])
        mac.isReadable = false
        me.fields.unmap()
        #expect(mac.mapping.count == 2 && me.watch.isRunning && !CapsLockRemap.sentAsControl(me.note).isEmpty)
        mac.isReadable = true
        me.fields.unmap()
        #expect(mac.mapping == [Self.othersEntry] && !me.watch.isRunning)
    }

    @Test("Two programs on one Mac, Caps Lock Pilot's and Command, Option or Control the key test's: neither undoes the other's mapping, in any order, a crash included",
          arguments: [[LayerKey.leftCommand], [.leftOption], [.leftControl], [.leftControl, .rightCommand]], [false, true])
    func besidePilot(_ testKeys: [LayerKey], crashes: Bool) {
        // i/o: Pilot sees the field come and go; I/O: the key test does, its O a crash when `crashes`.
        for order in ["iIoO", "iIOo", "IioO", "IiOo", "iIOIoO", "IioiOo"] {
            let mac = Mac(), pilot = Program(mac, [.capsLock]), test = Program(mac, testKeys, left: [])
            let outside = Set(mac.mapping)
            var pilotIn = false, testIn = false
            for step in order {
                switch step {
                case "i", "o": pilotIn = step == "i"; pilot.field(pilotIn)
                case "I": testIn = true; test.field(true)
                default: testIn = false; if crashes { test.crash() } else { test.field(false) }
                }
                let caps: KeyMappingEntry = pilotIn ? Self.entry(.capsLock) : .pilotCapsLockToF18
                let mine = testIn ? HyperAsControl(layerKeys: testKeys)!.entries : []
                #expect(Set(mac.mapping) == Set([caps] + mine), "\(order) at \(step)")
                if crashes, step == "O" { break }
            }
            if !crashes { #expect(Set(mac.mapping) == outside) }
        }
    }
}
