import Foundation

/// The tidy-up of a take (spec dictation-clean-up T1): ums, words said twice, and corrections ("2, my bad, 4"). Fixed
/// rules, never a model: words are only removed, but for the one swap ("to my bad for" is 4), and in doubt they stay as
/// said. The sentences it must get right are Tests/DictateTests/Resources/sentences.json.
enum CleanUp {
    /// `text`, its ums and commands dealt with, without its repeats and corrections. Its capital and its last mark stay.
    static func tidied(_ text: String) -> String {
        let raw = text.pieces.joined(separator: " ")
        var out = correct(repeats(fillers(raw)))
        if out.isEmpty { return text }
        if raw.startsUpper { out = out.capitalised }
        if let mark = raw.last, ".?!".contains(mark), !".?!".contains(out.last!) { out.append(mark) }
        return out
    }

    // MARK: Words and their kinds

    enum Kind: String { case number, day, month, colour, side, part, ordinal, code, name }

    static let numberWords = wordSet("zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty thirty forty fifty sixty seventy eighty ninety hundred thousand million half")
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
    /// Words that mean something said twice: "very very", "bye bye".
    static let keptTwice = wordSet("very really so no yes bye had that much many more ha blah knock again please never far long")
    /// Small words a repeat of which is a stumble.
    static let stutters = wordSet("i the a an to we and it is my in of can so but he she they you on for with at this if what your our was be are not just do i'm it's he's she's we're they're that's i'll we'll i've before from by when could would there")
    /// A comma between two of these can end one clause and start the next: "I will fix it, it is late".
    static let clauseEnds = wordSet("it you this that on in with for is are do was be to")
    static let joiners = wordSet("and or but with of in on at to for from by some any buy get add need want make order send grab bring take have cook drink eat use open call book pick put see like")
    static let edgeMarks: Set<Character> = [".", ",", "?", "!", ";", ":", "\"", "(", ")", "…"]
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

    static func hasVerb(_ words: [String]) -> Bool {
        words.indices.contains { i in
            let word = bare(words[i])
            if verbs.contains(word) { return !(word == "am" && i > 0 && words[i - 1].startsDigit) }
            return i > 0 && word.count > 4 && word.hasSuffix("ed")
        }
    }

    // MARK: Ums

    private static let filler = #"(?:u+m+|u+h+|uhm+|erm+|er|hm+|mmm+|(?<!\d )(?<!millimetres )mm)"#
    /// Stands where an um was, until what is around it is settled.
    private static let gap = "\u{E000}"
    private static let ums = Rx(#"(?i)(?:(?<=^)|(?<=\s))"# + filler + #"(?:[,.…]+|\b)(?=\s|$)"#)
    private static let gapAtEnd = Rx(#"\s*,?\s*\#(gap)(?:\s*\#(gap))*\s*$"#)
    private static let gapInRepeat = Rx(#"(?i)\b((?:[\w']+ ){0,3}[\w']+),?\s*\#(gap)(?:\s*\#(gap))*\s*\1\b(?!['-])"#)
    private static let gapElsewhere = Rx(#",?\s*\#(gap)(?:\s*\#(gap))*\s*"#)

    /// The words without their ums; "Um, so the train" starts with So.
    static func fillers(_ text: String) -> String {
        var out = ums.replacing(in: text, with: gap)
        guard out.contains(gap) else { return out.stripped([" ", ","]) }
        out = gapAtEnd.replacing(in: out, with: "")
        out = gapInRepeat.replacing(in: out) { $0[1]! }  // "before, uh, before"
        out = gapElsewhere.replacing(in: out, with: " ").stripped([" ", ","])
        return text.trimmingCharacters(in: .whitespaces).startsUpper ? out.capitalised : out
    }

    // MARK: New lines

    private static let breaks = Rx(#"(?i)(?:(?<=^)|(?<=[.?!:…,]\s)|(?<=\n))(?<new>new ?(?:line|paragraph))(?:(?<mark>[.,?!:;])(?=\s|$)|$)\s*"#)

    /// "New line" and "new paragraph" as sentences of their own (T7) as what they ask for; anywhere else they are words.
    static func broken(_ text: String) -> String {
        guard text.range(of: "new", options: .caseInsensitive) != nil else { return text }
        var out = "", last = 0, breaks = 0
        for match in Self.breaks.matches(in: text) {
            out += piece(match.source.substring(with: NSRange(location: last, length: match.start - last)), opens: breaks > 0)
            out += match["new"]!.lowercased().hasSuffix("line") ? "\n" : "\n\n"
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

    private static let twice = Rx(#"(?i)\b((?:[\w']+ ){0,3}[\w']+)(?:,|\.\.\.|…| -|-)? \1\b(?!['-])"#)

    static func repeats(_ text: String) -> String {
        var out = text
        for _ in 0..<3 {
            let next = twice.replacing(in: out) { match in
                let words = match[1]!.pieces.map(bare)
                if words.last == "line" || words.last == "paragraph" { return match.text }  // "New line, new line"
                if words.count == 1, keptTwice.contains(words[0]) || !stutters.contains(words[0])
                    || clauseEnds.contains(words[0]) && match.text.contains(",") { return match.text }
                return match[1]!
            }
            if next == out { break }
            out = next
        }
        return out
    }

    // MARK: Corrections

    private static let cue = Rx(#"(?i)(?<pre>[,.;:?!…]|\s[-–—])?\s+(?<cue>(?:oh,?\s+|ah,?\s+)?(?:no,?\s+|sorry,?\s+|wait,?\s+|oops,?\s+)*"#
        + #"(?:my bad|no,?\s+wait|wait,?\s+no|scratch that|make that|or rather|i mean|i meant|oops|correction|actually|sorry|wait|no)"#
        + #"(?:,?\s+(?:sorry|i mean|i meant|make it|make that))*)(?<post>[,.:;…]|\s[-–—])?\s+(?=\S)"#)
    private static let apology = wordSet("for about if that on there again i it")
    private static let leadIns = wordSet("and but so because was is it's that's were be my the a since")
    private static let nothing = wordSet("the a an my your his her our their this that it me you him us them not being i we what")
    /// Cues that are also plain words: they need a pause before them.
    private static let weak: Set<String> = ["no", "actually", "sorry", "wait", "i mean", "oops", "correction"]
    private static let gaps = Rx(#"[,\s]+"#)

    static func correct(_ text: String) -> String {
        var text = text, at = 0
        for _ in 0..<12 {
            guard let found = cue.first(in: text, from: at) else { return text }
            at = found.start + 1
            let cue = gaps.replacing(in: found["cue"]!.lowercased(), with: " ").trimmingCharacters(in: .whitespaces)
            let pre = found["pre"], post = found["post"], before = found.before
            // The clause the cue is in, and what stands before it.
            let cut = [". ", "? ", "! ", "\n"].compactMap { before.range(of: $0, options: .backwards)?.lowerBound }.max()
            let head = cut.map { String(before[...$0]) } ?? ""
            let left = (cut.map { String(before[before.index(after: $0)...]) } ?? before).pieces
            let right = found.after.pieces
            guard let last = left.last, let next = right.first else { continue }
            let ended = pre.map { ".?!".contains($0) } ?? false
            // "Scratch that." as a sentence of its own is a command (SpokenCommands), never a correction.
            if cue.hasSuffix("scratch that"), ended, post == "." { continue }
            // Whisper's own mishearing of "two, my bad, four": the one swap, when it is the whole sentence or a pause stands
            // on both sides of the cue ("I need to, my bad, for chairs", never "down to my bad for once").
            if cue.hasSuffix("my bad"), ["to", "too"].contains(bare(last)), bare(next) == "for",
               left.count == 1 && (right.count == 1 || ".?!".contains(next.last!))
                || pre != nil && post != nil && right.count > 1 && !nothing.contains(bare(right[1])) && !bare(right[1]).hasSuffix("ing") {
                text = join(head, left.dropLast(), ["4" + String(next.dropFirst(3))] + right.dropFirst()); at = 0
                continue
            }
            if cue.hasSuffix("my bad"), post == nil, apology.contains(bare(next)) { continue }
            if leadIns.contains(bare(last)), !",;".contains(last.last!) { continue }
            let isWeak = weak.contains(cue)
            if isWeak, ended, ["no", "actually", "wait", "correction"].contains(cue) { continue }
            // Without a pause before it a weak cue is part of the sentence, and a strong one needs like for like.
            if isWeak, pre == nil { continue }
            // "my bad, not pears, plums"
            if bare(next) == "not", right.count > 2, bare(right[1]) == bare(last), right[1].hasSuffix(",") {
                text = join(head, left.dropLast(), Array(right.dropFirst(2))); at = 0
                continue
            }
            let gone = replaced(left, right, cue: cue, ended: ended)
            if gone == 0 || isWeak && post == nil && ["no", "sorry", "wait"].contains(cue) && kind(next, mid: true) == nil { continue }
            var new = right
            if gone == 1 { new[0] = signed(last, next) }
            text = join(head, left.dropLast(gone), new); at = 0
        }
        return text
    }

    /// How many words at the end of `left` the start of `right` replaces; 0 for none.
    private static func replaced(_ left: [String], _ right: [String], cue: String, ended: Bool) -> Int {
        // The words after the cue up to the next mark, at most eight.
        let stop = right.prefix(8).firstIndex { ",.?!;:".contains($0.last!) }
        let phrase = Array(right.prefix(stop.map { $0 + 1 } ?? 8))
        let old = left.indices.map { kind(left[$0], mid: $0 != 0) }
        var new = phrase.map { kind($0, mid: true) }
        // After a full stop the recogniser writes a capital, which proves no name.
        if ended, new[0] == .name, old.last! != .name { new[0] = nil }
        let count = left.count, low = left.map(bare), first = bare(right[0])

        func fits(_ n: Int) -> Bool {
            let gone = Array(left.suffix(n))
            if gone.dropLast().contains(where: { ".?!".contains($0.last!) }) { return false }
            // A number, day or name goes only when another of its kind takes its place.
            if old.suffix(n).contains(where: { $0 != nil && !new.contains($0) }) { return false }
            let starts = hasVerb(phrase), goes = hasVerb(gone)
            if n < count, starts, !goes { return false }
            // One clause for another only when both start alike, or he says to drop it.
            if starts, goes, !cue.hasSuffix("scratch that"), !cue.hasSuffix("make that"),
               gone.count < 2 || bare(gone[1]) != (phrase.count > 1 ? bare(phrase[1]) : "") { return false }
            return true
        }

        var candidates: [Int] = []
        // 1. The same kind of thing on both sides: "2 … 4", "Monday … Tuesday", "Anna … Maria".
        if let kind = new[0] {
            if old.last! == kind {
                var n = 1
                if kind == .number { n = count - numberStart(left, endingAt: count - 1) }
                if kind == .name {
                    let names = new.prefix { $0 == .name }.count
                    while n < count, n < names, old[count - n - 1] == .name, !",.".contains(left[count - n - 1].last!) { n += 1 }
                }
                candidates.append(n)
            } else if kind == .number,  // "10 copies … 12", "ten minutes … fifteen minutes"
                      let i = stride(from: count - 1, to: max(-1, count - 4), by: -1).first(where: { old[$0] == .number }) {
                let tail = low[(i + 1)...], rest = phrase.filter { Self.kind($0, mid: true) != .number }.map(bare)
                if rest.isEmpty || rest.starts(with: tail) { candidates.append(count - numberStart(left, endingAt: i)) }
            }
        }
        // 2. The words after start again on a word already said: "to the left … to the right".
        if phrase.count >= 2 {
            func article(_ word: String) -> String { word == "an" ? "a" : word }
            let again = stride(from: count - 1, to: max(-1, count - 8), by: -1).first { i in
                article(low[i]) == article(first) && count - i >= 2 && (!pronouns.contains(first) || low[i + 1] == bare(phrase[1]))
            }
            if let again { candidates.append(count - again) }
        }
        // 3. Both end on the same word: "oat milk … almond milk".
        if let last = low.last, !last.isEmpty, !pronouns.contains(last), !stutters.contains(last), !pronouns.contains(first),
           let at = (1..<max(1, min(4, phrase.count))).first(where: { bare(phrase[$0]) == last && $0 + 1 <= count }) {
            var n = 1
            while n <= at, !",.;".contains(left[count - n - 1].last!), !joiners.contains(low[count - n - 1]) { n += 1 }
            candidates.append(n)
        }
        return candidates.first(where: fits) ?? 0
    }

    /// Where the number that ends at `end` starts: "twenty five" is one.
    private static func numberStart(_ words: [String], endingAt end: Int) -> Int {
        var start = end
        while start > 0, kind(words[start - 1], mid: true) == .number, !",.;".contains(words[start - 1].last!) { start -= 1 }
        return start
    }

    private static let signedNumber = Rx(whole: #"([$€£]?)\d[\d.,]*(%?)[.,?!;:]*"#), plainNumber = Rx(whole: #"(\d[\d.,]*?)([.,?!;:]*)"#)

    /// A bare number in the place of "€40" or "10%" keeps the sign.
    static func signed(_ old: String, _ new: String) -> String {
        guard let a = signedNumber.first(in: old), let b = plainNumber.first(in: new) else { return new }
        return a[1]! + b[1]! + a[2]! + b[2]!
    }

    private static let movesDown = stutters.union(["to", "in", "at", "on"]).subtracting(["i"])

    private static func join(_ head: String, _ left: some Collection<String>, _ right: [String]) -> String {
        var right = right
        if left.isEmpty { right[0] = right[0].capitalised }
        else if right[0].startsUpper, movesDown.contains(bare(right[0])) { right[0] = right[0].lowercased() }
        let head = head.trimmingCharacters(in: .whitespacesAndNewlines)
        return ((head.isEmpty ? [] : [head]) + left + right).joined(separator: " ")
    }
}
