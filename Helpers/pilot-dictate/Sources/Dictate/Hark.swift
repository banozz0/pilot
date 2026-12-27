import Foundation
import os

/// Waits for "Hey Pilot, mark up" (Captures › Start by voice), the microphone open meanwhile. Only a short stretch of voice
/// with quiet either side is read, by macOS's own speech recognition on this Mac: talk, a video or music is let go unread.
/// It hears "Hey Pilot" but writes "mark up" as "America" (4 of 9 clips right, 2026-12-27; a hint changed none), so one that
/// opens with "pilot" is read again by the speech model (8 of 9, none wrongly), loaded for it alone. Nothing heard is kept, logged or said
/// but that the phrase came.
public enum Hark {
    /// macOS has no English on this Mac to read the phrase with.
    public struct NoLanguage: Error {}

    /// Back once the phrase was said; false when the input went away.
    public static func phrase(_ base: URL, said: @escaping @Sendable (String) -> Void) async throws -> Bool {
        let reader = try await reader()
        let recording = Recording(keepsTake: false), gate = OSAllocatedUnfairLock(initialState: Gate())
        let (stretches, stretch) = AsyncStream.makeStream(of: [Float]?.self, bufferingPolicy: .bufferingNewest(4))
        try recording.start(buffer: { samples in
            if let whole = gate.withLock({ $0.add(samples) }) { stretch.yield(whole) }
        }, lost: { stretch.yield(nil) })
        defer { _ = recording.stop() }
        said("listening")
        for await samples in stretches {
            guard let samples else { return false }
            // The first load after an update can take minutes: a phrase that old is not acted on any more.
            let said = ContinuousClock.now
            if try await isPhrase(in: samples, reader, base), .now - said < .seconds(8) { return true }
        }
        return false
    }

    /// Whether `samples` say the phrase, cut as the microphone's are: a check by hand on a recorded file.
    public static func isPhrase(in samples: [Float], _ base: URL) async throws -> Bool {
        let reader = try await reader(), whole = samples + [Float](repeating: 0, count: Gate.quiet * 2)
        var gate = Gate()
        for start in stride(from: 0, to: whole.count, by: Dictate.frame) {
            let next = Array(whole[start..<min(start + Dictate.frame, whole.count)])
            if let stretch = gate.add(next), try await isPhrase(in: stretch, reader, base) { return true }
        }
        return false
    }

    /// A model that cannot be loaded throws, so the listening never runs on deaf.
    private static func isPhrase(in samples: [Float], _ reader: StandIn, _ base: URL) async throws -> Bool {
        guard let heard = try? await reader.text(samples, sure: 0), afterPilot(heard) != nil else { return false }
        return isPhrase(try await Dictate.transcribe(Dictate.load(base), samples))
    }

    private static func reader() async throws -> StandIn {
        guard let reader = await StandIn.installed(for: ["en"]) else { throw NoLanguage() }
        return reader
    }

    /// The whole of what was said, however "mark up" is written.
    static func isPhrase(_ text: String) -> Bool { afterPilot(text).map { ["mark up", "markup", "mark it up"].contains($0) } ?? false }

    /// What follows "pilot", its first word or its second: "hey" comes out as "big" and "K" too.
    private static func afterPilot(_ text: String) -> String? {
        let words = WhisperTranscriber.words(text).split(separator: " ")
        guard let pilot = words.prefix(2).firstIndex(of: "pilot") else { return nil }
        return words.dropFirst(pilot + 1).joined(separator: " ")
    }

    /// Cuts the sound into stretches of voice. One over `longest` is no phrase and is dropped as it runs on.
    struct Gate {
        private static let longest = Dictate.frame * 40
        fileprivate static let quiet = Dictate.frame * 6
        private var stretch: [Float] = [], voiced = 0, still = 0, isLong = false

        /// The stretch `samples` ended, if they did.
        mutating func add(_ samples: [Float]) -> [Float]? {
            let loud = Dictate.loudness(samples).contains { $0 > Dictate.speaking }
            (voiced, still) = loud ? (voiced + samples.count, 0) : (voiced, still + samples.count)
            stretch += samples
            // The room before a word, so its soft start stays in.
            if voiced == 0 { stretch.removeFirst(max(0, stretch.count - Dictate.margin)) }
            if stretch.count > Self.longest { isLong = true; stretch.removeAll(keepingCapacity: true) }
            guard voiced > 0, still >= Self.quiet else { return nil }
            defer { self = Gate() }
            return !isLong && voiced >= Dictate.frame * 4 ? stretch : nil
        }
    }
}
