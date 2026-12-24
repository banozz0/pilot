import Darwin
import Dispatch
import Foundation
import os
import PilotCore
import Testing
@testable import Pilot

/// A reopen made the moment the main app's pid is gone (Pilot's own relaunch shell, or any reopener keyed on the pid) goes
/// to a settings process or spare still alive, which ends a moment later, and no Pilot comes back (Sven's 1.4.6 VM check
/// 5, 2026-12-07; a probe app laid out the same way). So the main app's quit ends its other children first.
@Suite("Settings process at quit")
@MainActor
struct SettingsProcessQuitTests {
    @Test("Pilot's quit ends every settings process but the one that asked, and waits until they have gone")
    func quitEndsChildren() throws {
        let process = SettingsProcess()
        let spare = try Self.sleeper(), asker = try Self.sleeper()
        defer { kill(asker, SIGKILL); kill(spare, SIGKILL) }
        process.track(spare)
        process.track(asker)
        process.quitAsker = asker

        // The main thread held the whole time, as in a quit begun inside a main-queue callout (Uninstall's end).
        let ended = DispatchSemaphore(value: 0)
        process.endForQuit { ended.signal() }
        #expect(ended.wait(timeout: .now() + 3) == .success, "the quit's wait needed the main queue")

        #expect(kill(spare, 0) != 0, "spare \(spare) still running after the quit's wait")
        #expect(kill(asker, 0) == 0, "the asker \(asker) was ended: it ends after the main app")
    }

    /// A child that runs until it is ended, standing in for a settings process.
    static func sleeper() throws -> pid_t {
        var pid = pid_t()
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("30"), nil]
        defer { argv.forEach { free($0) } }
        let status = posix_spawn(&pid, "/bin/sleep", nil, nil, argv, nil)
        try #require(status == 0)
        return pid
    }
}

/// A spare let go (a listed store written, a shown setting moved) was never replaced until a window closed, so the next
/// open was cold (speed spec T15; Sven's log: `spare 17633 let go, binds.json written`, none after).
@Suite("Settings process: the spare is replaced")
@MainActor
struct SettingsProcessSpareTests {
    @Test("A burst of changes with no window open starts one spare once it is quiet; a spare that ends by itself is replaced once, and none starts while a window is open")
    func replacedOnce() async throws {
        try #require(SettingsProcess.spareWanted)
        let process = SettingsProcess()
        process.quiet = .milliseconds(200)
        var starts = 0
        process.startsSpare = { starts += 1 }
        // Until `count` starts (a loaded run's main actor comes late), then a while longer for any extra one.
        func settled(at count: Int, within limit: TimeInterval = 10) async throws {
            let until = Date() + limit
            while starts < count, Date() < until { try await Task.sleep(for: .milliseconds(50)) }
            try await Task.sleep(for: .milliseconds(800))
        }

        for store in ["binds.json", "rings.json", "quicklinks.json"] { process.changed("\(store) written") }
        try await settled(at: 1)
        #expect(starts == 1, "a burst of three let-gos")

        process.spareEnded()
        try await settled(at: 2)
        process.spareEnded()
        try await settled(at: 3, within: 3)
        #expect(starts == 2, "a spare that ended by itself twice was replaced twice")

        process.pid = getpid()
        process.changed("binds.json written")
        try await settled(at: 3, within: 3)
        #expect(starts == 2, "a change while a window is open started a spare; its close starts the next")
    }
}

/// A later open while the window's process is open (Sven, 2026-12-19, on build 3878: Keep awake's bar menu row
/// brought the window forward on Home, where it was).
@Suite("Settings process: an open while one shows")
@MainActor
struct SettingsProcessOpenTests {
    @Test("The open window's process is sent the place a later open names, and nothing for an open that names none")
    func openMovesTheWindow() throws {
        let process = SettingsProcess()
        let child = try SettingsProcessQuitTests.sleeper()
        defer { kill(child, SIGKILL) }
        process.pid = child
        let sent = OSAllocatedUnfairLock(initialState: [JSONValue]())
        let watcher = ControlWatch.shared.add([.open]) { event in sent.withLock { $0.append(event) } }
        defer { ControlWatch.shared.remove(watcher) }

        try process.open(nil)
        try process.open(AppPlace(.keepAwake))

        let words = sent.withLock { $0 }.map { event in
            guard case .array(let words)? = event.fields["words"] else { return [String]() }
            return words.compactMap(\.string)
        }
        #expect(words == [["--page", "system", "--tab", "keepAwake"]])
    }

    @Test("Display settings, Wi-Fi, Sound and Bluetooth in Pilot reach their System section in the window's process (Sven, 2026-12-19)")
    func systemSectionsReachTheProcess() throws {
        try #require(SettingsProcess.isOn)
        let process = SettingsProcess.shared, child = try SettingsProcessQuitTests.sleeper()
        defer { kill(child, SIGKILL); process.pid = nil }
        process.pid = child
        let sent = OSAllocatedUnfairLock(initialState: [JSONValue]())
        let watcher = ControlWatch.shared.add([.open]) { event in sent.withLock { $0.append(event) } }
        defer { ControlWatch.shared.remove(watcher) }

        for section in [SetupSection.displays, .wifi, .sound, .bluetooth] { AppWindowController.shared.open(.system, setup: section) }

        let setups = sent.withLock { $0 }.map { event in
            guard case .array(let words)? = event.fields["words"] else { return "none" }
            return SettingsRole.setup(ControlArguments(words.compactMap(\.string)))?.rawValue ?? "none"
        }
        #expect(setups == ["displays", "wifi", "sound", "bluetooth"])
    }

    @Test("The tip for a take a quit left opens Recent takes on Voice's More, where the take is")
    func keptTakeTipOpensTheTake() throws {
        try #require(SettingsProcess.isOn)
        let process = SettingsProcess.shared, child = try SettingsProcessQuitTests.sleeper()
        defer { kill(child, SIGKILL); process.pid = nil }
        process.pid = child
        let sent = OSAllocatedUnfairLock(initialState: [JSONValue]())
        let watcher = ControlWatch.shared.add([.open]) { event in sent.withLock { $0.append(event) } }
        defer { ControlWatch.shared.remove(watcher) }

        let rig = try PilotDictationTests.Rig().onDisk()
        try Data("Hello".utf8).write(to: rig.base.appending(path: "take-99999991.macos.txt"))
        rig.pilot.collectKept()
        try #require(rig.button).run()

        let places = sent.withLock { $0 }.map { event -> AppPlace? in
            guard case .array(let words)? = event.fields["words"] else { return nil }
            return SettingsRole.place(ControlArguments(words.compactMap(\.string)))
        }
        #expect(places == [AppPlace(.voiceTakes)])
    }
}
