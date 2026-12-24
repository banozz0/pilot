// PROTOTYPE, never for main (branch pill-live-words): plays a clip's samples into the real live-words loop at the pace a
// microphone would, no microphone and no sound, and prints when each thing happened. Question: how late do live words
// come, what holds them back, and does macOS's own live transcription beside Whisper do better?
import AVFoundation
import FluidAudio
import Foundation
import os
import Speech
import WhisperKit

public enum Replay {
    /// Seconds since the clip's first sample, for every line printed.
    nonisolated(unsafe) static var zero = ContinuousClock.now
    static func now() -> Double { let d = zero.duration(to: .now).components; return Double(d.seconds) + Double(d.attoseconds) / 1e18 }
    /// Set while a replay runs: hears each pass of `Dictate.partials`.
    nonisolated(unsafe) static var pass: (@Sendable (_ start: Double, _ end: Double, _ seconds: Double) -> Void)?
    /// The rest between passes, when a run tries another one than Pilot's.
    nonisolated(unsafe) static var gap: Duration?

    static func say(_ fields: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }
    static func round3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }

    /// This process's memory as Activity Monitor counts it, in MB, and its CPU seconds so far.
    static func cost() -> (mb: Double, cpu: Double) {
        var info = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
        var base = mach_timebase_info_data_t(); mach_timebase_info(&base)
        let ticks = Double(info.ri_user_time + info.ri_system_time) * Double(base.numer) / Double(base.denom)
        return (Double(info.ri_phys_footprint) / 1_048_576, ticks / 1e9)
    }

    /// `live`: "whisper" = Pilot's own passes, "macos" = macOS's live words, "macos-fast" = with its fast option, "none".
    public static func run(_ base: URL, clip: URL, live: String, gapMS: Int?, warm: Double? = nil, ahead: Bool = false) async throws {
        let samples = try Dictate.samples(of: clip)
        gap = gapMS.map { .milliseconds($0) }
        let recording = Recording(keepsRecent: true)
        zero = .now
        say(["kind": "start", "clip": clip.lastPathComponent, "live": live, "seconds": round3(Double(samples.count) / 16_000), "mb": round3(cost().mb)])
        pass = { say(["kind": "pass", "start": round3($0), "end": round3($1), "audio": round3($2)]) }
        let loading = Task { () -> any Transcriber in
            let model = try await Dictate.load(base)
            say(["kind": "loaded", "t": round3(now()), "mb": round3(cost().mb)])
            return model
        }
        let (inputs, input) = AsyncStream.makeStream(of: [Float].self)
        let words: Task<Void, Never>? = switch live {
        case "whisper": Task { await Dictate.partials(loading, recording) { line in
            let text = (try? JSONDecoder().decode(String.self, from: Data(line.dropFirst("partial ".count).utf8))) ?? ""
            say(["kind": "words", "t": round3(now()), "text": text, "final": false])
        } }
        case "macos", "macos-fast": Task { do { try await macOS(inputs, fast: live == "macos-fast") } catch { say(["kind": "error", "text": "\(error)"]) } }
        default: nil
        }
        // Whisper's first pass after a rest is slow: one short pass each `warm` seconds keeps it ready for the final text.
        let warming = warm.map { every in Task {
            guard let model = try? await loading.value else { return }
            while !Task.isCancelled {
                let began = now(); _ = try? await model.text(Array(samples.prefix(16_000)))
                say(["kind": "warm", "start": round3(began), "end": round3(now())])
                try? await Task.sleep(for: .seconds(every))
            }
        } }
        // `ahead`: at each pause Whisper writes the whole take down once; nothing said after it, and that is the final text.
        let heard = OSAllocatedUnfairLock(initialState: (end: -1, pass: Task<String, Never>?.none))
        let listeningAhead = ahead ? Task {
            guard let model = try? await loading.value else { return }
            while !Task.isCancelled {
                let all = recording.samples(from: 0)
                if all.count >= 16_000, let speech = Dictate.speech(in: all), speech.upperBound < all.count, speech.upperBound > heard.withLock({ $0.end }) {
                    let began = now()
                    let pass = Task { (try? await Dictate.transcribe(model, all)) ?? "" }
                    heard.withLock { $0 = (speech.upperBound, pass) }
                    _ = await pass.value
                    say(["kind": "ahead", "start": round3(began), "end": round3(now()), "audio": round3(Double(all.count) / 16_000)])
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        } : nil
        // A microphone buffer is a tenth of a second and arrives once it is full.
        let step = 1_600
        for (i, start) in stride(from: 0, to: samples.count, by: step).enumerated() {
            try await Task.sleep(until: zero + .milliseconds(100 * (i + 1)), tolerance: .milliseconds(2), clock: .continuous)
            let part = Array(samples[start..<min(start + step, samples.count)])
            recording.feed(part)
            input.yield(part)
            if i % 20 == 19 { say(["kind": "cost", "t": round3(now()), "mb": round3(cost().mb), "cpu": round3(cost().cpu)]) }
        }
        let stopped = now()
        input.finish()
        if live == "whisper" { words?.cancel() }
        if live == "whisper" { await words?.value }
        warming?.cancel(); await warming?.value
        listeningAhead?.cancel()
        var text = "", used = false
        let (end, pass) = heard.withLock { $0 }
        if let pass, let speech = Dictate.speech(in: samples), speech.upperBound <= end { text = await pass.value; used = !text.isEmpty }
        else { await listeningAhead?.value }
        if !used { text = try await Dictate.transcribe(try await loading.value, samples) }
        say(["kind": "aheadUsed", "used": used])
        say(["kind": "words", "t": round3(now()), "text": text, "final": true, "afterStop": round3(now() - stopped)])
        await words?.value
        say(["kind": "end", "t": round3(now()), "mb": round3(cost().mb), "cpu": round3(cost().cpu)])
    }

    /// macOS's live words, on installed languages only (StandIn): no download, no question.
    static func macOS(_ inputs: AsyncStream<[Float]>, fast: Bool) async throws {
        guard let locale = await StandIn.installed()?.locale else { return say(["kind": "error", "text": "no language installed"]) }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: fast ? [.volatileResults, .fastResults] : [.volatileResults],
                                            attributeOptions: [.transcriptionConfidence])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { return }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.prepareToAnalyze(in: format)
        say(["kind": "liveReady", "t": round3(now()), "locale": locale.identifier, "rate": format.sampleRate])
        let results = Task {
            var settled = ""
            for try await result in transcriber.results {
                let text = String(result.text.characters)
                if result.isFinal { settled += text }
                say(["kind": "words", "t": round3(now()), "text": (result.isFinal ? settled : settled + text).trimmingCharacters(in: .whitespaces),
                     "sure": settled.trimmingCharacters(in: .whitespaces).count, "final": false])
            }
        }
        let (takes, take) = AsyncStream.makeStream(of: AnalyzerInput.self)
        try await analyzer.start(inputSequence: takes)
        for await part in inputs {
            if let buffer = Dictate.buffer(part), let input = try StandIn.converted(buffer, to: format) { take.yield(AnalyzerInput(buffer: input)) }
        }
        take.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        try await results.value
        say(["kind": "liveDone", "t": round3(now())])
    }
}

/// What Parakeet writes for every tenth of a second more of a clip, with each word's own times and how sure it is: any
/// pass rhythm can then be worked out from one run, on a busy Mac too.
public extension Replay {
    static func sweep(_ base: URL, clip: URL) async throws {
        let samples = try Dictate.samples(of: clip)
        guard let model = try await Dictate.load(base) as? ParakeetTranscriber else { return say(["kind": "error", "text": "not Parakeet"]) }
        for end in stride(from: 4_800, through: min(samples.count, 20 * 16_000), by: 1_600) {
            let part = Array(samples[..<end])
            guard let speech = Dictate.speech(in: part), speech.count >= 4_800 else { continue }
            let began = ContinuousClock.now
            var state = TdtDecoderState.make(decoderLayers: await model.asr.decoderLayerCount)
            guard let result = try? await model.asr.transcribe(Array(part[speech.lowerBound...]), decoderState: &state) else { continue }
            let took = began.duration(to: .now).components, from = Double(speech.lowerBound) / 16_000
            say(["kind": "sweep", "audio": round3(Double(end) / 16_000), "took": round3(Double(took.seconds) + Double(took.attoseconds) / 1e18), "text": result.text,
                 "tokens": (result.tokenTimings ?? []).map { [$0.token, round3(from + $0.startTime), round3(from + $0.endTime), round3(Double($0.confidence))] as [Any] }])
        }
    }
}
