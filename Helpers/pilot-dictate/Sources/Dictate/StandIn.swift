import AVFoundation
import Foundation
import Speech

/// macOS's own speech recognition, on this Mac alone, writing a take down while the speech model is not ready: it needs no
/// compile and answered the 4.4 s test clip in 0.3 to 0.5 s where the model took minutes (2026-12-23). Only with a language
/// of the user's already on the Mac: it downloads nothing. SpeechTranscriber asks for no permission; SFSpeechRecognizer
/// would, so never call that here.
struct StandIn: Transcriber {
    let locale: Locale

    /// The language it writes, "en", for Pilot to say.
    var language: String { locale.language.languageCode?.identifier ?? locale.identifier }

    /// Nil when macOS has none of the user's languages on disk.
    static func installed() async -> StandIn? {
        guard SpeechTranscriber.isAvailable else { return nil }
        return pick(from: await SpeechTranscriber.installedLocales, for: Locale.preferredLanguages).map(StandIn.init)
    }

    /// The first preferred language that is there, in its own region, else the language's main one (en-MT gets en-US), else
    /// the first by name. macOS's own supportedLocale(equivalentTo:) answered en-MT with another English each time.
    static func pick(from installed: [Locale], for preferred: [String]) -> Locale? {
        for wanted in preferred.map({ Locale.Language(identifier: $0) }) {
            let same = installed.filter { $0.language.languageCode == wanted.languageCode }.sorted { $0.identifier < $1.identifier }
            let main = wanted.languageCode.flatMap { Locale.Language(identifier: Locale.Language(identifier: $0.identifier).maximalIdentifier).region }
            if let found = same.first(where: { $0.region == wanted.region }) ?? same.first(where: { $0.region == main }) ?? same.first { return found }
        }
        return nil
    }

    func text(_ samples: [Float]) async throws -> String {
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let take = Dictate.buffer(samples) else { throw Dictate.DictateError.noStandIn }
        let input = try Self.converted(take, to: format)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let words = Task {
            var words = ""
            for try await result in transcriber.results { words += String(result.text.characters) }
            return words
        }
        let (takes, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        feed.yield(AnalyzerInput(buffer: input))
        feed.finish()
        do {
            if let end = try await analyzer.analyzeSequence(takes) { try await analyzer.finalizeAndFinish(through: end) }
            else { await analyzer.cancelAndFinishNow() }
        } catch {
            words.cancel()
            throw error
        }
        return try await words.value
    }

    /// The analyzer takes 16-bit samples where the take holds floats, and converts nothing itself.
    private static func converted(_ take: AVAudioPCMBuffer, to format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        if take.format == format { return take }
        let frames = AVAudioFrameCount((Double(take.frameLength) * format.sampleRate / take.format.sampleRate).rounded(.up)) + 1
        guard let converter = AVAudioConverter(from: take.format, to: format),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { throw Dictate.DictateError.noStandIn }
        nonisolated(unsafe) var given = false
        nonisolated(unsafe) let take = take
        var failure: NSError?
        converter.convert(to: out, error: &failure) { _, status in
            status.pointee = given ? .endOfStream : .haveData
            defer { given = true }
            return given ? nil : take
        }
        if let failure { throw failure }
        return out
    }
}
