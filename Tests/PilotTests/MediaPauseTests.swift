import Foundation
import PilotCore
import Testing
@testable import Pilot

/// pilot-media's hold, built against a stand-in for macOS's MediaRemote (Tests/Fixtures/MediaRemote): nothing on this Mac is
/// asked, paused or played.
@MainActor
@Suite("Media pause", .timeLimit(.minutes(5)))
struct MediaPauseTests {
    @Test("What a take paused plays again as it ends: the helper stays until macOS took its Play. What was paused already, has quit, or gave way to another app is left alone")
    func hold() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "media-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../..").standardized
        let remote = folder.appending(path: "remote.dylib").path, library = folder.appending(path: "media.dylib").path
        for (source, built, defines) in [("Tests/Fixtures/MediaRemote/MediaRemote.m", remote, "-DFOLDER=\"\(folder.path)\""),
                                         ("Helpers/pilot-media/pilot-media.m", library, "-DMEDIA_REMOTE=\"\(remote)\"")] {
            _ = try await ChildProcess.run("/usr/bin/xcrun", ["clang", "-fobjc-arc", "-dynamiclib", "-framework", "Foundation", defines,
                                                              root.appending(path: source).path, "-o", built])
        }
        let script = root.appending(path: "Helpers/pilot-media/pilot-media.pl").path, mine = ProcessInfo.processInfo.processIdentifier
        func file(_ name: String) -> URL { folder.appending(path: name) }
        func heard() -> String { (try? String(contentsOf: file("heard"), encoding: .utf8)) ?? "" }
        func world(_ now: String, next: String? = nil) throws {
            for name in ["heard", "next"] { try? FileManager.default.removeItem(at: file(name)) }
            try Data(now.utf8).write(to: file("now"))
            if let next { try Data(next.utf8).write(to: file("next")) }
        }

        try world("\(mine) 1")
        let media = BundledMediaControl(script: script, library: library)
        #expect(await withCheckedContinuation { paused in media.pauseIfPlaying { paused.resume(returning: $0) } })
        #expect(heard() == "pause\n")
        media.play()
        for _ in 0..<500 where heard() == "pause\n" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(heard() == "pause\nplay\n")

        // Whole runs, their stdin ended from the start. No process has the last one's number.
        for (now, next, said, sent) in [("\(mine) 0", nil, "idle\n", ""), ("\(mine) 1", "1 1", "paused\nkept\n", "pause\n"),
                                        ("99999999 1", nil, "paused\nkept\n", "pause\n")] as [(String, String?, String, String)] {
            try world(now, next: next)
            let lines = try await ChildProcess.run("/usr/bin/perl", [script, library, "hold"], timeout: .seconds(60))
            #expect(lines == said && heard() == sent)
        }
    }
}
