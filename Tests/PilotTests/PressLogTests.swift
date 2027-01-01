import Foundation
import PilotCore
import Testing
@testable import Pilot

/// The presses' saves (Sven's Mac, 2026-12-28: Pilot stood still 2.2 s, waiting on the disk for them).
@MainActor
@Suite("Press log")
struct PressLogTests {
    @Test("A save never waits on the disk, and the last one is there once the saves are through")
    func savesOffMain() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "PressLogTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let counts = PressCountStore(url: dir.appending(path: "counts.json"))
        let log = PressLog(today: DayFile(url: dir.appending(path: "today.json")), counts: counts)
        log.load()
        // A disk that does not answer, until the test lets it.
        let disk = DispatchSemaphore(value: 0)
        LateSave.run { disk.wait() }
        defer { disk.signal() }  // a throw below never leaves the queue stuck for the tests after it
        log.count("apps.launcher")
        log.saveIfWaiting()
        #expect(try counts.load().counts == [:], "written while the disk was stuck, so on this thread")
        log.count("apps.launcher")
        log.saveIfWaiting()
        disk.signal()
        LateSave.finish()
        #expect(try counts.load().counts == ["apps.launcher": 2])
    }
}
