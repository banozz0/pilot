import AppKit
import Carbon.HIToolbox
import PilotCore

/// A shortcut as macOS registers one: a key code and its modifiers, either side of each (macOS tells no sides apart).
struct HotKey: Hashable {
    let keyCode: Int64
    let modifiers: Modifiers

    init(_ keyCode: Int64, _ modifiers: Modifiers = []) { self.keyCode = keyCode; self.modifiers = modifiers.eitherSide }
}

/// Registers shortcuts with macOS (CarbonHotKeys); a test's keeps a list instead.
@MainActor protocol HotKeyRegistrar: AnyObject {
    /// `at` is when the key was pressed, as systemUptime counts.
    var onKey: (HotKey, _ down: Bool, _ at: TimeInterval) -> Void { get set }
    func register(_ key: HotKey) -> Bool
    func unregister(_ key: HotKey)
}

/// Hyper and the launcher while a password field has the keyboard (ADR 0001's amendment, Sven 2026-12-16: "have hyper
/// binds still work in password fields"). Secure input hides every typed key from the tap, but macOS may still hand an
/// app the shortcuts it registered, and tells it nothing of any other key. So Pilot registers, with macOS:
///
/// - `standing`, always, while secure input is on: the chord ⌃⌥⌘ with each key Hyper binds, and the launcher's and the
///   clipboard's own shortcuts with ⌘ or ⌃ (Option+V types √, so it waits).
/// - Only with General's switch on (`isFull`, off until set): the Hyper key itself when it is no modifier, while the tap
///   runs at all, so a press before SecureInputMonitor's next look is noticed; and `claimed`, the keys a hold takes, by
///   `Path`, while Hyper is held or, as Control, could be. Off, none of `Path` registers, remaps or takes a key.
///
/// Each press goes through `HyperTap.routeUnseen`, and only while secure input is on at that moment, when the tap is
/// blind to it: no press runs twice, and none is logged, counted or named. A modifier as Hyper waits as before
/// (LayerKey.worksInPasswordFields).
@MainActor
final class SecureHotKeys: ScreenPausing {
    /// How a hold reaches its binds. Which shortcuts macOS delivers there only real presses show (Sven's key test), so
    /// both are here until it picks one: the other goes then, with every line that names its case. Letters' alone are
    /// also `Hold`, `hyper`, `spend`, `claim(_:)`, `check`, `appSwitched`, `released`, `endHold` and the three limits.
    enum Path {
        /// The Hyper key is sent as right Control (Engine.writeMapping), so the tap sees it go down and up, and ⌃+key is
        /// claimed for as long as it is sent so, never a key that types alone (`follow`). A key with no bind is claimed
        /// too: ⌃C must not reach a terminal. No clock ends a hold: a lost release takes no typed key, and left Control's
        /// own press lets its shortcuts go (HyperTap.dropLayerIfLost, onOtherControl).
        case control
        /// The Hyper key's own hot key starts the hold and the bare letters Hyper binds are claimed, so a hold has an end
        /// of its own: the key's release, the key read up, secure input off, another app in front, the screen locked,
        /// the tap paused or off, a bind or Hyper key changed, its first bind or `unread` when the key never reads down,
        /// and `longest` whatever else happens. Until one of them a lost release gives Pilot bound letters typed.
        case letters
    }
    nonisolated static let path = Path.control

    /// The longest the letters stay claimed on one press of Hyper, so a release macOS never tells of cannot keep them.
    nonisolated static let longest: TimeInterval = 5
    /// The same while the Hyper key has not read down in this hold: under secure input macOS may read every key up
    /// (reported for modifiers, SharpHook#178), and then no read finds a lost release. Its first bind ends it too.
    nonisolated static let unread: TimeInterval = 1
    /// How often a hold is checked, while Hyper is held only.
    nonisolated static let tick: TimeInterval = 0.1
    /// The plain shortcuts kept alive: what opens Pilot and the clipboard.
    nonisolated static let opening: Set<String> = [Dropdown.launcherAction, "apps.clipboard", "apps.clipboardOptionV"]
    nonisolated static let chord: Modifiers = [.ctrl, .alt, .cmd]

    /// What a standing shortcut is: the Hyper key, or a bind with the flags its press carries.
    enum Standing: Equatable { case layer(LayerKey), bind(flags: UInt64) }

    private struct Hold {
        let key: LayerKey, since: TimeInterval
        let timer: Timer, appSwitch: Watch
        /// The key has read down in this hold, so a read of up is its release.
        var readDown = false
        /// Never read down and one bind ran: that key alone is kept, until it comes up.
        var isSpent = false
    }

    private let tap: HyperTap
    private let registrar: any HotKeyRegistrar
    private let path: Path
    /// The binds that run now (BindTable.runs).
    var binds: () -> [Key: String] = { [:] }
    var isSecure: () -> Bool = { IsSecureEventInputEnabled() }
    /// General's switch: Hyper itself is taken on there, not the chord and the launcher alone.
    var isFull: () -> Bool = { false }
    var isLocked: () -> Bool = { ScreenEvents.isLocked() }
    /// The tap is installed and not paused for Bitwarden's unlock.
    var isRunning: () -> Bool
    var isKeyDown: (LayerKey) -> Bool
    /// Control: the Hyper key came as itself, so secure input came on since SecureInputMonitor last looked.
    var onEarly: () -> Void = { }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var after: (TimeInterval, @escaping @MainActor () -> Void) -> Void = { seconds, run in
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { run() }
    }
    /// Pilot posted this key itself just now: macOS hands it to a hot key as it would the keyboard's.
    var isOwn: @MainActor (HotKey) -> Bool = { Post.justSent($0) }

    private(set) var standing: [HotKey: Standing] = [:]
    /// The letters path's keys, as `sync` last read the binds.
    private var letters: [HotKey] = []
    private(set) var claimed: [HotKey] = []
    /// The shortcuts down now, whose release the tap is owed, each with when it was last told down.
    private var pressed: [HotKey: TimeInterval] = [:]
    private var hold: Hold?
    /// A press told again this soon with no release between is the key repeating; later, its release was lost.
    /// Capped, as with Key repeat off macOS's delay is hours.
    var repeatWithin: () -> TimeInterval = { min(max(NSEvent.keyRepeatDelay, NSEvent.keyRepeatInterval), 2) + 0.1 }
    /// Hyper is held through a hot key (letters), or comes as Control, whose release the tap sees: it has none to lose.
    var isHolding: Bool { hold != nil || tap.controlIsHyper != nil }
    /// Anything of the switch's is registered or sent: the Hyper key itself, a claimed key, or the mapping.
    var takesHyper: Bool {
        isHolding || !claimed.isEmpty || standing.values.contains { if case .layer = $0 { true } else { false } }
    }
    /// The screen is locked or asleep (ScreenEvents).
    private var asleep = false

    init(tap: HyperTap, registrar: any HotKeyRegistrar, path: Path = SecureHotKeys.path) {
        self.tap = tap
        self.registrar = registrar
        self.path = path
        isKeyDown = HyperTap.hidKeyState
        isRunning = { tap.isRunning && !tap.isPaused }
        registrar.onKey = { [weak self] in self?.fired($0, down: $1, at: $2) }
    }

    /// What stands registered while the tap runs. `binds` are those that run now; a side named by a launcher or clipboard
    /// shortcut is dropped, as macOS takes either. No `path`: the switch is off, and the Hyper key is left alone.
    nonisolated static func standing(layerKeys: [LayerKey], binds: [Key: String], path: Path?) -> [HotKey: Standing] {
        var all: [HotKey: Standing] = [:]
        for (key, action) in binds where keyboard(key) {
            if key.hyper {
                guard !layerKeys.isEmpty, key.modifiers.isEmpty || key.modifiers == .shift else { continue }
                all[HotKey(key.keyCode, chord.union(key.modifiers))] = .bind(flags: flags(chord.union(key.modifiers)))
            } else if opening.contains(action), !key.modifiers.isDisjoint(with: [.cmd, .ctrl]) {
                // The chord is Hyper first, as in HyperLayer.
                let hotKey = HotKey(key.keyCode, key.modifiers)
                if all[hotKey] == nil { all[hotKey] = .bind(flags: KeyEvent.flags(for: key.modifiers)) }
            }
        }
        // Under every modifier, as the tap takes it: Shift+Caps Lock is still Caps Lock, and Control may go down first.
        // Control only asks for an early look (onEarly), which a modifier going down does itself (HyperTap.onSecureInput).
        for key in layerKeys where path != nil && key.worksInPasswordFields {
            for held in path == .control ? [[]] : Self.modifierSets { all[HotKey(key.keyCode, held)] = .layer(key) }
        }
        return all
    }

    private nonisolated static let modifierSets: [Modifiers] = [Modifiers.shift, .ctrl, .alt, .cmd].reduce([[]]) { sets, m in sets + sets.map { $0.union(m) } }

    /// A Hyper press's modifiers with both sides' bits, as macOS tells none: right Shift as another Hyper key then leaves
    /// Hyper+Shift+J its Shift.
    private nonisolated static func flags(_ modifiers: Modifiers) -> UInt64 {
        let left: Modifiers = [.leftShift, .leftCtrl, .leftAlt, .leftCmd], both = modifiers.eitherSide
        return KeyEvent.flags(for: both.intersection(left)) | KeyEvent.flags(for: both.subtracting(left))
    }

    private nonisolated static func keyboard(_ key: Key) -> Bool { (0..<128).contains(key.keyCode) }

    /// Control with one of these stops, ends or suspends what a terminal runs, and ⌃⌘Q locks the screen: claimed first.
    private nonisolated static let dangerous = ["c", "d", "z", "\\", "q"].map { Key($0).keyCode }

    /// Codes 54 to 63, the modifiers' own, which no shortcut is made of.
    private nonisolated static let modifierCodes = Int64(kVK_RightCommand)...Int64(kVK_Function)
    /// What is claimed for as long as Hyper comes as Control, in the order it is registered: every key a keyboard has,
    /// arrows, F keys and keypad included, with Control and each mix of the other modifiers, bound or not, so none reaches
    /// the app as Control's own shortcut. macOS refuses code 127.
    nonisolated static let controls: [HotKey] = {
        let held = modifierSets.filter { $0.contains(.ctrl) }
        let rest = (0..<127).filter { !modifierCodes.contains($0) && !dangerous.contains($0) }
        return (dangerous + rest).flatMap { code in held.map { HotKey(code, $0) } }
    }()

    /// Whether Hyper is to run there with these Hyper keys: one that is no modifier, which Control needs right Control for.
    nonisolated static func works(_ layerKeys: [LayerKey]) -> Bool {
        layerKeys.contains(where: \.worksInPasswordFields) && (path == .letters || !layerKeys.contains(.rightControl))
    }

    /// Registers what stands now, after anything it comes from changed: the tap on, off, paused or back, a bind, a Hyper
    /// key, Hyper's switch. A hold ends first. Control's shortcuts stay where they still belong (`follow`): let go and taken
    /// again, a press in between would reach the app.
    func sync() {
        endHold()
        if path == .letters { unclaim() }
        register()
        follow()
    }

    /// Secure input came on or off: the shortcuts are registered only while it is on, as macOS would take them from every
    /// other app, the other side of a one-sided launcher key included. A hold goes on.
    func secureInputChanged() {
        register()
        // Plain keys reach the tap again: a layer whose release was lost must not take the first one.
        if tap.controlIsHyper != nil, !isSecure() { tap.mayHaveLostRelease() }
    }

    private func register() {
        let binds = isRunning() && !asleep ? binds() : [:], on = isRunning() && !asleep && tap.layer.isOn
        let wanted = Self.standing(layerKeys: on ? tap.layer.layerKeys : [], binds: isSecure() ? binds : [:], path: isFull() ? path : nil)
        letters = binds.keys.filter { $0.hyper && Self.keyboard($0) }.map { HotKey($0.keyCode, $0.modifiers) }
        for key in standing.keys where wanted[key] == nil && !claimed.contains(key) {
            registrar.unregister(key)
            // Down as it goes: its release will never be told, so a held action ends now.
            letGo(key)
        }
        // One macOS refuses (another app holds it alone) is left out, and tried again at the next change.
        standing = wanted.filter { standing[$0.key] != nil || claimed.contains($0.key) || registrar.register($0.key) }
    }

    func pause() {
        asleep = true
        if let key = tap.controlIsHyper, tap.layer.isDown { layerUp(key) }
        sync()
    }
    func resume() { if asleep { asleep = false; sync() } }

    /// Not while the keyboard is locked for cleaning: every key is the lock's then.
    private var mayRun: Bool { isSecure() && isRunning() && tap.keyboardLock == nil && !isLocked() }

    private func fired(_ hotKey: HotKey, down: Bool, at: TimeInterval) {
        if down, isOwn(hotKey) { return }
        let what = standing[hotKey]
        if case .layer(let key) = what, !claimed.contains(hotKey) {
            if path == .letters { hyper(key, hotKey.modifiers, down: down) } else if down, isSecure() { onEarly() }
            return
        }
        guard down else {
            letGo(hotKey)
            if hold?.isSpent == true, claimed.contains(hotKey) { endHold() }
            return
        }
        guard mayRun else { return endHold() }
        check()
        let mine = claimed.contains(hotKey), sublayer = hotKey.modifiers.subtracting(.ctrl)
        if mine, path == .letters {
            press(hotKey, Self.flags(hotKey.modifiers))
            if hold?.readDown == false { spend(on: hotKey) }
        } else if mine, tap.layer.isDown {
            // Pressed before Hyper was and told only now: left Control's, which did nothing in time.
            if tap.wasHeld(at: at) { press(hotKey, Self.flags(sublayer)) }
        } else if mine, tap.wasHeld(at: at), sublayer.isSubset(of: .shift) {
            // Pressed under a hold already over when the main thread had its turn: its bind runs as the chord's.
            press(hotKey, Self.flags(Self.chord.union(sublayer)))
        } else if case .bind(let flags) = what {
            press(hotKey, flags)
        } else if tap.isLeftControlDown {
            // Left Control faster than `follow`: that one is lost, the next goes through. Any other is a Hyper press the tap
            // missed: it does nothing.
            stepAside(for: 1)
        }
    }

    /// Control: its shortcuts are let go a moment for a ⌃ shortcut that is not Hyper's, left Control's or one Pilot posts
    /// (Post.key). Never with Hyper held.
    func stepAside(for seconds: TimeInterval = 0.2) {
        guard path == .control, !claimed.isEmpty, !tap.layer.isDown else { return }
        unclaim()
        after(seconds) { [weak self] in self?.follow() }
    }

    /// Control: ⌃ with each key stands claimed for as long as the Hyper key is sent as right Control, held or not, so it is
    /// in place before Hyper goes down: claimed at the press, a fast key went to the app as a real Control+key. Left
    /// Control alone has it let go until it comes up. Out of a field, on one hold, the tap takes the key first.
    func follow() {
        guard path == .control else { return }
        let isUp = !tap.layer.isDown
        if tap.controlIsHyper == nil || isUp && tap.isOtherControlDown || !isRunning() || asleep { unclaim() } else if claimed.isEmpty { claimKeys() }
        // What a key still down holds ends with Hyper.
        if isUp { pressed.keys.filter(claimed.contains).forEach(letGo) }
    }

    /// Changes which Hyper key comes as right Control; `write` sets the key mapping. Its shortcuts stand while the key may
    /// come as Control: before the mapping on the way in, until it is gone on the way out. False, and as before, when the
    /// mapping was refused.
    func send(asControl key: LayerKey?, write: () -> Bool) -> Bool {
        let before = tap.controlIsHyper
        func follow(_ key: LayerKey?) { tap.setControl(key); self.follow() }
        if key != nil { follow(key) }
        let wrote = write()
        follow(wrote ? key : before)
        return wrote
    }

    private func claimKeys() { claimed = (path == .control ? Self.controls : letters).filter { standing[$0] != nil || registrar.register($0) } }

    /// Every claimed key goes, but `kept` while it is down.
    private func unclaim(but kept: HotKey? = nil) {
        let ended = claimed.filter { $0 != kept }
        claimed.removeAll { $0 != kept }
        for key in ended where standing[key] == nil { registrar.unregister(key) }
        ended.forEach(letGo)
    }

    /// That one stays until it comes up: let go while down, its repeats would go into the field.
    private func spend(on kept: HotKey) {
        hold?.isSpent = true
        unclaim(but: kept)
    }

    /// The Hyper key, whichever modifiers it went down or came up with. Its own repeats start no hold, so a hold lasts
    /// `longest` at most.
    private func hyper(_ key: LayerKey, _ modifiers: Modifiers, down: Bool) {
        let id = HotKey(key.keyCode)
        guard down else { pressed[id] = nil; return endHold() }
        guard mayRun else { return endHold() }
        if told(id) { return }
        endHold()
        // Still down as the tap knows it: that release was lost.
        if tap.layer.isDown { layerUp(key) }
        route(.keyDown, key.keyCode, KeyEvent.flags(for: modifiers))
        // Shift+Caps Lock is no hold.
        if tap.layer.isDown { claim(key) }
    }

    /// Notes a press; true when it is the key repeating.
    private func told(_ hotKey: HotKey) -> Bool {
        let last = pressed.updateValue(now(), forKey: hotKey)
        return last.map { now() - $0 < repeatWithin() } ?? false
    }

    private func press(_ hotKey: HotKey, _ flags: UInt64) {
        route(.keyDown, hotKey.keyCode, flags, autorepeat: told(hotKey))
    }

    private func letGo(_ hotKey: HotKey) {
        if pressed.removeValue(forKey: hotKey) != nil { route(.keyUp, hotKey.keyCode) }
    }

    private func route(_ kind: KeyEvent.Kind, _ code: Int64, _ flags: UInt64 = 0, autorepeat: Bool = false) {
        tap.routeUnseen(KeyEvent(kind: kind, keyCode: code, flags: flags, autorepeat: autorepeat, time: now()))
    }

    /// Hyper is held: a hold even with no letter to claim (Key binds off), as its release must reach the tap.
    private func claim(_ key: LayerKey) {
        claimKeys()
        let timer = Timer(timeInterval: Self.tick, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        timer.tolerance = Self.tick / 5
        RunLoop.main.add(timer, forMode: .common)
        let appSwitch = Watch.observing(NSWorkspace.didActivateApplicationNotification, on: NSWorkspace.shared.notificationCenter) { [weak self] _ in
            MainActor.assumeIsolated { self?.appSwitched() }
        }
        hold = Hold(key: key, since: now(), timer: timer, appSwitch: appSwitch)
    }

    /// A hold's own clock: secure input went off and the tap sees the keys again, or the hold is over.
    func check() {
        guard let hold else { return }
        guard isSecure() else { return endHold(tapSeesKeys: true) }
        let down = isKeyDown(hold.key)
        if down { self.hold?.readDown = true }
        let limit = down || hold.readDown ? Self.longest : Self.unread
        if !down, hold.readDown { released(hold) } else if !tap.layer.isDown || now() - hold.since >= limit { endHold() }
    }

    /// Another app came to the front: the hold goes on only if the key reads down (Hyper+1, Hyper+2 on one hold).
    func appSwitched() {
        if let hold, !isKeyDown(hold.key) { released(hold) }
    }

    /// The key reads up though macOS told of no release: its next press is a new one.
    private func released(_ hold: Hold) {
        pressed[HotKey(hold.key.keyCode)] = nil
        endHold()
    }

    /// The letters go at once, then every bind they still hold ends, then the layer, unless the tap sees its release from
    /// here on.
    private func endHold(tapSeesKeys: Bool = false) {
        guard let hold else { return }
        self.hold = nil
        hold.timer.invalidate()
        hold.appSwitch.cancel()
        unclaim()
        guard tapSeesKeys else { return layerUp(hold.key) }
        tap.mayHaveLostRelease()
        // Its release is the tap's to see: a new press in the next field is no repeat of this one.
        pressed[HotKey(hold.key.keyCode)] = nil
    }

    /// Never a quick tap: a key with no bind may have been typed under the hold, and macOS never says, so an Escape could
    /// close the dialog it went to.
    private func layerUp(_ key: LayerKey) {
        tap.layerUsed()
        route(.keyUp, key.keyCode)
    }
}

/// macOS's own registry of shortcuts, Carbon's RegisterEventHotKey: it needs no permission and gives Pilot the shortcuts
/// registered and nothing else. On the main thread only, where its events arrive.
@MainActor
final class CarbonHotKeys: HotKeyRegistrar {
    private nonisolated static let signature = OSType(HyperTap.ownEventMark)
    var onKey: (HotKey, _ down: Bool, _ at: TimeInterval) -> Void = { _, _, _ in }
    private var refs: [HotKey: (id: UInt32, ref: EventHotKeyRef)] = [:]
    private var lastID: UInt32 = 0
    private var handler: EventHandlerRef?

    func register(_ key: HotKey) -> Bool {
        guard refs[key] == nil, listen() else { return false }
        lastID &+= 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(key.keyCode), Self.carbon(key.modifiers), EventHotKeyID(signature: Self.signature, id: lastID),
                                         GetEventDispatcherTarget(), 0, &ref)
        guard status == noErr, let ref else {
            log.error("hot key not registered: \(status, privacy: .public)")
            return false
        }
        refs[key] = (lastID, ref)
        return true
    }

    func unregister(_ key: HotKey) {
        if let ref = refs.removeValue(forKey: key)?.ref { UnregisterEventHotKey(ref) }
    }

    static func carbon(_ modifiers: Modifiers) -> UInt32 {
        [(Modifiers.shift, shiftKey), (.ctrl, controlKey), (.alt, optionKey), (.cmd, cmdKey)]
            .reduce(0) { $0 | (modifiers.isDisjoint(with: $1.0) ? 0 : UInt32($1.1)) }
    }

    private func listen() -> Bool {
        guard handler == nil else { return true }
        let kinds = [kEventHotKeyPressed, kEventHotKeyReleased].map { EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0)) }
        return InstallEventHandler(GetEventDispatcherTarget(), { _, event, me in
            var id = EventHotKeyID()
            guard let event, let me, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                                       MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == CarbonHotKeys.signature else { return OSStatus(eventNotHandledErr) }
            let number = id.id, down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            // The event's own time; one that makes no sense is now.
            let now = ProcessInfo.processInfo.systemUptime, told = GetEventTime(event), at = (now - 10...now).contains(told) ? told : now
            let hotKeys = Unmanaged<CarbonHotKeys>.fromOpaque(me).takeUnretainedValue()
            return MainActor.assumeIsolated {
                guard let key = hotKeys.refs.first(where: { $0.value.id == number })?.key else { return OSStatus(eventNotHandledErr) }
                hotKeys.onKey(key, down, at)
                return noErr
            }
        }, kinds.count, kinds, Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr
    }
}
