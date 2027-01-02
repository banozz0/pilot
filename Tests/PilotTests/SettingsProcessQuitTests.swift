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
        func settled(at count: Int) async throws {
            try await SystemSamplerTests.wait(seconds: 10) { starts >= count }
            try await Task.sleep(for: .milliseconds(800))
        }

        for store in ["binds.json", "rings.json", "quicklinks.json"] { process.changed("\(store) written") }
        try await settled(at: 1)
        #expect(starts == 1, "a burst of three let-gos")

        process.spareEnded()
        try await settled(at: 2)
        process.spareEnded()
        try await Task.sleep(for: .milliseconds(3800))   // none may come: as long as a late one took on a loaded Mac
        #expect(starts == 2, "a spare that ended by itself twice was replaced twice")

        process.pid = getpid()
        process.changed("binds.json written")
        try await Task.sleep(for: .milliseconds(3800))   // none may come: as long as a late one took on a loaded Mac
        #expect(starts == 2, "a change while a window is open started a spare; its close starts the next")
    }
}

/// The spare waits light and builds its window only once an open looks likely (Sven, 2026-12-24: a warm one held 45 MB
/// all day).
@Suite("Settings process: the spare waits light")
@MainActor
struct SettingsProcessLightTests {
    /// A process whose spares are stand-ins, each with the read end of its stdin.
    @MainActor
    final class Rig {
        let process = SettingsProcess()
        private(set) var spares: [(pid: pid_t, output: FileHandle)] = []

        init() {
            // A spare's start reads every setting: read first with no engine up, the live list lacks General and part 2's for
            // the rest of the run.
            withExtendedLifetime(Engine()) { _ = SettingsSchema.live }
            process.staysWarm = .milliseconds(300)
            // Weak: a start still waiting when its test has given up comes after the rig is gone.
            process.startsSpare = { [weak self] in
                guard let self else { return }
                let pipe = Pipe()
                // Or a stand-in holds the pipe open, and its end never comes.
                for end in [pipe.fileHandleForReading, pipe.fileHandleForWriting] { _ = fcntl(end.fileDescriptor, F_SETFD, FD_CLOEXEC) }
                let child = try SettingsProcessQuitTests.sleeper()
                spares.append((child, pipe.fileHandleForReading))
                process.spareStarted(child, input: pipe.fileHandleForWriting)
            }
        }
        isolated deinit { for spare in spares { kill(spare.pid, SIGKILL) } }

        /// What spare `i` was sent, once it was let go or taken.
        func heard(_ i: Int) -> [SettingsRole.Heard] {
            var heard: [SettingsRole.Heard] = []
            SettingsRole.hear(spares[i].output) { heard.append($0) }
            return heard
        }

        /// 500 turns on the main actor, never 10 s by the clock: a full run holds it longer than that before a start's turn.
        func spares(_ count: Int) async throws {
            for _ in 0..<500 where spares.count < count { try await Task.sleep(for: .milliseconds(20)) }
            try #require(spares.count == count)
        }
    }

    @Test("A spare is told nothing until an open is likely, then to warm once; with no open a light one takes its place")
    func warmsThenCools() async throws {
        try #require(SettingsProcess.spareWanted)
        let rig = Rig()
        rig.process.startSpare(after: .zero)
        try await rig.spares(1)
        rig.process.mayOpen("a test")
        rig.process.mayOpen("a test")
        try await rig.spares(2)
        #expect(rig.process.sparePid == rig.spares[1].pid)
        #expect(rig.heard(0) == [.warm, .end])

        try await Task.sleep(for: .milliseconds(900))
        #expect(rig.spares.count == 2, "a light spare was let go for no open")
        rig.process.letSpareGo("the test ends")
        #expect(rig.heard(1) == [.end], "the spare that took its place was not light")
    }

    @Test("Each sign of an open starts the wait again")
    func waitsLonger() async throws {
        try #require(SettingsProcess.spareWanted)
        let rig = Rig()
        rig.process.startSpare(after: .zero)
        try await rig.spares(1)
        rig.process.mayOpen("a test")
        rig.process.staysWarm = .seconds(60)
        rig.process.mayOpen("a test")
        try await Task.sleep(for: .milliseconds(900))
        #expect(rig.process.sparePid == rig.spares[0].pid, "let go while an open was still likely")
        rig.process.letSpareGo("the test ends")
        #expect(rig.heard(0) == [.warm, .end])
    }

    @Test("A spare that starts while an open is likely warms too")
    func startsWarm() async throws {
        try #require(SettingsProcess.spareWanted)
        let rig = Rig()
        rig.process.staysWarm = .seconds(60)
        rig.process.mayOpen("a test")
        rig.process.startSpare(after: .zero)
        try await rig.spares(1)
        rig.process.letSpareGo("the test ends")
        #expect(rig.heard(0) == [.warm, .end])
    }

    @Test("The spare reads a warm and an open that come as one, and stops at the open: the end behind it is not its own")
    func hearsBoth() throws {
        let pipe = Pipe()
        try pipe.fileHandleForWriting.write(contentsOf: Data("[\"warm\"]\n[\"--page\",\"home\"]\n".utf8))
        try pipe.fileHandleForWriting.close()
        var heard: [SettingsRole.Heard] = []
        SettingsRole.hear(pipe.fileHandleForReading) { heard.append($0) }
        #expect(heard == [.warm, .open(["--page", "home"])])
    }

    @Test("An open ends the wait: the spare after its window starts light")
    func lightAfterAnOpen() async throws {
        try #require(SettingsProcess.spareWanted)
        let rig = Rig()
        rig.process.staysWarm = .seconds(60)
        rig.process.startSpare(after: .zero)
        try await rig.spares(1)
        rig.process.mayOpen("a test")
        // Taken by the spare, or by a new process (refused here: no socket) where another suite moved a setting meanwhile.
        _ = try? rig.process.open(nil)
        rig.process.pid = nil
        rig.process.startSpare(after: .zero)
        try await rig.spares(2)
        rig.process.letSpareGo("the test ends")
        #expect(rig.heard(1) == [.end])
    }

    @Test("The launcher's opening says Settings may be next, an emoji or sticker grid's does not")
    func launcherSays() {
        let menu = PilotMenu()
        var signs = 0
        menu.mayOpenSettings = { signs += 1 }
        menu.branchOpened(.emoji, opening: true)
        menu.branchOpened(.stickers, opening: true)
        #expect(signs == 0)
        menu.branchOpened(nil, opening: true)
        #expect(signs == 1)
    }

    /// A hidden window is told of no pointer, so the row's own rule is asked, not its `.onHover`.
    @Test("The pointer on Pilot's dock icon or the one beside it says Settings may be next, further along not")
    func dockSays() {
        let apps = (0..<6).map { DockApp(bundleID: $0 == 1 ? nil : "test.app\($0)", url: nil, name: "App \($0)", pinned: true, pid: nil, windows: 0, front: false) }
        var by: [Int] = [], at = 0
        var row = DockIconRow(apps: apps, icon: 40, gap: 8, magnifies: false, hover: DockHover(), magnify: .off, windows: { _ in [] },
                              tiler: nil, dock: nil, tint: .off, tintPoints: 0, drag: nil)
        row.mayOpenSettings = { by.append(at) }
        for (pilot, near) in [("test.app3", [2, 3, 4]), (nil, [])] as [(String?, [Int])] {
            (row.pilot, by) = (pilot, [])
            for i in apps.indices { at = i; row.entered(i) }
            #expect(by == near)
        }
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

    @Test("Widget settings… in the dock picks that widget on the Dock page in the window's process (review, 2027-01-01)")
    func aDockWidgetReachesTheProcess() throws {
        try #require(SettingsProcess.isOn)
        let process = SettingsProcess.shared, child = try SettingsProcessQuitTests.sleeper()
        defer { kill(child, SIGKILL); process.pid = nil }
        process.pid = child
        let sent = OSAllocatedUnfairLock(initialState: [JSONValue]())
        let watcher = ControlWatch.shared.add([.open]) { event in sent.withLock { $0.append(event) } }
        defer { ControlWatch.shared.remove(watcher) }

        let slots: [DockSlot?] = [.widget(.clock), .extensionItem("lazygit"), nil]
        for slot in slots { DockPageFocus().open(slot) }

        let picked = sent.withLock { $0 }.map { event -> DockSlot? in
            guard case .array(let words)? = event.fields["words"] else { return .widget(.battery) }
            let window = DockPageFocus()
            (window.dock, window.editing) = ("work", .widget(.battery))
            window.take(ControlArguments(words.compactMap(\.string)))
            return window.dock == nil ? window.editing : .widget(.battery)
        }
        #expect(picked == slots)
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
