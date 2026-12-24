import Foundation

/// The tidy-up of a take (spec dictation-clean-up T1): ums, words said twice, and corrections ("2, my bad, 4"). Fixed
/// rules, never a model: words are only removed, but for the one swap ("to my bad for" is 4), and in doubt they stay as
/// said. The sentences it must get right are Tests/DictateTests/Resources/sentences.json.
enum CleanUp {
    /// `text`, whose ums and commands are gone already, without its repeats and corrections. Its capital and its last mark stay.
    static func tidied(_ text: String) -> String {
        let raw = text.pieces.joined(separator: " ")
        var out = correct(repeats(raw))
        if out.isEmpty { return text }
        if raw.startsUpper { out = out.capitalised }
        if let mark = raw.last, ".?!".contains(mark), !".?!".contains(out.last!) { out.append(mark) }
        return out
    }

    // MARK: Words and their kinds

    enum Kind: String { case number, day, month, colour, side, part, ordinal, code, name }

    static let numberWords = Set(Numbers.units + Numbers.tens + ["hundred", "thousand", "million", "half"])
    static let kinds: [String: Kind] = {
        let lists: [(Kind, String)] = [
            (.day, "monday tuesday wednesday thursday friday saturday sunday today tomorrow tonight yesterday"),
            (.month, "january february march april june july august september october november december"),
            (.colour, "red blue green yellow orange purple pink black white grey gray brown navy teal"),
            (.side, "left right top bottom up down"),
            (.part, "morning afternoon evening noon midnight"),
            (.ordinal, "first second third fourth fifth sixth seventh eighth ninth tenth"),
        ]
        return Dictionary(uniqueKeysWithValues: lists.flatMap { kind, words in words.pieces.map { ($0, kind) } })
    }()
    /// Words that show a new sentence has started, so what follows the cue is no replacement.
    static let verbs = wordSet("is are was were be been am isn't wasn't aren't weren't has have had hasn't haven't will won't would can can't could couldn't should must may might do does did don't didn't doesn't went came got said told made took gave found left lost broke forgot thought knew sent kept ran saw felt fell needs wants works means looks goes says gets keeps it's that's he's she's there's i'm we're they're you're i'll we'll i've we've i'd")
    static let pronouns = wordSet("i he she we they it you that there this what who when if because so but and")
    /// Small words.
    static let stutters = wordSet("i the a an to we and it is my in of can so but he she they you on for with at this if what your our was be are not just do i'm it's he's she's we're they're that's i'll we'll i've before from by when could would there")
    /// Those that never stand twice in good English, so a repeat is a stumble. No verb and no preposition is one: "what it is
    /// is", "log in in the morning", "looking at at the moment"; nor "you" ("I told you you were") or "my" ("my my").
    private static let stumbles = wordSet("i the a an we and but he she they your our i'm it's he's she's we're they're i'll we'll i've")
    /// Before these a pronoun can end its clause: "you and I, I think", "so do we, we hope".
    private static let endsOnPronoun = wordSet("and or than as but not nor only do does did am are is was were can could will would have has had should must")
    static let joiners = wordSet("and or but with of in on at to for from by some any buy get add need want make order send grab bring take have cook drink eat use open call book pick put see like")
    static let edgeMarks: Set<Character> = [".", ",", "?", "!", ";", ":", "\"", "“", "”", "(", ")", "…"]
    static let selves: Set<String> = ["i", "i'm", "i'll", "i've", "i'd"]

    /// A word without the marks at its ends, in lower case.
    static func bare(_ word: String) -> String {
        word.lowercased().stripped(edgeMarks).replacingOccurrences(of: "’", with: "'")
    }

    private static let figure = Rx(whole: #"[$€£]?\d[\d.,:]*(?:%|am|pm|k|px|gb|mb|kg|km|th|st|nd|rd)?"#)
    private static let codeLike = Rx(#"[a-z][A-Z]|_|\w\.\w|/"#)

    /// The kind of thing a word names; a capital is a name only away from the start of a sentence (`mid`).
    static func kind(_ word: String, mid: Bool) -> Kind? {
        let plain = bare(word)
        if plain.isEmpty { return nil }
        if numberWords.contains(plain) || figure.matches(plain) { return .number }
        if let kind = kinds[plain] { return kind }
        let raw = word.stripped(edgeMarks)
        if codeLike.matches(raw) { return .code }
        return mid && raw.startsUpper && !selves.contains(plain) ? .name : nil
    }

    /// A word, `bare`, that is a verb by the list or by its "-ed".
    static func isVerb(_ word: String) -> Bool { verbs.contains(word) || word.count > 4 && word.hasSuffix("ed") }

    static func hasVerb(_ words: [String]) -> Bool {
        words.indices.contains { i in
            let word = bare(words[i])
            if i == 0 { return verbs.contains(word) }
            return isVerb(word) && !(word == "am" && words[i - 1].startsDigit)
        }
    }

    // MARK: Ums

    /// With a capital only where a sentence starts ("the ER", "Umm Qasr"); "er" only after a pause, and "mm" only as a
    /// sentence's first word with a pause after it ("cm, mm, and inches"). The word itself stays: "the word um", "er means".
    private static let filler = #"(?<!\b(?:word|words|say|says|saying)\s)(?:u+m+|u+h+(?!\s+huh)|uhm+|erm+|hm+|mmm+|(?<=[.,?!;:…]\s)er|(?<=^|[.?!…]\s)(?:U+m+|U+h+(?!\s+huh)|Uhm+|Erm+|Hm+|Mmm+|Er|er|(?:Mm|mm)(?=[,.…])))(?!\s+means\b)"#
    /// Stands where an um was, until what is around it is settled.
    private static let gap = "\u{E000}"
    private static let ums = Rx(#"(?<!\S)"# + filler + #"(?:[,.…]+|\b)(?=\s|$)"#)
    private static let gapAtEnd = Rx(#"\s*,?\s*\#(gap)(?:\s*\#(gap))*\s*$"#)
    private static let gapInRepeat = Rx(#"(?i)\b((?:[\w']+ ){0,3}[\w']+),?\s*\#(gap)(?:\s*\#(gap))*\s*\1\b(?!['-])"#)
    private static let gapElsewhere = Rx(#",?\s*\#(gap)(?:\s*\#(gap))*\s*"#)

    /// The words without their ums; "Um, so the train" starts with So.
    static func fillers(_ text: String) -> String {
        var out = ums.replacing(in: text, with: gap)
        guard out.contains(gap) else { return out.stripped([" ", ","]) }
        out = gapAtEnd.replacing(in: out, with: "")
        out = gapInRepeat.replacing(in: out) { match in  // "before, uh, before"
            let said = match[1]!, words = said.pieces
            return words.count > 1 && isCode(words) ? said + (match.text.contains(",") ? ", " : " ") + said : said
        }
        out = gapElsewhere.replacing(in: out, with: " ").stripped([" ", ","])
        return text.trimmingCharacters(in: .whitespaces).startsUpper ? out.capitalised : out
    }

    // MARK: New lines

    private static let breaks = Rx("(?i)\(Rx.opening(".?!:…,"))(new ?(?:line|paragraph))(?:[.,?!:;](?=\\s|$)|$)\\s*")

    /// "New line" and "new paragraph" as sentences of their own (T7) as what they ask for; anywhere else they are words.
    static func broken(_ text: String) -> String {
        guard text.range(of: "new", options: .caseInsensitive) != nil else { return text }
        var out = "", last = 0, breaks = 0
        for match in Self.breaks.matches(in: text) {
            out += piece(match.source.substring(with: NSRange(location: last, length: match.start - last)), opens: breaks > 0)
            out += match[1]!.lowercased().hasSuffix("line") ? "\n" : "\n\n"
            last = match.end
            breaks += 1
        }
        return breaks == 0 ? text : out + piece((text as NSString).substring(from: last), opens: true)
    }

    /// What stands between two breaks: no spaces at its ends, and a capital after a break unless a code name opens it.
    private static let plainStart = Rx(#"\A[\p{L}'’]+[.,?!;:…]*(?=\s|\z)"#)
    private static func piece(_ text: String, opens: Bool) -> String {
        let text = text.trimmingCharacters(in: .whitespaces)
        return opens && plainStart.matches(text) ? text.capitalised : text
    }

    // MARK: Words said twice

    private static let twice = Rx(#"(?i)\b((?:[\w']+ ){0,3}[\w']+)(?<pause>,|\.\.\.|…| -|-)? \1\b(?!['-])"#)

    /// A number, a code name or letters: said twice they are no stumble ("22 33 22 33", "B4 C7 B4 C7", "a b a b").
    private static func isCode(_ words: [String]) -> Bool {
        words.contains { $0.contains(where: \.isNumber) || [.number, .code].contains(kind($0, mid: true)) } || words.allSatisfy { $0.count == 1 }
    }

    /// Whether a phrase said twice, `match`, is a stumble: he goes straight on after one, so what a mark or the end follows
    /// is meant ("I know, I know.", "and so on and so on."), and in good English too words stand twice ("When you open the
    /// file, the file name is shown").
    private static func isStumble(_ match: Rx.Match) -> Bool {
        let said = match[1]!.pieces, words = said.map(bare), first = words[0], pause = match["pause"]
        let before = match.wordBefore, after = match.wordAfter, opens = before.isEmpty || ".?!".contains(before.last!)
        guard !after.isEmpty, match.goesOn || words.count == 1 && bare(after) == first else { return false }  // "the, the, the"
        guard opens || match.text.hasSuffix(match[1]!) else { return false }  // "plan A, a cheaper one"
        let again = String(match.text.suffix(match[1]!.utf16.count)), starts = opens || clauses.contains(bare(before)) || ",;:".contains(before.last!)
        if words.count == 1 {
            if again.startsUpper, !selves.contains(first) { return false }  // "The The are playing"
            if ["a", "an", "the", "says", "said", "word", "words", "typed"].contains(bare(before)) { return false }  // "typed the the"
            // "World War I, I think", "better than I I think"
            if pause == nil { return stumbles.contains(first) && (starts || !endsOnPronoun.contains(bare(before)) && !before.hasSuffix("n't") && !(first == "i" && before.startsUpper)) }
            if pause == " -" { return false }  // "I can do it - it only takes a minute"
            return first == "i" ? starts : first == "the" || pause != "," && unended.contains(first)
        }
        if isCode(said) || Set(words).count == 1 { return false }  // "very very very very"
        if unended.contains(said.last!) { return true }  // "to the, to the": nothing ends on one
        // "We need to, we need to", "I think, I think we should", "Can we, can we": he starts his clause again.
        // Never "if you have to, you have to", nor "give the dog the dog food".
        guard pause != nil, starts, !conditions.contains(bare(before)), !words.contains(where: { $0.hasSuffix("n't") || $0 == "not" }) else { return false }
        return words.last == "to" || restarts.contains(words.joined(separator: " ")) && bare(after) != "not"
    }
    private static let conditions = wordSet("if when that because")
    private static let unended = wordSet("the a an your our their")
    private static let restarts = Set(["i think", "i guess", "i believe"] + ["can", "could"].flatMap { can in ["i", "we", "you", "he", "she", "they"].map { can + " " + $0 } })
    private static let clauses = wordSet("so but well because that if when then maybe yeah")

    static func repeats(_ text: String) -> String {
        var out = text
        for _ in 0..<3 {
            let next = twice.replacing(in: out) { isStumble($0) ? $0[1]! : $0.text }
            if next == out { break }
            out = next
        }
        return out
    }

    // MARK: Corrections

    /// "Wait" alone is no cue: "Close the app, wait, open the app" is two steps.
    private static let cue = Rx(#"(?i)(?<pre>[,.;:?!…]|\s[-–—])?\s+(?<cue>(?:oh,?\s+|ah,?\s+)?(?:no,?\s+|sorry,?\s+|wait,?\s+|oops,?\s+)*"#
        + #"(?:my bad|no,?\s+wait|wait,?\s+no|scratch that|make that|or rather|i mean|i meant|oops|correction|actually|sorry|no)"#
        + #"(?:,?\s+(?:sorry|i mean|i meant|make it|make that))*)(?<post>[,.:;…]|\s[-–—])?\s+(?=\S)"#)
    private static let apology = wordSet("for about if that on there again i it")
    private static let leadIns = wordSet("and but so because was is it's that's were be my the a since")
    /// Cues that are also plain words, "oh" before them or not: they need a pause before them.
    private static let weak: Set<String> = ["no", "actually", "sorry", "i mean", "oops", "correction"]
    private static let gaps = Rx(#"[,\s]+"#)

    static func correct(_ text: String) -> String {
        var text = text, at = 0
        for _ in 0..<12 {
            guard let found = cue.first(in: text, from: at) else { return text }
            at = found.range("cue").upperBound
            var cue = gaps.replacing(in: found["cue"]!.lowercased(), with: " ")
            if cue.hasPrefix("oh ") || cue.hasPrefix("ah ") { cue.removeFirst(3) }
            if Set(cue.pieces) == ["no"] { cue = "no" }  // "no no no"
            let pre = found["pre"], post = found["post"], ended = pre.map { ".?!".contains($0) } ?? false
            // Without a pause before it a weak cue is part of the sentence, and a strong one needs like for like.
            if weak.contains(cue), pre == nil || ended && ["no", "actually", "correction"].contains(cue) { continue }
            // "There's no wait on the phone", "Can you make that a ticket?", "the song I meant the other day".
            if pre == nil, post == nil, ["no wait", "wait no", "make that", "i meant"].contains(cue),
               kind(found.wordAfter, mid: true) == nil || cue == "make that" && Symbols.plain.contains(bare(found.wordBefore)) { continue }
            // The clause the cue is in, and what stands before it.
            let before = found.before, cut = before.lastSentence
            let head = String(before[..<cut]), left = String(before[cut...]).pieces
            // The words the rules look at; the rest of the take stays one piece.
            let right = found.after.split(maxSplits: 12, whereSeparator: \.isWhitespace).map(String.init), clause = head.utf16.count
            guard let last = left.last, let next = right.first else { continue }
            // "Scratch that." as a sentence of its own is a command (SpokenCommands), never a correction.
            if cue.hasSuffix("scratch that"), ended, post == "." { continue }
            // Whisper's own mishearing of "two, my bad, four": the one swap, when it is the whole sentence, or with a pause on
            // both sides of the cue where a count belongs ("I need to, my bad, for chairs", never "down to my bad for once").
            if cue.hasSuffix("my bad"), ["to", "too"].contains(bare(last)), bare(next) == "for",
               left.count == 1 && (right.count == 1 || ".?!".contains(next.last!))
                || pre != nil && post != nil && left.count > 1 && joiners.contains(bare(left[left.count - 2])) && right.count > 1 && isPlural(bare(right[1])) {
                text = join(head, left.dropLast(), ["4" + String(next.dropFirst(3))] + right.dropFirst()); at = clause
                continue
            }
            if cue.hasSuffix("my bad"), post == nil, apology.contains(bare(next)) { continue }
            if leadIns.contains(bare(last)), !",;".contains(last.last!) { continue }
            // "Click the first button. No, wait for the second one."
            if ended, post == nil, cue.hasSuffix("wait"), ["for", "until", "till"].contains(bare(next)) { continue }
            // "When I say Monday, I mean Monday morning."
            if cue == "i mean", left.suffix(6).contains(where: { ["say", "says", "said"].contains(bare($0)) }) { continue }
            // "my bad, not pears, plums"
            if bare(next) == "not", right.count > 2, bare(right[1]) == bare(last), right[1].hasSuffix(",") {
                text = join(head, left.dropLast(), Array(right.dropFirst(2))); at = clause
                continue
            }
            let gone = replaced(left, right, cue: cue, ended: ended)
            if gone == 0 || post == nil && ["no", "sorry"].contains(cue) && kind(next, mid: true) == nil { continue }
            if post == nil, cue == "no", let kind = kind(next, mid: true), [.name, .code].contains(kind) { continue }  // "on a Mac, no AI"
            let old = Array(left.suffix(gone))
            if cue.hasSuffix("make that") || cue.hasSuffix("make it"), !isLike(old, phrase(right)) { continue }
            // "I was late, my bad, I was stuck in traffic": from his surest cues only a whole clause has to prove itself.
            if loose.contains(cue) || slips.matches(cue) && old.count > 1 && pronouns.contains(bare(old[0])), !isFix(old, phrase(right), after: Array(left.dropLast(gone))) { continue }
            var new = counted(old, right)
            new[0] = signed(old[0], new[0])
            text = join(head, left.dropLast(gone), new); at = clause
        }
        return text
    }

    /// The words after the cue up to the next mark, at most eight.
    private static func phrase(_ right: [String]) -> [String] {
        Array(right.prefix(right.prefix(8).firstIndex { ",.?!;:".contains($0.last!) }.map { $0 + 1 } ?? 8))
    }

    /// Cues he also says when he corrects nothing: "I was late, sorry, I was stuck in traffic."
    private static let loose = weak.union(["i meant"]).subtracting(["correction", "oops"])
    /// "My bad", "oops", and two loose cues in a row: "no, sorry", "sorry, I mean".
    private static let slips = Rx(whole: #"(?:(?:no|sorry|actually|oops|i mean|i meant|my bad)(?: |$))+"#)
    private static let negations = wordSet("not never no nobody nothing neither nor cannot")
    /// What can follow a day or a name that takes another's place; anything else says something new: "Monday too", "Anna here".
    private static let goingOn = wordSet("and or at in on for to with of please instead then if because so morning afternoon evening night noon am pm")
    private static let stronger = wordSet("really very so super quite pretty extremely absolutely totally incredibly way truly seriously")
    private static let another = wordSet("more quick other last thing things question questions"), clockTime = wordSet("at around by until till about")

    /// "Make that" and "make it" are orders of their own too ("Create a settings page. Make that the default page."), so they
    /// only put a number, day, name or the like where another of its kind stood. "Make that one bigger" and "Make that Monday
    /// meeting an hour long" point at a thing.
    private static func isLike(_ old: [String], _ new: [String]) -> Bool {
        if old.count == 1, new.count > 1, new[0].lowercased() == "one" { return false }
        func same(_ a: String, _ b: String) -> Bool {
            [a, b].map(bare).allSatisfy(["am", "pm"].contains) || kind(b, mid: true).map { $0 == kind(a, mid: true) } ?? false
        }
        let differ = zip(old, new).filter { bare($0) != bare($1) }
        guard let changed = differ.first else { return false }
        // "Open Safari. Make that Chrome window bigger": more is said about the new one, so it is no swap.
        if let kind = kind(changed.1, mid: true), kind != .number,
           let next = new.dropFirst(old.count).first(where: { self.kind($0, mid: true) != kind }), !goingOn.contains(bare(next)) { return false }
        return bare(old[0]) != bare(new[0]) && same(old[0], new[0]) || differ.allSatisfy(same)
    }

    /// Whether `new` really takes the place of `old`, which stands after `rest`: for a cue that may be plain words, both must
    /// be built alike, word for word but for what he corrects.
    private static func isFix(_ old: [String], _ new: [String], after rest: [String]) -> Bool {
        let a = old.map(bare), b = new.map(bare), clause = rest[((rest.lastIndex { ",;".contains($0.last!) } ?? -1) + 1)...].map(bare)
        // "It's not a bug, no, a feature", "I don't mean Monday, I mean Tuesday": the new words go with the old.
        if clause.contains(where: { negations.contains($0) || $0.hasSuffix("n't") }) || b.contains(where: ["too", "also", "either", "maybe"].contains) { return false }
        // "It's expensive, I mean, really expensive": said again, only stronger.
        if stronger.contains(b[0]), a[0] != b[0] { return false }
        let differ = zip(old, new).filter { bare($0) != bare($1) }
        // "Node 22 … Node 24", and "greyed out, or maybe hidden, no, greyed out".
        if a.count > 1, b.count > 1, differ.allSatisfy({ self.kind($0, mid: true) != nil && self.kind($0, mid: true) == self.kind($1, mid: true) }) {
            return a.count <= b.count || differ.isEmpty
        }
        guard let kind = kind(new[0], mid: true), old.contains(where: { self.kind($0, mid: true) == kind }) else {
            // "The blue shirt, sorry, the red shirt"; but "I was late, sorry, I was sick".
            if b.count >= a.count, a.last == b[a.count - 1] { return differ.count == 1 || b.count == a.count }
            return a.count == b.count && !hasVerb(old) && !pronouns.contains(a[0])
        }
        let next = new.dropFirst().drop { self.kind($0, mid: true) == kind }.map(bare)
        switch kind {
        case .name, .day, .month, .part: return next.first.map(goingOn.contains) ?? true
        case .ordinal: return !(next.first.map { pronouns.contains($0) || $0 == "let" || $0 == "of" } ?? false)
        case .side: return !(next.first.map { ["here", "now", "there", "away", "after", "before", "back"].contains($0) } ?? false)
        case .number:
            // "At 7, actually, one more thing", "at 3, sorry, 4 people are late".
            if next.prefix(2).contains(where: another.contains) { return false }
            guard let unit = next.first, clockTime.contains(clause.last ?? "") else { return true }
            return goingOn.contains(unit) || ["a.m", "p.m", "o'clock"].contains(unit)
        default: return true
        }
    }

    private static func isPlural(_ word: String) -> Bool { word.hasSuffix("s") && !Symbols.plain.contains(word) }

    /// How many words at the end of `left` the start of `right` replaces; 0 for none.
    private static func replaced(_ left: [String], _ right: [String], cue: String, ended: Bool) -> Int {
        let phrase = phrase(right)
        // Asked only of the last few words: a take without a full stop is one long clause.
        func old(_ i: Int) -> Kind? { kind(left[i], mid: i != 0) }
        func low(_ i: Int) -> String { bare(left[i]) }
        var new = phrase.map { kind($0, mid: true) }
        // After a full stop the recogniser writes a capital, which proves no name.
        let count = left.count, first = bare(right[0])
        if ended, new[0] == .name, old(count - 1) != .name { new[0] = nil }

        func fits(_ n: Int) -> Bool {
            let gone = Array(left.suffix(n))
            if gone.dropLast().contains(where: { ".?!".contains($0.last!) }) { return false }
            // A number, day or name goes only when another of its kind takes its place.
            if (count - n..<count).contains(where: { i in old(i).map { !new.contains($0) } ?? false }) { return false }
            let starts = hasVerb(phrase), goes = hasVerb(gone)
            if n < count, starts, !goes { return false }
            // One clause for another only when both start alike, or he says to drop it.
            if starts, goes, !cue.hasSuffix("scratch that"), !cue.hasSuffix("make that"),
               gone.count < 2 || bare(gone[1]) != (phrase.count > 1 ? bare(phrase[1]) : "") { return false }
            return true
        }

        var candidates: [Int] = []
        // 1. The same kind of thing on both sides: "2 … 4", "Monday … Tuesday", "Anna … Maria".
        if let kind = new[0], !(kind == .number && isAnotherThing(left, phrase, ended: ended && weak.contains(cue))) {
            if old(count - 1) == kind {
                var n = 1
                if kind == .number { n = count - numberStart(left, endingAt: count - 1) }
                if kind == .name {
                    let names = new.prefix { $0 == .name }.count
                    while n < count, n < names, old(count - n - 1) == .name, !",.".contains(left[count - n - 1].last!) { n += 1 }
                }
                candidates.append(n)
            } else if kind == .number,  // "10 copies … 12", "ten minutes … fifteen minutes"
                      let i = stride(from: count - 1, to: max(-1, count - 4), by: -1).first(where: { old($0) == .number }) {
                let tail = (i + 1..<count).map(low), rest = phrase.filter { Self.kind($0, mid: true) != .number }.map(bare)
                if rest.isEmpty || rest.starts(with: tail) { candidates.append(count - numberStart(left, endingAt: i)) }
            }
        }
        // 2. The words after start again on a word already said: "to the left … to the right".
        if phrase.count >= 2 {
            func article(_ word: String) -> String { word == "an" ? "a" : word }
            let again = stride(from: count - 1, to: max(-1, count - 8), by: -1).first { i in
                article(low(i)) == article(first) && count - i >= 2 && (!pronouns.contains(first) || low(i + 1) == bare(phrase[1]))
            }
            if let again { candidates.append(count - again) }
        }
        // 3. Both end on the same word: "oat milk … almond milk".
        let last = low(count - 1)
        if !last.isEmpty, !pronouns.contains(last), !stutters.contains(last), !pronouns.contains(first),
           let at = (1..<min(4, phrase.count)).first(where: { bare(phrase[$0]) == last && $0 + 1 <= count }) {
            var n = 1
            while n <= at, !",.;".contains(left[count - n - 1].last!), !joiners.contains(low(count - n - 1)) { n += 1 }
            candidates.append(n)
        }
        return candidates.first(where: fits) ?? 0
    }

    private static let durations = wordSet("second seconds minute minutes min mins hour hours day days week weeks month months year years")
    private static let howLong = wordSet("for takes take took in within wait waited another every last next spend spent lasts lasted")
    private static let timers = wordSet("timer countdown timeout delay limit")
    private static let relative = wordSet("late early later earlier ago before after")
    /// "I'll be there around 3, sorry, 10 minutes late": the number after the cue counts something else than the bare one
    /// before it. A length of time takes a bare number's place only where one belongs ("a timer for 5, sorry, 10 minutes"),
    /// and after a full stop (`ended`) a number only when it is all he says, or a time of day.
    private static func isAnotherThing(_ left: [String], _ phrase: [String], ended: Bool) -> Bool {
        let words = phrase.map(bare)
        if words.contains(where: durations.contains), words.contains(where: relative.contains) { return true }
        guard kind(left.last!, mid: true) == .number, let unit = zip(phrase, words).first(where: { kind($0.0, mid: true) != .number })?.1 else { return false }
        if ["am", "pm", "a.m", "p.m", "o'clock"].contains(unit) { return false }
        let start = numberStart(left, endingAt: left.count - 1)
        return ended || durations.contains(unit) && !(start > 0 && howLong.contains(bare(left[start - 1]))) && !left.map(bare).contains(where: timers.contains)
    }

    /// Where the number that ends at `end` starts: "twenty five" is one.
    private static func numberStart(_ words: [String], endingAt end: Int) -> Int {
        var start = end
        while start > 0, kind(words[start - 1], mid: true) == .number, !",.;".contains(words[start - 1].last!) { start -= 1 }
        return start
    }

    /// "We need 12 chairs. Scratch that, 14." keeps its chairs: the new words, with what the old number (`gone`) counted when
    /// they are a number and nothing else.
    private static func counted(_ gone: [String], _ new: [String]) -> [String] {
        let stop = new.firstIndex { ",.?!;:".contains($0.last!) } ?? new.count - 1
        guard new[...stop].allSatisfy({ kind($0, mid: true) == .number }), let from = gone.firstIndex(where: { kind($0, mid: true) != .number }), from > 0 else { return new }
        let figure = new[stop].strippedEnd(edgeMarks), mark = new[stop].dropFirst(figure.count)
        var unit = Array(gone[from...])
        unit[unit.count - 1] = unit.last!.strippedEnd(edgeMarks) + mark
        return new[..<stop] + [figure] + unit + new[(stop + 1)...]
    }

    private static let signedNumber = Rx(whole: #"([$€£]?)\d[\d.,]*(%?)[.,?!;:]*"#), plainNumber = Rx(whole: #"(\d[\d.,]*?)([.,?!;:]*)"#)

    /// A bare number in the place of "€40" or "10%" keeps the sign.
    static func signed(_ old: String, _ new: String) -> String {
        guard let a = signedNumber.first(in: old), let b = plainNumber.first(in: new) else { return new }
        return a[1]! + b[1]! + a[2]! + b[2]!
    }

    private static let movesDown = stutters.subtracting(selves)

    private static func join(_ head: String, _ left: some Collection<String>, _ right: [String]) -> String {
        var right = right
        if left.isEmpty { right[0] = right[0].capitalised }
        else if right[0].startsUpper, movesDown.contains(bare(right[0])) { right[0] = right[0].lowercased() }
        let head = head.trimmingCharacters(in: .whitespacesAndNewlines)
        return ((head.isEmpty ? [] : [head]) + left + right).joined(separator: " ")
    }
}
