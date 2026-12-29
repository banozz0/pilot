import Foundation
import PilotCore
import Testing
@testable import Pilot

/// pilot-media's hold, built against a stand-in for macOS's MediaRemote (Tests/Fixtures/MediaRemote): nothing on this Mac is
/// asked, paused or played.
@MainActor
@Suite("Media pause", .timeLimit(.minutes(5)))
struct MediaPauseTests {
    @Test("What a take paused plays again as it ends: the helper stays until macOS took its Play. What was paused already, gave way to another app or tab, or was played by him meanwhile is left alone")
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

        // A take, and the next one started the moment it ended: that one pauses what the first has playing again.
        try world("\(mine) 1 A")
        let media = BundledMediaControl(script: script, library: library)
        func pauses() async -> Bool { await withCheckedContinuation { paused in media.pauseIfPlaying { paused.resume(returning: $0) } } }
        #expect(await pauses())
        #expect(heard() == "pause\n")
        media.play()
        #expect(await pauses())
        #expect(heard() == "pause\nplay\npause\n")
        media.play()
        for _ in 0..<500 where !heard().hasSuffix("play\n") { try await Task.sleep(for: .milliseconds(10)) }
        #expect(heard() == "pause\nplay\npause\nplay\n")
        // The stand-in's player plays 0.1 s after that Play, which must not land in the next world on a slow start of its helper.
        func plays() -> Bool { (try? String(contentsOf: file("now"), encoding: .utf8)) == "\(mine) 1 A" }
        for _ in 0..<500 where !plays() { try await Task.sleep(for: .milliseconds(10)) }

        // Whole runs, their stdin ended from the start: paused already; another app has taken its place, playing or paused;
        // its tab closed, and another tab of the same browser has.
        for (now, next, said, sent) in [("\(mine) 0 A", nil, "idle\n", ""), ("\(mine) 1 A", "1 1 A", "paused\nkept\n", "pause\n"),
                                        ("\(mine) 1 A", "1 0 A", "paused\nkept\n", "pause\n"),
                                        ("\(mine) 1 A", "\(mine) 0 B", "paused\nkept\n", "pause\n")] as [(String, String?, String, String)] {
            try world(now, next: next)
            let lines = try await ChildProcess.run("/usr/bin/perl", [script, library, "hold"], timeout: .seconds(60))
            #expect(lines == said && heard() == sent)
        }

        // Its stdin still open, he plays it himself and pauses it again: it is his, and the helper is done.
        try world("\(mine) 1 A", next: "\(mine) 0 A\n\(mine) 1 A\n\(mine) 0 A")
        var said: [Bool] = []
        media.pauseIfPlaying { said.append($0) }
        for _ in 0..<500 where said.last != false { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await pauses() == false)
        #expect(said == [true, false])
        media.play()
        #expect(heard() == "pause\n")
    }

    @Test("Dictation and Read aloud share one pause: what played plays again once neither needs it, and a take started before the answer keeps it")
    func shared() {
        let media = PilotDictationTests.FakeMedia(), pause = MediaPause(media: media)
        pause.started(.readAloud)
        media.answers.removeFirst()(true)
        pause.started(.dictation)
        pause.ended(.readAloud)
        #expect(media.asked == ["pause"])
        pause.ended(.dictation)
        #expect(media.asked == ["pause", "play"])

        pause.started(.dictation)
        pause.ended(.dictation)
        pause.started(.dictation)
        media.answers.removeFirst()(true)
        #expect(media.asked == ["pause", "play", "pause"])
        pause.ended(.dictation)
        #expect(media.asked == ["pause", "play", "pause", "play"])

        // He plays something himself while it reads: a take then pauses that, and plays it again though the reading goes on.
        pause.started(.readAloud)
        media.answers[0](true)
        media.answers.removeFirst()(false)
        pause.started(.dictation)
        media.answers.removeFirst()(true)
        pause.ended(.dictation)
        #expect(media.asked.suffix(3) == ["pause", "pause", "play"])
        pause.ended(.readAloud)
        #expect(media.asked.count == 7)
    }
}
