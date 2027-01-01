@preconcurrency import Cocoa
import Carbon.HIToolbox
import PilotCore
import PilotTiler

/// The HID-level event tap (ADR 0001). Swallows the layer key, swallows every key while Hyper is held and
/// runs the bound action in-process. Never re-posts or rewrites a key to trigger another app's hotkey.
///
/// The tap runs on its own thread (EventTapThread), never the main run loop, so no main-thread turn holds a key or a
/// click. Every piece of its state is behind `lock`: the callback holds it for the whole event, and every property and
/// method the rest of Pilot reaches takes it too. Its hooks run inside the callback: one that reaches main-thread state
/// hands its work to the main queue (`hopping`, `onMain`); one that answers (`isBound`, `onTyped`, `onBrightness`,
/// `isFromMouse`, `isKeyFromMouse`) reads only state safe off the main thread and never waits on the main thread.
final class HyperTap: @unchecked Sendable {
    /// Events Pilot posts itself (quick-tap Escape, later ctrl+N) carry this so the tap lets them through.
    static let ownEventMark: Int64 = 0x50494C54  // "PILT"
    /// Log every keyboard event the tap sees (debug level). Set PILOT_TRACE=1 in the environment.
    static let traceEvents = ProcessInfo.processInfo.environment["PILOT_TRACE"] == "1"
    /// Every piece of the tap's state: held by the callback for the whole event and by every caller from outside.
    /// Recursive, as a hook the callback runs may call back in.
    let lock = NSRecursiveLock()
    /// The event `handle` is on, nil outside it: a bind the press runs reads when its key went down (keyDownTime). Read
    /// and written only under `lock`.
    nonisolated(unsafe) private static var handling: CGEvent?
    /// When the key-down whose bind runs now went down, in systemUptime's seconds: the event's own timestamp, not the
    /// handler's clock. A real key-down carries it in mach ticks, so it is scaled by the tick's length; NSEvent(cgEvent:)
    /// reads it as nanoseconds (build 3268 logged "751178360 ms from key down to first frame") and, on this thread, can
    /// trap: its key-down path asks TSM for the input sources, which asserts the main queue (crash 2026-11-27). Nil
    /// outside the tap or for any other event. Read inside the callback (Engine's onRun), which hands it on to the main
    /// thread as `pressedAt`.
    static var keyDownTime: TimeInterval? {
        handling.flatMap { $0.type == .keyDown ? Double($0.timestamp) * secondsPerTick : nil }
    }
    /// One mach tick in seconds (mach_timebase_info: 125/3 ns on Apple silicon, 1 ns on Intel).
    private static let secondsPerTick: Double = {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return Double(base.numer) / Double(base.denom) / 1e9
    }()
    /// A system-defined event's subtype and data1 fields (undocumented): the storage NSEvent(cgEvent:) reads them from and
    /// NSEvent.otherEvent writes them to, checked both ways on 2026-11-27. Read from the CGEvent, never through NSEvent,
    /// on the tap thread. Nil if macOS ever drops them: the event then passes untouched.
    static let systemDefinedFields = CGEventField(rawValue: 99).flatMap { subtype in CGEventField(rawValue: 149).map { (subtype, $0) } }

    /// When `event` happened, as the shortcuts macOS tells of are timed (CarbonHotKeys); now for a time that makes no sense.
    private static func time(of event: CGEvent) -> TimeInterval {
        let now = ProcessInfo.processInfo.systemUptime, at = Double(event.timestamp) * secondsPerTick
        return (now - 10...now).contains(at) ? at : now
    }

    static func systemDefined(_ event: CGEvent) -> (subtype: Int, data1: Int)? {
        systemDefinedFields.map { (Int(event.getIntegerValueField($0.0)), Int(event.getIntegerValueField($0.1))) }
    }
    /// The key-down of the bind running now on the main thread, as Engine's onRun sets it around the action: the menu
    /// times Hyper+Space to its first frame from it (spec pilot-1.1 T74). Nil outside a bind's run.
    @MainActor static var pressedAt: TimeInterval?

    @TapLocked private(set) var layer: HyperLayer
    @TapLocked var isBound: (Key) -> Bool = { _ in false }
    @TapLocked var onLayerChange: (Bool) -> Void = { _ in }
    @TapLocked var onRun: (Key, _ autorepeat: Bool) -> Void = { _, _ in }
    @TapLocked var onUnbound: (Key, _ autorepeat: Bool) -> Void = { _, _ in }
    /// The key a bind ran came up, or the tap lost track of it: a held action ends (card agent-bo-95423008).
    @TapLocked var onRelease: (Key) -> Void = { _ in }
    @TapLocked var onToggleCapsLock: () -> Void = { }
    /// Shift, Ctrl, Alt or Cmd pressed or released while the layer is held: the sublayer they name.
    @TapLocked var onModifiers: (Modifiers) -> Void = { _ in }
    /// Any key the layer takes, bound, unbound or recorded by the Binds editor: the hold-Hyper overlay closes on it.
    @TapLocked var onKey: () -> Void = { }
    /// One-shot: the next Hyper key comes here instead of running its bind (the Binds editor's Record, which takes a
    /// plain combo too).
    @TapLocked var captureNext: ((Key) -> Void)? = nil
    /// The capture takes Hyper keys alone: a Cmd, Ctrl or Alt combo and every plain key go on as if none waited, so typing
    /// in the front app goes on while it waits (story 122).
    @TapLocked var captureOnlyHyper = false
    /// While set, every Hyper key comes here too: the Binds board picks it (card agent-bo-95422993, G5). A bound one
    /// still runs, so every bind works with the board in front (T48, Sven 2026-11-04); a free one only picks. Plain
    /// combos run as ever, so the window's own Cmd keys keep working.
    @TapLocked var picking: ((Key) -> Void)? = nil
    @TapLocked var onTapDisabled: (String) -> Void = { _ in }
    /// A Cmd+V going past, Sven's or one Pilot posted: a paste in sequence moves on (card agent-bo-95423071). Watched,
    /// never swallowed; it must return at once, as it runs inside the tap callback.
    @TapLocked var onPaste: () -> Void = { }
    /// Esc went down, whatever the layer does with it: a tiler drag under way is cancelled (card agent-bo-95423034).
    @TapLocked var onEscape: () -> Void = { }
    /// A take of Pilot's own dictation is starting or listening (Sven on Build 63: "esc doesn't stop dictation"): the
    /// keyboard's Esc, which the pill never gets as it is never key, is taken and `onDictationEscape` cancels the take as
    /// the pill's ✕ does. False outside a take, so every key pays this one check.
    @TapLocked var cancelsDictationOnEscape = false
    @TapLocked var onDictationEscape: () -> Void = { }
    /// A scrolling capture is running (Sven, 2026-10-18): the keyboard's Return ends it and keeps what it caught, and its
    /// Esc throws it away (Sven, dev build 3799; Esc kept it before), whichever app is in front, Pilot's own control too,
    /// and the key is taken. Nil outside a capture.
    @TapLocked var endScrollCapture: (() -> Void)? = nil
    @TapLocked var cancelScrollCapture: (() -> Void)? = nil
    /// A recording counts down (spec `loom-recording.html`, Sven 2026-12-12): the keyboard's Esc cancels it, whichever app
    /// is in front, and is taken. Nil outside a count down.
    @TapLocked var cancelCountdown: (() -> Void)? = nil
    /// Talk and mark up runs (TalkMarkup): the keyboard's Esc cancels it, whichever app is in front, and is taken; what was
    /// said and drawn is kept for Undo. Nil outside a session.
    @TapLocked var cancelTalk: (() -> Void)? = nil
    /// A ring is open (P74): the keyboard's Esc goes back up a level inside a group, else closes it, running nothing, and
    /// is taken, under Hyper too (a ring a key holds open has Hyper down). Nil while no ring is open.
    @TapLocked var endRing: (() -> Void)? = nil
    /// A zoom box is up (spec zoom-box): the keyboard's Esc zooms out, whichever app is in front, and is taken, under
    /// Hyper too, after an open ring's (the ring closes first); a quick tap of Hyper zooms out in its place. Nil while
    /// no zoom is up.
    @TapLocked var endZoom: (() -> Void)? = nil
    /// A zoom box is up and live (spec zoom-box, Sven Q680): the keyboard's Space freezes it into a still to draw on, and
    /// is taken, so it never reaches the app under the zoom; never under Hyper (Hyper+Space stays the launcher's). Nil
    /// while no zoom is up and once it is frozen (the still's panel has the keyboard then).
    @TapLocked var freezeZoom: (() -> Void)? = nil
    /// The open ring closed outright, running nothing, whatever level shows: every hold let go at once (releaseAll).
    @TapLocked var closeRing: (() -> Void)? = nil
    /// The file ring's drag key (spec better-rings T4, Q1): its press is handed to `onDragKey` on the main queue after the
    /// callback returns, nothing else read here; Off hands nothing. A side of Option that is the layer key is Hyper. Nil
    /// until rings.json is read (extras-page T3): both keys are handed over then, and a Hyper press is used up, since a
    /// quick tap's Escape would cancel the drag.
    @TapLocked var fileDragKey: Rings.DragKey?
    @TapLocked var onDragKey: (@Sendable (Rings.DragKey) -> Void)? = nil
    /// The left button is down: the main queue hears the drag key only during a drag (a shared-memory read, safe here).
    private static var dragging: Bool { CGEventSource.buttonState(.combinedSessionState, button: .left) }
    /// How long a mouse trigger whose hold is bound must stay down before the hold runs (P74, Settings › Rings' Hold after);
    /// a quicker press is its click.
    @TapLocked var holdAfter: TimeInterval = 0.18
    /// A hold-bound media key let go before Hold after with no Click bind: it goes on to macOS's own Now Playing as Pilot's
    /// own media key, after the callback returned (ADR 0001: posted keys only into macOS's own). A button's or a keystroke's
    /// quick press runs its Click bind or nothing (Sven, Q370).
    @TapLocked var onReplay: (Key) -> Void = { _ in }
    /// The hold's one timer, armed as a hold-bound press is taken: off the tap's callback, so a test replaces it and calls
    /// `holdFired(_:)` itself. It carries the hold generation it was armed in.
    @TapLocked var armHold: (HyperTap, Key) -> Void = { tap, key in
        let generation = tap.holdGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + tap.holdAfter) { [weak tap] in
            tap?.holdFired(key, generation: generation)
        }
    }
    /// Bumped whenever every hold is let go (releaseAll): a timer armed before then finds a press whose release was lost
    /// and runs nothing, so no ring opens that nothing will close.
    @TapLocked private(set) var holdGeneration = 0
    /// Every key down the tap lets through to the focused app, with the characters it types, read only when asked:
    /// snippets watch for a keyword (card agent-bo-95423044). True keeps it from the app.
    @TapLocked var onTyped: (KeyEvent, () -> String) -> Bool = { _, _ in false }
    /// Each key down the layer let through, before the paste watch: true takes it, its repeats and release too (Finder's
    /// cut and paste). It must return at once, as it runs inside the tap callback.
    @TapLocked var takeKey: (KeyEvent) -> Bool = { _ in false }
    /// The keyboard's brightness up or down, as a system-defined event (card agent-bo-95423314). True takes it from
    /// macOS; it must return at once, as it runs inside the tap callback.
    @TapLocked var onBrightness: (BrightnessKeys.Press) -> Bool = { _ in false }
    /// One-shot: the next mouse trigger, a plain button or a media key the mouse sent, comes here and is taken (Binds ›
    /// Mouse's Learn, Q184).
    @TapLocked var captureMouse: ((Key) -> Void)? = nil
    /// Learn listening (MouseButtons): each key pressed, with the HID service that sent it, so a mouse button remapped to
    /// a key is named (Q221). Only watched, never taken; nil outside Learn, so the tap pays one check.
    @TapLocked var learnKey: ((KeyEvent, UInt64) -> Void)? = nil
    /// The catch waiting (MouseButtons): the key type of each media key that passes as the keyboard's, so Binds › Mouse
    /// says so, or asks for Input Monitoring. Only watched, never taken; nil outside a catch.
    @TapLocked var learnMedia: ((Int) -> Void)? = nil
    /// The key codes bound as keys a mouse sends (MouseKeys.key, NGenuity's Esc on a side button): only these, any key
    /// while a catch waits, and the release of one taken, ask `isKeyFromMouse`, so every other key pays one set lookup.
    @TapLocked var mouseKeyCodes: Set<Int64> = []
    /// Whether a key, as its mouse trigger, came from the mouse it is bound to, or from a mouse at all while a catch waits;
    /// the second value is the HID service that sent it. Inside the tap callback: a lookup in ids resolved beforehand
    /// (MouseSenders), never the I/O registry.
    @TapLocked var isKeyFromMouse: (Key, UInt64) -> Bool = { _, _ in false }
    /// The event field holding the registry id of the HID service that sent the event (undocumented; Learn's log shows it).
    /// Nil if macOS ever drops it: Learn then names the key without its device.
    static let senderField = CGEventField(rawValue: 87)
    /// `senderField`, resolved when the tap is made, never first inside its callback.
    private let senderField = HyperTap.senderField
    /// Whether the mouse, not the keyboard, sent this media key (MouseMedia). Asked only for a first press that is bound
    /// to a mouse trigger or learnt, inside the tap callback, so it must return within milliseconds.
    @TapLocked var isFromMouse: (MouseKeys.MediaPress, Key) -> Bool = { _, _ in false }
    /// Whether a layer key is physically down now, read from the HID state rather than from events: a release the tap
    /// never saw (macOS had it off, a password field took the keyboard) must not leave the layer stuck down. Engine sets
    /// `hidKeyState`; the default trusts the events, so a test's tap never reads the real keyboard.
    @TapLocked var isLayerKeyDown: (LayerKey) -> Bool = { _ in true }
    static let hidKeyState: @Sendable (LayerKey) -> Bool = { CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0.keyCode)) }
    /// Voice › Dictation key (Q224): its tap or hold, for dictation's own action. The key is never taken.
    @TapLocked var onDictationKey: (DictationKeyWatch.Decision) -> Void = { _ in }
    /// Whether a mouse button went down or the wheel scrolled in the last so many seconds, asked once on a release that
    /// would be a dictation tap and once as a hold would start (a Ctrl+click or Ctrl+scroll zoom is neither). Engine sets
    /// `hidClickedWithin`; a test's tap never reads the real mouse.
    @TapLocked var clickedWithin: (TimeInterval) -> Bool = { _ in false }
    static let hidClickedWithin: @Sendable (TimeInterval) -> Bool = { seconds in
        [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel].contains {
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) < seconds
        }
    }

    /// The seconds since any key went down, whichever it was.
    static let hidSinceLastKey: @Sendable () -> TimeInterval = { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown) }

    /// Whether an app Pilot steps back in is in front now (StepBack). Nil while none of them runs, so a key pays this one
    /// check. Asked inside the tap callback, as a key goes down.
    @TapLocked private(set) var isRemoteInFront: (() -> Bool)? = nil
    /// Pilot steps back: every key goes to the app in front.
    @TapLocked private(set) var isSteppedBack = false
    @TapLocked var onStepBack: () -> Void = { }
    /// The keys whose press went past Pilot to such an app, each until its release.
    private var steppedPast: Set<Int64> = []
    /// The keys whose press Pilot took while such an app runs, each until its release.
    private var kept: Set<Int64> = []

    /// Whether keys are Pilot's to take: not paused for Bitwarden's unlock, nor stepped back.
    var takesKeys: Bool { !isPaused && !isSteppedBack }

    /// Another app came to the front, or which apps to step back in changed.
    func stepBack(when isRemoteInFront: (() -> Bool)?) {
        lock.lock(); defer { lock.unlock() }
        self.isRemoteInFront = isRemoteInFront
        lookAtFront()
    }

    /// Steps back or in again, as the front app has it now. A Hyper held since before is Pilot's until it comes up, so
    /// Hyper and an arrow walk past such an app's window.
    private func lookAtFront() {
        if releaseMayBeLost { dropLayerIfKeyUp() }
        let isBack = !layer.isDown && isRemoteInFront?() == true
        guard isBack != isSteppedBack else { return }
        isSteppedBack = isBack
        onStepBack()
    }

    /// Whether `e` goes past Pilot, to an app it steps back in. The press asks who is in front; its repeats and release go
    /// where it went, so a switch in between leaves no key down on either side.
    private func stepsBack(_ e: KeyEvent) -> Bool {
        guard isRemoteInFront != nil || !steppedPast.isEmpty else { return false }
        // Hyper's own repeats stop at that app: no other gets a stream of them.
        if e.autorepeat { return steppedPast.contains(e.keyCode) && (isSteppedBack || layer.layerKey(keyCode: e.keyCode) == nil) }
        guard e.kind == .keyDown || e.isModifierDown else { return steppedPast.remove(e.keyCode) != nil }
        lookAtFront()
        // Caps Lock arrives as F18 (CapsLockRemap), so where it means Caps Lock, Pilot still flips it.
        guard isSteppedBack, !layer.isCapsLock(e) else { steppedPast.remove(e.keyCode); return false }
        steppedPast.insert(e.keyCode)
        if e.kind == .keyDown, e.keyCode == KeyCode.escape { onEscape() }
        return true
    }

    /// Whether Pilot takes `e`, as `route` answered: a key it took the press of stays its own once Hyper or ⌘ came up first,
    /// so such an app gets no repeats of a key it never had.
    private func keeps(_ e: KeyEvent, taken: Bool) -> Bool {
        guard isRemoteInFront != nil || !kept.isEmpty else { return taken }
        switch e.kind {
        case .keyDown where e.autorepeat: return taken || kept.contains(e.keyCode)
        case .keyDown: if taken { kept.insert(e.keyCode) } else { kept.remove(e.keyCode) }; return taken
        case .keyUp: return kept.remove(e.keyCode) != nil || taken
        case .flagsChanged: return taken
        }
    }

    /// Hyper comes as one Control key for now: a password field has the keyboard (SecureHotKeys), and modifier changes
    /// still reach the tap there.
    @TapLocked private(set) var controlIsHyper: HyperAsControl? = nil
    /// macOS's modifier flags as they are now: key states may read up under secure input.
    @TapLocked var modifiersNow: () -> UInt64 = { KeyEvent.flags(for: .rightCtrl) }
    static let sessionModifiers: @Sendable () -> UInt64 = { CGEventSource.flagsState(.combinedSessionState).rawValue }

    /// Another modifier changed, and `flags`, which name every modifier held, hold no Hyper key: its release was lost.
    private func dropLayerIfLost(_ keyCode: Int64, flags: UInt64) {
        guard let control = controlIsHyper, layer.isDown, layer.layerKey(keyCode: keyCode) == nil else { return }
        if !control.isHeld(in: flags), !holdsLayerKey(flags) { dropLayer() }
    }

    /// A layer key's own bit is in `flags`: one another tool remaps is not sent as Control.
    private func holdsLayerKey(_ flags: UInt64) -> Bool { layer.layerKeys.contains { flags & ($0.deviceFlag ?? 0) != 0 } }

    /// The Control that is not Hyper's is down alone: its ⌃C is the app's (SecureHotKeys.follow).
    @TapLocked private(set) var isOtherControlDown = false
    @TapLocked var onOtherControl: () -> Void = { }

    /// The modifiers held on the keyboard at `time`, each by its side, as the tap last saw them change by then; nil for a
    /// time before the changes it keeps.
    func sides(at time: TimeInterval = .infinity) -> Modifiers? {
        lock.lock(); defer { lock.unlock() }
        return heldSides.last { $0.at <= time }.flatMap { KeyEvent(kind: .keyDown, keyCode: 0, flags: $0.flags).plainCombos.first?.modifiers }
    }

    /// The Control that is not Hyper's was held at `time`, by the same changes: macOS names no side in a shortcut, so one
    /// pressed under Hyper does not say it was there too.
    func wasOtherControlHeld(at time: TimeInterval) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let control = controlIsHyper, let held = heldSides.last(where: { $0.at <= time }) else { return false }
        return control.without(held.flags) & KeyEvent.ctrlMask != 0
    }

    /// Hyper's Control is down by macOS's flags now, whatever the tap was told.
    var isHyperControlDownNow: Bool { controlIsHyper?.isHeld(in: modifiersNow()) == true }

    /// The same by macOS's flags now, for a press the main thread has before the tap's word.
    var isOtherControlDownNow: Bool { isOtherControlDown || controlIsHyper?.isOtherHeld(in: modifiersNow()) == true }

    private func otherControl(_ flags: UInt64) {
        let isDown = controlIsHyper?.isOtherHeld(in: flags) == true
        guard isDown != isOtherControlDown else { return }
        isOtherControlDown = isDown
        onOtherControl()
    }

    /// Hyper's hold now, or the last one whose release was seen.
    private var lastHold: (from: TimeInterval, to: TimeInterval) = (0, 0)

    /// What else this hold had, where Hyper comes as Control: why it was no quick tap (FieldLog). A shortcut pressed under it
    /// leaves no line.
    private enum FieldHold: String {
        case bare = "Hyper was held too long", modifier = "another modifier was held with it", shortcut
        case media = "a volume, brightness or play key came with it", other = "the mouse or the lock screen used the hold"
    }
    private var fieldHold = FieldHold.bare

    /// How late the tap may hear of Hyper going down.
    static let heldSlack: TimeInterval = 0.05

    /// Hyper was held at `time`, for a press the main thread has after Hyper is up or down again. The tap may hear of
    /// Hyper a moment after it went down.
    func wasHeld(at time: TimeInterval) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return time >= lastHold.from - Self.heldSlack && (layer.isDown || time <= lastHold.to)
    }

    /// Hyper comes as `control` from now, or as itself.
    func setControl(_ control: HyperAsControl?) {
        lock.lock(); defer { lock.unlock() }
        guard control != controlIsHyper else { return }
        controlIsHyper = control
        isOtherControlDown = control?.isOtherHeld(in: modifiersNow()) == true
    }

    /// The mapping of `keys` changed: macOS lets one held through it go, so the layer it holds is let go too. A Control that
    /// is Hyper itself is in no mapping and stays held.
    func mappingChanged(_ keys: [LayerKey]) {
        lock.lock(); defer { lock.unlock() }
        if layer.isDown, layer.heldBy.map(keys.contains) == true { dropLayer() }
    }

    /// The Control whose press went on to macOS as Hyper's.
    @TapLocked private var passedControl: HyperAsControl? = nil

    /// Whether `e`, a modifier's change as macOS sent it, goes on to macOS though the layer takes it: Hyper's Control, as
    /// macOS matches the shortcuts SecureHotKeys registers on it. Its release goes on whenever its press did, whatever Hyper
    /// comes as by then, or Control would stay down for the app.
    private func goesOn(_ e: KeyEvent) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let passed = passedControl, passed.isIt(e), !passed.isDown(e) { passedControl = nil; return true }
        guard let control = controlIsHyper, control.isIt(e) else { return false }
        if control.isDown(e) { passedControl = control }
        return true
    }

    /// With Hyper sent as Control, whether a modifier's change is anything but that Control pressed or let go alone: the
    /// hold is no quick tap then. Another modifier, Fn or Caps Lock is a key of its own, held since before Hyper too, and
    /// macOS may take a shortcut with it first; a Hyper key another tool remaps types its keys there unseen; a second press
    /// means a release was lost.
    private func sharesHold(_ e: KeyEvent) -> Bool {
        guard let control = controlIsHyper, e.kind == .flagsChanged else { return false }
        return !control.isIt(e) || control.without(e.flags) & KeyEvent.modifierMask != 0 || layer.isDown && control.isDown(e)
    }

    /// `e` with Hyper's Control read as the Hyper key it stands for, and gone from every other key's modifiers.
    func asHyper(_ e: KeyEvent) -> KeyEvent {
        lock.lock(); defer { lock.unlock() }
        guard let control = controlIsHyper else { return e }
        var e = e
        let flags = withoutHyper(e.flags)
        guard control.isIt(e) else { e.flags = flags; return e }
        return control.asHyper(e, flags: flags)
    }

    /// `flags` less the Control that is Hyper held.
    private func withoutHyper(_ flags: UInt64) -> UInt64 {
        guard let controlIsHyper, layer.isDown else { return flags }
        return controlIsHyper.without(flags)
    }

    /// The sublayer `flags`, as macOS has them now, name while Hyper is held.
    func sublayer(flags: UInt64) -> Modifiers { lock.withLock { layer.sublayer(flags: withoutHyper(flags)) } }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var lockObserver: (any NSObjectProtocol)?
    private let escapeSource = CGEventSource(stateID: .hidSystemState)
    /// The last four modifier changes the tap saw, Pilot's own too: what `optionWithoutCommand` logs (Sven on Build 74,
    /// "Cmd+C sometimes types ç"): their flags and the HID service that sent each, never a key code or text.
    private var recentModifiers: [(flags: UInt64, own: Bool, sender: UInt64)] = []
    /// The keyboard's own last eight modifier changes, each with when, for the side of a shortcut pressed in a password
    /// field (`sides(at:)`, `wasOtherControlHeld(at:)`). Never one Pilot posts: what is held on the keyboard stays so.
    private var heldSides: [(flags: UInt64, at: TimeInterval)] = []
    /// Keys whose keyDown ran a bind, by key code, until their keyUp.
    private var down: [Int64: Key] = [:]
    private var mouse = MouseKeys.Router()
    private var mouseKeys = MouseKeys.KeyRouter()
    /// The dictation key picked, kept while a layer key takes it, so it comes back when that key stops being one.
    private var dictationPick: (key: DictationKey, mode: DictationKeyMode) = (.off, .toggle)
    private var dictationKey = DictationKeyWatch()
    private var rightControl = RightControlTap()
    /// Hold mode's one timer, armed as the key goes down alone: held past the tap window, talking starts. Off the tap's
    /// callback, so a test replaces it and calls `dictationKeyHeld(at:)` itself.
    @TapLocked var armDictationHold: (HyperTap) -> Void = { tap in
        DispatchQueue.main.asyncAfter(deadline: .now() + DictationKeyWatch.window) { [weak tap] in
            tap?.dictationKeyHeld(at: ProcessInfo.processInfo.systemUptime)
        }
    }
    /// Secure input is on (a password field): the dictation key's release may never reach the tap, so it is ignored.
    private var secureInput = false
    /// A modifier changed and macOS's secure input is not as the once-a-second check last found it (SecureInputMonitor).
    @TapLocked var onSecureInput: () -> Void = { }
    /// Asked as a quick tap ends: `secureInput` may be a moment behind.
    @TapLocked var isSecureNow: () -> Bool = { IsSecureEventInputEnabled() }
    /// A modifier changed while secure input is on: a bind that names one side waits while the other is held (SecureHotKeys).
    @TapLocked var onFieldModifiers: () -> Void = { }
    /// A quick tap of Hyper, from its press to its release, while secure input is on: whether it is Escape is
    /// SecureHotKeys' to say, as the keys under it come to it and not to the tap.
    @TapLocked var onFieldTap: (_ from: TimeInterval, _ to: TimeInterval) -> Void = { _, _ in }
    /// The keys a modal or `takeKey` took (dictation's Esc, a scrolling capture's Esc or Return, Finder's ⌘X), each until its release: their repeats
    /// and release are taken too, even once the modal has ended.
    private var modalKeysDown: Set<Int64> = []
    /// Lock keyboard for cleaning (KeyboardLock): while set, every key is taken before anything else looks at it. Nil
    /// otherwise, so an unlocked key pays this one check.
    @TapLocked private(set) var keyboardLock: KeyboardLock? = nil
    /// Esc went down (true) or came up while locked, at that uptime: the 3 s hold starts or stops.
    @TapLocked var onLockEscape: (Bool, TimeInterval) -> Void = { _, _ in }
    /// The lock ended, whichever way: the overlay closes.
    @TapLocked var onUnlock: (KeyboardLock.End) -> Void = { _ in }

    init(layer: HyperLayer) {
        _layer = TapLocked(wrappedValue: layer)
        _ = (Self.secondsPerTick, Self.systemDefinedFields)   // resolved as the tap is made, never first inside its callback
    }

    var isRunning: Bool { lock.withLock { tap != nil } }

    func update(layerKeys: [LayerKey], quickTapEscape: Bool) {
        lock.lock(); defer { lock.unlock() }
        let wasDown = layer.isDown
        layer = HyperLayer(layerKeys: layerKeys, quickTapEscape: quickTapEscape, quickTapWindow: layer.quickTapWindow, isOn: layer.isOn)
        if wasDown { onLayerChange(false) }
        update(dictationKey: dictationPick.key, mode: dictationPick.mode)
    }

    /// The quick tap's window, kept across re-arms (HoldOverlay.quickTapWindow).
    func update(quickTapWindow: TimeInterval) { lock.lock(); defer { lock.unlock() }; layer.quickTapWindow = quickTapWindow }

    /// The dictation key and its mode; a layer key is Hyper, never the dictation key too.
    func update(dictationKey key: DictationKey, mode: DictationKeyMode) {
        lock.lock(); defer { lock.unlock() }
        dictationPick = (key, mode)
        let next = DictationKeyWatch(key: key.isFree(layerKeys: layer.layerKeys) ? key : .off, mode: mode)
        guard next.key != dictationKey.key || next.mode != dictationKey.mode else { return }
        dictated(dictationKey.reset())
        dictationKey = next
    }

    private func dictated(_ decision: DictationKeyWatch.Decision) {
        switch decision {
        case .none: break
        case .arm: armDictationHold(self)
        case .toggle, .hold: onDictationKey(decision)
        }
    }

    /// Hold mode's timer fired.
    func dictationKeyHeld(at now: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        let decision = dictationKey.held(at: now, clickedWithin: clickedWithin)
        // The press is dictation's now: Hyper coming down on it makes it no tap of Right Control's own.
        if decision == .hold(true) { rightControl = RightControlTap() }
        dictated(decision)
    }

    /// Secure input on or off (SecureInputMonitor): on, the dictation key is let go and ignored until it is off.
    func setSecureInput(_ on: Bool) {
        lock.lock(); defer { lock.unlock() }
        if on != secureInput {
            touches.hand += 1
            switcher = .closed
        }
        secureInput = on
        if on { dictated(dictationKey.reset()) }
    }

    /// The layer let go without its key's release: a fresh layer, reported off once if it was down.
    private func dropLayer() {
        releaseMayBeLost = false
        update(layerKeys: layer.layerKeys, quickTapEscape: layer.quickTapEscape)
    }

    /// The layer key's release may have gone past the tap unseen: the screen locked or a password field took the keyboard
    /// while Hyper was held. Until the layer changes, a key under Hyper checks the key's real state.
    @TapLocked private(set) var releaseMayBeLost = false

    func mayHaveLostRelease() { lock.lock(); defer { lock.unlock() }; if layer.isDown { releaseMayBeLost = true } }

    /// Whether Hyper is held, as a mouse press or a scroll under it asks (P51): once its release may have gone by unseen
    /// (the screen locked or secure input came on: `releaseMayBeLost`), the layer key's real state answers first
    /// (dropLayerIfKeyUp), so such a release does not keep a click or a scroll taken. A tap macOS turned off settles its
    /// own at re-enable (tapDisabled); a release lost any other way is not checked here. A mouse event's flags are not read: a modifier layer key (Control, Option or Command) may not show its device bit there.
    func isHyperHeld() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if releaseMayBeLost { dropLayerIfKeyUp() }
        return layer.isDown
    }

    /// The layer is down but no layer key is: its release was lost, so let it go. `flags` is the arriving event's, whose
    /// device bits answer for a modifier layer key. Caps Lock has no bit, and the HID read is the key's state
    /// now, not the event's: a stalled tap reaching a fast Hyper+H after Caps Lock came up would drop a held layer. So an
    /// event trusts that read only once a release may be lost; the tap's own re-enable always reads it.
    private func dropLayerIfKeyUp(flags: UInt64? = nil) {
        guard layer.isDown else { return }
        let held = if let control = controlIsHyper {
            // A hot key's flags name no Hyper key: macOS's own answer.
            flags != nil && !releaseMayBeLost || control.isHeld(in: modifiersNow()) || layer.heldBy.map { !control.keys.contains($0) && isLayerKeyDown($0) } == true
        } else {
            layer.layerKeys.contains { key in
                if let flags, let bit = key.deviceFlag { return flags & bit != 0 }
                return flags != nil && !releaseMayBeLost || isLayerKeyDown(key)
            }
        }
        if held {
            releaseMayBeLost = false   // read down now with the tap on: its release will be seen
        } else {
            log.notice("Hyper release lost: layer let go")
            dropLayer()
        }
    }

    /// Hyper on or off (card agent-bo-95422986); the tap stays installed, so plain combos still run.
    func setHyper(_ on: Bool) {
        lock.lock(); defer { lock.unlock() }
        let wasDown = layer.isDown
        layer.isOn = on
        if wasDown && !on { onLayerChange(false) }
    }

    enum StartError: Error { case tapCreationFailed }

    /// The tap's C callback, for the probe to deliver an event the way the window server does.
    static let callback: CGEventTapCallBack = tapCallback

    @MainActor func start() throws(StartError) {
        lock.lock(); defer { lock.unlock() }
        guard tap == nil else { return }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventMask(BrightnessKeys.eventType))
        let me = Unmanaged.passUnretained(self).toOpaque()
        // Last among HID taps, whenever Pilot starts: a keyboard-sharing app's tap (Deskflow) swallows every key while
        // its input is on another computer, so Hyper+Space reaches that computer rather than opening Pilot's menu (T29).
        guard let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .tailAppendEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: tapCallback, userInfo: me) else {
            throw .tapCreationFailed
        }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)!
        EventTapThread.shared.add(source)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        lockObserver = DistributedNotificationCenter.default().addObserver(forName: ScreenEvents.locked, object: nil, queue: .main) { [weak self] _ in
            self?.mayHaveLostRelease()
        }
    }

    /// Off without being taken down: macOS stops sending Pilot any key until resume. Bitwarden's unlock pauses it so the
    /// master password typed into bw never reaches Pilot (card agent-bo-95422814).
    @TapLocked private(set) var isPaused = false

    func pause() {
        lock.lock(); defer { lock.unlock() }
        guard let tap, !isPaused else { return }
        unlockKeyboard(.tapOff)
        isPaused = true
        CGEvent.tapEnable(tap: tap, enable: false)
        dropLayer()
        releaseAll()
    }

    func resume() {
        lock.lock(); defer { lock.unlock() }
        guard let tap, isPaused else { return }
        isPaused = false
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        unlockKeyboard(.tapOff)
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { EventTapThread.shared.remove(source) }
        dropLayer()
        releaseAll()
        if let lockObserver { DistributedNotificationCenter.default().removeObserver(lockObserver) }
        tap = nil; source = nil; lockObserver = nil
    }

    /// Key ups the tap will not see (paused, stopped, or dropped while macOS had it off) end every hold now.
    private func releaseAll() {
        touches.hand += 1
        switcher = .closed
        // An open ring closes first, running nothing: its trigger's release below was lost, never let go on a wedge.
        closeRing?()
        otherControl(modifiersNow())
        holdGeneration &+= 1
        let keys = down.values
        down = [:]
        mouseKeys.reset()   // a button's late release is still taken (`mouse` keeps its holds); a key's passes
        modalKeysDown = []
        keys.forEach(onRelease)
        dictated(dictationKey.reset())
    }

    /// What went to the app in front, for dictation's change to its last take (DictationLastTake): equal counts mean nobody
    /// touched it. Counts only, never which key.
    struct Touches: Equatable, Sendable {
        /// Keys pressed and binds run, and each moment keys may have gone past the tap.
        var hand = 0
        /// The Returns among them that send a message: with neither Shift nor Option.
        var returns = 0
        /// Pilot's own keys.
        var own = 0
        /// Clicks of the left and right buttons, and of the others less those Pilot took.
        var clicks = 0, others = 0
    }
    @TapLocked private var touches = Touches()

    /// The counts now; nil while the tap may not see every key.
    func touchesNow() -> Touches? {
        lock.lock(); defer { lock.unlock() }
        guard tap != nil, !isPaused, !secureInput else { return nil }
        var now = touches
        func hid(_ type: CGEventType) -> Int { Int(CGEventSource.counterForEventType(.hidSystemState, eventType: type)) }
        now.clicks = hid(.leftMouseDown) + hid(.rightMouseDown)
        now.others += hid(.otherMouseDown)
        return now
    }

    /// A bind ran: it may have changed the app in front.
    func touched() {
        lock.withLock {
            touches.hand += 1
            switcher = .closed
        }
    }

    /// Command-Tab was his last key, or an arrow in its switcher (Show desktop: who brought the next app forward). It
    /// switches only as Command comes up, which the tap sees first: a switch while it is open is macOS's own.
    enum Switcher { case closed, open, letGo }
    @TapLocked private(set) var switcher = Switcher.closed
    /// Command came up with it open.
    @TapLocked var onSwitcherLetGo: () -> Void = { }

    /// Command-M went on to the app in front: the tiler looks whether its window goes to the Dock.
    @TapLocked var onMinimiseKey: () -> Void = { }

    /// His keys by now for the tiler; nil while the tap may not see every key.
    func handKeys() -> HandKeys? {
        lock.lock(); defer { lock.unlock() }
        guard tap != nil, !isPaused, !secureInput else { return nil }
        return HandKeys(count: touches.hand, switchesApps: switcher == .letGo, switcherOpen: switcher == .open)
    }

    /// The counts without the mouse's, which a test's tap never reads.
    var keyTouches: Touches { touches }

    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        lock.lock(); defer { lock.unlock() }
        if type == .flagsChanged, event.getIntegerValueField(.eventSourceUserData) != Self.ownEventMark,
           switcher == .open, !event.flags.contains(.maskCommand) {
            switcher = .letGo
            onSwitcherLetGo()
        }
        let passed = decide(type: type, event: event)
        guard type == .keyDown, passed != nil else { return passed }
        if event.getIntegerValueField(.eventSourceUserData) == Self.ownEventMark { touches.own += 1 } else {
            touches.hand += 1
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let switches = code == KeyCode.tab || switcher == .open && [KeyCode.leftArrow, KeyCode.rightArrow].contains(code)
            switcher = switches && event.flags.contains(.maskCommand) ? .open : .closed
            if event.flags.contains(.maskCommand), event.getIntegerValueField(.keyboardEventAutorepeat) == 0, Self.characters(of: event) == "m" { onMinimiseKey() }
            if code == KeyCode.returnKey || code == KeyCode.keypadEnter, event.flags.isDisjoint(with: [.maskShift, .maskAlternate]) { touches.returns += 1 }
        }
        return passed
    }

    private func decide(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        Self.handling = event
        defer { Self.handling = nil }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            tapDisabled(type == .tapDisabledByTimeout ? "timeout" : "user input")
            return pass
        }
        if keyboardLock != nil { return locked(type, event) ? nil : pass }
        if Self.traceEvents {
            log.debug("event \(type.rawValue, privacy: .public) key \(event.getIntegerValueField(.keyboardEventKeycode), privacy: .public) flags \(event.flags.rawValue, privacy: .public)\(event.getIntegerValueField(.eventSourceUserData) == Self.ownEventMark ? " (own)" : "", privacy: .public)")
        }
        if type.rawValue == BrightnessKeys.eventType {
            let own = event.getIntegerValueField(.eventSourceUserData) == Self.ownEventMark
            return systemDefined(event, own: own) ? nil : pass
        }
        let kind: KeyEvent.Kind
        switch type {
        case .keyDown: kind = .keyDown
        case .keyUp: kind = .keyUp
        case .flagsChanged: kind = .flagsChanged
        default: return pass
        }
        let sent = KeyEvent(kind: kind, keyCode: event.getIntegerValueField(.keyboardEventKeycode),
                            flags: event.flags.rawValue,
                            autorepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                            time: kind == .flagsChanged && secureInput ? Self.time(of: event) : ProcessInfo.processInfo.systemUptime)
        let goesOn = kind == .flagsChanged && goesOn(sent), e = asHyper(sent)
        // Before its release is judged (route), and after its press has begun the hold.
        let sharesHold = sharesHold(sent)
        if sharesHold { layer.markUsed() }
        defer { if sharesHold { layer.markUsed(); if fieldHold == .bare { fieldHold = .modifier } } }
        if kind == .flagsChanged {
            if IsSecureEventInputEnabled() != secureInput { onSecureInput() }
            if event.getIntegerValueField(.eventSourceUserData) != Self.ownEventMark { dropLayerIfLost(e.keyCode, flags: event.flags.rawValue) }
            otherControl(event.flags.rawValue)
            if secureInput { onFieldModifiers() }
            if recentModifiers.count == 4 { recentModifiers.removeFirst() }
            recentModifiers.append((e.flags, event.getIntegerValueField(.eventSourceUserData) == Self.ownEventMark, sender(of: event)))
            if event.getIntegerValueField(.eventSourceUserData) != Self.ownEventMark { heldSides = heldSides.suffix(7) + [(e.flags, e.time)] }
            if fileDragKey ?? .option == .option, sent.keyCode == KeyCode.leftOption || sent.keyCode == KeyCode.rightOption, event.flags.contains(.maskAlternate),
               layer.layerKey(keyCode: sent.keyCode) == nil, let onDragKey, !secureInput, Self.dragging {
                DispatchQueue.main.async { onDragKey(.option) }
            }
        }
        // A Cmd+V that reaches the app counts, Pilot's own too (the first paste of a sequence, Omarchy's Hyper+V); one the
        // layer takes does not (Hyper+V with right Command as the layer key carries Command).
        if event.getIntegerValueField(.eventSourceUserData) == Self.ownEventMark {
            if e.isPaste { onPaste() }
            return pass
        }
        // A layer key or a Hyper chord is the keyboard's, never a mouse button's: Learn watches neither.
        func mouseMay() -> Bool { !layer.isDown && layer.layerKey(keyCode: e.keyCode) == nil }
        // A key a mouse sends (its app set it on a button) is the mouse's: taken while a catch waits or when bound, from
        // that mouse only, so its Esc is caught rather than cancelling; the keyboard's same key goes on below. Under Hyper
        // a bound one runs its Hyper bind, else its plain one, and never reaches the layer. A taken press's repeats and
        // release follow it by sender, even once the catch has ended or a layer key went down.
        if kind != .flagsChanged, captureMouse != nil || mouseKeyCodes.contains(e.keyCode) || mouseKeys.holds(e.keyCode) {
            let sender = self.sender(of: event)
            let hyper = kind == .keyDown && !e.autorepeat && isHyperHeld() ? layer.sublayer(flags: e.flags) : nil
            let decision = mouseKeys.route(keyCode: e.keyCode, flags: e.flags, sender: sender, isDown: kind == .keyDown,
                                           isRepeat: e.autorepeat, learning: captureMouse != nil,
                                           mayStart: layer.layerKey(keyCode: e.keyCode) == nil, hyper: hyper,
                                           isBound: isBound, fromMouse: { isKeyFromMouse($0, sender) }, holds: isBound)
            if take(decision) { return nil }
        }
        // After the mouse's keys: a side button bound to Esc did its bind above, so only the keyboard's Esc gets here.
        if cancelsDictationOnEscape || cancelCountdown != nil || cancelTalk != nil || endScrollCapture != nil || endRing != nil || endZoom != nil || !modalKeysDown.isEmpty, kind != .flagsChanged, modalKey(e) { return nil }
        if let learnKey, kind == .keyDown, !e.autorepeat, mouseMay() { learnKey(e, sender(of: event)) }
        if stepsBack(e) {
            if e.isPaste { onPaste() }
            return pass
        }
        if keeps(e, taken: route(e)) { return goesOn ? pass : nil }
        // Before onPaste, so a ⌘V taken to move files is no paste in sequence; its repeats and release go with it (modalKey).
        if kind == .keyDown, takeKey(e) { modalKeysDown.insert(e.keyCode); return nil }
        if e.isPaste { onPaste() }
        guard kind == .keyDown else { return pass }
        optionWithoutCommand(e, from: sender(of: event))
        return onTyped(e, { Self.characters(of: event) }) ? nil : pass
    }

    /// A C or V reaching the app with Option and no Command or Control, as a keyboard sent it: ç or √ where a copy or a
    /// paste was meant. The tap passes it untouched, so the modifier changes before it say who sent the Option: left
    /// Option's device bit (0x20) without Command is the keyboard's; Command (0x100000) there and gone from the key lost it
    /// in the HID state; the sender ids name the keyboard or the mouse (the media log lines list each device's). Logs
    /// modifier flags and device ids only, never which key or what it types.
    private func optionWithoutCommand(_ e: KeyEvent, from sender: UInt64) {
        guard !e.autorepeat, e.keyCode == KeyCode.c || e.keyCode == KeyCode.v,
              e.flags & KeyEvent.chordMask == KeyEvent.altMask else { return }
        let before = recentModifiers.map { "0x\(String($0.flags, radix: 16)) from \($0.sender)\($0.own ? " (own)" : "")" }
        log.notice("Option without Command on a copy or paste key, flags 0x\(String(e.flags, radix: 16), privacy: .public) from \(sender, privacy: .public); modifier changes before it: \(before.joined(separator: ", "), privacy: .public)")
    }

    /// What a press of `keyCode` does while a modal runs: Esc zooms out of a zoom box and Space freezes it; Esc cancels a
    /// dictation take, a recording's count down or Talk and mark up; Return ends a scrolling capture and Esc cancels it. Nil lets it pass.
    /// Under Hyper only an open ring and a zoom take their Esc (a key holds a ring open); every other key is the layer's.
    private func modalAction(_ keyCode: Int64, underHyper: Bool = false) -> (() -> Void)? {
        if let endRing, keyCode == KeyCode.escape { return endRing }
        if let endZoom, keyCode == KeyCode.escape { return endZoom }
        if underHyper { return nil }
        if keyCode == KeyCode.space, let freezeZoom { return freezeZoom }
        if cancelsDictationOnEscape, keyCode == KeyCode.escape { return onDictationEscape }
        if let cancelCountdown, keyCode == KeyCode.escape { return cancelCountdown }
        if let cancelTalk, keyCode == KeyCode.escape { return cancelTalk }
        switch keyCode {
        case KeyCode.escape: return cancelScrollCapture
        case KeyCode.returnKey, KeyCode.keypadEnter: return endScrollCapture
        default: return nil
        }
    }

    /// A key while a modal runs: true takes it. A press decides afresh, so a release the tap missed never keeps a key
    /// taken; its repeats and release go where the press went, even once the modal has ended, so the app never gets a
    /// release without its press. Under Hyper the key is the layer's (modalAction); with Cmd, Ctrl or Option it is a
    /// shortcut (Cmd+Opt+Esc opens Force Quit).
    private func modalKey(_ e: KeyEvent) -> Bool {
        switch e.kind {
        case .keyDown where !e.autorepeat:
            let action = e.flags & KeyEvent.chordMask != 0 ? nil : modalAction(e.keyCode, underHyper: layer.isDown)
            if let action { modalKeysDown.insert(e.keyCode); action() } else { modalKeysDown.remove(e.keyCode) }
            return action != nil
        case .keyUp: return modalKeysDown.remove(e.keyCode) != nil
        default: return modalKeysDown.contains(e.keyCode)
        }
    }

    /// The registry id of the HID service that sent `event`; 0 when macOS does not say.
    private func sender(of event: CGEvent) -> UInt64 {
        senderField.map { UInt64(bitPattern: event.getIntegerValueField($0)) } ?? 0
    }

    /// Locks the keyboard (KeyboardLock): from now every key is taken until `unlockKeyboard`. The layer and every hold let
    /// go first, as their releases will not be seen. Refused while the tap is not taking keys (off, paused) or already
    /// locked, so a lock never claims keys it cannot take.
    func lockKeyboard(_ newLock: KeyboardLock) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard tap != nil, !isPaused, keyboardLock == nil else { return false }
        dropLayer()
        releaseAll()
        keyboardLock = newLock
        return true
    }

    /// Ends the lock, once: every later call does nothing. A key the lock took that is still down (Esc, held 3 s) stays
    /// taken as a modal's key, its repeats and release with it (modalKey), so none reaches the app in front.
    func unlockKeyboard(_ end: KeyboardLock.End) {
        lock.lock(); defer { lock.unlock() }
        guard let ended = keyboardLock else { return }
        keyboardLock = nil
        modalKeysDown.formUnion(ended.takenDown)
        onUnlock(end)
    }

    /// An event while the keyboard is locked: true takes it. Pilot's own posts pass; of the system-defined events only the
    /// keys' are taken (KeyboardLock.takes), so the mouse stays live. Past the safety unlock the lock ends and the event goes
    /// the unlocked way, a held key's repeat taken with its release (unlockKeyboard).
    private func locked(_ type: CGEventType, _ event: CGEvent) -> Bool {
        guard event.getIntegerValueField(.eventSourceUserData) != Self.ownEventMark, var held = keyboardLock else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        if type.rawValue == BrightnessKeys.eventType {
            if now >= held.until { unlockKeyboard(.safety); return decide(type: type, event: event) == nil }
            return Self.systemDefined(event).map { KeyboardLock.takes(systemDefinedSubtype: $0.subtype, data1: $0.data1) } ?? true
        }
        let kind: KeyEvent.Kind
        switch type {
        case .keyDown: kind = .keyDown
        case .keyUp: kind = .keyUp
        case .flagsChanged: kind = .flagsChanged
        default: return false
        }
        let outcome = held.handle(KeyEvent(kind: kind, keyCode: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags.rawValue,
                                           autorepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0, time: now))
        keyboardLock = held
        switch outcome {
        case .take: return true
        case .pass: return false
        case .escape(let down): onLockEscape(down, now); return true
        case .expired: unlockKeyboard(.safety); return decide(type: type, event: event) == nil
        }
    }

    /// macOS turned the tap off: back on, and every release it may have missed meanwhile is settled now. Keys went past it
    /// meanwhile, so a keyboard lock ends.
    func tapDisabled(_ reason: String) {
        lock.lock(); defer { lock.unlock() }
        unlockKeyboard(.tapOff)
        if let tap, !isPaused { CGEvent.tapEnable(tap: tap, enable: true) }
        dropLayerIfKeyUp()
        releaseAll()
        onTapDisabled(reason)
    }

    /// A system-defined event: a media key the mouse sent and a bind or Learn wants is taken; the brightness keys go to
    /// onBrightness, which may take them; every other one (volume, media, the keyboard's own) passes untouched. Pilot's
    /// own media keys (Post.media) are never the mouse's.
    private func systemDefined(_ event: CGEvent, own: Bool) -> Bool {
        guard let (subtype, data1) = Self.systemDefined(event) else { return false }
        // A volume, brightness or play key under Hyper in a password field: no quick tap.
        if !own, controlIsHyper != nil, KeyboardLock.takes(systemDefinedSubtype: subtype, data1: data1) { layer.markUsed(); fieldHold = .media }
        if captureMouse != nil {
            log.notice("mouse learn: system-defined subtype \(subtype, privacy: .public) data1 0x\(String(data1, radix: 16), privacy: .public)\(own ? " (own)" : "", privacy: .public) fields \(Self.fields(of: event), privacy: .public)")
        }
        if !own, let media = MouseKeys.MediaPress(subtype: subtype, data1: data1) {
            let hyper = media.isDown && !media.isRepeat && isHyperHeld()
            let decision = mouse.route(media.key, isDown: media.isDown, isRepeat: media.isRepeat, hyper: hyper, learning: captureMouse != nil,
                                       isBound: isBound, fromMouse: { isFromMouse(media, $0) }, holds: isBound)
            if take(decision) { return true }
            if let learnMedia, media.isDown, !media.isRepeat { learnMedia(media.keyType) }
        }
        guard !isSteppedBack, let press = BrightnessKeys.press(subtype: subtype, data1: data1) else { return false }
        return onBrightness(press)
    }

    /// A mouse button past 2 (MouseButtonTap): true takes it. Paused (Bitwarden's unlock) or the keyboard locked, every
    /// press passes and no mouse bind runs. Under Hyper its Hyper bind runs (P51).
    func mouseButton(_ number: Int64, isDown: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !isPaused, keyboardLock == nil else { return false }
        if captureMouse != nil, isDown { log.notice("mouse learn: button \(number, privacy: .public) (Mouse \(number + 1, privacy: .public))") }
        let taken = take(mouse.route(MouseKeys.button(number), isDown: isDown, hyper: isDown && isHyperHeld(), learning: captureMouse != nil,
                                     isBound: isBound, holds: isBound))
        if isDown { if taken { touches.others -= 1 } else { (touches.hand, switcher) = (touches.hand + 1, .closed) } }
        return taken
    }

    /// One step of Hyper + the wheel, bound (HyperScroll, after its callback): run and let go at once.
    func scrolled(_ key: Key) {
        lock.lock(); defer { lock.unlock() }
        guard keyboardLock == nil else { return }
        _ = take(.run(key))
        _ = take(.release(key))
    }

    /// Hold after ran out on a hold-bound press (P74): its hold runs if the press is still down and waiting, and every
    /// hold was not let go since the timer was armed (`generation`; nil from a test).
    func holdFired(_ key: Key, generation: Int? = nil) {
        lock.lock(); defer { lock.unlock() }
        guard !isPaused, keyboardLock == nil, generation.map({ $0 == holdGeneration }) ?? true else { return }
        _ = take(MouseKeys.isKey(key.keyCode) ? mouseKeys.fire(key) : mouse.fire(key))
    }

    /// Runs what a mouse trigger's decision says: true takes the event.
    private func take(_ decision: MouseKeys.Decision) -> Bool {
        switch decision {
        case .pass: return false
        case .swallow: return true
        // Held in `down` with the keys, so releaseAll ends a held mouse bind too. A bind run under Hyper, its Hyper one or
        // its plain one, used the held layer: no quick-tap Escape at its release.
        case .run(let key):
            layerUsed()
            down[key.keyCode] = key
            onRun(key, false)
        case .release(let key): if let key = down.removeValue(forKey: key.keyCode) { onRelease(key) }
        case .arm(let key): armHold(self, key)
        // A click with a bind of its own runs it at once; with none, a media key goes on to Now Playing, and a button's or
        // a keystroke's does nothing (Sven, Q370).
        case .click(let key):
            if isBound(key) { _ = take(.run(key)); _ = take(.release(key)) } else if MouseKeys.isMedia(key.keyCode) { onReplay(key) }
        case .learn(let key):
            let capture = captureMouse
            captureMouse = nil
            capture?(key)
        }
        return true
    }

    /// Every integer field the event has set, "n=v" for fields 0 to 199: Learn's log line, so the first press shows
    /// whether any field names the device that sent it.
    static func fields(of event: CGEvent) -> String {
        (UInt32(0)..<200).compactMap { raw -> String? in
            guard let field = CGEventField(rawValue: raw) else { return nil }
            let v = event.getIntegerValueField(field)
            return v == 0 ? nil : "\(raw)=\(v)"
        }.joined(separator: " ")
    }

    /// The characters a key event types, as the focused app gets them (the layout and Shift or Option applied).
    static func characters(of event: CGEvent) -> String {
        var length = 0
        var units = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
        return String(utf16CodeUnits: units, count: length)
    }

    /// The press being routed came through a hot key while a password field had the keyboard (SecureHotKeys): onRun and
    /// onUnbound read it, and nothing then logs, counts or names the key.
    @TapLocked private(set) var isUnseen = false

    /// `route` for such a press.
    func routeUnseen(_ e: KeyEvent) {
        lock.lock(); defer { lock.unlock() }
        isUnseen = true
        defer { isUnseen = false }
        _ = route(e)
    }

    /// What the tap does with a key event, CGEvent aside, so tests drive it: true swallows it.
    func route(_ e: KeyEvent) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if e.kind == .keyDown, e.keyCode == KeyCode.escape { onEscape() }
        // Hyper stuck down by a lost release would make dictation's Right Control a bind's.
        if e.keyCode == KeyCode.rightControl, e.isModifierDown, layer.layerKey(keyCode: e.keyCode) == nil { dropLayerIfKeyUp(flags: e.flags) }
        // Watched, never taken: a lone tap of the dictation key reaches the app as the plain modifier it is.
        if dictationKey.key != .off, !secureInput { dictated(dictationKey.handle(e, layerDown: layer.isDown, clickedWithin: clickedWithin)) }
        if e.kind == .keyDown, !e.autorepeat, layer.isDown, layer.layerKey(keyCode: e.keyCode) == nil {
            fieldHold = .shortcut
            // One HID read per key pressed under Hyper, never per typed key: a layer stuck down lets this key through.
            dropLayerIfKeyUp(flags: e.flags)
        }
        if e.kind == .flagsChanged, layer.isDown, layer.layerKey(keyCode: e.keyCode) == nil { onModifiers(layer.sublayer(flags: e.flags)) }
        let onlyHyper = captureOnlyHyper, bound = isBound
        let decision = layer.handle(e, isBound: captureNext == nil ? isBound : { $0.hyper || !onlyHyper || bound($0) })
        if e.keyCode == KeyCode.rightControl || rightControl.isDown, !secureInput { rightControl(rightControl.handle(e, layer: layer, clickedWithin: clickedWithin)) }
        if e.kind == .keyUp, let key = down.removeValue(forKey: e.keyCode) { onRelease(key) }
        switch decision {
        case .pass: return false
        case .swallow: return true
        case .layerOn:
            releaseMayBeLost = false
            lastHold = (e.time, e.time)
            fieldHold = .bare
            onLayerChange(true)
            // Hyper as the drag key, pressed during a drag: used here, in the callback, as layerUsed marks a hold, so a
            // quick tap's release never posts the Escape that would cancel the drag, however late the main queue puts the
            // panel up; onKey after onLayerChange, so the binds overlay it just timed never shows over the ring.
            if fileDragKey ?? .hyper == .hyper, let onDragKey, !secureInput, Self.dragging {
                layer.markUsed()
                fieldHold = .other
                onKey()
                DispatchQueue.main.async { onDragKey(.hyper) }
            }
        case .layerOff(let quickTap):
            releaseMayBeLost = false
            lastHold.to = e.time
            onLayerChange(false)
            lookAtFront()
            if quickTap { if controlIsHyper != nil || secureInput || isSecureNow() { onFieldTap(lastHold.from, e.time) } else { quickTapped() } }
            else if controlIsHyper != nil, layer.quickTapEscape, fieldHold != .shortcut {
                FieldLog.say("no quick tap: \(fieldHold.rawValue)")
            }
        case .run(let key, let autorepeat):
            onKey()
            if let capture = captureNext, key.hyper || !captureOnlyHyper { captureNext = nil; capture(key) }
            else {
                // The board shows the key, then the bind runs: a pick never eats a bound key (T48).
                _ = pick(key, autorepeat)
                if !autorepeat { down[e.keyCode] = key }
                onRun(key, autorepeat)
            }
        case .unbound(let key):
            onKey()
            if !pick(key, e.autorepeat) { onUnbound(key, e.autorepeat) }
        case .toggleCapsLock: onToggleCapsLock()
        }
        return true
    }

    /// Right Control under Hyper (RightControlTap): a tap runs its bind, as a key would, pressed and let go at once. With no
    /// bind on it, nothing here changes what it did.
    private func rightControl(_ step: RightControlTap.Step) {
        let key = RightControlTap.key
        guard step != .none, captureNext != nil || picking != nil || isBound(key) else { return }
        if step == .began { return layer.markUsed() }
        onKey()
        if let capture = captureNext { captureNext = nil; return capture(key) }
        _ = pick(key, false)
        guard isBound(key) else { return }
        onRun(key, false)
        onRelease(key)
    }

    /// Whether a mouse press is under Hyper, held or as its flags' chord (isHyperHeld, isHeldAlone), under one lock: the
    /// drag tap's press gate asks it of every press.
    func holdsHyper(flags: UInt64) -> Bool { lock.withLock { isHyperHeld() || layer.isHeldAlone(flags: withoutHyper(flags)) } }

    func isHeldAlone(flags: UInt64) -> Bool { lock.withLock { layer.isHeldAlone(flags: withoutHyper(flags)) } }

    /// A Hyper drag took the held layer (MouseDragTap): no quick-tap Escape at its release, and the overlay closes as
    /// for a key. No bind runs: the tap never sees the mouse.
    func layerUsed() {
        lock.lock(); defer { lock.unlock() }
        guard layer.isDown else { return }
        layer.markUsed()
        fieldHold = .other
        onKey()
    }

    /// A Hyper key to the Binds board while it picks, once per press; false when it is not picking. A free key stops
    /// here; a bound one runs after it (route).
    private func pick(_ key: Key, _ autorepeat: Bool) -> Bool {
        guard let picking, key.hyper else { return false }
        if !autorepeat { picking(key) }
        return true
    }

    /// Escape for a quick tap. During a zoom, a take or a scrolling capture it is theirs, as the keyboard's is; posted, it
    /// would pass as Pilot's own.
    func quickTapped() {
        lock.lock(); defer { lock.unlock() }
        if let action = modalAction(KeyCode.escape) { action() } else { postEscape() }
    }

    /// The one key Pilot sends to the focused app: Escape for a quick tap of the layer key, as the user asked.
    private func postEscape() {
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: escapeSource, virtualKey: CGKeyCode(KeyCode.escape), keyDown: down) else { continue }
            e.setIntegerValueField(.eventSourceUserData, value: Self.ownEventMark)
            // Bare there: with Hyper's Control in it, it would be a shortcut SecureHotKeys claims.
            if secureInput { e.flags = [] }
            e.post(tap: .cghidEventTap)
        }
        if !secureInput { log.notice("quick tap: Escape") }
    }
}

private let tapCallback: CGEventTapCallBack = { _, type, event, userInfo in
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    // On the tap thread (EventTapThread): handle holds the tap's lock for the whole event.
    return Unmanaged<HyperTap>.fromOpaque(userInfo).takeUnretainedValue().handle(type: type, event: event)
}

/// One of HyperTap's properties, read and written under the tap's lock: the tap thread's callback and the main thread
/// both reach them.
@propertyWrapper
struct TapLocked<Value> {
    private var value: Value

    init(wrappedValue: Value) { value = wrappedValue }

    @available(*, unavailable, message: "HyperTap's own properties only")
    var wrappedValue: Value {
        get { fatalError() }
        set { fatalError() }
    }

    static subscript(_enclosingInstance tap: HyperTap, wrapped _: ReferenceWritableKeyPath<HyperTap, Value>,
                     storage storage: ReferenceWritableKeyPath<HyperTap, TapLocked>) -> Value {
        get { tap.lock.withLock { tap[keyPath: storage].value } }
        set { tap.lock.withLock { tap[keyPath: storage].value = newValue } }
    }
}
