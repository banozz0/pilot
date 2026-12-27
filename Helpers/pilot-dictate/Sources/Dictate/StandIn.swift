import AVFoundation
import Foundation
import Speech

/// macOS's own speech recognition, on this Mac alone, writing a take down while the speech model is not ready: it needs no
/// compile and answered the 4.4 s test clip in 0.3 to 0.5 s where the model took minutes (2026-12-23). Only with a language
/// of the user's already on the Mac: it downloads nothing. SpeechTranscriber asks for no permission; SFSpeechRecognizer
/// would, so never call that here.
struct StandIn: Transcriber {
    let locale: Locale
    /// The least sure macOS may be of a take, 0 to 1 over its letters: under it the take was likely spoken in another
    /// language and came out as made-up words. English clips scored 0.51 (full of product names) to 0.99, Spanish, German
    /// and Italian ones 0 to 0.63 (62 clips in macOS's voices, 2026-12-23). A first sieve only: a Spanish sentence among
    /// English ones is left out with no sign of it, so the model writes the take down again later (Dictate.Take).
    static let sure = 0.5

    /// The language it writes, "en", for Pilot to say.
    var language: String { locale.language.languageCode?.identifier ?? locale.identifier }

    /// Nil when macOS has none of `languages`, the user's, on disk.
    static func installed(for languages: [String] = Locale.preferredLanguages) async -> StandIn? {
        guard SpeechTranscriber.isAvailable else { return nil }
        return pick(from: await SpeechTranscriber.installedLocales, for: languages).map(StandIn.init)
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

    /// Empty when it is not `sure`, as when it hears no words: the take is the model's then (Dictate.listen).
    func text(_ samples: [Float]) async throws -> String { try await text(samples, sure: Self.sure) }

    /// `text`, let through from `sure` on.
    func text(_ samples: [Float], sure: Double) async throws -> String {
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.transcriptionConfidence])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let take = Dictate.buffer(samples), let input = try Self.converted(take, to: format) else { return "" }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let words = Task {
            var words = "", sureness = 0.0, rated = 0.0
            for try await result in transcriber.results {
                words += String(result.text.characters)
                for run in result.text.runs {
                    guard let confidence = run.transcriptionConfidence else { continue }
                    let letters = Double(result.text[run.range].characters.count)
                    sureness += confidence * letters
                    rated += letters
                }
            }
            return sureness >= sure * rated ? words : ""
        }
        let takes = AsyncStream<AnalyzerInput> { $0.yield(AnalyzerInput(buffer: input)); $0.finish() }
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
    private static func converted(_ take: AVAudioPCMBuffer, to format: AVAudioFormat) throws -> AVAudioPCMBuffer? {
        if take.format == format { return take }
        let frames = AVAudioFrameCount((Double(take.frameLength) * format.sampleRate / take.format.sampleRate).rounded(.up)) + 1
        guard let converter = AVAudioConverter(from: take.format, to: format),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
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
