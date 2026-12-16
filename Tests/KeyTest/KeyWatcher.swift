import Foundation
import PilotCore
@testable import Pilot

/// The key test's second process: however the test ends, its keys are themselves again. It waits for the test to end,
/// crash and Force Quit included, or for the time limit, then takes back only what the test's own note says it sent.
enum KeyWatcher {
    static let folder = URL.applicationSupportDirectory.appending(path: "Hyper Key Test")
    static let note = folder.appending(path: "keys-sent-as-control.json")
    /// The test closes itself after this; a test that hangs is ended `grace` later.
    static let limit: TimeInterval = 600, grace: TimeInterval = 15
    /// Pilot beside it puts its own key back within a second and a bit of the field going: both at once, one could write
    /// over the other.
    static let settle: TimeInterval = 2

    /// `--watch <the test's pid> [<note>] [<seconds>]`: says "ready" once it watches.
    @MainActor static func run() -> Never {
        let words = Array(CommandLine.arguments.dropFirst(2))
        guard let pid = words.first.flatMap(pid_t.init) else { exit(2) }
        let note = words.count > 1 ? URL(filePath: words[1]) : note, seconds = words.count > 2 ? TimeInterval(words[2]) ?? limit : limit + grace
        // A log out or `kill` ends the test first, then this.
        signal(SIGTERM, SIG_IGN); signal(SIGINT, SIG_IGN); signal(SIGHUP, SIG_IGN)
        let ended = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        ended.setEventHandler { MainActor.assumeIsolated { putBack(pid, note) } }
        ended.resume()
        if kill(pid, 0) != 0 { putBack(pid, note) }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { kill(pid, SIGKILL) }
        print("ready")
        fflush(stdout)
        withExtendedLifetime(ended) { RunLoop.main.run() }
        exit(0)
    }

    @MainActor private static func putBack(_ pid: pid_t, _ note: URL) -> Never {
        // A test that closed by itself put its keys back and left no note.
        if !CapsLockRemap.sentAsControl(note, by: pid).isEmpty {
            Thread.sleep(forTimeInterval: settle)
            for _ in 0..<3 {
                CapsLockRemap.takeBackControl(from: pid, note: note)
                if isBack(note) { try? FileManager.default.removeItem(at: note); break }
                Thread.sleep(forTimeInterval: 1)
            }
        }
        exit(0)
    }

    /// The test that wrote the note there is.
    static var leftBy: pid_t? { (try? Data(contentsOf: note)).flatMap { try? JSONDecoder().decode(CapsLockRemap.ControlNote.self, from: $0) }?.pid }

    /// No key the note names is sent as Control now.
    static func isBack(_ note: URL) -> Bool { Set(CapsLockRemap.sentAsControl(note)).isDisjoint(with: CapsLockRemap.current) }
}
