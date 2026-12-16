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
    var onKey: (HotKey, _ down: Bool) -> Void { get set }
    func register(_ key: HotKey) -> Bool
    func unregister(_ key: HotKey)
}

/// Hyper and the launcher while a password field has the keyboard (ADR 0001's amendment, Sven 2026-12-16: "have hyper
/// binds still work in password fields"). Secure input hides every key from the tap, but macOS still hands an app the
/// shortcuts it registered, and tells it nothing of any other key. So Pilot registers, with macOS:
///
/// - `standing`, while the tap runs: the Hyper key itself when it is no modifier, the chord ⌃⌥⌘ with each key Hyper
///   binds, and the launcher's and the clipboard's own shortcuts with ⌘ or ⌃. None of them types a character.
/// - `claimed`, only while Hyper is held with secure input on: the keys Hyper binds, unbound ones never. These are
///   letters, so a hold has an end of its own: the key's release, the key read up, secure input off, another app in
///   front, the screen locked, the tap paused or off, a bind or Hyper key changed, and `longest` whatever else happens.
///
/// So a key typed into the field reaches Pilot only if it is pressed with Hyper. Each press goes through `HyperTap.route`
/// like the tap's own, and only while secure input is on at that moment, when the tap is blind: no press runs twice.
/// A modifier Hyper key needs no hot key: macOS still shows the tap modifier changes, so the tap says when it is held.
/// Right Shift and Option wait as before: with them held a key types a character, which is the field's.
@MainActor
final class SecureHotKeys: ScreenPausing {
    /// The longest the letters stay claimed on one press of Hyper, so a release macOS never tells of cannot keep them.
    nonisolated static let longest: TimeInterval = 5
    /// How often a hold is checked, while Hyper is held only.
    nonisolated static let tick: TimeInterval = 0.1
    /// The plain shortcuts kept alive: what opens Pilot and the clipboard.
    nonisolated static let opening: Set<String> = [Dropdown.launcherAction, "apps.clipboard", "apps.clipboardOptionV"]
    nonisolated static let chord: Modifiers = [.ctrl, .alt, .cmd]

    /// What a standing shortcut is: the Hyper key, or the bind's own key.
    enum Standing: Equatable { case layer(LayerKey), bind(Key) }

    private struct Hold {
        let key: LayerKey, since: TimeInterval
        /// The key has read down in this hold, so a read of up is its release.
        var readDown = false
        var timer: Timer?
        var appSwitch: (any NSObjectProtocol)?
    }

    private let tap: HyperTap
    private let registrar: any HotKeyRegistrar
    /// The binds that run now (BindTable.runs).
    var binds: () -> [Key: String] = { [:] }
    var isSecure: () -> Bool = { IsSecureEventInputEnabled() }
    var isLocked: () -> Bool = { ScreenEvents.isLocked() }
    /// The tap takes keys: installed, not paused for Bitwarden's unlock, the keyboard not locked for cleaning.
    var isRunning: () -> Bool
    var isKeyDown: (LayerKey) -> Bool = HyperTap.hidKeyState
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    private(set) var standing: [HotKey: Standing] = [:]
    private(set) var claimed: [HotKey: Key] = [:]
    /// The shortcuts down now, each with the key whose release the tap is owed.
    private var pressed: [HotKey: Int64] = [:]
    private var hold: Hold?
    /// The screen is locked or asleep (ScreenEvents).
    private var asleep = false

    init(tap: HyperTap, registrar: any HotKeyRegistrar) {
        self.tap = tap
        self.registrar = registrar
        isRunning = { tap.isRunning && !tap.isPaused && tap.keyboardLock == nil }
        registrar.onKey = { [weak self] in self?.fired($0, down: $1) }
    }

    /// What stands registered while the tap runs. `binds` are those that run now; a side named by a launcher or clipboard
    /// shortcut is dropped, as macOS takes either.
    nonisolated static func standing(layerKeys: [LayerKey], binds: [Key: String]) -> [HotKey: Standing] {
        var all: [HotKey: Standing] = [:]
        for (key, action) in binds where keyboard(key) {
            if key.hyper {
                guard !layerKeys.isEmpty, key.modifiers.isEmpty || key.modifiers == .shift else { continue }
                all[HotKey(key.keyCode, chord.union(key.modifiers))] = .bind(key)
            } else if opening.contains(action), !key.modifiers.isDisjoint(with: [.cmd, .ctrl]) {
                let hotKey = HotKey(key.keyCode, key.modifiers)
                // The chord is Hyper first, as in HyperLayer.
                if hotKey.modifiers.isSuperset(of: chord), all[hotKey] != nil { continue }
                all[hotKey] = .bind(key)
            }
        }
        // With Shift too, so Shift+Caps Lock is still Caps Lock.
        for key in layerKeys where key.side == nil {
            for held in [Modifiers(), .shift] { all[HotKey(key.keyCode, held)] = .layer(key) }
        }
        return all
    }

    /// The letters one hold of `layerKey` claims; none for right Shift and Option.
    nonisolated static func letters(holding layerKey: LayerKey, binds: [Key: String]) -> [HotKey: Key] {
        guard layerKey.worksInPasswordFields else { return [:] }
        let own = layerKey.side ?? []
        var all: [HotKey: Key] = [:]
        for key in binds.keys where key.hyper && keyboard(key) {
            let hotKey = HotKey(key.keyCode, key.modifiers.union(own))
            // Right Command held, Hyper+J and Hyper+Cmd+J are one shortcut to macOS: the plain one wins.
            if let other = all[hotKey], other.modifiers.rawValue.nonzeroBitCount <= key.modifiers.rawValue.nonzeroBitCount { continue }
            all[hotKey] = key
        }
        return all
    }

    private nonisolated static func keyboard(_ key: Key) -> Bool { (0..<128).contains(key.keyCode) }

    /// Registers what stands now, after anything it comes from changed: the tap on, off, paused or back, a bind, a Hyper
    /// key, Hyper's switch. A hold ends first.
    func sync() {
        endHold()
        let wanted = isRunning() && !asleep ? Self.standing(layerKeys: tap.layer.isOn ? tap.layer.layerKeys : [], binds: binds()) : [:]
        for key in standing.keys where wanted[key] == nil {
            registrar.unregister(key)
            // Down as it goes: its release will never be told, so a held action ends now.
            if let code = pressed.removeValue(forKey: key) { route(.keyUp, code) }
        }
        // One macOS refuses (another app holds it alone) is left out, and tried again at the next change.
        standing = wanted.filter { standing[$0.key] != nil || registrar.register($0.key) }
    }

    func pause() { asleep = true; sync() }
    func resume() { asleep = false; sync() }

    /// Hyper went down or up as the tap saw it: with secure input on that is a modifier's, so its hold starts or ends here.
    func layer(down: Bool) {
        guard down else { return tap.layer.isDown ? () : endHold() }
        guard hold == nil, tap.layer.isDown, let key = tap.layer.heldBy, key.side != nil, mayRun else { return }
        claim(key)
    }

    private var mayRun: Bool { isSecure() && isRunning() && !isLocked() }

    private func fired(_ hotKey: HotKey, down: Bool) {
        guard down else {
            if let code = pressed.removeValue(forKey: hotKey) { route(.keyUp, code) }
            // The Hyper key's release, whichever Shift it went down with.
            if case .layer(let key) = standing[hotKey], hold?.key == key { endHold() }
            return
        }
        guard mayRun else { return endHold() }
        if hold != nil, isOver { endHold() }
        if let key = claimed[hotKey] {
            press(hotKey, key.keyCode, KeyEvent.flags(for: key.modifiers.union(hold?.key.side ?? [])))
        } else {
            switch standing[hotKey] {
            case .layer(let key):
                // Still down as the tap knows it: its release was lost.
                endHold()
                if tap.layer.isDown { route(.keyUp, key.keyCode) }
                route(.keyDown, key.keyCode, KeyEvent.flags(for: hotKey.modifiers))
                // Shift+Caps Lock is no hold.
                if tap.layer.isDown { claim(key) }
            case .bind(let key):
                press(hotKey, key.keyCode, KeyEvent.flags(for: key.hyper ? Self.chord.union(key.modifiers) : key.modifiers))
            case nil: break
            }
        }
    }

    private func press(_ hotKey: HotKey, _ code: Int64, _ flags: UInt64) {
        pressed[hotKey] = code
        route(.keyDown, code, flags)
    }

    private func route(_ kind: KeyEvent.Kind, _ code: Int64, _ flags: UInt64 = 0) {
        _ = tap.route(KeyEvent(kind: kind, keyCode: code, flags: flags, time: now()))
    }

    private func claim(_ key: LayerKey) {
        let letters = Self.letters(holding: key, binds: binds())
        guard !letters.isEmpty else { return }
        claimed = letters.filter { standing[$0.key] != nil || registrar.register($0.key) }
        var hold = Hold(key: key, since: now())
        let timer = Timer(timeInterval: Self.tick, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        RunLoop.main.add(timer, forMode: .common)
        hold.timer = timer
        hold.appSwitch = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appSwitched() }
        }
        self.hold = hold
    }

    /// A hold's own clock: secure input went off and the tap sees the keys again, or the hold is over.
    func check() {
        guard hold != nil else { return }
        if !isSecure() { endHold(tapSeesKeys: true) } else if isOver { endHold() }
    }

    /// Another app came to the front: the hold goes on only if the key reads down (Hyper+1, Hyper+2 on one hold).
    func appSwitched() {
        if let hold, !isKeyDown(hold.key) { endHold() }
    }

    private var isOver: Bool {
        guard let hold else { return false }
        if isKeyDown(hold.key) { self.hold?.readDown = true } else if hold.readDown { return true }
        return now() - hold.since >= Self.longest
    }

    /// The letters go at once, then every bind they still hold ends, then the layer, unless the tap saw it go down or sees
    /// its release from here on.
    private func endHold(tapSeesKeys: Bool = false) {
        guard let hold else { return }
        self.hold = nil
        hold.timer?.invalidate()
        if let appSwitch = hold.appSwitch { NSWorkspace.shared.notificationCenter.removeObserver(appSwitch) }
        let letters = claimed.keys
        claimed = [:]
        for key in letters where standing[key] == nil { registrar.unregister(key) }
        for key in letters { if let code = pressed.removeValue(forKey: key) { route(.keyUp, code) } }
        if tapSeesKeys { tap.mayHaveLostRelease() } else if hold.key.side == nil { route(.keyUp, hold.key.keyCode) }
    }
}

/// macOS's own registry of shortcuts, Carbon's RegisterEventHotKey: it needs no permission and gives Pilot the shortcuts
/// registered and nothing else. On the main thread only, where its events arrive.
@MainActor
final class CarbonHotKeys: HotKeyRegistrar {
    private static let signature: OSType = 0x50494C54  // "PILT"
    var onKey: (HotKey, _ down: Bool) -> Void = { _, _ in }
    private var refs: [HotKey: (id: UInt32, ref: EventHotKeyRef)] = [:]
    private var keys: [UInt32: HotKey] = [:]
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
        keys[lastID] = key
        return true
    }

    func unregister(_ key: HotKey) {
        guard let (id, ref) = refs.removeValue(forKey: key) else { return }
        keys[id] = nil
        UnregisterEventHotKey(ref)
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
            guard let event, let me = me.map(UInt.init(bitPattern:)), GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                                       MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr else { return OSStatus(eventNotHandledErr) }
            let number = id.id, ours = id.signature == 0x50494C54, down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            return MainActor.assumeIsolated {
                guard let me = UnsafeRawPointer(bitPattern: me).map({ Unmanaged<CarbonHotKeys>.fromOpaque($0).takeUnretainedValue() }) else { return OSStatus(eventNotHandledErr) }
                guard ours, let key = me.keys[number] else { return OSStatus(eventNotHandledErr) }
                me.onKey(key, down)
                return noErr
            }
        }, kinds.count, kinds, Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr
    }
}
