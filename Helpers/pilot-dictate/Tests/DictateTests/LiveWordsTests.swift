@testable import Dictate
import Foundation
import os
import Testing

/// The live words and the text written ahead, on made-up sound and a stand-in for the model: no microphone, no download.
@Suite("Live words")
struct LiveWordsTests {
    /// A model that answers its passes in order, the last answer again after that.
    final class Scripted: Transcriber {
        let passes: [Pass], soonest = Dictate.shortest
        private let read = OSAllocatedUnfairLock(initialState: [Int]())
        init(_ passes: [Pass]) { self.passes = passes }
        /// How many samples each pass read.
        var reads: [Int] { read.withLock { $0 } }
        func text(_ samples: [Float]) async throws -> String { try await pass(samples).text }
        func settled(_ samples: [Float]) async throws -> Pass { try await pass(samples) }
        func pass(_ samples: [Float]) async throws -> Pass {
            passes[min(passes.count, read.withLock { $0.append(samples.count); return $0.count }) - 1]
        }
    }

    static func sound(_ seconds: Double, loud: Float) -> [Float] {
        (0..<Int(seconds * 16_000)).map { loud * sin(Float($0) * 0.08) }
    }

    /// Up to 3 s for `done`.
    static func until(_ done: () -> Bool) async {
        for _ in 0..<60 where !done() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    @Test("A word the recording's end cut off waits for a pass that writes it the same, in a pause too")
    func cutOffWord() async {
        let model = Scripted([Pass(text: "Open the mall", open: 1), Pass(text: "Open the Maltese", open: 1), Pass(text: "Open the Maltese.", open: 1)])
        let recording = Recording(keepsRecent: true), said = OSAllocatedUnfairLock(initialState: [String]())
        recording.add(Self.sound(0.6, loud: 0.2))
        let live = Task { _ = await Dictate.partials(Task { model }, recording) { line in said.withLock { $0.append(line) } } }
        await Self.until { said.withLock { $0.count } == 2 }
        try? await Task.sleep(for: .milliseconds(500))
        live.cancel()
        await live.value
        #expect(said.withLock { $0 } == [#"partial "Open the""#, #"partial "Open the Maltese.""#])
        #expect(model.reads.count == 3, "once the word is there, a pause makes no more passes")
    }

    /// A take with a pause in it, 1 s of speech and half a second of a quiet room, written ahead there.
    static func pausedTake(_ model: Scripted) async -> (take: [Float], written: Dictate.Written?) {
        let take = sound(1, loud: 0.2) + sound(0.5, loud: 0.0005), recording = Recording(keepsRecent: true)
        recording.add(take)
        let ahead = Task { await Dictate.ahead(Task { model }, recording) }
        await until { model.reads.count == 1 }
        ahead.cancel()
        return (take, await ahead.value)
    }

    @Test("A take stopped in a pause has its text from the pass made there")
    func writtenAhead() async throws {
        let model = Scripted([Pass(text: "Open the settings."), Pass(text: "written again")])
        let (take, written) = await Self.pausedTake(model)
        #expect(written?.count == take.count)
        #expect(try await Dictate.text(of: take + Self.sound(0.4, loud: 0.0005), by: model, written, shown: "") == "Open the settings.")
        #expect(model.reads.count == 1)
    }

    @Test("A soft last word said after that pass is never lost")
    func softWordAfter() async throws {
        let model = Scripted([Pass(text: "Open the settings."), Pass(text: "Open the settings now.")])
        let (take, written) = await Self.pausedTake(model)
        #expect(try await Dictate.text(of: take + Self.sound(0.4, loud: 0.008), by: model, written, shown: "") == "Open the settings now.")
    }

    @Test("Speech after a pause ends the pass made there")
    func resumed() async throws {
        let model = Scripted([Pass(text: "Open the settings.")]), recording = Recording(keepsRecent: true)
        recording.add(Self.sound(1, loud: 0.2) + Self.sound(0.5, loud: 0.0005))
        let ahead = Task { await Dictate.ahead(Task { model }, recording) }
        await Self.until { model.reads.count == 1 }
        recording.add(Self.sound(0.5, loud: 0.2))
        try await Task.sleep(for: .milliseconds(300))
        ahead.cancel()
        #expect(await ahead.value.map(\.count) == nil)
        #expect(model.reads.count == 1, "he is still speaking")
    }
}
