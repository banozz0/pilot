import CoreGraphics
import Foundation
import PilotCore
import Testing
@testable import Pilot

/// Pilot steps back while an app on its list, one that shows another computer, is in front (a tester, 2026-12-23: ⌘Space
/// opened Pilot's launcher, not the remote one). The front app here is made up, and no key is pressed or posted.
@MainActor
@Suite("Step back")
struct StepBackTests {
    @MainActor final class Rig {
        final class Front: @unchecked Sendable { var app: UInt64 = 1, asked = 0 }
        static let remote: UInt64 = 7, cmdSpace = Key("space", .cmd, hyper: false)

        let tap: HyperTap, stepBack: StepBack, keys = SecureHotKeysTests.Keys(), hot: SecureHotKeys, front = Front()
        var apps = ["com.apple.ScreenSharing"], runs: [Key] = [], releases: [Key] = [], typed = 0, escapes = 0, capsLocks = 0

        init(_ layerKey: LayerKey = .capsLock) {
            tap = HyperTap(layer: HyperLayer(layerKey: layerKey))
            stepBack = StepBack(tap: tap)
            hot = SecureHotKeys(tap: tap, registrar: keys)
            tap.isBound = { [Key("j"), Self.cmdSpace].contains($0) }
            tap.onRun = { [unowned self] key, isRepeat in if !isRepeat { runs.append(key) } }
            tap.onRelease = { [unowned self] in releases.append($0) }
            tap.onTyped = { [unowned self] _, _ in typed += 1; return true }
            tap.onToggleCapsLock = { [unowned self] in capsLocks += 1 }
            tap.onStepBack = { [unowned self] in hot.sync() }
            hot.binds = { [Key("j"): "apps.passwords"] }
            hot.isSecure = { false }
            hot.isFull = { true }
            // The real one asks for an installed tap too.
            hot.isRunning = { [unowned self] in tap.takesKeys }
            hot.sync()
            stepBack.apps = { [unowned self] in apps }
            stepBack.running = { $0 == "com.apple.ScreenSharing" ? [Self.remote] : [] }
            stepBack.front = { [front] in front.asked += 1; return front.app }
            stepBack.follow()
        }

        func inFront(_ remote: Bool) { front.app = remote ? Self.remote : 1 }

        /// The key as the keyboard sends it; true when it reaches the app in front.
        @discardableResult func key(_ code: Int64, _ isDown: Bool = true, flags: UInt64 = 0, again: Bool = false) -> Bool {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: isDown)!
            if LayerKey(keyCode: code)?.side != nil { event.type = .flagsChanged }
            event.flags = CGEventFlags(rawValue: flags)
            event.setIntegerValueField(.keyboardEventAutorepeat, value: again ? 1 : 0)
            return tap.handle(type: event.type, event: event) != nil
        }
        func tapped(_ code: Int64, flags: UInt64 = 0) -> [Bool] { [key(code, flags: flags), key(code, false, flags: flags)] }
    }

    static let j = Key("j").keyCode, space = Key("space").keyCode, f18 = KeyCode.f18
    static let cmd = KeyEvent.flags(for: .leftCmd), chord = KeyEvent.chordMask

    @Test("In front: ⌘Space, Hyper, a Hyper chord and a snippet's keys all go to it; behind, each is Pilot's again, with no word of the switch")
    func everyKey() {
        let rig = Rig()
        #expect(rig.tapped(Self.space, flags: Self.cmd) == [false, false] && rig.runs == [Rig.cmdSpace])
        rig.inFront(true)
        #expect(rig.tapped(Self.space, flags: Self.cmd) == [true, true])
        #expect(rig.key(Self.f18) && rig.tapped(Self.j) == [true, true] && rig.key(Self.f18, false))
        #expect(rig.tapped(Self.j, flags: Self.chord) == [true, true])
        #expect(rig.tapped(0) == [true, true] && rig.typed == 0)
        #expect(rig.runs == [Rig.cmdSpace] && rig.tap.isSteppedBack)
        rig.inFront(false)
        #expect(rig.tapped(Self.space, flags: Self.cmd) == [false, false])
        #expect(!rig.key(Self.f18) && !rig.key(Self.j) && rig.runs == [Rig.cmdSpace, Rig.cmdSpace, Key("j")])
        #expect(!rig.tap.isSteppedBack)
    }

    @Test("A bind's key held as such an app comes to the front: its repeats and release stay Pilot's, and a Hyper held on runs its next bind")
    func intoIt() {
        let rig = Rig()
        rig.key(Self.f18); rig.key(Self.j)
        rig.inFront(true)
        rig.stepBack.follow()
        #expect(!rig.key(Self.j, again: true) && !rig.key(Self.j, false) && rig.releases == [Key("j")])
        #expect(rig.tapped(Self.j) == [false, false] && rig.runs.count == 2, "Hyper is still held")
        #expect(!rig.key(Self.f18, false) && !rig.tap.layer.isDown)
        #expect(rig.tap.isSteppedBack && rig.tapped(Self.j) == [true, true])

        // Hyper up before the arrow it moved with: the app never had its press, so it gets no run of repeats.
        let first = Rig()
        first.key(Self.f18); first.key(Self.j)
        first.inFront(true)
        #expect(!first.key(Self.f18, false) && first.tap.isSteppedBack)
        #expect(!first.key(Self.j, again: true) && !first.key(Self.j, false) && first.releases == [Key("j")])
        #expect(first.tapped(Self.j) == [true, true])

        let plain = Rig()
        plain.key(Self.space, flags: Self.cmd)
        plain.inFront(true)
        #expect(!plain.key(Self.space, again: true), "⌘ up before Space")
        #expect(!plain.key(Self.space, flags: Self.cmd, again: true) && !plain.key(Self.space, false) && plain.releases == [Rig.cmdSpace])
    }

    @Test("Hyper's release hidden by a password field there: the next key goes to the app all the same")
    func lostRelease() {
        let rig = Rig()
        rig.tap.isLayerKeyDown = { _ in false }
        rig.key(Self.f18)
        rig.tap.mayHaveLostRelease()
        rig.inFront(true)
        #expect(rig.tapped(Self.space, flags: Self.cmd) == [true, true] && rig.runs.isEmpty)
    }

    @Test("A key held in such an app as another comes to the front: its release goes on, so no app keeps it down, and Hyper works at its next press",
          arguments: [LayerKey.capsLock, .rightCommand, .leftOption])
    func outOfIt(_ hyper: LayerKey) {
        let rig = Rig(hyper), held = hyper.side.map(KeyEvent.flags(for:)) ?? 0
        rig.inFront(true)
        #expect(rig.key(hyper.keyCode, flags: held) && rig.key(Self.j, flags: held))
        rig.inFront(false)
        rig.stepBack.follow()
        #expect(rig.key(Self.j, false, flags: held) && rig.key(hyper.keyCode, false))
        #expect(!rig.tap.layer.isDown && rig.runs.isEmpty)
        #expect(!rig.key(hyper.keyCode, flags: held) && !rig.key(Self.j, flags: held) && rig.runs == [Key("j")])
    }

    @Test("Its app taken off the list while in front: Pilot's keys work at once, and put back on, they go to it")
    func listChanged() {
        let rig = Rig()
        rig.inFront(true)
        #expect(rig.tapped(Self.space, flags: Self.cmd) == [true, true])
        rig.apps = []
        rig.stepBack.follow()
        #expect(!rig.tap.isSteppedBack && rig.tapped(Self.space, flags: Self.cmd) == [false, false])
        rig.apps = ["com.apple.ScreenSharing"]
        rig.stepBack.follow()
        #expect(rig.tap.isSteppedBack && rig.tapped(Self.space, flags: Self.cmd) == [true, true])
        rig.stepBack.stop()
        #expect(!rig.tap.isSteppedBack && rig.tapped(Self.space, flags: Self.cmd) == [false, false])
    }

    @Test("Pilot's shortcuts registered with macOS are let go meanwhile and taken again after")
    func registered() {
        let rig = Rig(), before = rig.keys.registered
        #expect(!before.isEmpty)
        rig.inFront(true)
        rig.stepBack.follow()
        #expect(rig.keys.registered.isEmpty)
        rig.inFront(false)
        rig.stepBack.follow()
        #expect(rig.keys.registered == before)
    }

    @Test("What Pilot itself put up still takes its Esc there, and Shift+Caps Lock is still Caps Lock")
    func stillPilots() {
        let rig = Rig()
        rig.inFront(true)
        rig.tap.endZoom = { [unowned rig] in rig.escapes += 1 }
        #expect(rig.tapped(KeyCode.escape) == [false, false] && rig.escapes == 1)
        rig.tap.endZoom = nil
        #expect(rig.tapped(KeyCode.escape) == [true, true])
        #expect(rig.tapped(Self.f18, flags: KeyEvent.shiftMask) == [false, false] && rig.capsLocks == 1)
    }

    @Test("No app of the list running: no key asks who is in front")
    func asksNothing() {
        let rig = Rig()
        rig.apps = ["com.microsoft.rdc.macos"]
        rig.stepBack.follow()
        rig.front.asked = 0
        _ = rig.tapped(0); _ = rig.tapped(Self.space, flags: Self.cmd)
        #expect(rig.front.asked == 0)
    }

    @Test("The list is the remote desktop apps until set; `pilot set stepBack.apps` takes bundle ids, comma-separated, or none")
    func setting() async {
        let rig = SettingsSchemaTests.Rig()
        #expect(rig.settings.stepBackApps.prefix(2) == ["com.apple.ScreenSharing", "com.microsoft.rdc.macos"])
        #expect(await rig.ask("set", StepBackApps.key, "com.utmapp.UTM, com.apple.ScreenSharing").ok)
        #expect(await rig.ask("get", StepBackApps.key).result == .string("com.utmapp.UTM,com.apple.ScreenSharing"))
        #expect(await rig.ask("set", StepBackApps.key, "").ok)
        #expect(rig.settings.stepBackApps.isEmpty)
    }
}
