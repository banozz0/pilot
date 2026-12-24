import Foundation

/// NSRegularExpression with what the dictation rules need: ICU's syntax, named groups, and UTF-16 offsets into an NSString.
struct Rx: @unchecked Sendable {
    let regex: NSRegularExpression
    init(_ regex: NSRegularExpression) { self.regex = regex }
    /// A pattern of the rules' own: one that doesn't compile is a bug every test meets.
    init(_ pattern: String) { regex = try! NSRegularExpression(pattern: pattern) }
    /// One that must cover all of the text.
    init(whole pattern: String) { self.init(#"\A(?:"# + pattern + #")\z"#) }

    struct Match {
        let result: NSTextCheckingResult
        let source: NSString
        var start: Int { result.range.location }
        var end: Int { NSMaxRange(result.range) }
        var text: String { source.substring(with: result.range) }
        subscript(_ group: Int) -> String? { piece(result.range(at: group)) }
        subscript(_ name: String) -> String? { piece(result.range(withName: name)) }
        /// The group's place; not found when the pattern has no such group.
        func range(_ name: String) -> NSRange {
            result.regularExpression?.pattern.contains("(?<\(name)>") == true ? result.range(withName: name) : NSRange(location: NSNotFound, length: 0)
        }
        /// What stands before and after the match.
        var before: String { source.substring(to: start) }
        var after: String { source.substring(from: end) }
        private func piece(_ range: NSRange) -> String? { range.location == NSNotFound ? nil : source.substring(with: range) }
    }

    func matches(in text: String) -> [Match] {
        let source = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: source.length)).map { Match(result: $0, source: source) }
    }

    /// The first match at or after `at`; what stands before `at` still counts for a lookbehind, as in Python's search.
    func first(in text: String, from at: Int = 0) -> Match? {
        let source = text as NSString
        guard at <= source.length else { return nil }
        return regex.firstMatch(in: text, options: [.withTransparentBounds, .withoutAnchoringBounds],
                                range: NSRange(location: at, length: source.length - at)).map { Match(result: $0, source: source) }
    }

    func matches(_ text: String) -> Bool { first(in: text) != nil }

    func replacing(in text: String, with new: (Match) -> String) -> String {
        let source = text as NSString
        var out = "", last = 0
        for match in matches(in: text) {
            out += source.substring(with: NSRange(location: last, length: match.start - last)) + new(match)
            last = match.end
        }
        return last == 0 ? (out.isEmpty ? text : out + text) : out + source.substring(from: last)
    }

    func replacing(in text: String, with new: String) -> String { replacing(in: text) { _ in new } }
}

extension String {
    /// Python's strip(chars).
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
}

/// A word list written as one string.
func wordSet(_ words: String) -> Set<String> { Set(words.pieces) }
