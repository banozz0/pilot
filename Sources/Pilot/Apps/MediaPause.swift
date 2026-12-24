import Foundation
import OSLog
import PilotCore
import Synchronization

private let mediaLog = Logger(subsystem: "dev.banozz.pilot", category: "media")

/// Pauses and plays the app macOS counts as now playing (Control Centre's Now Playing): the tests pass a recorder.
@MainActor
protocol MediaControlling: AnyObject {
    /// Pauses it if it is playing; `done` hears whether it did.
    func pauseIfPlaying(_ done: @escaping @MainActor (Bool) -> Void)
    func play()
}

/// Through MediaRemote's Pause and Play commands, never a key (ADR 0001): `/usr/bin/perl` runs Contents/Helpers/
/// pilot-media.pl with pilot-media.dylib (Helpers/pilot-media), as macOS 15.4 and later tell only Apple's own programs
/// what is playing. One child holds the media paused until its stdin ends, so it plays again even when Pilot quits or dies
/// mid-take.
final class BundledMediaControl: MediaControlling {
    static let script = Bundle.main.bundleURL.appending(path: "Contents/Resources/pilot-media.pl").path
    static let library = Bundle.main.bundleURL.appending(path: "Contents/Helpers/pilot-media.dylib").path

    private let script: String, library: String
    private var holding: ChildProcess.Session?

    init(script: String = BundledMediaControl.script, library: String = BundledMediaControl.library) {
        (self.script, self.library) = (script, library)
    }

    func pauseIfPlaying(_ done: @escaping @MainActor (Bool) -> Void) {
        guard FileManager.default.fileExists(atPath: library) else {
            mediaLog.error("pilot-media is not in the bundle")
            return done(false)
        }
        // Its first line is the answer; a child that ends without one paused nothing.
        let answered = Mutex(false)
        let answer: @Sendable (Bool) -> Void = { paused in
            guard answered.withLock({ was in defer { was = true }; return !was }) else { return }
            Task { @MainActor in done(paused) }
        }
        do {
            holding = try ChildProcess.Session("/usr/bin/perl", [script, library, "hold"], lines: {
                mediaLog.notice("pilot-media: \($0, privacy: .public)")
                answer($0 == "paused")
            }, ended: { status, reason in
                if status != 0 { mediaLog.error("pilot-media ended \(status): \(reason, privacy: .public)") }
                answer(false)
            })
        } catch {
            mediaLog.error("pilot-media: \(String(describing: error), privacy: .public)")
            done(false)
        }
    }

    func play() {
        holding?.closeInput()
        holding = nil
    }
}

/// Dictation › Pause media while dictating (Sven on Build 62) and Read aloud's Pause media while reading aloud
/// (Q282): a take pauses what is playing and plays it again as the take ends, only when it was playing. A take that ends
/// before the pause answered plays it once the answer comes.
@MainActor
final class MediaPause {
    private enum State { case idle, pausing(endedMeanwhile: Bool), paused }

    private var state = State.idle
    private let media: MediaControlling

    init(media: MediaControlling) { self.media = media }

    func takeStarted() {
        guard case .idle = state else { return }
        state = .pausing(endedMeanwhile: false)
        media.pauseIfPlaying { [weak self] paused in
            guard let self, case .pausing(let ended) = state else { return }
            state = paused && !ended ? .paused : .idle
            if paused && ended { media.play() }
        }
    }

    func takeEnded() {
        switch state {
        case .idle, .pausing(endedMeanwhile: true): break
        case .pausing: state = .pausing(endedMeanwhile: true)
        case .paused:
            state = .idle
            media.play()
        }
    }
}
