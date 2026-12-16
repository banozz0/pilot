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
    /// macOS's mapping, read and set whole; a test's is a list of its own.
    @ObservationIgnored var current: () -> [KeyMappingEntry] = { CapsLockRemap.current }
    @ObservationIgnored var set: ([KeyMappingEntry]) -> Bool = CapsLockRemap.set
    @ObservationIgnored private let note: URL
    /// False for the key test: Caps Lock to F18 is then the Pilot's running beside it, never its own to remove.
    @ObservationIgnored private let isPilot: Bool
    /// The screen is locked or asleep: its own password is typed with every key itself.
    @ObservationIgnored private var asleep = false

    /// Pilot's mapping set as last written (Caps Lock to F18, the swaps), empty when none is.
    @ObservationIgnored private(set) var written: [KeyMappingEntry] = []
    /// The entries Pilot did not write, as last read: Binds › Swap keys refuses a swap on their keys.
    private(set) var foreign: [KeyMappingEntry] = []

    init(tap: HyperTap, hotKeys: SecureHotKeys, note: URL = CapsLockRemap.controlNote, isPilot: Bool = true) {
        self.tap = tap
        self.hotKeys = hotKeys
        self.note = note
        self.isPilot = isPilot
        isRunning = { tap.isRunning }
    }

    /// How Hyper comes in a password field; nil while its switch is off or no Hyper key can work there.
    var control: HyperAsControl? { isOn() ? HyperAsControl(layerKeys: layerKeys(), foreign: foreign) : nil }

    /// How it should come now; nil for as itself. Not with the tap paused for Bitwarden's unlock, when nothing would catch
    /// its Control+key.
    private var wanted: HyperAsControl? { isSecure() && !asleep && isRunning() && !tap.isPaused && tap.layer.isOn ? control : nil }

    /// Every entry Pilot wrote or may have. A key sent as Control only where Pilot noted it, a killed Pilot's included: the
    /// user may map a key to Control too.
    var own: Set<KeyMappingEntry> {
        let written = written + CapsLockRemap.sentAsControl(note)
        return isPilot ? KeyMappingEntry.pilotOwned(written: written, swaps: swaps()) : Set(written)
    }

    /// A password field took the keyboard or let it go, or what `wanted` asks changed. Out of one only once Hyper is up, as
    /// macOS lets a held key go when its mapping changes. Into one, a modifier held as Hyper comes up first too: let go
    /// under the hand, the next key would be typed bare into the field. Any other Hyper key's release is hidden there, and
    /// its keys type bare already.
    func follow() {
        let wanted = wanted
        guard isRunning(), (wanted != nil) != (tap.controlIsHyper != nil) else { return }
        if tap.layer.isDown {
            guard let wanted, let held = tap.layer.heldBy, held.side == nil || !wanted.mapped.contains(held) else { return }
        }
        write()
    }

    func pause() { asleep = true; follow() }
    func resume() { if asleep { asleep = false; follow() } }

    /// Pilot's set as the settings and a password field want it now, over every other entry there is (`mapping`, as read
    /// just before).
    func write(over mapping: [KeyMappingEntry]? = nil) {
        let mapping = mapping ?? current(), own = own
        let others = mapping.filter { !own.contains($0) }
        if others != foreign { foreign = others }
        let control = wanted, mapped = control?.mapped ?? []
        let next = KeyMappingEntry.pilotSet(layerKeys: layerKeys(), swaps: swaps(), foreign: foreign, control: control)
        // Noted before it is written, so a Pilot killed in between still knows its own.
        if let control, !mapped.isEmpty {
            try? JSONEncoder().encode(CapsLockRemap.ControlNote(keys: mapped.map(\.hidUsage), control: control.side.hidUsage)).write(to: note)
        }
        // Written also when a killed Pilot left a mapping behind; skipped when every keyboard holds it already.
        let all = KeyMappingEntry.merged(mapping, own: own, next: next), isWritten = next == written && Set(all) == Set(mapping)
        guard !isWritten || control != tap.controlIsHyper else {
            // One a crashed Pilot left, its key put back since.
            if mapped.isEmpty { forget() }
            return
        }
        send(next, as: control) { isWritten || set(all) }
    }

    /// Every entry of Pilot's gone, and every key itself again: the tap off, and quit.
    func unmap() {
        guard !written.isEmpty || tap.controlIsHyper != nil else { return }
        send([], as: nil) {
            let mapping = current(), all = KeyMappingEntry.merged(mapping, own: own, next: [])
            return Set(all) == Set(mapping) || set(all)
        }
    }

    /// `entries` are Pilot's set once `set` has written them, and Hyper comes as `control`.
    private func send(_ entries: [KeyMappingEntry], as control: HyperAsControl?, _ set: () -> Bool) {
        let wrote = hotKeys.send(as: control, write: set)
        if wrote {
            written = entries
            if control?.mapped.isEmpty != false { forget() }
        }
        onWrite(wrote)
    }

    private func forget() { try? FileManager.default.removeItem(at: note) }
}
