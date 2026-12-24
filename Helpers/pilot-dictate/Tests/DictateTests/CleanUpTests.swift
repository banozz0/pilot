@testable import Dictate
import Foundation
import Testing

/// The dictation rules on made-up sentences, never a recording (spec dictation-clean-up T1). Resources/sentences.json
/// holds them with every text that is right; what misses stays as said.
@Suite("Dictation: tidy-up")
struct CleanUpTests {
    struct Sentence: Decodable { let said: String; let want: [String]; let before: String? }

    static let sentences: [String: [Sentence]] = {
        let file = Saved.file("sentences", "json")
        let all = try! JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        return all.filter { !$0.key.hasPrefix("_") }.mapValues { try! JSONDecoder().decode([Sentence].self, from: JSONSerialization.data(withJSONObject: $0)) }
    }()

    static let numbers = Dictionary(uniqueKeysWithValues: "zero one two three four five six seven eight nine ten eleven twelve".pieces.enumerated().map { ($0.element, String($0.offset)) })

    /// The words, without case, punctuation or a number's spelling.
    static func words(_ text: String) -> [String] {
        Rx(#"[\w'][\w'.:/-]*"#).matches(in: text.replacingOccurrences(of: "’", with: "'")).compactMap {
            let word = $0.text.stripped([".", ":", "'", "-"]).lowercased()
            return word.isEmpty ? nil : numbers[word] ?? word
        }
    }

    static func answer(_ said: String, last: String? = nil) -> String {
        let answer = Typed(said: said, context: TakeContext(last: last))
        return answer.change ?? answer.typed
    }

    @Test("Each group scores as planned, and a miss stays as said", arguments: [
        ("written_by_planner_1", 19, 0), ("written_by_planner_2", 63, 0), ("unseen_1_then_tuned", 58, 0),
        ("unseen_2_then_tuned", 50, 1), ("unseen_3_final", 55, 0), ("commands_by_planner", 25, 0), ("commands_unseen", 33, 0),
    ])
    /// The one change too many, in unseen_2 and the prototype's too: "two apples, no wait, three apples, and some oat milk"
    /// is a line to write down there, and comes out with its three apples alone. The prototype has 56 in unseen_3: "Send the
    /// pr the pr link" stays as said here, as "Give the DJ the DJ table" must.
    func scores(_ group: String, right: Int, wrong: Int) throws {
        let all = try #require(Self.sentences[group])
        let misses = all.map { ($0, Self.answer($0.said, last: $0.before)) }
            .filter { sentence, got in !sentence.want.contains { Self.words($0) == Self.words(got) } }
        let changed = misses.filter { Self.words($0.0.said) != Self.words($0.1) }
        #expect(all.count - misses.count >= right, "\(misses.map { "\($0.0.said) → \($0.1)" }.joined(separator: "\n"))")
        #expect(changed.count <= wrong, "\(changed.map { "\($0.0.said) → \($0.1)" }.joined(separator: "\n"))")
    }

    @Test("Text exactly as typed", arguments: [
        ("To my bad for.", "4."),
        ("It was down to my bad for once.", "It was down to my bad for once."),
        ("Um, so the train leaves at 6.", "So the train leaves at 6."),
        ("The dress is $40, my bad, 45.", "The dress is $45."),
        ("Um.", "Um."),
        ("I like cats. Scratch that.", ""),
        ("Maybe he's late, sorry, I'm late.", "Maybe I'm late."),
        ("I need to, my bad, for chairs.", "I need 4 chairs."),
        ("I said I'd go to, my bad, for dinner at six.", "I said I'd go to, my bad, for dinner at six."),
    ])
    func exact(_ said: String, _ typed: String) { #expect(Self.answer(said) == typed) }

    /// The review's sentences and those like them.
    @Test("Ordinary English stays as said", arguments: [
        "He went to the ER.", "Draw the ER diagram.", "Give me the size in mm.", "The UM campus is far.", "Uh huh, that works.",
        "The code is 22 33 22 33.", "Dial one two one two.", "What it is is a mess.", "Log in in the morning.", "I told you you were right.",
        "I need this this week.", "The one you gave it to to fix is Anna.", "What I put it on on Monday is gone.", "He had had enough.",
        "It was very, very good.", "If you know you know.", "Again and again and again.",
        "I'll be there at 3. Sorry, 10 minutes late.", "I'll be there at 3, sorry, 10 minutes late.",
        "It is in stock at amazon.com.", "Shop at amazon.com for the rest.", "We shipped version 2 at example.com.",
        "You need to register at example.com.", "The support page is live at example.com.", "Send the link to the guide at example.com.",
        "It was a mad dash home.", "Supermarkets slash prices.", "They made a quick dash across the road.", "Add a dash of salt.",
        "Shops slash jobs again.", "Open parent directory.", "The open parents evening is on Monday.", "Close parent folder first.",
        "In German, er means he.", "Count the word um in it.", "Count how often I say uh in it.", "We drove past Umm Qasr.",
        "When I say Monday, I mean Monday morning.", "The units are cm, mm, and inches.", "What are you looking at at the moment?", "I'd help if I could, could you ask Anna?",
        "The code is B4 C7 B4 C7.", "The rhyme goes a b a b.", "I know, I know.", "She talked and so on and so on.",
        "The more you have the more you have to lose.", "You and I, I think, should go.", "So do we, we hope.",
        "I'll be there around 3, sorry, 10 minutes late.", "It starts about 3, sorry, 10 minutes later.",
        "I'll be there at 3. My bad, 10 minutes late.", "Meet at 3. Sorry, 4 people are late.",
        "Log in with GitHub at vercel.com.", "Sign up with Google at example.com.",
        "We sent you a code to use at amazon.com.", "I sent you the link to download at example.com.",
        "The copy is up at example.com.", "The message is online at example.com.", "Send the link to order at example.com.",
        "The email is broken at example.com.", "Our message board at example.com is new.", "We moved to version 2 at example.com.",
        "Companies slash 500 jobs.", "It was a quick dash home at 5 p.m.", "She made a quick dash home for the package.",
        "He called it a quick dash home.", "The route was a short dash north.", "The branch manager made a quick dash home.",
        "Open parent folder, then close parent folder.",
        "The Paris dash Berlin train is late.", "Ask Anna dash Maria knows.", "Don't allow dot inside tag name.",
        "You can make slash check strict.", "It works again and again and never fails.",
        "There's more info at example.com.", "You get free support at example.com.", "The error message shown at example.com is wrong.", "The address is listed at example.com.",
        "Email works at example.com again.", "Email delivery at example.com is slow.", "My email is safe at example.com.", "Log in as usual at example.com.", "Say hello at example.com.",
        "I got an A, a B and two Cs.", "We went with plan A, a cheaper option.", "Press left right left right to unlock it.", "New York, New York is a great song.",
        "When you open the file, the file name is shown.", "In the end the end user decides.", "Everything I know I know from her.", "I think I think too much.",
        "Retailers slash PS5 prices.", "Carriers slash 5G prices.", "Companies slash 1.25 million jobs.", "Cargo ships slash prices.", "Branch managers slash costs.",
        "Banks slash city branch budgets.", "We had to slash home prices.", "Results underscore growth potential.", "Cat dash dog fights are loud.", "The red dot app is neat.", "It runs on this Mac, no AI, English only.",
        "I'm busy Monday, sorry, Tuesday next week is fine.", "I'm away on Friday, sorry. Monday next week?",
        // Steps with a wait between them: "wait" alone corrects nothing, "no wait" does.
        "Close the app, wait, open the app.", "Click the button, wait, click the button again.", "Press Escape, wait, press Return.", "Run test 1, wait, run test 2.",
        // "Make that" as an order of its own, and "what I said", which is no "what I just said".
        "Create a settings page. Make that the default page.", "Add a button to the header. Make that button blue.",
        "Look at the title in the sidebar. Make that title bigger.", "Add a header, make that the main header.", "Set the count to 2. Make that one bigger.",
        "Create a settings page. Actually, make it the default page.", "Open the settings page, actually, make it the default page.",
        "Add a button. Sorry, make it a link button.", "Add a row for each user. Actually, make it a row for each team.",
        "Add a meeting on Monday. Make that Monday meeting an hour long.", "Open Ghostex. Make that Ghostex window bigger.",
        "Open Safari. Make that Chrome window bigger.", "Look at the first button. Make that second button blue.", "Send it to Anna. Actually, make it Maria's task.",
        "Click the first button. No, wait for the second button.", "I was late, no, sorry, I was sick.",
        "Sorry about yesterday. Please forget what I said.", "Please forget what I said.",
    ])
    func stays(_ said: String) { #expect(Self.answer(said) == said && Self.answer(said, last: "Meet at 3.") == said) }

    /// F and I, written without a look at the rules; G and H, by writers who read them and looked for what they would break.
    @Test("Ordinary sentences from other writers stay as said", arguments: ["F", "G", "H", "I"])
    func ordinary(_ set: String) throws {
        let all = try JSONSerialization.jsonObject(with: Data(contentsOf: Saved.file("ordinary", "json"))) as? [String: Any]
        for said in try #require(all?[set] as? [String]) { #expect(Self.answer(said) == said) }
    }

    /// They still lose or join a word. One that starts to hold fails here: move it to its set.
    @Test("Ordinary sentences that are known to change")
    func misses() throws {
        let all = try JSONSerialization.jsonObject(with: Data(contentsOf: Saved.file("ordinary", "json"))) as? [String: Any]
        for said in try #require(all?["known misses"] as? [String]) { withKnownIssue { #expect(Self.answer(said) == said) } }
    }

    @Test("What is a stumble or a slip still goes", arguments: [
        ("It is, um, is late.", "It is late."),
        ("Er, meet at 3.", "Meet at 3."),
        ("The the train is late.", "The train is late."),
        ("Meet at 3, uh, 3 pm.", "Meet at 3 pm."),
        ("The code is 22 33, uh, 22 33.", "The code is 22 33, 22 33."),
        ("Mm, I think so.", "I think so."),
        ("We need 12 chairs. Scratch that, 14.", "We need 14 chairs."),
        ("Invite 2 people there, no, 3, and tell Anna.", "Invite 3 people there, and tell Anna."),
        ("Marta at example.com is the email address to use.", "marta@example.com is the email address to use."),
        ("Set a timer for 5, sorry, 10 minutes.", "Set a timer for 10 minutes."),
        ("Meet at 3. My bad. 4 in the lobby.", "Meet at 4 in the lobby."),
        ("The branch is called fix slash login.", "The branch is called fix/login."),
        ("Email Laura at example.com and Peter at example.com.", "Email laura@example.com and peter@example.com."),
        ("It costs $40 now, sorry, 45.", "It costs $45 now."),
        ("Go to the, to the shop.", "Go to the shop."),
        ("I'll be there at 3. Sorry, 4.", "I'll be there at 4."),
        ("I'll be there at 3, sorry, 4 pm.", "I'll be there at 4 pm."),
        ("It takes 5 minutes, sorry, 10 minutes.", "It takes 10 minutes."),
        ("Meet at 3. Actually, make it 4.", "Meet at 4."), ("Meet at 9 am, make that 9 pm.", "Meet at 9 pm."),
        ("Put it on the left. Actually, make it on the right.", "Put it on the right."), ("Send it to Anna, no, sorry, Maria.", "Send it to Maria."),
    ])
    func goes(_ said: String, _ typed: String) { #expect(Self.answer(said) == typed) }

    @Test("A command on a last take with lines leaves the other lines", arguments: [
        ("Correct what I just said with buy bread.", "Buy milk\n\nBuy bread."),
        ("Change eggs to fifteen eggs in what I just said.", "Buy milk\n\nBuy fifteen eggs."),
    ])
    func lines(_ said: String, _ change: String) {
        #expect(Typed(said: said, context: TakeContext(last: "Buy milk\n\nBuy eggs.")).change == change)
    }

    /// T7, on sentences another agent wrote.
    @Test("New line and new paragraph, as sentences of their own")
    func newLines() throws {
        for sentence in try Saved.sets("newlines").values.joined() {
            #expect(sentence.want.contains(Self.answer(sentence.said)), "\(sentence.said)")
        }
        #expect(Typed(said: "Hi. New line. Bye.", context: TakeContext(cleanUp: false)).typed == "Hi. New line. Bye.")
    }

    @Test("Each switch turns off its own half")
    func switches() {
        func typed(_ said: String, last: String? = nil, cleanUp: Bool = true, fix: Bool = true) -> Typed {
            Typed(said: said, context: TakeContext(last: last, cleanUp: cleanUp, fixByVoice: fix))
        }
        // "Scratch that" as its own sentence is Fix by voice; with the new words after it, it is a correction.
        #expect(typed("Lunch is on us. I like cats. Scratch that. Meet at 3.", fix: false).typed == "Lunch is on us. I like cats. Scratch that. Meet at 3.")
        #expect(typed("Lunch is on us. I like cats. Scratch that. Meet at 3.", cleanUp: false).typed == "Lunch is on us. Meet at 3.")
        #expect(typed("Meet at 2, scratch that, 4.", fix: false).typed == "Meet at 4.")
        #expect(typed("Meet at 2, scratch that, 4.", cleanUp: false).typed == "Meet at 2, scratch that, 4.")
        #expect(typed("Scratch that.", last: "Meet at 3.") == Typed(typed: "Scratch that.", change: ""))
        #expect(typed("Scratch that.", last: "Meet at 3.", fix: false) == Typed(typed: "Scratch that."))
        #expect(typed("Scratch that.") == Typed(typed: "Scratch that."))
    }

    /// As DictationWords.replaced makes them (the same example in Tests/PilotCoreTests/DictationWordsTests.swift): whole words, any case, the longest first, one pass.
    @Test("Replacements come out as Pilot's own")
    func replacements() {
        let taught = [("ghost ex", "Ghostex"), ("Ghost", "Spirit"), ("pilot", "Pilot"), ("my cue", "my bad"), ("ghost", "never")].map { Replacement(heard: $0.0, written: $0.1) }
        #expect(Replacement.applied(taught, to: "GHOST  ex, ghostly ghost and pilot's co-pilot") == "Ghostex, ghostly Spirit and Pilot's co-Pilot")
        #expect(Typed(said: "Meet at 2, my cue, 4.", replacements: taught).typed == "Meet at 4.")
    }

    @Test("The line Pilot reads, and the one it sends")
    func lines() throws {
        #expect(Typed(typed: "a/b \"c\"", clipboard: [[0, 1]], ask: .init(kind: .rewrite, on: .take)).line
            == #"typed {"ask":{"kind":"rewrite","on":"take"},"clipboard":[[0,1]],"typed":"a/b \"c\""}"#)
        #expect(TakeContext(line: #"{"last":"Meet at 3.","cleanUp":false}"#) == TakeContext(last: "Meet at 3.", cleanUp: false))
        #expect(TakeContext(line: "cancel") == nil)
    }

    /// Under 5 ms as Pilot ships it (`swift test -c release -Xswiftc -enable-testing`); a debug build only shows it stays in order.
    @Test("A take of 400 words is quick")
    func speed() {
        let all = Self.sentences.values.joined().map(\.said).sorted().joined(separator: " ").pieces
        let take = all.prefix(400).joined(separator: " ")
        _ = Typed(said: take)
        let clock = ContinuousClock()
        let best = (0..<5).map { _ in clock.measure { _ = Typed(said: take) } }.min()!
        print("400 words in \(best)")
        #if DEBUG
        #expect(best < .milliseconds(40))
        #else
        #expect(best < .milliseconds(5))
        #endif
    }
}
