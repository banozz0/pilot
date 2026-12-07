import Foundation
import Testing
@testable import Pilot

/// Quit & Reopen (PermissionDragPanel.relaunch): Sven's 1.4.6 VM check 5, 2026-12-07, "had to re open myself manually".
@Suite("Relaunch")
struct RelaunchTests {
    /// A settings process or spare of the same bundle can outlive the main app by a moment; a plain `open` then hands the
    /// open to that dying process and no new Pilot starts. The relaunch must ask for a new instance.
    @Test("The relaunch waits for the pid to go, then opens a new instance of the bundle")
    func opensNewInstance() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "relaunch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let said = dir.appending(path: "open.args"), fake = dir.appending(path: "open")
        try "#!/bin/sh\necho \"$@\" > '\(said.path)'\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

        // A pid that has gone: a finished child's.
        let gone = Process()
        gone.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try gone.run()
        gone.waitUntilExit()

        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = PermissionDragPanel.relaunchArguments(waitingOn: gone.processIdentifier, bundle: "/Applications/Pilot.app", open: fake.path)
        try shell.run()
        shell.waitUntilExit()

        let opened = try String(contentsOf: said, encoding: .utf8)
        #expect(opened == "-n /Applications/Pilot.app\n")
    }
}
