@testable import Dictate
import Foundation
import Testing

/// Asks for an AI on made-up sentences (spec dictation-clean-up T13). Resources/asks.json holds sets other agents wrote.
@Suite("Dictation: asks for an AI")
struct AsksTests {
    struct Sentence: Decodable {
        struct Want: Decodable, Equatable { let `do`: String?; let on: String? }
        let said: String, want: Want, kind: String
    }

    static func answer(_ said: String, last: String? = "Meet at 3.", askAI: Bool = true) -> Typed {
        Typed(said: said, context: TakeContext(last: last, askAI: askAI))
    }

    /// Set D's two misses are takes with no punctuation at all, where nothing says the ask starts its own sentence.
    @Test("An ask is heard, and what only looks like one is typed", arguments: [("A", 0), ("B", 0), ("C", 0), ("D", 2), ("E", 0)])
    func sentences(_ set: String, missed: Int) throws {
        let all = try #require(try JSONDecoder().decode([String: [Sentence]].self, from: Data(contentsOf: Saved.file("asks", "json")))[set])
        let wrong = all.filter { sentence in
            let ask = Self.answer(sentence.said).ask
            return Sentence.Want(do: ask?.kind.rawValue, on: ask?.on.rawValue) != sentence.want
        }
        #expect(wrong.count <= missed, "\(wrong.map(\.said).joined(separator: "\n"))")
        #expect(wrong.allSatisfy { $0.kind == "ask" && Self.answer($0.said).ask == nil }, "a miss is typed as said")
    }

    @Test("What it works on, how, and what is typed when it fails")
    func answers() {
        #expect(Self.answer("Um, meet at 2, my bad, 4. Rewrite what I just said. Less harsh.")
            == Typed(typed: "Meet at 4.", ask: .init(kind: .rewrite, on: .take, wish: "Less harsh")))
        #expect(Self.answer("The build is broken. Turn what I just said into a prompt.")
            == Typed(typed: "The build is broken.", ask: .init(kind: .prompt, on: .take)))
        // An ask starts its own sentence: after a comma it is the end of one that describes something.
        for said in ["When I press the shortcut, turn what I just said into a prompt.", "When the user presses the button, make the selected text shorter."] {
            #expect(Self.answer(said) == Typed(typed: said))
        }
        #expect(Self.answer("Make my last sentence shorter.") == Typed(typed: "Make my last sentence shorter.", ask: .init(kind: .rewrite, on: .last, wish: "shorter")))
        #expect(Self.answer("Rewrite the selected text, please.") == Typed(typed: "Rewrite the selected text, please.", ask: .init(kind: .rewrite, on: .selection)))
        // Nothing to work on, or the switch off: the words are typed.
        #expect(Self.answer("Make my last sentence shorter.", last: nil) == Typed(typed: "Make my last sentence shorter."))
        #expect(Self.answer("Rewrite the selected text.", askAI: false) == Typed(typed: "Rewrite the selected text."))
        #expect(TakeContext(line: "{}") == TakeContext(cleanUp: true, fixByVoice: true, askAI: false))
    }
}
