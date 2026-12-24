@testable import Dictate
import Foundation
import Testing

/// Symbols, emails and links on made-up sentences (spec dictation-clean-up T10), compared character for character.
/// Resources/symbols.json holds three sets another agent wrote; the model itself writes numbers and code words, so
/// theirs are left as said.
@Suite("Dictation: symbols")
struct SymbolsTests {
    @Test("Every symbol, email and link is written, every look-alike stays", arguments: ["A", "B", "C", "D", "E"])
    func sentences(_ set: String) throws {
        for sentence in try #require(try Saved.sets("symbols")[set]) where !["number", "codeword"].contains(sentence.kind) {
            #expect(sentence.want.contains(CleanUpTests.answer(sentence.said)), "\(sentence.kind)")
        }
    }

    @Test("What the model wrote and pauses in between", arguments: [
        ("Add.env.local to the ignore list.", "Add .env.local to the ignore list."),
        ("Kevin forty two at example dot org bounced.", "kevin42@example.org bounced."),
        ("Git push, dash dash force, dash with, dash lease.", "Git push --force-with-lease."),
        ("Um, git log dash dash oneline dash n twenty", "Git log --oneline -n 20"),
        ("Correct what I just said with max underscore retries.", "Correct what I just said with max_retries."),
    ])
    func written(_ said: String, _ typed: String) { #expect(CleanUpTests.answer(said) == typed) }

    @Test("Off with Clean up what I say")
    func off() {
        #expect(Typed(said: "Rename retry underscore limit.", context: TakeContext(cleanUp: false)).typed == "Rename retry underscore limit.")
    }
}

/// The saved sentences: sets A, B and C of one feature.
enum Saved {
    struct Sentence: Decodable { let said: String; let want: [String]; let kind: String }
    static func sets(_ name: String) throws -> [String: [Sentence]] {
        try JSONDecoder().decode([String: [Sentence]].self, from: Data(contentsOf: file(name, "json")))
    }
    static func file(_ name: String, _ type: String) -> URL { Bundle.module.url(forResource: name, withExtension: type, subdirectory: "Resources")! }
}
