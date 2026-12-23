import Foundation
import Observation
import PilotCore

/// Pilot's one key mapping set on this Mac (KeyMappingEntry.pilotSet), and how Hyper comes while a password field has the
/// keyboard, whichever keys are Hyper: as one Control key (HyperAsControl), so the tap and SecureHotKeys work there. The
/// engine runs it, and the password field key test (Tests/KeyTest) the same code with a note of its own. Another program's
/// entries stay as they are, another Pilot's included.
@Observable @MainActor
final class HyperInFields: ScreenPausing {
    @ObservationIgnored private let tap: HyperTap
    @ObservationIgnored private let hotKeys: SecureHotKeys
    /// Clipboard's switch.
    @ObservationIgnored var isOn: () -> Bool = { false }
    @ObservationIgnored var layerKeys: () -> [LayerKey] = { [] }
    @ObservationIgnored var swaps: () -> [KeySwap] = { [] }
    /// A password field has the keyboard (SecureInputMonitor).
    @ObservationIgnored var isSecure: () -> Bool = { false }
    /// The tap is installed.
    @ObservationIgnored var isRunning: () -> Bool
    /// The mapping was written, or macOS refused it.
    @ObservationIgnored var onWrite: (_ wrote: Bool) -> Void = { _ in }
    /// macOS's mapping, read (nil when it gave no answer) and set whole; a test's is a list of its own.
    @ObservationIgnored var current: () -> [KeyMappingEntry]? = { CapsLockRemap.current }
    @ObservationIgnored var set: ([KeyMappingEntry]) -> Bool = CapsLockRemap.set
    @ObservationIgnored private let note: URL
    /// What a killed Pilot may have left with no note. None for the key test: that is the Pilot's running beside it.
    @ObservationIgnored private let left: [KeyMappingEntry]
    /// The screen is locked or asleep: its own password is typed with every key itself.
    @ObservationIgnored private var asleep = false

    /// Pilot's mapping set as last written (Caps Lock to F18, the swaps), empty when none is.
    @ObservationIgnored private(set) var written: [KeyMappingEntry] = []
    /// The entries Pilot did not write, as last read: Binds › Swap keys refuses a swap on their keys.
    private(set) var foreign: [KeyMappingEntry] = []

    /// Gives the keys back should this app end while one is sent as Control.
    @ObservationIgnored private let keysBack: any KeyReturning
    /// It could not start, or ended: Hyper waits for the rest of this password field, and the tips say so.
    private(set) var isUnwatched = false

    init(tap: HyperTap, hotKeys: SecureHotKeys, note: URL = CapsLockRemap.controlNote, left: [KeyMappingEntry] = [.pilotCapsLockToF18],
         keysBack: (any KeyReturning)? = nil) {
        self.tap = tap
        self.hotKeys = hotKeys
        self.note = note
        self.left = left
        self.keysBack = keysBack ?? KeysBack(note: note)
        isRunning = { tap.isRunning }
    }

    /// How Hyper comes in a password field; nil while its switch is off or no Hyper key can work there.
    var control: HyperAsControl? { needsWatch(possible) && isUnwatched ? nil : possible }
    private var possible: HyperAsControl? { isOn() ? HyperAsControl(layerKeys: layerKeys(), foreign: foreign) : nil }
    private func needsWatch(_ control: HyperAsControl?) -> Bool { control?.mapped.isEmpty == false }

    /// How it should come now, the watch aside; nil for as itself. Not with the tap paused for Bitwarden's unlock, when
    /// nothing would catch its Control+key, nor while Pilot steps back.
    private var asked: HyperAsControl? { isSecure() && !asleep && isRunning() && tap.takesKeys && tap.layer.isOn ? control : nil }

    /// How it may come now: no key is sent as Control before KeysBack says it watches. Until then Hyper is itself, and its
    /// word brings `follow` back.
    private func wanted() -> HyperAsControl? {
        guard let asked, needsWatch(asked), !keysBack.isReady else { return asked }
        keysBack.start { [weak self] isReady in
            if !isReady { self?.isUnwatched = true }
            self?.follow()
        }
        return keysBack.isReady ? asked : nil
    }

    private func letWatchGo() { if !needsWatch(asked), !needsWatch(tap.controlIsHyper) { keysBack.end() } }

    /// Every entry Pilot wrote or may have. A key sent as Control only where Pilot noted it, a killed Pilot's included: the
    /// user may map a key to Control too.
    var own: Set<KeyMappingEntry> { KeyMappingEntry.pilotOwned(written: written + CapsLockRemap.sentAsControl(note), swaps: swaps(), left: left) }

    /// A password field took the keyboard or let it go, or what `asked` asks changed.
    func follow() {
        if isUnwatched, !isSecure() { isUnwatched = false }
        if isRunning(), wanted() != tap.controlIsHyper { write() } else { letWatchGo() }
    }

    /// Whether the change to `next` waits for Hyper to come up, which calls `follow`. Out of a field always, as macOS lets a
    /// held key go when its mapping changes. Into one, a modifier held as Hyper comes up first too: let go under the hand,
    /// the next key would be typed bare into the field. Any other Hyper key's release is hidden there, and its keys type bare
    /// already.
    private func waits(for next: HyperAsControl?) -> Bool {
        guard tap.layer.isDown else { return false }
        guard let next, let held = tap.layer.heldBy else { return true }
        return held.side != nil && next.mapped.contains(held)
    }

    func pause() { asleep = true; follow() }
    func resume() { if asleep { asleep = false; follow() } }

    /// Pilot's set as the settings and a password field want it now, over every other entry there is (`mapping`, as read
    /// just before). Nothing is written when macOS would not say what there is.
    func write(over mapping: [KeyMappingEntry]? = nil) {
        defer { letWatchGo() }
        guard let mapping = mapping ?? current() else { return onWrite(false) }
        let own = own, others = mapping.filter { !own.contains($0) }
        if others != foreign { foreign = others }
        let control = wanted(), before = tap.controlIsHyper
        guard control == before || !waits(for: control) else { return }
        let next = KeyMappingEntry.pilotSet(layerKeys: layerKeys(), swaps: swaps(), foreign: foreign, control: control)
        // Noted before it is written, with what an earlier note names, so whichever is in force as Pilot is killed can be
        // put back; not noted, not written.
        if let control, needsWatch(control) {
            let noted = CapsLockRemap.sentAsControl(note)
            guard CapsLockRemap.note(noted + control.entries.filter { !noted.contains($0) }, at: note) else { return onWrite(false) }
        }
        // Written also when a killed Pilot left a mapping behind; skipped when every keyboard holds it already.
        let all = KeyMappingEntry.merged(mapping, own: own, next: next), isWritten = next == written && Set(all) == Set(mapping)
        guard !isWritten || control != before else {
            // One a crashed Pilot left, its key put back since.
            if !needsWatch(control) { forget() }
            return
        }
        send(next, as: control) {
            // Looked at again at the last moment: a Hyper press since would have its key let go under the hand.
            if control != before, waits(for: control) { return nil }
            return isWritten || set(all)
        }
    }

    /// Every entry of Pilot's gone, and every key itself again: the tap off, and quit. Refused, the note and the watch stay.
    func unmap() {
        guard !written.isEmpty || tap.controlIsHyper != nil else { return }
        send([], as: nil) {
            guard let mapping = current() else { return false }
            let all = KeyMappingEntry.merged(mapping, own: own, next: [])
            return Set(all) == Set(mapping) || set(all)
        }
        if !needsWatch(tap.controlIsHyper) { keysBack.end() }
    }

    /// `entries` are Pilot's set once `set` has written them, and Hyper comes as `control`; `set` answers nil to leave it for
    /// later.
    private func send(_ entries: [KeyMappingEntry], as control: HyperAsControl?, _ set: () -> Bool?) {
        var answer: Bool?
        guard hotKeys.send(as: control, write: { answer = set(); return answer == true }) else {
            if answer == false { onWrite(false) }
            return
        }
        written = entries
        if !needsWatch(control) { forget() }
        onWrite(true)
    }

    private func forget() { try? FileManager.default.removeItem(at: note) }
}
