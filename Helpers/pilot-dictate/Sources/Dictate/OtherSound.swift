import AudioToolbox
import CoreAudio
import Darwin
import Foundation
import os

/// Dictation › Other sound: the Mac's own output turned down or muted while a take records, and back after. It works on
/// the output itself, so it covers what Pause media cannot reach: a game, a second tab, an app that takes no media keys.
///
/// It is the helper's because the helper outlives a crash of Pilot and hears of it at once (its stdin ends). What was
/// found and what was set are on disk before anything changes, so whoever is left puts it back: this helper at the stop,
/// at a cancel, when Pilot goes or when macOS ends it (main.swift); Pilot, when the helper died (`sound-back`); Pilot's
/// next start, when both did. A level that is no longer the one set here was changed by hand, and that wins. With
/// another app recording (a call) nothing is touched.
public struct OtherSound: Sendable {
    public enum Mode: String, Sendable { case lower, mute }

    /// One output a take changed.
    struct Change: Codable, Equatable {
        /// The helper whose take holds it down.
        var helper: pid_t
        /// The device's UID: its numeric id changes when it is plugged in again.
        let device: String
        /// The levels found and set, 0 to 1; both nil when it was muted instead.
        var found: Float?
        var set: Float?
    }

    /// In the Speech folder, beside the models; there only while something is still to be put back. Pilot looks for it
    /// (PilotDictation.soundFile).
    static let file = "other-sound.json", lockFile = "other-sound.lock"
    /// macOS's volume keys move a sixteenth. Lower lands on one of those steps, which a Bluetooth output rounds to anyway,
    /// so within a third of a step of it is still the level set here and a key press is not.
    static let step: Float = 1 / 16, near: Float = 0.02

    let folder: URL
    let output: any SoundOutput
    let helper: pid_t
    /// Whether that process is a pilot-dictate still at work.
    let isAtWork: @Sendable (pid_t) -> Bool

    /// `speech`: the Speech folder, which holds each model's.
    public init(in speech: URL) {
        self.init(in: speech, output: DefaultOutput(), helper: getpid(), isAtWork: DefaultOutput.isHelper)
    }

    init(in speech: URL, output: any SoundOutput, helper: pid_t, isAtWork: @escaping @Sendable (pid_t) -> Bool) {
        folder = speech
        self.output = output
        self.helper = helper
        self.isAtWork = isAtWork
    }

    /// Turns the default output down, or mutes it. Nothing with another app recording, on an output already as quiet, on
    /// one that takes no volume from a program, or when what was found cannot be written down first.
    public func quiet(_ mode: Mode) {
        locked {
            let device = output.current(), call = output.othersRecord()
            var changes = read()
            changes.removeAll { change in
                // Left down by a helper that died, or by the last take, still recording its last word: this take goes on
                // from there, so what comes back is the level from before both.
                if change.device == device, !call, holds(change) { return false }
                return isFree(change) && putBack(change, last: true)
            }
            if let i = changes.firstIndex(where: { $0.device == device && !call && holds($0) }) {
                changes[i].helper = helper
                write(changes)
                return
            }
            guard let device, !call, let change = change(device, mode), write(changes + [change]) else {
                write(changes)
                return Self.log.notice("other sound: left alone\(call ? ", another app records" : "", privacy: .public)")
            }
            guard let set = change.set else {
                _ = output.mute(true, device)
                return Self.log.notice("other sound: muted")
            }
            _ = output.setLevel(set, device)
            // The step the output rounded it to, which some report a moment late.
            for _ in 0..<10 {
                if let now = output.level(device), now != change.found {
                    var told = change
                    told.set = now
                    write(changes + [told])
                    break
                }
                output.pause(0.05)
            }
            Self.log.notice("other sound: lowered")
        }
    }

    /// Puts back what this take changed and what a helper that is gone left behind. An output no longer plugged in keeps
    /// its place in the file until it is back. False while an output is at another level than the one set here: a volume
    /// key, or a headset between its call and its music sound, whose own level comes back once the microphone is off. So
    /// `last` looks once more after that and then lets go.
    @discardableResult
    public func putBack(last: Bool = false) -> Bool {
        guard FileManager.default.fileExists(atPath: folder.appending(path: Self.file).path) else { return true }
        return locked {
            var changes = read()
            // The latest first: with two on one output, the older one's level is no longer there after it.
            for i in changes.indices.reversed() where isFree(changes[i]) && !isTakenOver(changes[i], in: changes) {
                if putBack(changes[i], last: last) { changes.remove(at: i) }
            }
            write(changes)
            Self.log.notice("other sound: put back, \(changes.count) left")
            return !changes.contains { isFree($0) && output.isThere($0.device) }
        }
    }

    /// Nobody else's: this helper's own, or one whose helper is gone.
    private func isFree(_ change: Change) -> Bool { change.helper == helper || !isAtWork(change.helper) }

    /// Another take under way holds the same output down: that one puts it back.
    private func isTakenOver(_ change: Change, in changes: [Change]) -> Bool {
        changes.contains { $0.device == change.device && !isFree($0) }
    }

    /// The output is still as the change left it.
    private func holds(_ change: Change) -> Bool {
        guard let set = change.set else { return output.isMuted(change.device) == true }
        return output.level(change.device).map { abs($0 - set) <= Self.near } ?? false
    }

    /// True once there is nothing left to do for it.
    private func putBack(_ change: Change, last: Bool) -> Bool {
        guard output.isThere(change.device) else { return false }
        guard holds(change) else { return last }
        return if let found = change.found { output.setLevel(found, change.device) } else { output.mute(false, change.device) }
    }

    /// What `mode` changes on `device`; nil for nothing. An output without a mute is turned down to nothing instead.
    private func change(_ device: String, _ mode: Mode) -> Change? {
        let muted = output.isMuted(device)
        guard muted != true else { return nil }
        if mode == .mute, muted == false { return Change(helper: helper, device: device) }
        guard let found = output.level(device) else { return nil }
        let set = mode == .mute ? 0 : max(Self.step, (found / 4 / Self.step).rounded() * Self.step)
        return found - set > Self.near ? Change(helper: helper, device: device, found: found, set: set) : nil
    }

    private func read() -> [Change] {
        (try? Data(contentsOf: folder.appending(path: Self.file))).flatMap { try? JSONDecoder().decode([Change].self, from: $0) } ?? []
    }

    /// False when it is not on disk. Nothing to put back leaves no file.
    @discardableResult
    private func write(_ changes: [Change]) -> Bool {
        let file = folder.appending(path: Self.file)
        guard !changes.isEmpty else { try? FileManager.default.removeItem(at: file); return true }
        do { try JSONEncoder().encode(changes).write(to: file, options: .atomic) } catch {
            Self.log.error("other sound: not written down: \(String(describing: error), privacy: .public)")
            return false
        }
        return true
    }

    /// `work` while no other helper reads or changes the file: a take that starts as the last one ends takes it over whole.
    private func locked<T>(_ work: () -> T) -> T {
        let lock = open(folder.appending(path: Self.lockFile).path, O_CREAT | O_RDWR, 0o600)
        if lock >= 0 { flock(lock, LOCK_EX) }
        defer { if lock >= 0 { close(lock) } }
        return work()
    }

    private static let log = Logger(subsystem: "dev.banozz.pilot", category: "dictation")
}

/// The Mac's sound outputs, each by its UID; the tests pass a fake, so none changes the real volume.
protocol SoundOutput: Sendable {
    /// The one in use.
    func current() -> String?
    func isThere(_ device: String) -> Bool
    /// 0 to 1; nil when a program cannot set it, as on some monitors.
    func level(_ device: String) -> Float?
    func setLevel(_ level: Float, _ device: String) -> Bool
    /// Nil when it has no mute a program can set.
    func isMuted(_ device: String) -> Bool?
    func mute(_ on: Bool, _ device: String) -> Bool
    /// An app other than Pilot and its helpers records: a call. Also true when that cannot be read.
    func othersRecord() -> Bool
    func pause(_ seconds: TimeInterval)
}

/// The real ones, through CoreAudio's public properties; no permission needed. A small copy of what Pilot's
/// CoreAudioSystem does (System/Audio.swift), which the helper cannot link.
struct DefaultOutput: SoundOutput {
    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let volume = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
    private static let mute = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)

    func current() -> String? {
        guard let id = Self.get(Self.system, Self.address(kAudioHardwarePropertyDefaultOutputDevice), AudioObjectID(0)), id != kAudioObjectUnknown
        else { return nil }
        return Self.get(id, Self.address(kAudioDevicePropertyDeviceUID), nil as Unmanaged<CFString>?)??.takeRetainedValue() as String?
    }

    func isThere(_ device: String) -> Bool { id(device) != nil }

    func level(_ device: String) -> Float? {
        guard let id = id(device), Self.settable(id, Self.volume) else { return nil }
        return Self.get(id, Self.volume, Float32(0))
    }

    func setLevel(_ level: Float, _ device: String) -> Bool { id(device).map { Self.set($0, Self.volume, Float32(level)) } ?? false }

    func isMuted(_ device: String) -> Bool? {
        guard let id = id(device), Self.settable(id, Self.mute) else { return nil }
        return Self.get(id, Self.mute, UInt32(0)).map { $0 != 0 }
    }

    func mute(_ on: Bool, _ device: String) -> Bool { id(device).map { Self.set($0, Self.mute, UInt32(on ? 1 : 0)) } ?? false }

    func othersRecord() -> Bool {
        var list = Self.address(kAudioHardwarePropertyProcessObjectList), size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(Self.system, &list, 0, nil, &size) == noErr else { return true }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(Self.system, &list, 0, nil, &size, &processes) == noErr else { return true }
        return processes.contains { process in
            guard Self.get(process, Self.address(kAudioProcessPropertyIsRunningInput), UInt32(0)) ?? 0 != 0,
                  let pid = Self.get(process, Self.address(kAudioProcessPropertyPID), pid_t(0)) else { return false }
            // Pilot, a take still recording its last word, and macOS listening for "Siri".
            return pid != getppid() && !Self.isHelper(pid) && Self.name(pid) != "corespeechd"
        }
    }

    func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    static func isHelper(_ pid: pid_t) -> Bool { name(pid) == name(getpid()) }

    /// Nil for a process that is gone.
    private static func name(_ pid: pid_t) -> String? {
        var name = [CChar](repeating: 0, count: 64)
        return proc_name(pid, &name, UInt32(name.count)) > 0 ? String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self) : nil
    }

    /// The device's id now; nil while it is not plugged in.
    private func id(_ uid: String) -> AudioObjectID? {
        var address = Self.address(kAudioHardwarePropertyTranslateUIDToDevice), id = AudioObjectID(0), name = uid as CFString
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafePointer(to: &name) {
            AudioObjectGetPropertyData(Self.system, &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &id)
        }
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func get<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ empty: T) -> T? {
        var address = address, value = empty, size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        return status == noErr ? value : nil
    }

    private static func set<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ value: T) -> Bool {
        var address = address
        return withUnsafePointer(to: value) { AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<T>.size), $0) } == noErr
    }

    private static func settable(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address, settable = DarwinBoolean(false)
        return AudioObjectHasProperty(object, &address) && AudioObjectIsPropertySettable(object, &address, &settable) == noErr && settable.boolValue
    }
}
