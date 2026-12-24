import Foundation
import OSLog
import PilotCore

private let mediaLog = Logger(subsystem: "dev.banozz.pilot", category: "media")

/// Pauses and plays the app macOS counts as now playing (Control Centre's Now Playing): the tests pass a recorder.
@MainActor
protocol MediaControlling: AnyObject {
    /// Pauses it if it is playing; `done` hears whether it did, and false later if Sven played something before `play`.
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
    private var child: ChildProcess.Session?
    /// Who hears the child until `play`, and a pause asked for while the child before it still plays its media again.
    private var answer: (@MainActor (Bool) -> Void)?, next: (@MainActor (Bool) -> Void)?

    init(script: String = BundledMediaControl.script, library: String = BundledMediaControl.library) {
        (self.script, self.library) = (script, library)
    }

    func pauseIfPlaying(_ done: @escaping @MainActor (Bool) -> Void) {
        guard child == nil else { return next = done }
        guard FileManager.default.fileExists(atPath: library) else {
            mediaLog.error("pilot-media is not in the bundle")
            return done(false)
        }
        answer = done
        do {
            child = try ChildProcess.Session("/usr/bin/perl", [script, library, "hold"], lines: { line in
                mediaLog.notice("pilot-media: \(line, privacy: .public)")
                DispatchQueue.main.async { MainActor.assumeIsolated { self.told(line == "paused") } }
            }, ended: { status, reason in
                if status != 0 { mediaLog.error("pilot-media ended \(status): \(reason, privacy: .public)") }
                DispatchQueue.main.async { MainActor.assumeIsolated { self.ended() } }
            })
        } catch {
            mediaLog.error("pilot-media: \(String(describing: error), privacy: .public)")
            ended()
        }
    }

    func play() {
        answer = nil
        child?.closeInput()
    }

    /// Whoever hears that nothing is held (any more) hears no more of this child.
    private func told(_ paused: Bool) {
        let done = answer
        if !paused { answer = nil }
        done?(paused)
    }

    /// A child that ends before `play` holds nothing: it had nothing to pause, failed, or Sven played something himself.
    private func ended() {
        child = nil
        told(false)
        guard let done = next else { return }
        next = nil
        pauseIfPlaying(done)
    }
}

/// Dictation › Pause media while dictating (Sven on Build 62) and Read aloud's Pause media while reading aloud
/// (Q282): a take or a reading pauses what is playing and plays it again as it ends, only when it was playing. The two
/// share one, so media plays again once neither needs it paused; one that ends before the pause answered plays it once
/// the answer comes. What Sven plays himself meanwhile is his: the next one to start pauses it afresh.
@MainActor
final class MediaPause {
    static let shared = MediaPause(media: BundledMediaControl())

    enum Holder { case dictation, readAloud }
    private enum State { case idle, pausing, paused }

    private var state = State.idle
    private var holders: Set<Holder> = []
    private let media: MediaControlling

    init(media: MediaControlling) { self.media = media }

    func started(_ holder: Holder) {
        holders.insert(holder)
        guard state == .idle else { return }
        state = .pausing
        media.pauseIfPlaying { [weak self] paused in
            guard let self else { return }
            state = paused ? .paused : .idle
            if !paused { holders = [] }
            playOnceFree()
        }
    }

    func ended(_ holder: Holder) {
        holders.remove(holder)
        playOnceFree()
    }

    private func playOnceFree() {
        guard state == .paused, holders.isEmpty else { return }
        state = .idle
        media.play()
    }
}
