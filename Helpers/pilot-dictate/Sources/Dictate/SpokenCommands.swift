import Foundation

/// "Correct what I just said with …", "Change X to Y in what I just said" and "Scratch that" (spec dictation-clean-up,
/// Fix by voice): a closed list, never a model. A command starts its own sentence and finds something to change; anything
/// else is typed as said.
enum SpokenCommands {
    private static func said(_ just: String) -> String { #"(?:what\s+i(?:'ve|\s+have)?\s+\#(just)said|(?:the\s+)?last\s+thing\s+i\s+said|my\s+last\s+(?:sentence|words|dictation|take))"# }
    private static let itself = said(#"(?:just\s+)?"#)
    private static let lead = #"(?:(?:no|oh|sorry|wait|oops|okay|ok|actually|please|pilot|my\s+bad)[,.]?\s+)*"#
    private static let verb = "(?:correct|change|replace|fix|swap)", with = #"\s+(?:with|to|by|for|into)"#
    private static let start = Rx.opening(".?!,;")
    /// The words he names. The length keeps a long take with many a "to" fast.
    private static let part = ".{1,200}?"

    private enum Command: CaseIterable {
        case named, swap, drop
        var pattern: Rx { switch self { case .named: SpokenCommands.named; case .swap: SpokenCommands.swap; case .drop: SpokenCommands.drop } }
    }
    private static let swap = Rx("(?i)\(start)\(lead)\(verb)\\s+\(itself)[,:]?\(with)[,:]?\\s*(?<y>.+?)\\s*(?:[.?!]|$)(?=\\s|$)")
    private static let named = Rx("(?i)\(start)\(lead)(?:\(verb)\\s+(?<x>\(part))\(with)\\s+(?<y>\(part))\\s+in\\s+\(itself)|in\\s+\(itself),?\\s+\(verb)\\s+(?<xb>\(part))\(with)\\s+(?<yb>\(part)))\\s*(?:[.?!]|$)(?=\\s|$)")
    /// What it takes away has no new words to show for it, so it needs his "just": "Please forget what I said" is for someone else.
    private static let drop = Rx("(?i)\(Rx.opening(".?!"))\(lead)(?:scratch\\s+that|(?:scratch|delete|remove|forget|drop|undo)\\s+\(said("just\\s+")))\\s*(?:[.?!]|$)(?=\\s|$)")
    /// In every command; most takes hold none of it and are done here.
    private static let anyCommand = Rx("(?i)\\b(?:scratch\\s+that|\(itself))\\b")

    /// A take with its commands applied to the words before them.
    static func applied(to take: String) -> String {
        guard anyCommand.matches(take) else { return take }
        // A command only changes what is before it: the next one is after it, and a kind not found by now is in none of the rest.
        var text = take, at = 0, left = Command.allCases
        for _ in 0..<4 {
            let found = left.compactMap { command in command.pattern.first(in: text, from: at).flatMap { $0.start > 0 ? (command, $0) : nil } }
            left = found.map(\.0)
            guard let (command, match) = found.min(by: { $0.1.start < $1.1.start }) else { return text }
            guard let new = apply(command, match, to: match.before.trimmingCharacters(in: .whitespacesAndNewlines).ended) else { return text }
            at = new.utf16.count
            text = [new, match.after.trimmingCharacters(in: .whitespacesAndNewlines)].filter { !$0.isEmpty }.joined(separator: " ")
        }
        return text
    }

    /// `last` as the command that is the whole of `take` leaves it; nil when the take is text. "Scratch that" drops all of
    /// the last take, not its last sentence.
    static func later(_ last: String, _ take: String) -> String? {
        guard anyCommand.matches(take) else { return nil }
        let take = take.trimmingCharacters(in: .whitespacesAndNewlines)
        for command in Command.allCases {
            guard let match = command.pattern.first(in: take, anchored: true), match.after.isEmpty else { continue }
            return command == .drop ? "" : apply(command, match, to: last.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    /// `text` after the command: a drop and a swap touch its last sentence, or line, alone.
    private static func apply(_ command: Command, _ match: Rx.Match, to text: String) -> String? {
        guard !text.isEmpty else { return nil }
        let cut = text.lastSentence
        switch command {
        case .drop: return text[..<cut].trimmingCharacters(in: .whitespacesAndNewlines)
        case .swap: return swapped(String(text[cut...]), for: match["y"]!).map { text[..<cut] + $0 }
        case .named: return renamed(text, match["x"] ?? match["xb"]!, match["y"] ?? match["yb"]!)
        }
    }

    private static let quotes: Set<Character> = [" ", "\"", "'", "“", "”", ","]
    private static let endMarks = Rx(#"[,.;:?!]*$"#)
    private static let small = CleanUp.stutters.union(CleanUp.joiners)

    /// `sentence` with its matching part replaced by the new words; nil when nothing says which part.
    private static func swapped(_ sentence: String, for new: String) -> String? {
        let new = new.stripped(quotes), said = new.pieces, words = sentence.pieces
        guard let first = said.first else { return nil }
        let kinds = said.map { CleanUp.kind($0, mid: true) }, old = words.indices.map { CleanUp.kind(words[$0], mid: $0 > 0) }

        func put(_ range: Range<Int>) -> String {
            var part = new.strippedEnd([".", "?", "!", ","])
            let proper = kinds[0] == .name || [.day, .month, .code].contains(kinds[0])
            if range.lowerBound > 0, first.startsUpper && !proper || small.contains(first.lowercased()) { part = part.uncapitalised }
            if range.count == 1 { part = CleanUp.signed(words[range.lowerBound], part) }
            let mark = endMarks.first(in: words[range.upperBound - 1])?.text ?? ""
            return (words[..<range.lowerBound] + [part + mark] + words[range.upperBound...]).joined(separator: " ").capitalised
        }

        // One thing of the same kind.
        if let kind = kinds[0], kinds.allSatisfy({ $0 == kind }) {
            var runs: [Range<Int>] = [], i = 0
            while i < words.count {
                guard old[i] == kind else { i += 1; continue }
                var j = i + 1
                while j < words.count, old[j] == kind, !",.;".contains(words[j - 1].last!) { j += 1 }
                runs.append(i..<j); i = j
            }
            if runs.count == 1 { return put(runs[0]) }
            if !runs.isEmpty { return nil }
        }
        // A clause takes the whole sentence's place.
        if CleanUp.hasVerb(said) || said.count >= 5 {
            let all = new.capitalised
            if ".?!".contains(all.last!) { return all }
            return all + (sentence.last.map { ".?!".contains($0) ? String($0) : "." } ?? ".")
        }
        // The phrase with the same first and last word, else the same last word, else the same first: "the blue folder".
        let low = words.map(CleanUp.bare), newLow = said.map(CleanUp.bare), n = said.count
        guard n >= 2, n <= words.count else { return nil }
        let same: [(Int) -> Bool] = [
            { low[$0] == newLow[0] && low[$0 + n - 1] == newLow[n - 1] },
            { low[$0 + n - 1] == newLow[n - 1] && !CleanUp.stutters.contains(newLow[n - 1]) },
            { low[$0] == newLow[0] },
        ]
        for test in same {
            let hits = (0...(words.count - n)).filter(test)
            if hits.count == 1 { return put(hits[0]..<(hits[0] + n)) }
            if hits.count > 1 { return nil }
        }
        return nil
    }

    /// `text` with its one `old` as `new`; nil when it isn't there exactly once.
    private static func renamed(_ text: String, _ old: String, _ new: String) -> String? {
        let old = old.stripped(quotes), new = new.stripped(quotes.union(["."]))
        func hits(_ forms: [String]) -> [Rx.Match] {
            let forms = forms.map(NSRegularExpression.escapedPattern).joined(separator: "|")
            guard let regex = try? NSRegularExpression(pattern: "(?i)(?<!\\w)(?:\(forms))(?!\\w)") else { return [] }
            return Rx(regex).matches(in: text)
        }
        var found = hits([old])
        if found.count != 1, let other = Numbers.twin(old) { found = hits([other, old]) }
        guard found.count == 1, let hit = found.first else { return nil }
        return hit.before + (hit.start == 0 && hit.text.startsUpper ? new.capitalised : new) + hit.after
    }
}
