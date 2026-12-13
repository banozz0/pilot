import Foundation
import Testing
@testable import WebApps

/// Lane B's done checks (spec pilot-web-apps T5–T7): the popover, sleep and another account, each on a headless stamp of
/// example.org in a temporary folder (example.org, not example.com: that one's WebKit store has older runs in it). Live
/// only, as the stamper's launch test: PILOT_LIVE=1 swift test --filter ModesTests.
@Suite("Web app modes", .serialized, .enabled(if: ProcessInfo.processInfo.environment["PILOT_LIVE"] == "1"))
struct ModesTests {
    static let template = WebAppStamperTests.template

    /// Stamps `spec` ad hoc into a fresh folder and runs `body` with its binary; removes the folder, and the WebKit
    /// folders the run made, after.
    func stamped(_ spec: WebAppSpec, _ body: (String) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pilot-modes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let leftovers = WebAppStamperTests.webKitFolders(for: spec.bundleID).filter { !FileManager.default.fileExists(atPath: $0.path) }
        defer {
            try? FileManager.default.removeItem(at: folder)
            leftovers.forEach { try? FileManager.default.removeItem(at: $0) }
        }
        let app = try WebAppStamper.stamp(spec, template: Self.template, into: folder, icon: nil, signingIdentity: "-")
        try body(app.appending(path: "Contents/MacOS/PilotWebApp").path)
    }

    @Test("T5: popover mode is an accessory app, and two reopens show then hide the popover")
    func popover() throws {
        var spec = try WebAppSpec(name: "Example", url: "https://example.org")
        spec.settings.mode = "popover"
        try stamped(spec) { binary in
            let out = try run(binary, [], env: ["PILOT_HEADLESS": "1", "PILOT_REOPEN": "2"]).output
            #expect(out.contains("PILOT_MODE popover accessory"), "\(out)")
            let states = out.split(separator: "\n").filter { $0.hasPrefix("PILOT_POPOVER") }
            #expect(states == ["PILOT_POPOVER shown", "PILOT_POPOVER hidden"], "\(out)")
        }
    }

    @Test("T6: asleep, the page process is gone; a reopen wakes it on the same address")
    func sleep() throws {
        try stamped(try WebAppSpec(name: "Example", url: "https://example.org")) { binary in
            let process = Process()
            process.executableURL = URL(filePath: binary)
            process.environment = ProcessInfo.processInfo.environment.merging(
                ["PILOT_HEADLESS": "1", "PILOT_SLEEP_SECONDS": "5", "PILOT_SLEEP_HOLD": "6"]) { $1 }
            let pipe = Pipe()
            process.standardOutput = pipe
            let lines = Lines()
            pipe.fileHandleForReading.readabilityHandler = { lines.add($0.availableData) }
            try process.run()
            defer { if process.isRunning { process.terminate() } }
            // While asleep (the hold): the page process the load had has exited, as footprint finds it.
            let deadline = Date.now.addingTimeInterval(25)
            while !lines.text.contains("PILOT_SLEEP asleep"), process.isRunning, Date.now < deadline { Thread.sleep(forTimeInterval: 0.2) }
            Thread.sleep(forTimeInterval: 2)
            let text = lines.text
            #expect(text.contains("PILOT_SLEEP asleep"), "\(text)")
            #expect(text.contains("PILOT_WEB_PID_ASLEEP 0"), "\(text)")
            let pid = try #require(text.firstMatch(of: /PILOT_WEB_PID (\d+)/).map { String($0.1) }, "\(text)")
            #expect(pid != "0")
            let footprint = try run("/usr/bin/footprint", ["-p", pid])
            #expect(footprint.status != 0, "page process \(pid) still there: \(footprint.output.prefix(300))")
            process.waitUntilExit()
            let all = lines.text
            #expect(all.contains("PILOT_SLEEP awake https://example.org/"), "\(all)")
            #expect(all.contains("PILOT_SLEEP loaded https://example.org/"), "\(all)")
        }
    }

    @Test("T7: a Work copy has its own bundle id and data store, and a cookie set in one does not read in the other")
    func account() throws {
        let first = try WebAppSpec(name: "Example", url: "https://example.org")
        let folder = FileManager.default.temporaryDirectory.appending(path: "pilot-modes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let firstApp = try WebAppStamper.stamp(first, template: Self.template, into: folder, icon: nil, signingIdentity: "-")
        let installed = try #require(WebAppDirectory.read(firstApp))
        let work = try Accounts.spec(copying: installed, label: "Work")
        #expect(Accounts.refusal(work, apps: [installed], folder: folder) == nil)
        let leftovers = (WebAppStamperTests.webKitFolders(for: first.bundleID) + WebAppStamperTests.webKitFolders(for: work.bundleID))
            .filter { !FileManager.default.fileExists(atPath: $0.path) }
        defer {
            try? FileManager.default.removeItem(at: folder)
            leftovers.forEach { try? FileManager.default.removeItem(at: $0) }
        }
        let workApp = try WebAppStamper.stamp(work, template: Self.template, into: folder, icon: nil, signingIdentity: "-")
        let copy = try #require(WebAppDirectory.read(workApp))
        #expect(workApp.lastPathComponent == "Example (Work).app")
        #expect(copy.bundleID == "dev.banozz.pilot.webapp.example-org.work")
        #expect(copy.spec.dataStoreID != installed.spec.dataStoreID)
        // "work!" slugs as "work": the same id, so the same logins; refused, as is the file already there.
        let again = try Accounts.spec(copying: installed, label: "work!")
        #expect(Accounts.refusal(again, apps: [installed, copy], folder: folder) == .sharesLogins(with: "Example (Work)"))

        let probe = "pilot_lane_b_\(UUID().uuidString.prefix(8))"
        let set = try run(firstApp.appending(path: "Contents/MacOS/PilotWebApp").path, [], env: [
            "PILOT_HEADLESS": "1", "PILOT_EVAL": "document.cookie = '\(probe)=1; max-age=600'; document.cookie"])
        #expect(set.output.contains("\(probe)=1"), "\(set.output)")
        let read = try run(workApp.appending(path: "Contents/MacOS/PilotWebApp").path, [], env: [
            "PILOT_HEADLESS": "1", "PILOT_EVAL": "document.cookie"])
        #expect(read.output.contains("PILOT_EVAL result="), "\(read.output)")
        #expect(!read.output.contains(probe), "the Work copy reads the first app's cookie: \(read.output)")
    }
}

/// A child's output as it arrives, read from its pipe's handler thread.
final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func add(_ chunk: Data) { lock.withLock { data.append(chunk) } }
    var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
}
