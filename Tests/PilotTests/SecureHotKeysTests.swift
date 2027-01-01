import AppKit
import Carbon.HIToolbox
import Clipboard
import CoreGraphics
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// Sven, 2026-12-16: "a hyper bind set to bitwarden command 'generate password' never works", and a web password field
/// stopped ⌘Space until the page was refreshed. The hot keys macOS still delivers run the binds. No real shortcut is registered here: `Keys` stands in for macOS.
@MainActor
@Suite("Hot keys in a password field")
struct SecureHotKeysTests {
    /// macOS's part: which shortcuts are registered, and a key pressed as it would deliver it, only to a registered one.
    @MainActor final class Keys: HotKeyRegistrar {
        var onKey: (HotKey, Bool, TimeInterval) -> Void = { _, _, _ in }
        var registered: Set<HotKey> = []
        var refused: Set<HotKey> = []
        func register(_ key: HotKey) -> Bool { !refused.contains(key) && registered.insert(key).inserted }
        var unregistered: [HotKey] = []
        func unregister(_ key: HotKey) { registered.remove(key); unregistered.append(key) }
        /// True when Pilot was told of the key; false leaves it to the password field.
        @discardableResult func send(_ key: HotKey, down: Bool = true, at: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
            // ⌥ or ⌥⇧ alone on a key that types: macOS lets it be registered and gives it to no app there.
            if key.modifiers.isDisjoint(with: [.ctrl, .cmd]), (0...50).contains(key.keyCode), ![36, 48, 49].contains(key.keyCode) { return false }
            guard registered.contains(key) else { return false }
            onKey(key, down, at)
            return true
        }
    }

    @MainActor final class Rig {
        let keys = Keys(), tap: HyperTap, hot: SecureHotKeys
        var full = true, secure = true, locked = false, running = true, clock: TimeInterval = 100, keyDown = true
        var runs: [Key] = [], releases: [Key] = []
        var binds: [Key: String] = [Key("j"): "apps.generatePassword", Key("j", .shift): "apps.passwords", Key("space"): "apps.launcher",
                                    Key("space", .leftCmd, hyper: false): "apps.launcher", Key("v", .alt, hyper: false): "apps.clipboardOptionV"]

        init(_ layerKeys: LayerKey...) {
            tap = HyperTap(layer: HyperLayer(layerKeys: layerKeys.isEmpty ? [.capsLock] : layerKeys))
            hot = SecureHotKeys(tap: tap, registrar: keys)
            tap.isBound = { [unowned self] in binds[$0] != nil }
            tap.onRun = { [unowned self] key, _ in runs.append(key) }
            tap.onRelease = { [unowned self] in releases.append($0) }
            hot.binds = { [unowned self] in binds }
            hot.isSecure = { [unowned self] in secure }
            hot.isFull = { [unowned self] in full }
            hot.isLocked = { [unowned self] in locked }
            hot.isRunning = { [unowned self] in running }
            hot.now = { [unowned self] in clock }
            tap.isSecureNow = { [unowned self] in secure }
            tap.onFieldTap = { [unowned self] in hot.quickTapped(from: $0, to: $1) }
            tap.onFieldModifiers = { [unowned self] in hot.modifiersChanged() }
            hot.sync()
        }

        static let hyper = HotKey(KeyCode.f18), j = HotKey(Key("j").keyCode)
        func hold() { keys.send(Self.hyper) }
        /// Modifier `code` changed, as macOS tells the tap, with `flags` every one held after it.
        func modifier(_ code: Int64, _ flags: UInt64, own: Bool = false) {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true)!
            event.type = .flagsChanged
            event.flags = CGEventFlags(rawValue: flags)
            if own { event.setIntegerValueField(.eventSourceUserData, value: HyperTap.ownEventMark) }
            _ = tap.handle(type: .flagsChanged, event: event)
        }
    }

    @Test("With the switch on every bind runs there but one with Option alone on a key that types, which macOS keeps for the password; a key that types alone or with Shift is never taken")
    func everyBindRuns() {
        let rig = Rig(), kept = [Key("v", .alt, hyper: false), Key("e", [.alt, .shift], hyper: false)]
        let plain = [Key("d", .cmd, hyper: false), Key("f5", .ctrl, hyper: false), Key("v", [.alt, .cmd], hyper: false),
                     Key("up", .alt, hyper: false), Key("f5", .alt, hyper: false), Key("space", .alt, hyper: false)]
        for key in plain + kept + [Key("a", hyper: false), Key("a", .shift, hyper: false)] { rig.binds[key] = "apps.notes" }
        rig.hot.sync()
        for key in kept + plain {
            let hotKey = HotKey(key.keyCode, key.modifiers)
            #expect(rig.keys.registered.contains(hotKey) && rig.keys.send(hotKey) == !kept.contains(key))
        }
        #expect(rig.runs == plain)
        rig.modifier(KeyCode.leftCommand, KeyEvent.flags(for: .leftCmd))
        rig.keys.send(HotKey(Key("space").keyCode, .cmd))
        rig.keys.send(HotKey(Key("j").keyCode, SecureHotKeys.chord))
        #expect(rig.runs.suffix(2) == [Key("space", .leftCmd, hyper: false), Key("j")])
        #expect(rig.keys.registered.allSatisfy { $0.keyCode == KeyCode.f18 || !$0.modifiers.isDisjoint(with: SecureHotKeys.chord) },
                "nothing that types a plain character stands registered")
    }

    @Test("The switch off, the launcher, the clipboard's ⌘ or ⌃ and the ⌃⌥⌘ chords are all Pilot takes there")
    func switchOff() {
        let rig = Rig()
        #expect(rig.hot.takesHyper && rig.keys.registered.contains(Rig.hyper))
        rig.full = false
        rig.hot.sync()
        #expect(rig.keys.registered == [HotKey(Key("space").keyCode, .cmd), HotKey(Key("j").keyCode, SecureHotKeys.chord),
                                        HotKey(Key("j").keyCode, SecureHotKeys.chord.union(.shift)), HotKey(Key("space").keyCode, SecureHotKeys.chord)])
        for key in rig.keys.registered { rig.keys.send(key); rig.keys.send(key, down: false) }
        #expect(Set(rig.runs) == [Key("space", .leftCmd, hyper: false), Key("j"), Key("j", .shift), Key("space")] && !rig.hot.takesHyper && !rig.tap.layer.isDown)
        rig.secure = false
        rig.hot.secureInputChanged()
        #expect(rig.keys.registered.isEmpty, "out of a field nothing is taken, the Hyper key's own neither")
    }

    @Test("Secure input off, the hot keys run nothing: the tap takes the press, so no bind runs twice")
    func tapAloneWhenNotSecure() {
        let rig = Rig()
        rig.secure = false
        rig.hold()
        rig.keys.send(HotKey(Key("space").keyCode, .cmd))
        #expect(rig.runs.isEmpty && !rig.keys.registered.contains(Rig.j))
        rig.hot.secureInputChanged()
        #expect(rig.keys.registered.allSatisfy { $0.keyCode == KeyCode.f18 }, "no shortcut is taken outside a password field: right ⌘Space stays another app's")
    }

    @Test("A press there leaves no line, no count and no name behind; the same press anywhere else does")
    func leavesNoTrace() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let log = PressLog(today: DayFile(url: dir.appending(path: "today.json")), counts: PressCountStore(url: dir.appending(path: "counts.json")))
        log.load()
        let hyper = ControlRig(), rig = hyper.rig
        // As the engine wires it.
        rig.tap.onRun = { [unowned rig] key, autorepeat in
            log.ran(key, id: "apps.generatePassword", label: "Generate a password", autorepeat: autorepeat, unseen: rig.tap.isUnseen)
        }
        rig.tap.onUnbound = { [unowned rig] key, _ in log.unbound(key, unseen: rig.tap.isUnseen) }
        hyper.control(true)
        #expect(rig.keys.send(ControlRig.j))
        rig.keys.send(ControlRig.j, down: false)
        rig.tap.isBound = { _ in false }
        rig.keys.send(ControlRig.j)
        #expect(log.recent.isEmpty && log.today == TodayPresses() && log.counts == PressCounts(counts: [:]))
        rig.tap.isBound = { _ in true }
        _ = rig.tap.route(KeyEvent(kind: .keyDown, keyCode: Rig.j.keyCode, time: rig.clock))
        #expect(log.recent.count == 1 && log.counts == PressCounts(counts: ["apps.generatePassword": 1]))
    }

    @Test("A modifier as Hyper is never registered by itself; Caps Lock is, for the early look")
    func modifierAloneStaysFree() {
        for key in LayerKey.allCases where key.side != nil {
            #expect(Rig(key).keys.registered.allSatisfy { !$0.modifiers.isEmpty })
        }
    }

    // MARK: Hyper comes as one Control key, which the tap still sees

    @MainActor final class ControlRig {
        let rig: Rig
        static let j = HotKey(Key("j").keyCode, .ctrl), shiftJ = HotKey(Key("j").keyCode, [.ctrl, .shift]), c = HotKey(Key("c").keyCode, .ctrl)

        init(_ rig: Rig = Rig()) {
            self.rig = rig
            let control = HyperAsControl(layerKeys: rig.tap.layer.layerKeys)!
            rig.tap.modifiersNow = { [unowned rig] in rig.keyDown ? KeyEvent.flags(for: control.side.side!) : 0 }
            rig.tap.setControl(control)
            rig.tap.onLayerChange = { [unowned self] _ in hop() }
            rig.tap.onOtherControl = { [unowned self] in hop() }
            rig.hot.follow()
        }

        /// As the engine's `hopping`: the main thread's turn comes later, when a test says so (`drain`).
        private func hop() { if isLate { waiting += 1 } else { rig.hot.follow() } }
        var isLate = false, waiting = 0
        func drain() { isLate = false; if waiting > 0 { waiting = 0; rig.hot.follow() } }

        /// A Control going down or up as macOS tells the tap; false: the tap kept it from the app.
        @discardableResult func control(_ down: Bool, right: Bool = true) -> Bool {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(right ? KeyCode.rightControl : KeyCode.leftControl), keyDown: down)!
            event.type = .flagsChanged
            event.flags = CGEventFlags(rawValue: down ? KeyEvent.flags(for: right ? .rightCtrl : .leftCtrl) : 0)
            return rig.tap.handle(type: .flagsChanged, event: event) != nil
        }
    }

    @Test("Right Control as Hyper: Hyper+J and Hyper+Shift+J run, Hyper+C with no bind does nothing, and no bare key is ever claimed")
    func controlRuns() {
        let hyper = ControlRig(), rig = hyper.rig
        #expect(hyper.control(true), "Control goes on to macOS")
        #expect(rig.hot.claimed.allSatisfy { !$0.modifiers.isDisjoint(with: .ctrl) } && !rig.keys.send(Rig.j))
        rig.keys.send(ControlRig.j); rig.keys.send(ControlRig.j, down: false)
        rig.keys.send(ControlRig.shiftJ); rig.keys.send(ControlRig.shiftJ, down: false)
        #expect(rig.keys.send(ControlRig.c), "⌃C never reaches the app under Hyper")
        #expect(rig.keys.send(HotKey(ControlRig.c.keyCode, [.ctrl, .shift])), "nor ⌃⇧C, from Hyper+Shift+C with no bind")
        hyper.control(false)
        #expect(rig.runs == [Key("j"), Key("j", .shift)] && rig.releases == rig.runs)
        #expect(!rig.tap.layer.isDown)
    }

    /// Hyper as Control with its quick tap on, and the launcher opened from the field a second ago. macOS's last-key time is
    /// as 27.2.1 tells it (2026-12-16): half a second coarse, and only at the next half second.
    @MainActor final class TapRig {
        let rig = Rig(), hyper: ControlRig
        var escapes = 0, panel = false
        /// When each key went down, told to Pilot or not.
        var downs: [TimeInterval] = []
        private var waiting: [(TimeInterval, @MainActor () -> Void)] = [], ahead: TimeInterval = 0

        init(refused: Set<HotKey> = []) {
            let before = ProcessInfo.processInfo.systemUptime - 1
            downs = [before]
            rig.keys.refused = refused
            hyper = ControlRig(rig)
            rig.hot.now = { [unowned self] in ProcessInfo.processInfo.systemUptime + ahead }
            rig.hot.sinceLastKey = { [unowned self] in
                let now = rig.hot.now()
                return now - (downs.map { ($0 / 0.5).rounded(.down) * 0.5 }.filter { $0 + 0.5 <= now }.max() ?? 0)
            }
            rig.hot.isPanelKey = { [unowned self] in panel }
            rig.keys.send(HotKey(Key("space").keyCode, .cmd), at: before)
            rig.tap.update(layerKeys: [.capsLock], quickTapEscape: true)
            rig.tap.cancelsDictationOnEscape = true   // an Escape comes here, never to the Mac
            rig.tap.onDictationEscape = { [unowned self] in escapes += 1 }
            rig.hot.after = { [unowned self] seconds, run in waiting.append((seconds, run)) }
        }
        func waits(_ run: @escaping @MainActor () -> Void) { waiting.append((0.5, run)) }
        /// Every moment Pilot waits passes.
        func settle() {
            while !waiting.isEmpty { let (seconds, run) = waiting.removeFirst(); ahead += seconds; run() }
            ahead = 0
        }
    }

    @Test("A quick tap of Hyper closes the launcher opened from a password field, at once and each time, also after a hold that ran a bind")
    func quickTapIsEscape() {
        let it = TapRig()
        it.panel = true
        it.hyper.control(true); it.hyper.control(false); it.settle()
        #expect(it.escapes == 1 && !it.rig.tap.layer.isDown)
        it.downs.append(ProcessInfo.processInfo.systemUptime)
        it.hyper.control(true); it.rig.keys.send(ControlRig.j); it.hyper.control(false); it.settle()
        #expect(it.escapes == 1)
        usleep(60_000)   // the next press is a later one
        it.hyper.control(true); it.hyper.control(false); it.settle()
        #expect(it.escapes == 2)
    }

    @Test("In the field itself a quick tap is Escape too, once macOS's last-key time shows no key went by under it")
    func quickTapInTheField() {
        let it = TapRig()
        it.hyper.control(true); it.hyper.control(false); it.settle()
        #expect(it.escapes == 1)
    }

    @Test("Only the launcher and the clipboard are closed by Escape and nothing more; a bare panel, as the terminal drop's, passes it on")
    func onlyClosesOnEscape() throws {
        testApp()
        func closes(_ panel: NSPanel) -> Bool { (panel as? KeyPanel)?.onlyClosesOnEscape == true }
        let store = try ClipboardStore(path: FileManager.default.temporaryDirectory.appending(path: "pilot-panel-\(UUID().uuidString).sqlite"))
        #expect(closes(PilotMenu.makePanel(MenuModel(nav: MenuNavigator(entries: [])))))
        #expect(closes(ClipboardHistory.makePanel(PanelModel(store: store), returnCopies: false)))
        #expect(!closes(HUD.makePanel(Text("x"))))
        #expect(!closes(KeyPanel()))
    }

    enum NoEscape: CaseIterable { case bound, unbound, toldLate, shift, shiftBefore, capsLock, volume, releaseLost, macOSTookIt, stoodAside, movedOn, fieldClosed, refused, locked, heldAgain }

    @Test("No Escape after any key under the hold, told late too, nor when one may have gone by unseen", arguments: NoEscape.allCases)
    func noEscape(_ why: NoEscape) {
        let it = TapRig(refused: why == .refused ? [ControlRig.c] : []), hyper = it.hyper, rig = it.rig
        let shift = KeyEvent.flags(for: .leftShift), control = KeyEvent.flags(for: .rightCtrl)
        if why == .stoodAside { rig.hot.stepAside() }
        if why == .shiftBefore { rig.modifier(56, shift); rig.hot.follow() }
        hyper.control(true)
        let during = ProcessInfo.processInfo.systemUptime
        switch why {
        case .bound: rig.keys.send(ControlRig.j)
        case .unbound: rig.keys.send(ControlRig.c)
        case .shift: rig.modifier(56, shift | control); rig.modifier(56, control)
        case .shiftBefore: rig.modifier(56, control)
        case .capsLock: rig.modifier(57, control | 0x10000)
        case .volume:
            let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                           context: nil, subtype: 8, data1: 0xA00, data2: -1)!.cgEvent!
            _ = rig.tap.handle(type: event.type, event: event)
        case .releaseLost: hyper.control(true)
        case .macOSTookIt: it.downs.append(during)
        default: break
        }
        hyper.control(false)
        switch why {
        case .toldLate: rig.keys.send(ControlRig.c, at: during)
        case .locked: rig.locked = true
        case .heldAgain: hyper.control(true)
        case .movedOn: rig.hot.after = { _, run in rig.hot.place = { .init(app: 2) }; it.waits(run) }
        case .fieldClosed: rig.hot.after = { _, run in rig.secure = false; it.waits(run) }
        default: break
        }
        it.settle()
        #expect(it.escapes == 0)
    }

    @Test("A password field that took the keyboard under the hold, Pilot not told yet: no Escape, as its keys went by unseen")
    func fieldOpensUnderHold() {
        let it = TapRig()
        it.rig.tap.setControl(nil)
        it.rig.tap.update(layerKeys: [.rightCommand], quickTapEscape: true)
        it.rig.modifier(KeyCode.rightCommand, KeyEvent.flags(for: .rightCmd))
        it.rig.modifier(KeyCode.rightCommand, 0)
        it.settle()
        #expect(it.escapes == 0 && !it.rig.tap.layer.isDown)
    }

    @Test("With the switch off a quick tap is the tap's to say, as before")
    func quickTapSwitchOff() {
        let it = TapRig()
        it.rig.full = false
        it.hyper.control(true); it.hyper.control(false)
        #expect(it.escapes == 1)
    }

    @Test("A bind on left ⌥ leaves right ⌥ to the field: let go while that is held, and a faster press runs nothing")
    func oneSide() {
        let rig = Rig(), up = Key("up", .leftAlt, hyper: false), key = HotKey(up.keyCode, .alt)
        func hold(_ held: Modifiers) { rig.modifier(KeyCode.leftOption, KeyEvent.flags(for: held)) }
        rig.binds[up] = "system.missionControl"
        rig.hot.sync()
        for other in [Modifiers.rightAlt, .alt] {
            hold(other)
            #expect(rig.keys.send(key) && rig.runs.isEmpty)
            #expect(!rig.keys.send(key) && rig.keys.registered.contains(HotKey(Key("v").keyCode, .alt)), "the next is the field's; a bind on either side stays")
            hold([])
            rig.hot.modifiersChanged()
        }
        hold(.leftAlt)
        let pressed = ProcessInfo.processInfo.systemUptime
        hold([])
        #expect(rig.keys.send(key, at: pressed) && rig.runs == [up], "told once ⌥ is up already, it is still left ⌥'s")
        hold(.leftAlt)
        for flags in [KeyEvent.flags(for: .leftShift), KeyEvent.flags(for: [.leftShift, .leftCmd]), KeyEvent.flags(for: .leftShift), 0] { rig.modifier(56, flags, own: true) }
        rig.hot.modifiersChanged()
        #expect(rig.keys.send(key) && rig.runs == [up, up], "⌥ still held after a key Pilot typed itself")
    }

    @Test("At the lock screen Hyper runs nothing")
    func lockedScreen() {
        let hyper = ControlRig(), rig = hyper.rig
        rig.locked = true
        hyper.control(true)
        #expect(rig.keys.send(ControlRig.j) && rig.runs.isEmpty)
    }

    @Test("Caps Lock and right Shift both Hyper: Hyper+Shift+J keeps its Shift")
    func shiftBesideRightShift() {
        let hyper = ControlRig(Rig(.capsLock, .custom(KeyCode.rightShift))), rig = hyper.rig
        hyper.control(true)
        rig.keys.send(ControlRig.shiftJ)
        #expect(rig.runs == [Key("j", .shift)])
    }

    @Test("A held key told again and again runs its bind once")
    func repeats() {
        let hyper = ControlRig(), rig = hyper.rig
        var repeated: [Bool] = []
        rig.tap.onRun = { repeated.append($1) }
        hyper.control(true)
        for _ in 0..<60 { rig.keys.send(ControlRig.j); rig.clock += 0.1 }
        #expect(repeated.count == 60 && repeated.count { !$0 } == 1)
    }

    @Test("A key pressed before Pilot's main thread has its turn after Hyper never reaches the app as Control+C, D, Z, \\ or ⌃⌘Q, bound or not, with Shift, Option or Command")
    func fastPressNeverLeaks() {
        let hyper = ControlRig(), rig = hyper.rig
        hyper.isLate = true
        hyper.control(true)
        for key in ["c", "d", "z", "\\", "q", "j"] {
            for held: Modifiers in [[], .shift, .alt, .cmd, [.shift, .cmd]] {
                let sent = HotKey(Key(key).keyCode, held.union(.ctrl))
                #expect(rig.keys.send(sent), "\(key) with \(held) went to the app with Control held")
                rig.keys.send(sent, down: false)
            }
        }
        #expect(rig.runs == [Key("j"), Key("j", .shift)])
    }

    @Test("The Control shortcuts stand while the key mapping is written, on the way in and on the way out; a refused one puts them back as they were")
    func claimedAroundTheMapping() {
        let hyper = ControlRig(), rig = hyper.rig
        func standsWhile(_ key: LayerKey?, wrote: Bool) -> Bool? {
            let control = key.flatMap { HyperAsControl(layerKeys: [$0]) }
            var stood: Bool?
            #expect(rig.hot.send(as: control) { stood = rig.keys.registered.contains(ControlRig.c); return wrote } == wrote)
            return stood
        }
        #expect(standsWhile(nil, wrote: false) == true && rig.keys.registered.contains(ControlRig.c), "not taken back: Caps Lock is still Control")
        #expect(standsWhile(nil, wrote: true) == true && !rig.keys.registered.contains(ControlRig.c), "gone only after Caps Lock was itself")
        #expect(standsWhile(.capsLock, wrote: false) == true && !rig.keys.registered.contains(ControlRig.c))
        #expect(standsWhile(.capsLock, wrote: true) == true && rig.keys.registered.contains(ControlRig.c))
    }

    @Test("A bind changed or the switch turned off while Caps Lock still comes as Control never lets a shortcut go")
    func syncKeepsThem() {
        let rig = ControlRig().rig
        rig.keys.unregistered = []
        rig.binds[Key("k")] = "apps.notes"
        rig.hot.sync()
        rig.full = false
        rig.hot.sync()
        #expect(rig.keys.unregistered.allSatisfy { $0.modifiers.isDisjoint(with: .ctrl) } && rig.keys.registered.contains(ControlRig.c))
    }

    @Test("An arrow, F key, keypad or navigation key with no bind never reaches the app with Hyper's Control", arguments: [kVK_LeftArrow, kVK_UpArrow, kVK_F2, kVK_F12, kVK_ANSI_KeypadEnter, kVK_ANSI_Keypad1, kVK_Home, kVK_PageDown, kVK_ForwardDelete, kVK_Return])
    func otherKeysStay(_ code: Int) {
        let hyper = ControlRig(), rig = hyper.rig
        hyper.control(true)
        for held: Modifiers in [[], .shift, .cmd] { #expect(rig.keys.send(HotKey(Int64(code), held.union(.ctrl)))) }
        #expect(rig.runs.isEmpty)
    }

    @Test("Hyper+J over before the main thread's turn still runs its bind, as it was pressed under Hyper; with Option it does nothing, and a key from before Hyper runs nothing")
    func judgedByThePress() {
        let hyper = ControlRig(), rig = hyper.rig, before = ProcessInfo.processInfo.systemUptime - 1
        hyper.isLate = true
        hyper.control(true)
        #expect(rig.keys.send(ControlRig.j, at: before) && rig.runs.isEmpty, "left Control's, told late")
        let pressed = ProcessInfo.processInfo.systemUptime
        hyper.control(false)
        rig.keyDown = false
        rig.keys.send(ControlRig.shiftJ, at: pressed); rig.keys.send(ControlRig.shiftJ, down: false, at: pressed)
        #expect(rig.runs == [Key("j", .shift)] && rig.releases == rig.runs)
        #expect(rig.keys.send(HotKey(ControlRig.j.keyCode, [.ctrl, .alt]), at: pressed) && rig.keys.send(ControlRig.j) && rig.runs.count == 1)
    }

    @Test("The other Control held with Hyper counts: Hyper+Ctrl+J is never Hyper+J, whichever went down first, with Shift, Option or Command too; over before the main thread's turn, only a press that was Hyper+J runs as it",
          arguments: [LayerKey.capsLock, .leftControl, .rightCommand], [true, false])
    func otherControlCounts(_ key: LayerKey, hyperFirst: Bool) {
        let isLeft = key == .leftControl, own = KeyEvent.flags(for: isLeft ? .leftCtrl : .rightCtrl), other = KeyEvent.flags(for: isLeft ? .rightCtrl : .leftCtrl)
        let (ownCode, otherCode) = isLeft ? (KeyCode.leftControl, KeyCode.rightControl) : (KeyCode.rightControl, KeyCode.leftControl)
        func held(late: Bool = false, _ check: (Rig, @escaping () -> Void) -> Void) {
            let hyper = ControlRig(Rig(key)), rig = hyper.rig
            rig.tap.isBound = { $0.keyCode == Rig.j.keyCode }
            if hyperFirst { rig.modifier(ownCode, own) } else { rig.modifier(otherCode, other) }
            rig.modifier(hyperFirst ? otherCode : ownCode, own | other)
            hyper.isLate = late
            check(rig) { rig.modifier(otherCode, own); rig.modifier(ownCode, 0); rig.keyDown = false }
        }
        for more: Modifiers in [[], .shift, .alt, .cmd] {
            held { rig, _ in
                #expect(rig.keys.send(HotKey(Rig.j.keyCode, more.union(.ctrl))) && rig.runs == [Key("j", more.union(.ctrl))], "with \(more)")
            }
        }
        // ⌃⌥⌘ are Hyper themselves, so with all three held beside it the press is Hyper+J.
        for (more, runs) in [([], []), (.shift, []), ([.alt, .cmd], [Key("j")])] as [(Modifiers, [Key])] {
            held(late: true) { rig, letGo in
                let pressed = ProcessInfo.processInfo.systemUptime
                letGo()
                #expect(rig.keys.send(HotKey(Rig.j.keyCode, more.union(.ctrl)), at: pressed) && rig.runs == runs, "told late, with \(more)")
            }
        }
    }

    @Test("Hyper+Option+Command+J over before the main thread's turn is not the ⌃⌥⌘J that stands for Hyper+J")
    func lateOptionCommandIsNoChord() {
        let hyper = ControlRig(), rig = hyper.rig
        hyper.isLate = true
        hyper.control(true)
        let pressed = ProcessInfo.processInfo.systemUptime
        hyper.control(false)
        rig.keyDown = false
        #expect(rig.keys.send(HotKey(Rig.j.keyCode, SecureHotKeys.chord), at: pressed) && rig.runs.isEmpty)
        #expect(rig.keys.send(HotKey(Rig.j.keyCode, SecureHotKeys.chord)) && rig.runs == [Key("j")], "⌃⌥⌘J itself still is")
    }

    @Test("A ⌃ shortcut Pilot types goes through: the shortcuts step aside for it and come back, never with Hyper held")
    func stepsAside() {
        let hyper = ControlRig(), rig = hyper.rig
        var back: [@MainActor () -> Void] = []
        rig.hot.after = { _, run in back.append(run) }
        rig.hot.stepAside()
        #expect(!rig.keys.send(ControlRig.c) && back.count == 1)
        back.first?()
        #expect(rig.keys.registered.contains(ControlRig.c))
        hyper.control(true)
        rig.hot.stepAside()
        #expect(rig.keys.registered.contains(ControlRig.c) && back.count == 1)
        // A bind's own shortcut does the same for the key Pilot types, so a paste still pastes.
        let optionV = HotKey(Key("v").keyCode, .alt)
        rig.hot.stepAside(for: optionV)
        #expect(!rig.keys.registered.contains(optionV))
        back.last?()
        #expect(rig.keys.registered.contains(optionV))
    }

    @Test("A Hyper press the tap missed runs nothing and reaches nobody: Control+C stays taken while right Control is down")
    func missedHyperDoesNothing() {
        let rig = ControlRig().rig
        #expect(rig.keys.send(ControlRig.j) && rig.keys.send(ControlRig.c) && rig.keys.send(ControlRig.c) && rig.runs.isEmpty)
        // Hyper up again before the main thread had its turn: no Control is down, and the next press is still caught.
        rig.keyDown = false
        #expect(rig.keys.send(ControlRig.c) && rig.keys.send(ControlRig.c))
    }

    @Test("Left Control's ⌃C faster than Pilot's main thread is lost once, the next one is the terminal's, and Hyper's are taken again after it")
    func fastLeftControl() {
        let hyper = ControlRig(), rig = hyper.rig
        hyper.isLate = true
        hyper.control(true, right: false)
        rig.keyDown = false   // no right Control down
        #expect(rig.keys.send(ControlRig.c) && !rig.keys.send(ControlRig.c) && rig.runs.isEmpty)
        hyper.drain()
        hyper.control(false, right: false)
        #expect(rig.keys.registered.contains(ControlRig.c))
    }

    @Test("Left Control's own ⌃C and ⌃J stay the app's, with a password field stuck on, after a lost Hyper release too")
    func leftControlStays() {
        let hyper = ControlRig(), rig = hyper.rig
        hyper.control(true, right: false)
        #expect(!rig.tap.layer.isDown && rig.hot.claimed.isEmpty && !rig.keys.send(ControlRig.c) && !rig.keys.send(ControlRig.j))

        // Hyper's release lost before it: left Control's press carries no right Control.
        hyper.control(false, right: false)
        hyper.control(true)
        hyper.control(true, right: false)
        #expect(!rig.tap.layer.isDown && rig.hot.claimed.isEmpty && !rig.keys.send(ControlRig.c))
    }

    @Test("The shortcuts go with the mapping, and with the tap: off, paused or the screen locked, every Control key is the app's", arguments: [0, 1, 2])
    func controlLetsGo(_ way: Int) {
        let rig = ControlRig().rig
        #expect(rig.keys.registered.contains(ControlRig.c))
        switch way {
        case 0: rig.tap.setControl(nil); rig.hot.follow()
        case 1: rig.running = false; rig.hot.sync()
        default: rig.hot.pause()
        }
        #expect(rig.hot.claimed.isEmpty && !rig.keys.send(ControlRig.c))
    }

    @Test("Pilot gone in a field: the keys it noted are themselves again and every other mapping stays, looked at again until macOS says so; with no note, another Pilot's, or the key put back already, nothing is written")
    func putsBack() {
        let note = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let sent = KeyMappingEntry(src: LayerKey.capsLock.hidUsage, dst: LayerKey.rightControl.hidUsage)
        let left = KeyMappingEntry(src: LayerKey.rightOption.hidUsage, dst: LayerKey.leftControl.hidUsage)
        let other = KeyMappingEntry(src: LayerKey.leftOption.hidUsage, dst: LayerKey.leftCommand.hidUsage)
        var written: [[KeyMappingEntry]] = [], mapping = [sent, left, other], reads: [Bool] = [], takes: [Bool] = []
        func putBack(from pid: pid_t = getpid()) -> Bool {
            CapsLockRemap.putBack(from: pid, note: note, current: { reads.isEmpty || reads.removeFirst() ? mapping : nil },
                                  set: { written.append($0); if takes.isEmpty || takes.removeFirst() { mapping = $0 }; return true }, wait: { _ in })
        }
        #expect(putBack() && written.isEmpty, "no note")
        #expect(CapsLockRemap.note([sent, left], at: note))
        #expect(putBack(from: 1) && written.isEmpty, "another Pilot's")
        #expect(putBack() && written == [[other]])
        #expect(putBack() && written.count == 1, "back already")

        // A read that failed is no answer, and a write another program wrote over is done again.
        mapping = [sent, other]; written = []; reads = [false]; takes = [false]
        #expect(putBack() && mapping == [other] && written.count == 2)
        mapping = [sent]; reads = Array(repeating: false, count: 20)
        #expect(!putBack() && mapping == [sent])
    }

    @Test("A note from 1.7.1 names its keys alone: each was sent as right Control")
    func olderNote() throws {
        let note = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data(#"{"pid":7,"keys":[\#(LayerKey.capsLock.hidUsage)]}"#.utf8).write(to: note)
        #expect(CapsLockRemap.sentAsControl(note, by: 7) == [KeyMappingEntry(src: LayerKey.capsLock.hidUsage, dst: LayerKey.rightControl.hidUsage)])
    }

    /// PILOT_HOTKEYS=1 alone: it takes every Control shortcut on this Mac for a moment.
    @Test("What taking and letting go every Control shortcut costs, macOS's own", .enabled(if: ProcessInfo.processInfo.environment["PILOT_HOTKEYS"] == "1"))
    func cost() {
        let keys = CarbonHotKeys(), clock = ContinuousClock(), all = SecureHotKeys.controls
        for _ in 0..<5 {
            var taken: [HotKey] = []
            let claim = clock.measure { taken = all.filter { keys.register($0) } }
            let letGo = clock.measure { taken.forEach(keys.unregister) }
            print("controls \(all.count) taken \(taken.count) claim \(claim) let go \(letGo)")
        }
        print("clock: event time less uptime \(GetCurrentEventTime() - ProcessInfo.processInfo.systemUptime) s")
    }

    @Test("One hold goes out of the field and back, its keys the tap's in between; a release macOS never told of takes no plain key after")
    func controlEnds() {
        let hyper = ControlRig(), rig = hyper.rig
        hyper.control(true)
        rig.secure = false
        rig.hot.secureInputChanged()
        let j = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(Key("j").keyCode), keyDown: true)!
        j.flags = CGEventFlags(rawValue: KeyEvent.flags(for: .rightCtrl))
        #expect(rig.tap.handle(type: .keyDown, event: j) == nil && rig.runs == [Key("j")], "Hyper+J, not Hyper+Control+J")
        rig.secure = true
        rig.hot.secureInputChanged()
        #expect(rig.keys.send(ControlRig.j) && rig.runs == [Key("j"), Key("j")], "back in the field on the same hold")

        rig.keyDown = false
        rig.secure = false
        rig.hot.secureInputChanged()
        j.flags = []
        #expect(rig.tap.handle(type: .keyDown, event: j) != nil && rig.runs.count == 2 && !rig.tap.layer.isDown, "typed, with Hyper long up")
    }

    @Test("Hyper pressed before Pilot knows of the field asks for a look and runs nothing")
    func controlEarly() {
        let rig = Rig()
        var looks = 0
        rig.hot.onEarly = { looks += 1 }
        rig.hold()
        rig.keys.send(Rig.hyper, down: false)
        #expect(looks == 1 && rig.hot.claimed.isEmpty && !rig.tap.layer.isDown)
    }
}
