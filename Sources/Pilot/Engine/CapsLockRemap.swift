import Foundation
import IOKit.hidsystem
import PilotCore

/// Caps Lock becomes F18 at the HID level, the hidutil technique, on every keyboard service (the Keychron's second
/// interface included), and Binds › Swap keys' pairs swap there too (Q406): one mapping set
/// (KeyMappingEntry.pilotSet), applied at launch, removed on quit or when the layer keys or swaps change. Entries Pilot
/// did not write are written back with it, globally: one set on a single keyboard spreads to every keyboard and stays
/// there after quit. Karabiner grabbing the keyboard makes this a no-op, and the conflict tip says so.
enum CapsLockRemap {
    /// Every distinct entry on any keyboard service; nil when macOS gave no answer, twice: never "no mapping", or a write
    /// after it would drop another tool's.
    static var current: [KeyMappingEntry]? {
        let read = ["property", "--matching", #"{"PrimaryUsagePage":1,"PrimaryUsage":6}"#, "--get", "UserKeyMapping"]
        return (hidutil(read) ?? hidutil(read)).map(KeyMappingEntry.parse(hidutil:))
    }

    /// The keys Pilot's mapping sends as Control in a password field now, kept until it no longer does, in the folder every
    /// build of Pilot shares.
    static let controlNote = PilotFolder.support.appending(path: "keys-sent-as-control.json")

    /// The note: the Pilot that wrote it, as a dev build and the release may run at once, and its keys
    /// and the Control each is sent as, by HID usage.
    struct ControlNote: Codable {
        var pid = getpid()
        var keys: [Int]
        /// Right Control for every key when the note names none (1.7.1's).
        var controls: [Int]?

        init(_ entries: [KeyMappingEntry]) { keys = entries.map(\.src); controls = entries.map(\.dst) }
    }

    /// `entries` noted as this app's, whole or not at all; false when the note could not be written.
    static func note(_ entries: [KeyMappingEntry], at url: URL) -> Bool {
        (try? JSONEncoder().encode(ControlNote(entries)).write(to: url, options: .atomic)) != nil
    }

    /// What the note at `url` says was sent as Control, by `pid` alone when given; none without a note.
    static func sentAsControl(_ url: URL = controlNote, by pid: pid_t? = nil) -> [KeyMappingEntry] {
        guard let note = try? JSONDecoder().decode(ControlNote.self, from: Data(contentsOf: url)), pid == nil || pid == note.pid else { return [] }
        return zip(note.keys, note.controls ?? note.keys.map { _ in LayerKey.rightControl.hidUsage }).map(KeyMappingEntry.init)
    }

    /// The Pilot of `pid` ended in a password field with no time to clean up: the keys it sent as Control are themselves
    /// again, every other entry left as it is. KeysBack's process calls it; a quit leaves no note, and then nothing is read
    /// or written. Looked at again a second after each write, and after a failed read, up to `tries` times: true once macOS
    /// says they are back. The note stays for Pilot's next start, whose own note ends this.
    static func putBack(from pid: pid_t, note: URL, settle: TimeInterval = 0, tries: Int = 5, current: () -> [KeyMappingEntry]? = { current },
                        set: ([KeyMappingEntry]) -> Bool = set, wait: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> Bool {
        for turn in 0...tries {
            let sent = Set(sentAsControl(note, by: pid))
            guard !sent.isEmpty else { return true }
            wait(turn == 0 ? settle : 1)
            guard let mapping = current() else { continue }
            if sent.isDisjoint(with: mapping) { return true }
            if turn < tries { _ = set(mapping.filter { !sent.contains($0) }) }
        }
        return false
    }

    /// Shift+Caps Lock: flips the real Caps Lock state (and its light) through IOHIDSystem. Returns the new state.
    static func toggleCapsLockState() -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var connect: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connect) == KERN_SUCCESS else { return nil }
        defer { IOServiceClose(connect) }
        var on = false
        guard IOHIDGetModifierLockState(connect, Int32(kIOHIDCapsLockState), &on) == KERN_SUCCESS,
              IOHIDSetModifierLockState(connect, Int32(kIOHIDCapsLockState), !on) == KERN_SUCCESS else { return nil }
        return !on
    }

    /// Sets the whole mapping; false when hidutil refused it.
    static func set(_ mapping: [KeyMappingEntry]) -> Bool {
        let entries = mapping.map { ["HIDKeyboardModifierMappingSrc": $0.src, "HIDKeyboardModifierMappingDst": $0.dst] }
        guard let data = try? JSONSerialization.data(withJSONObject: ["UserKeyMapping": entries]),
              let json = String(data: data, encoding: .utf8) else { return false }
        return hidutil(["property", "--set", json]) != nil
    }

    private static func hidutil(_ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return nil }
        // Read before waiting: --get prints a block per HID service (130 on Sven's Mac) and can fill the pipe.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
