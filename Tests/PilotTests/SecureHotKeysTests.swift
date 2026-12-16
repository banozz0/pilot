import Carbon.HIToolbox
import CoreGraphics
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
        var onKey: (HotKey, Bool, TimeInterval) -> Void = { _, _, _ in }
        var registered: Set<HotKey> = []
        func register(_ key: HotKey) -> Bool { registered.insert(key).inserted }
        var unregistered: [HotKey] = []
        func unregister(_ key: HotKey) { registered.remove(key); unregistered.append(key) }
        /// True when Pilot was told of the key; false leaves it to the password field.
        @discardableResult func send(_ key: HotKey, down: Bool = true, at: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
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

        init(_ layerKeys: LayerKey..., path: SecureHotKeys.Path = .letters) {
            tap = HyperTap(layer: HyperLayer(layerKeys: layerKeys.isEmpty ? [.capsLock] : layerKeys))
            hot = SecureHotKeys(tap: tap, registrar: keys, path: path)
            tap.isBound = { [unowned self] in binds[$0] != nil }
            tap.onRun = { [unowned self] key, _ in runs.append(key) }
            tap.onRelease = { [unowned self] in releases.append($0) }
            hot.binds = { [unowned self] in binds }
            hot.isSecure = { [unowned self] in secure }
            hot.isFull = { [unowned self] in full }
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

    @Test("The switch off, the launcher, the clipboard's ⌘ or ⌃ and the ⌃⌥⌘ chords are all Pilot takes there, on either path", arguments: [SecureHotKeys.Path.control, .letters])
    func switchOff(_ path: SecureHotKeys.Path) {
        let rig = Rig(path: path)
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
        let rig = Rig()
        // As the engine wires it.
        rig.tap.onRun = { [unowned rig] key, autorepeat in
            log.ran(key, id: "apps.generatePassword", label: "Generate a password", autorepeat: autorepeat, unseen: rig.tap.isUnseen)
        }
        rig.tap.onUnbound = { [unowned rig] key, _ in log.unbound(key, unseen: rig.tap.isUnseen) }
        rig.hold()
        rig.keys.send(Rig.j)
        rig.keys.send(Rig.j, down: false)
        rig.tap.isBound = { _ in false }
        rig.keys.send(Rig.j)
        #expect(log.recent.isEmpty && log.today == TodayPresses() && log.counts == PressCounts(counts: [:]))
        rig.tap.isBound = { _ in true }
        _ = rig.tap.route(KeyEvent(kind: .keyDown, keyCode: Rig.j.keyCode, time: rig.clock))
        #expect(log.recent.count == 1 && log.counts == PressCounts(counts: ["apps.generatePassword": 1]))
    }

    @Test("The Hyper key never reads down, as macOS may hide its state there: a hold ends after its first bind, or within a second")
    func unreadHold() {
        let rig = Rig()
        rig.keyDown = false
        rig.hold()
        rig.hot.check()
        rig.keys.send(Rig.j)
        #expect(rig.runs == [Key("j")] && rig.keys.registered.contains(Rig.j), "J stays Pilot's while it is down, so it never repeats into the field")
        #expect(!rig.keys.send(Rig.shiftJ), "every other letter is the field's again")
        rig.keys.send(Rig.j, down: false)
        #expect(!rig.keys.send(Rig.j) && rig.hot.claimed.isEmpty && !rig.tap.layer.isDown)

        rig.keys.send(Rig.hyper, down: false)
        rig.hold()
        rig.clock += SecureHotKeys.unread
        rig.hot.check()
        #expect(rig.hot.claimed.isEmpty && !rig.keys.send(Rig.j) && rig.runs.count == 1)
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

    @Test("A short hold sends no Escape: macOS never says whether a key with no bind was typed under it")
    func noQuickTap() {
        let rig = Rig()
        var escapes = 0
        rig.tap.update(layerKeys: [.capsLock], quickTapEscape: true)
        rig.tap.cancelsDictationOnEscape = true   // an Escape would come here, never to the Mac
        rig.tap.onDictationEscape = { escapes += 1 }
        rig.hold()
        rig.keys.send(Rig.hyper, down: false)
        #expect(escapes == 0 && !rig.tap.layer.isDown)
    }

    @Test("Hyper pressed again at once after a release macOS never told of is a new hold")
    func againAfterALostRelease() {
        let rig = Rig()
        rig.hold()
        rig.hot.check()
        rig.keyDown = false
        rig.hot.check()
        rig.keyDown = true
        rig.hold()
        rig.keys.send(Rig.j)
        #expect(rig.runs == [Key("j")])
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

    @Test("A modifier as Hyper waits: nothing is claimed, so right Command's Hyper+V never takes a paste")
    func modifierHyperWaits() {
        for key in LayerKey.allCases where key.side != nil {
            #expect(Rig(key).keys.registered.allSatisfy { $0.modifiers.isSuperset(of: SecureHotKeys.chord) || $0.keyCode == Key("space").keyCode })
        }
    }

    @Test("Caps Lock and right Shift both Hyper: Hyper+Shift+J keeps its Shift")
    func shiftBesideRightShift() {
        let rig = Rig(.capsLock, .custom(KeyCode.rightShift))
        rig.hold()
        rig.keys.send(Rig.shiftJ)
        #expect(rig.runs == [Key("j", .shift)])
    }

    @Test("Key binds off, the launcher alone on ⌘Space: a Hyper press still comes up, so no key is swallowed after it")
    func noLettersStillLetsGo() {
        let rig = Rig()
        rig.binds = [Key("space", .leftCmd, hyper: false): "apps.launcher"]
        rig.hot.sync()
        rig.hold()
        #expect(rig.tap.layer.isDown)
        rig.keys.send(Rig.hyper, down: false)
        #expect(!rig.tap.layer.isDown)
    }

    @Test("A held key told again and again runs its bind once, and a repeating Hyper never outlasts the longest hold")
    func repeats() {
        let rig = Rig()
        var repeated: [Bool] = []
        rig.tap.onRun = { repeated.append($1) }
        rig.hold()
        rig.keys.send(Rig.j)
        for _ in 0..<60 { rig.clock += 0.1; rig.keys.send(Rig.hyper); rig.keys.send(Rig.j) }
        #expect(repeated.count { !$0 } == 1 && rig.hot.claimed.isEmpty && !rig.tap.layer.isDown)
    }

    // MARK: Path.control: the Hyper key comes as right Control, which the tap still sees

    @MainActor final class ControlRig {
        let rig = Rig(path: .control)
        static let j = HotKey(Key("j").keyCode, .ctrl), shiftJ = HotKey(Key("j").keyCode, [.ctrl, .shift]), c = HotKey(Key("c").keyCode, .ctrl)

        init() {
            let rig = rig
            rig.tap.setControl(.capsLock)
            rig.tap.modifiersNow = { [unowned rig] in rig.keyDown ? KeyEvent.flags(for: .rightCtrl) : 0 }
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
            var stood: Bool?
            #expect(rig.hot.send(asControl: key) { stood = rig.keys.registered.contains(ControlRig.c); return wrote } == wrote)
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
        #expect(rig.keys.unregistered.allSatisfy { $0.modifiers.isEmpty } && rig.keys.registered.contains(ControlRig.c))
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

    @Test("Pilot gone in a field: the key it noted is itself again and every other mapping stays; with no note, another Pilot's, or its key put back already, nothing is written")
    func takesBackControl() throws {
        let note = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let sent = KeyMappingEntry(src: LayerKey.capsLock.hidUsage, dst: LayerKey.rightControl.hidUsage)
        let other = KeyMappingEntry(src: LayerKey.leftOption.hidUsage, dst: LayerKey.leftCommand.hidUsage)
        var written: [[KeyMappingEntry]] = []
        func takeBack(_ now: [KeyMappingEntry], from pid: pid_t = getpid()) { CapsLockRemap.takeBackControl(from: pid, note: note, current: { now }, set: { written.append($0); return true }) }
        takeBack([sent, other])
        #expect(written.isEmpty)
        try JSONEncoder().encode(CapsLockRemap.ControlNote(keys: [sent.src])).write(to: note)
        takeBack([other])
        takeBack([sent, other], from: 1)
        #expect(written.isEmpty)
        takeBack([sent, other])
        #expect(written == [[other]])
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
        let rig = Rig(path: .control)
        var looks = 0
        rig.hot.onEarly = { looks += 1 }
        rig.hold()
        rig.keys.send(Rig.hyper, down: false)
        #expect(looks == 1 && rig.hot.claimed.isEmpty && !rig.tap.layer.isDown)
    }
}
