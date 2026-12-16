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

/// The binds while a password field has the keyboard (ADR 0001's amendment, Sven 2026-12-16: "have hyper binds still work
/// in password fields", and "if its set as a custom bind then all binds should overide anything"). Secure input hides
/// every typed key from the tap, but macOS may still hand an app the shortcuts it registered, and tells it nothing of any
/// other key. So Pilot registers, with macOS:
///
/// - `standing`, always, while secure input is on: the chord ⌃⌥⌘ with each key Hyper binds, and the launcher's and the
///   clipboard's own shortcuts with ⌘ or ⌃.
/// - Only with Clipboard's switch on (`isFull`, off until set), every bind without Hyper, over what its keys type or do
///   there (Option+V's √). Each holds ⌘, ⌃ or ⌥, so a key that types a plain character is never one. A bind that names one
///   side of a modifier waits while the other side is held, as macOS tells no sides apart: right ⌥ goes on typing with a
///   bind on left ⌥.
/// - Only with that switch on too: the Hyper key itself when it is no modifier, while the tap runs at all, so a press
///   before SecureInputMonitor's next look is noticed; and `claimed`. Hyper comes as one Control key there, whichever keys
///   are Hyper (HyperAsControl, HyperInFields), so the tap sees it go down and up, and ⌃+key is claimed for as long as it
///   does, never a key that types alone (`follow`). A key with no bind is claimed too: ⌃C must not reach a terminal. No
///   clock ends a hold: a lost release takes no typed key, and the other Control's own press lets its shortcuts go
///   (HyperTap.dropLayerIfLost, onOtherControl). Off, nothing of it registers, remaps or takes a key.
///
/// Each press goes through `HyperTap.routeUnseen`, and only while secure input is on at that moment, when the tap is
/// blind to it: no press runs twice, and none is logged, counted or named.
@MainActor
final class SecureHotKeys: ScreenPausing {
    /// The plain shortcuts kept alive with the switch off: what opens Pilot and the clipboard.
    nonisolated static let opening: Set<String> = [Dropdown.launcherAction, "apps.clipboard", "apps.clipboardOptionV"]
    nonisolated static let chord: Modifiers = [.ctrl, .alt, .cmd]

    /// What a standing shortcut is: the Hyper key, a bind with the flags its press carries, or the binds without Hyper on it,
    /// told apart by the sides they name.
    enum Standing: Equatable { case layer(LayerKey), bind(flags: UInt64), plain([Key]) }

    private let tap: HyperTap
    private let registrar: any HotKeyRegistrar
    /// The binds that run now (BindTable.runs).
    var binds: () -> [Key: String] = { [:] }
    var isSecure: () -> Bool = { IsSecureEventInputEnabled() }
    /// Clipboard's switch: Hyper itself and every bind are taken on there, not the chord and the launcher alone.
    var isFull: () -> Bool = { false }
    var isLocked: () -> Bool = { ScreenEvents.isLocked() }
    /// The tap is installed and not paused for Bitwarden's unlock.
    var isRunning: () -> Bool
    /// The Hyper key came as itself, so secure input came on since SecureInputMonitor last looked.
    var onEarly: () -> Void = { }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var after: (TimeInterval, @escaping @MainActor () -> Void) -> Void = { seconds, run in
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { run() }
    }
    /// Pilot posted this key itself just now: macOS hands it to a hot key as it would the keyboard's.
    var isOwn: @MainActor (HotKey) -> Bool = { Post.justSent($0) }

    private(set) var standing: [HotKey: Standing] = [:]
    private(set) var claimed: [HotKey] = []
    /// A bind without Hyper names one side of a modifier.
    private var namesSides = false
    /// The shortcuts let go a moment for a key Pilot posts itself, each with how many posts it still waits out.
    private var aside: [HotKey: Int] = [:]
    /// While every one of `controls` stood claimed, `to` nil as they do: no key under Hyper went by unseen then. Nil with
    /// one macOS refused.
    private var stood: (from: TimeInterval, to: TimeInterval?)?
    /// When the last shortcut told was pressed.
    private var lastPress = -TimeInterval.infinity
    /// The seconds since any key went down (HyperTap.hidSinceLastKey), for one macOS took as a shortcut of its own before
    /// Pilot's (Control+1 to a desktop).
    var sinceLastKey: () -> TimeInterval = { .infinity }
    /// macOS counted those seconds from a shortcut pressed in a field, so it does so for a key it hides there. Until one
    /// has shown it, no quick tap is Escape.
    private var showsLastKey = false
    /// The shortcuts down now, whose release the tap is owed, each with when it was last told down.
    private var pressed: [HotKey: TimeInterval] = [:]
    /// A press told again this soon with no release between is the key repeating; later, its release was lost.
    /// Capped, as with Key repeat off macOS's delay is hours.
    var repeatWithin: () -> TimeInterval = { min(max(NSEvent.keyRepeatDelay, NSEvent.keyRepeatInterval), 2) + 0.1 }
    /// Anything of the switch's is registered or sent: the Hyper key itself, a claimed key, or the mapping.
    var takesHyper: Bool {
        tap.controlIsHyper != nil || !claimed.isEmpty || standing.values.contains { if case .layer = $0 { true } else { false } }
    }
    /// The screen is locked or asleep (ScreenEvents).
    private var asleep = false

    init(tap: HyperTap, registrar: any HotKeyRegistrar) {
        self.tap = tap
        self.registrar = registrar
        isRunning = { tap.isRunning && !tap.isPaused }
        registrar.onKey = { [weak self] in self?.fired($0, down: $1, at: $2) }
    }

    /// What stands registered while the tap runs. `binds` are those that run now. `isFull` off, the Hyper key and every bind
    /// without Hyper but the launcher's and the clipboard's are left alone, and a side those two name is dropped.
    nonisolated static func standing(layerKeys: [LayerKey], binds: [Key: String], isFull: Bool) -> [HotKey: Standing] {
        var all: [HotKey: Standing] = [:], plain: [HotKey: [Key]] = [:]
        for (key, action) in binds where keyboard(key) {
            if key.hyper {
                guard !layerKeys.isEmpty, key.modifiers.isEmpty || key.modifiers == .shift else { continue }
                all[HotKey(key.keyCode, chord.union(key.modifiers))] = .bind(flags: flags(chord.union(key.modifiers)))
            } else if isFull {
                // ⌃⌥⌘ is Hyper's, as in HyperLayer.
                let held = key.modifiers.eitherSide.intersection(chord)
                if !held.isEmpty, held != chord { plain[HotKey(key.keyCode, key.modifiers), default: []].append(key) }
            } else if opening.contains(action), !key.modifiers.isDisjoint(with: [.cmd, .ctrl]) {
                // The chord is Hyper first, as in HyperLayer.
                let hotKey = HotKey(key.keyCode, key.modifiers)
                if all[hotKey] == nil { all[hotKey] = .bind(flags: KeyEvent.flags(for: key.modifiers)) }
            }
        }
        for (hotKey, keys) in plain { all[hotKey] = .plain(keys) }
        // Alone only: it asks for an early look (onEarly), which a modifier going down does itself (HyperTap.onSecureInput).
        for key in layerKeys where isFull && key.side == nil { all[HotKey(key.keyCode)] = .layer(key) }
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

    /// Registers what stands now, after anything it comes from changed: the tap on, off, paused or back, a bind, a Hyper
    /// key, Hyper's switch. Control's shortcuts stay where they still belong (`follow`): let go and taken again, a press
    /// in between would reach the app.
    func sync() {
        register()
        follow()
    }

    /// Secure input came on or off: the shortcuts are registered only while it is on, as macOS would take them from every
    /// other app, the other side of a one-sided launcher key included.
    func secureInputChanged() {
        register()
        // Plain keys reach the tap again: a layer whose release was lost must not take the first one.
        if tap.controlIsHyper != nil, !isSecure() { tap.mayHaveLostRelease() }
    }

    private func register() {
        let binds = isRunning() && !asleep ? binds() : [:], on = isRunning() && !asleep && tap.layer.isOn
        var wanted = Self.standing(layerKeys: on ? tap.layer.layerKeys : [], binds: isSecure() ? binds : [:], isFull: isFull())
        let plain = wanted.compactMapValues { if case .plain(let keys) = $0 { keys } else { nil } }
        namesSides = plain.values.joined().contains { $0.modifiers != $0.modifiers.eitherSide }
        if namesSides {
            let held = tap.sides() ?? []
            for (hotKey, keys) in plain where !keys.contains(where: { $0.modifiers.allows(held) }) { wanted[hotKey] = nil }
        }
        for key in aside.keys { wanted[key] = nil }
        for key in standing.keys where wanted[key] == nil && !claimed.contains(key) {
            registrar.unregister(key)
            // Down as it goes: its release will never be told, so a held action ends now.
            letGo(key)
        }
        // One macOS refuses (another app holds it alone) is left out, and tried again at the next change.
        standing = wanted.filter { standing[$0.key] != nil || claimed.contains($0.key) || registrar.register($0.key) }
    }

    /// The modifiers held in a field changed (HyperTap.onFieldModifiers).
    func modifiersChanged() { if namesSides { register() } }

    func pause() {
        asleep = true
        if let key = tap.controlIsHyper?.key, tap.layer.isDown { layerUp(key) }
        sync()
    }
    func resume() { if asleep { asleep = false; sync() } }

    /// Not while the keyboard is locked for cleaning: every key is the lock's then.
    private var mayRun: Bool { isSecure() && isRunning() && tap.keyboardLock == nil && !isLocked() }

    private func fired(_ hotKey: HotKey, down: Bool, at: TimeInterval) {
        if down, isOwn(hotKey) { return }
        if down {
            lastPress = max(lastPress, at)
            if isSecure(), abs(sinceLastKey() - (now() - at)) < HyperTap.heldSlack { showsLastKey = true }
        }
        let what = standing[hotKey]
        if case .layer = what, !claimed.contains(hotKey) {
            if down, isSecure() { onEarly() }
            return
        }
        guard down else { return letGo(hotKey) }
        guard mayRun else { return }
        let mine = claimed.contains(hotKey), sublayer = hotKey.modifiers.subtracting(.ctrl)
        if mine, tap.layer.isDown {
            // Pressed before Hyper was and told only now: the other Control's, which did nothing in time.
            if tap.wasHeld(at: at) { press(hotKey, Self.flags(sublayer)) }
        } else if mine, tap.wasHeld(at: at), sublayer.isSubset(of: .shift) {
            // Pressed under a hold already over when the main thread had its turn: its bind runs as the chord's.
            press(hotKey, Self.flags(Self.chord.union(sublayer)))
        } else if case .bind(let flags) = what {
            press(hotKey, flags)
        } else if case .plain(let keys) = what, !(mine && (tap.wasHeld(at: at) || tap.isHyperControlDownNow)) {
            if let key = pressed(keys, of: hotKey, at: at) { press(hotKey, KeyEvent.flags(for: key.modifiers)) } else { modifiersChanged() }
        } else if tap.isOtherControlDownNow {
            // The other Control faster than `follow`: that one is lost, the next goes through. Any other is a Hyper press the tap
            // missed: it does nothing.
            stepAside(for: 1)
        }
    }

    /// The bind of `keys` a press of `hotKey` at `at` is, by the sides held then; nil for the other side's, faster than
    /// `register` let it go: that press is lost, the next goes through. With the sides not known, one on either side alone.
    private func pressed(_ keys: [Key], of hotKey: HotKey, at: TimeInterval) -> Key? {
        guard let held = tap.sides(at: at), held.eitherSide == hotKey.modifiers else { return keys.first { $0.modifiers == hotKey.modifiers } }
        return KeyEvent(kind: .keyDown, keyCode: hotKey.keyCode, flags: KeyEvent.flags(for: held)).plainCombos.first(where: keys.contains)
    }

    /// A quick tap of Hyper there, as the tap saw it: Escape, but only when no key can have been pressed under it. The
    /// tap has Hyper's release before this thread has the keys pressed under it, so it waits a moment for them. None with
    /// Control's shortcuts not all claimed for the whole hold: Hyper went down with the other Control held or just up,
    /// while they stood aside, before its key was sent as Control, or macOS refused one. macOS may still take a Control
    /// shortcut of its own first and say nothing: the time of the last key tells, once a shortcut there has shown that it
    /// does (`showsLastKey`). The switch off, the tap's word is enough, as it was.
    func quickTapped(from: TimeInterval, to: TimeInterval) {
        guard isFull() else { return tap.quickTapped() }
        let asked = now()
        after(Self.keysArrive) { [weak self] in
            guard let self else { return }
            // This thread was held up itself, and the keys with it.
            if now() - asked > Self.keysArrive * 2 { return quickTapped(from: from, to: to) }
            guard isRunning(), !asleep, !isLocked(), tap.keyboardLock == nil, !tap.layer.isDown,
                  let stood, stood.from <= from, stood.to.map({ $0 >= to }) ?? true,
                  lastPress < from - HyperTap.heldSlack, showsLastKey, sinceLastKey() > now() - from else { return }
            tap.quickTapped()
        }
    }
    private static let keysArrive: TimeInterval = 0.05

    /// Before Pilot posts `key` to every app: a shortcut of Pilot's own on it would take it.
    func stepAside(for key: HotKey) {
        if !key.modifiers.isDisjoint(with: .ctrl) { stepAside() }
        let isBind = if case .plain = standing[key] { true } else { false }
        guard isBind || aside[key] != nil else { return }
        aside[key, default: 0] += 1
        register()
        after(0.2) { [weak self] in
            guard let self, let posts = aside[key] else { return }
            aside[key] = posts > 1 ? posts - 1 : nil
            register()
        }
    }

    /// Control's shortcuts are let go a moment for a ⌃ shortcut that is not Hyper's, the other Control's or one Pilot posts
    /// (`stepAside(for:)`). Never with Hyper held.
    func stepAside(for seconds: TimeInterval = 0.2) {
        guard !claimed.isEmpty, !tap.layer.isDown else { return }
        unclaim()
        after(seconds) { [weak self] in self?.follow() }
    }

    /// ⌃ with each key stands claimed for as long as Hyper comes as Control, held or not, so it is in place before Hyper
    /// goes down: claimed at the press, a fast key went to the app as a real Control+key. The other Control alone has it
    /// let go until it comes up. Out of a field, on one hold, the tap takes the key first.
    func follow() {
        let isUp = !tap.layer.isDown
        if tap.controlIsHyper == nil || isUp && tap.isOtherControlDown || !isRunning() || asleep { unclaim() } else if claimed.isEmpty { claimKeys() }
        // What a key still down holds ends with Hyper.
        if isUp { pressed.keys.filter(claimed.contains).forEach(letGo) }
    }

    /// Changes how Hyper comes; `write` sets the key mapping. Control's shortcuts stand while it may
    /// come as Control: before the mapping on the way in, until it is gone on the way out. False, and as before, when the
    /// mapping was refused.
    func send(as control: HyperAsControl?, write: () -> Bool) -> Bool {
        let before = tap.controlIsHyper
        if control != nil { tap.setControl(control); follow() }
        let wrote = write()
        tap.setControl(wrote ? control : before)
        if wrote { tap.mappingChanged((before?.mapped ?? []) + (control?.mapped ?? [])) }
        follow()
        return wrote
    }

    private func claimKeys() {
        claimed = Self.controls.filter { standing[$0] != nil || registrar.register($0) }
        stood = claimed.count == Self.controls.count ? (now(), nil) : nil
    }

    private func unclaim() {
        let ended = claimed
        if !ended.isEmpty { stood?.to = now() }
        claimed = []
        for key in ended where standing[key] == nil { registrar.unregister(key) }
        ended.forEach(letGo)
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

    /// Hyper let go by Pilot, the screen locked or asleep: no quick tap.
    private func layerUp(_ key: LayerKey) {
        tap.layerUsed()
        route(key.side == nil ? .keyUp : .flagsChanged, key.keyCode)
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
