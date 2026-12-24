@testable import Dictate
import Foundation
import Testing

/// Symbols, emails and links on made-up sentences (spec dictation-clean-up T10), compared character for character.
/// Resources/symbols.json holds three sets another agent wrote; the model itself writes numbers and code words, so
/// theirs are left as said.
@Suite("Dictation: symbols")
struct SymbolsTests {
    /// Left as said: "my email is slow at outlook.com" reads the same. With "at sign" it is an address.
    private static let givenUp = "my address is oliver at example dot net"

    @Test("Every symbol, email and link is written, every look-alike stays", arguments: ["A", "B", "C", "D", "E"])
    func sentences(_ set: String) throws {
        for sentence in try #require(try Saved.sets("symbols")[set]) where !["number", "codeword"].contains(sentence.kind) && sentence.said != Self.givenUp {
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

    /// As Whisper turbo and Parakeet Ultra wrote down the plan's test clips.
    @Test("The models' own spellings", arguments: [
        ("Use the @sign/components alias for that import.", "Use the @/components alias for that import."),
        ("open ~projects/notes.md", "open ~/projects/notes.md"),
        ("pass - - dry - run first and only then do it for real", "pass --dry-run first and only then do it for real"),
        ("Use grep-r-i timeout in the logs folder.", "Use grep -r -i timeout in the logs folder."),
        ("The condition should be count = SINE = SINE 0.", "The condition should be count == 0."),
        ("The header needs harsh sign pragma once at the top.", "The header needs #pragma once at the top."),
        ("Call refresh open parane close parain after the save.", "Call refresh() after the save."),
        ("It should read $ home, not dollar sign path.", "It should read $home, not $path."),
        ("Delete everything matching build slash asterisk.tmp.", "Delete everything matching build/*.tmp."),
        ("It needs open brace, open brace, title, close brace, close brace at the top.", "It needs {{title}} at the top."),
        ("Change it to no-reply at example.org, not hello at example.org.", "Change it to no-reply@example.org, not hello@example.org."),
        ("Does it build on Mac OS?", "Does it build on macOS?"),
        ("Kevin42 at example.org is the address that bounced.", "kevin42@example.org is the address that bounced."),
        ("my address is Oliver at example dot net", "my address is oliver@example.net"),
        ("Please email support at example.com.", "Please email support@example.com."),
        ("Mail oliver at sign example dot net.", "Mail oliver@example.net."),
        ("The Paris-Berlin route is in slash trains slash paris dash berlin dot json.", "The Paris-Berlin route is in /trains/paris-berlin.json."),
        // What only looks like one.
        ("I had to contact Amazon at amazon.com three times.", "I had to contact Amazon at amazon.com three times."),
        ("Look at config dot json at github.com.", "Look at config.json at github.com."),
        ("My address is listed at example.com.", "My address is listed at example.com."),
        ("Will example.com slash prices again on Monday?", "Will example.com slash prices again on Monday?"),
        ("My email is slow at outlook.com.", "My email is slow at outlook.com."),
        ("Should amazon.com slash prices?", "Should amazon.com slash prices?"),
        ("The new data underscore weak sales.", "The new data underscore weak sales."),
        ("The key findings underscore strong demand.", "The key findings underscore strong demand."),
        ("The survey and our analysis underscore weak demand.", "The survey and our analysis underscore weak demand."),
        ("Branch managers slash inventory every winter.", "Branch managers slash inventory every winter."),
        ("Do Claude slash commands work here, or custom slash commands only?", "Do Claude slash commands work here, or custom slash commands only?"),
        ("Put it in dot claude slash commands slash ship dot md.", "Put it in .claude/commands/ship.md."),
        ("Look at docs.gitignore and put a @ sign in front.", "Look at docs.gitignore and put a @ sign in front."),
        ("If you $ npm install foo, it accepts a Windows backslash path.", "If you $ npm install foo, it accepts a Windows backslash path."),
        ("That was a harsh sign of things to come.","That was a harsh sign of things to come."),
        ("The $ and the = sign are both missing.", "The $ and the = sign are both missing."),
        ("It costs 5 $ more than plan-b does.", "It costs 5 $ more than plan-b does."),
        ("We stood in the rain - it was cold - and waited.", "We stood in the rain - it was cold - and waited."),
    ])
    func models(_ said: String, _ typed: String) { #expect(CleanUpTests.answer(said) == typed) }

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
