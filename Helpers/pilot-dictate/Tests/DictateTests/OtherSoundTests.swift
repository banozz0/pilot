@testable import Dictate
import Foundation
import os
import Testing

/// Dictation › Other sound over a fake output: no test reads or changes the Mac's own volume.
@Suite("Other sound")
struct OtherSoundTests {
    final class FakeOutput: SoundOutput {
        struct Device { var level: Float?, muted: Bool?, there = true }
        struct State {
            var devices: [String: Device], current: String?, call = false
            /// A set shows only after this many reads, as over USB.
            var lag = 0, waiting: Float?
            /// What the output makes of a level it is set to.
            var rounds: @Sendable (Float) -> Float = { $0 }
        }
        let state: OSAllocatedUnfairLock<State>
        init(level: Float? = 0.5, muted: Bool? = false) {
            state = .init(initialState: State(devices: ["speakers": Device(level: level, muted: muted)], current: "speakers"))
        }
        subscript(_ device: String) -> Device? {
            get { state.withLock { $0.devices[device] } }
            set { state.withLock { $0.devices[device] = newValue } }
        }
        var level: Float? { self["speakers"]?.level }
        func current() -> String? { state.withLock { $0.current } }
        func isThere(_ device: String) -> Bool { self[device]?.there == true }
        func level(_ device: String) -> Float? {
            state.withLock { state in
                guard state.devices[device]?.there == true else { return nil }
                if let waiting = state.waiting {
                    if state.lag == 0 { state.devices[device]?.level = waiting; state.waiting = nil } else { state.lag -= 1 }
                }
                return state.devices[device]?.level
            }
        }
        func setLevel(_ level: Float, _ device: String) -> Bool {
            state.withLock { state in
                guard state.devices[device]?.there == true else { return false }
                if state.lag > 0 { state.waiting = state.rounds(level) } else { state.devices[device]?.level = state.rounds(level) }
                return true
            }
        }
        func isMuted(_ device: String) -> Bool? { self[device].flatMap { $0.there ? $0.muted : nil } }
        func mute(_ on: Bool, _ device: String) -> Bool { self[device]?.muted = on; return true }
        func othersRecord() -> Bool { state.withLock { $0.call } }
        func pause(_ seconds: TimeInterval) {}
    }

    /// Helpers by number over one output and one Speech folder; `atWork` are those still running.
    final class Rig: Sendable {
        let output: FakeOutput
        let folder = FileManager.default.temporaryDirectory.appending(path: "other-sound-\(UUID().uuidString)")
        let atWork = OSAllocatedUnfairLock(initialState: Set<pid_t>())
        init(_ output: FakeOutput = FakeOutput()) {
            self.output = output
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: folder) }

        func take(_ pid: pid_t) -> OtherSound {
            _ = atWork.withLock { $0.insert(pid) }
            return OtherSound(in: folder, output: output, helper: pid) { [atWork] pid in atWork.withLock { $0.contains(pid) } }
        }
        func dies(_ pid: pid_t) { _ = atWork.withLock { $0.remove(pid) } }
        /// What Pilot runs after a helper died, and as it starts: `sound-back`.
        func soundBack() { take(99).putBack(last: true); dies(99) }
        var written: Bool { FileManager.default.fileExists(atPath: folder.appending(path: OtherSound.file).path) }
    }

    @Test("Lower goes to a quarter on a volume key's step, a stop or a cancel brings it back, and no file stays")
    func stop() {
        let rig = Rig(), take = rig.take(1)
        take.quiet(.lower)
        #expect(rig.output.level == 0.125 && rig.written)
        #expect(take.putBack() && rig.output.level == 0.5 && !rig.written)
        #expect(take.putBack() && rig.output.level == 0.5, "a second one, as macOS ends the helper, changes nothing")
    }

    @Test("Mute mutes and unmutes; an output without a mute goes to nothing and back")
    func mute() {
        let rig = Rig(), take = rig.take(1)
        take.quiet(.mute)
        #expect(rig.output["speakers"]?.muted == true && rig.output.level == 0.5)
        #expect(take.putBack() && rig.output["speakers"]?.muted == false && !rig.written)

        let plain = Rig(FakeOutput(muted: nil)), other = plain.take(1)
        other.quiet(.mute)
        #expect(plain.output.level == 0)
        #expect(other.putBack() && plain.output.level == 0.5)
    }

    @Test("The helper gone, or both gone: Pilot's look puts it back; a take under way keeps its own, Pilot gone or not")
    func gone() {
        let rig = Rig()
        rig.take(1).quiet(.lower)
        rig.soundBack()
        #expect(rig.output.level == 0.125, "its helper is still at work")
        rig.dies(1)
        rig.soundBack()
        #expect(rig.output.level == 0.5 && !rig.written)

        rig.take(2).quiet(.mute)
        rig.dies(2)
        rig.soundBack()
        #expect(rig.output["speakers"]?.muted == false && !rig.written)

        // Pilot gone alone ends the helper's stdin, which is a stop; the next Pilot may look before the helper is done.
        let take = rig.take(3)
        take.quiet(.lower)
        rig.soundBack()
        #expect(rig.output.level == 0.125 && rig.written)
        #expect(take.putBack() && rig.output.level == 0.5 && !rig.written)
    }

    @Test("A volume key pressed meanwhile wins, by one step or by many, up or unmuted")
    func volumeKey() {
        for pressed: Float in [0.1875, 0.0625, 1] {
            let rig = Rig(), take = rig.take(1)
            take.quiet(.lower)
            rig.output["speakers"]?.level = pressed
            #expect(!take.putBack() && rig.written, "asked once more after the microphone is off")
            #expect(take.putBack(last: true) && rig.output.level == pressed && !rig.written)
        }
        let rig = Rig(), take = rig.take(1)
        take.quiet(.mute)
        rig.output["speakers"] = .init(level: 0.6, muted: false)
        take.putBack(last: true)
        #expect(rig.output.level == 0.6 && rig.output["speakers"]?.muted == false && !rig.written)
    }

    @Test("Headphones plugged in meanwhile: the speakers come back and the headphones are left alone")
    func headphones() {
        let rig = Rig(), take = rig.take(1)
        take.quiet(.lower)
        rig.output["headphones"] = .init(level: 0.3, muted: false)
        rig.output.state.withLock { $0.current = "headphones" }
        #expect(take.putBack() && rig.output.level == 0.5 && rig.output["headphones"]?.level == 0.3 && !rig.written)
    }

    @Test("An output unplugged mid-take comes back at the next look that finds it; the one after it is lowered for itself")
    func unplugged() {
        let rig = Rig(), take = rig.take(1)
        take.quiet(.lower)
        rig.output["speakers"]?.there = false
        rig.output["monitor"] = .init(level: 0.8, muted: nil)
        rig.output.state.withLock { $0.current = "monitor" }
        #expect(take.putBack() && take.putBack(last: true) && rig.written)
        rig.dies(1)
        let next = rig.take(2)
        next.quiet(.lower)
        #expect(rig.output["monitor"]?.level == 0.1875)
        rig.output["speakers"]?.there = true
        next.putBack()
        #expect(rig.output["monitor"]?.level == 0.8 && rig.output.level == 0.5 && !rig.written)
    }

    @Test("A second take started early keeps the first one's level; the first one's end leaves it down")
    func secondTake() {
        let rig = Rig(), first = rig.take(1), second = rig.take(2)
        first.quiet(.lower)
        second.quiet(.lower)
        #expect(rig.output.level == 0.125, "not a quarter of a quarter")
        #expect(first.putBack() && first.putBack(last: true) && rig.output.level == 0.125)
        #expect(second.putBack() && rig.output.level == 0.5 && !rig.written)
    }

    @Test("A volume key, then a second take: the level he picked comes back")
    func keyThenTake() {
        let rig = Rig(), first = rig.take(1), second = rig.take(2)
        first.quiet(.lower)
        rig.output["speakers"]?.level = 0.6
        second.quiet(.lower)
        #expect(rig.output.level == 0.125)
        first.putBack(last: true)
        #expect(rig.output.level == 0.125)
        rig.dies(1)
        second.putBack()
        second.putBack(last: true)
        #expect(rig.output.level == 0.6 && !rig.written)
    }

    @Test("A take after a crash goes on from what the dead one left, and brings back the level from before it")
    func takeAfterCrash() {
        let rig = Rig()
        rig.take(1).quiet(.lower)
        rig.dies(1)
        let next = rig.take(2)
        next.quiet(.lower)
        #expect(rig.output.level == 0.125)
        #expect(next.putBack() && rig.output.level == 0.5)
    }

    @Test("With another app recording nothing is touched, but what a dead helper left still comes back")
    func call() {
        let rig = Rig()
        rig.output.state.withLock { $0.call = true }
        for mode in [OtherSound.Mode.lower, .mute] { rig.take(1).quiet(mode) }
        #expect(rig.output.level == 0.5 && rig.output["speakers"]?.muted == false && !rig.written)

        rig.output.state.withLock { $0.call = false }
        rig.take(2).quiet(.lower)
        rig.dies(2)
        rig.output.state.withLock { $0.call = true }
        rig.take(3).quiet(.lower)
        #expect(rig.output.level == 0.5 && !rig.written)
    }

    @Test("Nothing to do: no output, no volume a program can set, already muted, already as low")
    func nothing() {
        let none = FakeOutput()
        none.state.withLock { $0.current = nil }
        for output in [none, FakeOutput(level: nil, muted: nil), FakeOutput(muted: true), FakeOutput(level: 0.06), FakeOutput(level: 0)] {
            let rig = Rig(output), before = output.level
            rig.take(1).quiet(.lower)
            #expect(!rig.written && output.level == before)
        }
        let rig = Rig(FakeOutput(level: nil, muted: nil))
        rig.take(1).quiet(.mute)
        #expect(!rig.written)
    }

    @Test("Nothing changes when what was found cannot be written down")
    func noDisk() throws {
        let rig = Rig()
        try FileManager.default.removeItem(at: rig.folder)
        rig.take(1).quiet(.lower)
        rig.take(1).quiet(.mute)
        #expect(rig.output.level == 0.5 && rig.output["speakers"]?.muted == false)
    }

    @Test("An output that rounds the level, or shows it late, still counts as unchanged")
    func rounding() {
        let rig = Rig(FakeOutput(level: 0.7)), take = rig.take(1)
        rig.output.state.withLock { $0.rounds = { $0 == 0.7 ? 0.7 : 0.21 }; $0.lag = 3 }
        take.quiet(.lower)
        #expect(rig.output.level == 0.21)
        #expect(take.putBack() && rig.output.level == 0.7 && !rig.written)
    }

    @Test("A headset at its call volume while the take ends comes back once the microphone is off")
    func headset() {
        let rig = Rig(), take = rig.take(1)
        take.quiet(.lower)
        rig.output["speakers"]?.level = 0.8
        #expect(!take.putBack())
        rig.output["speakers"]?.level = 0.125
        #expect(take.putBack(last: true) && rig.output.level == 0.5 && !rig.written)
    }
}
