import Testing
@testable import PilotCore

/// pilot-dictate applies the Replacements itself before its rules, in code of its own: the same example is in
/// Helpers/pilot-dictate/Tests/DictateTests/CleanUpTests.swift (`replacements`), so the two cannot drift apart.
@Suite("Dictation: replacements")
struct DictationWordsTests {
    @Test("Replacements come out as the helper's own")
    func replaced() {
        let taught = [("ghost ex", "Ghostex"), ("Ghost", "Spirit"), ("pilot", "Pilot"), ("my cue", "my bad"), ("ghost", "never")]
        let words = DictationWords(replacements: taught.map { .init(heard: $0.0, written: $0.1) })
        #expect(words.replaced("GHOST  ex, ghostly ghost and pilot's co-pilot") == "Ghostex, ghostly Spirit and Pilot's co-Pilot")
    }
}
