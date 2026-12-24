import Foundation

/// NSRegularExpression with what the dictation rules need: ICU's syntax, named groups, and UTF-16 offsets into an NSString.
struct Rx: @unchecked Sendable {
    let regex: NSRegularExpression
    init(_ regex: NSRegularExpression) { self.regex = regex }
    /// A pattern of the rules' own: one that doesn't compile is a bug every test meets.
    init(_ pattern: String) { regex = try! NSRegularExpression(pattern: pattern) }
    /// One that must cover all of the text.
    init(whole pattern: String) { self.init(#"\A(?:"# + pattern + #")\z"#) }
    /// Where a clause can start: the text's start, a new line, or after one of `marks` and a space.
    static func opening(_ marks: String) -> String { #"(?<=^|[\#(marks)]\s|\n)"# }

    struct Match {
        let result: NSTextCheckingResult
        let source: NSString
        var start: Int { result.range.location }
        var end: Int { NSMaxRange(result.range) }
        var text: String { source.substring(with: result.range) }
        subscript(_ group: Int) -> String? { piece(result.range(at: group)) }
        subscript(_ name: String) -> String? { piece(result.range(withName: name)) }
        /// What stands before and after the match.
        var before: String { source.substring(to: start) }
        var after: String { source.substring(from: end) }
        func range(_ name: String) -> Range<Int> { Range(result.range(withName: name))! }
        /// Whether the text goes on after it with a space and no mark.
        var goesOn: Bool { end < source.length && source.character(at: end) == 32 }
        /// The word on each side of it, without reading the whole text; "" for none.
        var wordBefore: String { source.substring(with: NSRange(max(0, start - 60)..<start)).pieces.last ?? "" }
        var wordAfter: String { source.substring(with: NSRange(end..<min(source.length, end + 60))).pieces.first { $0.contains { $0.isLetter || $0.isNumber } } ?? "" }
        private func piece(_ range: NSRange) -> String? { range.location == NSNotFound ? nil : source.substring(with: range) }
    }

    func matches(in text: String) -> [Match] {
        let source = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: source.length)).map { Match(result: $0, source: source) }
    }

    /// The first match at or after `at` (`anchored`: exactly there); what stands before `at` still counts for a lookbehind.
    func first(in text: String, from at: Int = 0, anchored: Bool = false) -> Match? {
        let source = text as NSString
        guard at <= source.length else { return nil }
        return regex.firstMatch(in: text, options: anchored ? [.anchored, .withTransparentBounds] : [.withTransparentBounds, .withoutAnchoringBounds],
                                range: NSRange(location: at, length: source.length - at)).map { Match(result: $0, source: source) }
    }

    func matches(_ text: String, from at: Int = 0) -> Bool { first(in: text, from: at) != nil }

    func replacing(in text: String, with new: (Match) -> String) -> String {
        let found = matches(in: text), source = text as NSString
        guard !found.isEmpty else { return text }
        var out = "", last = 0
        for match in found {
            out += source.substring(with: NSRange(location: last, length: match.start - last)) + new(match)
            last = match.end
        }
        return out + source.substring(from: last)
    }

    func replacing(in text: String, with new: String) -> String { replacing(in: text) { _ in new } }
}

extension String {
    /// Without `marks` at its ends.
    func stripped(_ marks: Set<Character>) -> String {
        guard let from = firstIndex(where: { !marks.contains($0) }), let to = lastIndex(where: { !marks.contains($0) }) else { return "" }
        return String(self[from...to])
    }

    func strippedEnd(_ marks: Set<Character>) -> String {
        guard let to = lastIndex(where: { !marks.contains($0) }) else { return "" }
        return String(self[...to])
    }

    var capitalised: String { prefix(1).uppercased() + dropFirst() }
    var uncapitalised: String { prefix(1).lowercased() + dropFirst() }
    var startsUpper: Bool { first?.isUppercase == true }
    var startsDigit: Bool { first.map { $0.isNumber } == true }

    /// The words, split at white space.
    var pieces: [String] { split(whereSeparator: \.isWhitespace).map(String.init) }

    /// Where its last sentence, or line, starts.
    var lastSentence: Index {
        var after = endIndex
        while after > startIndex {
            let at = utf8.index(before: after)
            if utf8[at] == UInt8(ascii: "\n") { return after }
            if utf8[at] == UInt8(ascii: " "), at > startIndex, ".?!".utf8.contains(utf8[utf8.index(before: at)]) { return after }
            after = at
        }
        return startIndex
    }

    /// What stood before a command: a comma at its end was the command's, so it ends with a full stop.
    var ended: String { hasSuffix(",") || hasSuffix(";") ? strippedEnd([",", ";", " "]) + "." : self }
}

/// Number words up to ninety nine.
enum Numbers {
    static let units = "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen".pieces
    static let tens = "twenty thirty forty fifty sixty seventy eighty ninety".pieces
    /// One of them, as a pattern.
    static let pattern = "(?:(?:\(tens.joined(separator: "|")))(?:[ -](?:\(units[1...9].joined(separator: "|"))))?|\(units.joined(separator: "|")))"
    private static let values = Dictionary(uniqueKeysWithValues: units.enumerated().map { ($1, $0) } + tens.enumerated().map { ($1, ($0 + 2) * 10) })

    /// "forty two" as 42; the words when they are no number.
    static func digits(_ words: String) -> String {
        let parts = words.lowercased().split { " -".contains($0) }, found = parts.compactMap { values[String($0)] }
        return found.count == parts.count && !found.isEmpty ? String(found.reduce(0, +)) : words
    }

    /// The other way to write a number: 15 for "fifteen", "fifteen" for 15.
    static func twin(_ said: String) -> String? {
        let figure = digits(said)
        if figure != said { return figure }
        guard let n = Int(said), (0..<100).contains(n) else { return nil }
        return n < 20 ? units[n] : tens[n / 10 - 2] + (n % 10 == 0 ? "" : " " + units[n % 10])
    }
}

/// A word list written as one string.
func wordSet(_ words: String) -> Set<String> { Set(words.pieces) }
