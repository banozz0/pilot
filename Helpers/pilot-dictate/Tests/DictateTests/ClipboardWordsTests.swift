@testable import Dictate
import Foundation
import Testing

/// Where "my clipboard" stands for what was copied, on made-up sentences (spec dictation-clean-up T11), compared
/// character for character. Resources/clipboard.json holds sets other agents wrote; [CLIP] is the place.
@Suite("Dictation: my clipboard")
struct ClipboardWordsTests {
    static func filled(_ said: String) -> String {
        let answer = Typed(said: said), text = NSMutableString(string: answer.typed)
        for place in (answer.clipboard ?? []).reversed() { text.replaceCharacters(in: NSRange(location: place[0], length: place[1]), with: "[CLIP]") }
        return text as String
    }

    @Test("The place is found, and talk about the clipboard stays", arguments: [("A", 1), ("B", 0), ("C", 0), ("D", 0), ("E", 1)])
    func sentences(_ set: String, missed: Int) throws {
        let all = try #require(try Saved.sets("clipboard")[set])
        let wrong = all.filter { !$0.want.contains(Self.filled($0.said)) }
        #expect(wrong.count <= missed, "\(wrong.map { "\($0.said) → \(Self.filled($0.said))" }.joined(separator: "\n"))")
        #expect(wrong.allSatisfy { $0.kind == "insert" && Typed(said: $0.said).clipboard == nil }, "a miss stays as said")
    }

    @Test("The words stay in place, counted in UTF-16, and only with Clean up what I say on")
    func places() {
        let said = "Um, 👋 the error says my clipboard. New line. Translate the text on my clipboard into German."
        let answer = Typed(said: said)
        #expect(answer.typed == "👋 the error says my clipboard.\nTranslate the text on my clipboard into German.")
        #expect(answer.clipboard?.map { (answer.typed as NSString).substring(with: NSRange(location: $0[0], length: $0[1])) } == ["my clipboard", "on my clipboard"])
        #expect(Typed(said: said, context: TakeContext(cleanUp: false)).clipboard == nil)
    }
}
