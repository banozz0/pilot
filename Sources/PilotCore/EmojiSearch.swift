import Foundation

/// One emoji of the bundled list: github/gemoji's db/emoji.json (MIT, its notice in Packaging/gemoji-LICENSE.txt),
/// trimmed to the emoji, its name, its aliases and tags as keywords and its category, with what people mean by it: the
/// words of Unicode's CLDR (its notice in Packaging/CLDR-LICENSE.txt) and Pilot's own (Scripts/emoji-words.txt), all put
/// in one file by Scripts/emoji-json.py.
public struct Emoji: Decodable, Sendable, Equatable {
    /// The category is gemoji's ("Smileys & Emotion"); empty in a list made without one.
    public let emoji: String, name: String, keywords: [String], category: String
    /// Everyday words and slang for it ("like" for 👍), each with its place among that word's emoji, 0 the best.
    let own: [String: Int]
    /// The words of its name, and those of the keywords and CLDR's, lower case, split once as the list loads.
    let nameWords: [String], keyWords: [String]

    enum CodingKeys: String, CodingKey { case emoji = "e", name = "n", keywords = "k", category = "c", own = "o", words = "w" }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        emoji = try c.decode(String.self, forKey: .emoji)
        name = try c.decode(String.self, forKey: .name)
        keywords = try c.decode([String].self, forKey: .keywords)
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        nameWords = EmojiSearch.words(name)
        own = try c.decodeIfPresent([String: Int].self, forKey: .own) ?? [:]
        keyWords = keywords.flatMap(EmojiSearch.words) + (try c.decodeIfPresent(String.self, forKey: .words) ?? "").split(separator: " ").map(String.init)
    }
}

/// Emoji at the menu's root (card agent-bo-95422931; Vicinae's emoji search, rebuilt): every typed word starts a word of
/// the name or of a keyword, from the second character, at most `limit` rows, the menu putting one picked before ahead of
/// those that match no better.
/// What a word means comes before what merely starts with it (Sven, 2026-12-31: "like" shows 👍).
public enum EmojiSearch {
    public static let limit = 30

    public static func parse(_ data: Data) throws -> [Emoji] { try JSONDecoder().decode([Emoji].self, from: data) }

    /// How well an emoji answers the words, best first: named so, on our own list for them, holding each whole in its name
    /// or in a keyword, then a word of its name, of our list or of a keyword starting so.
    enum Match: Int { case name, own, nameWord, keyWord, nameStart, ownStart, keyStart

        /// Where the root lists it. A picked one leads those that match as well, a word start in the name counting as a
        /// whole word there, never a better match: 😂 picked stays under "cry"'s own emoji.
        func order(picked: Bool) -> Int {
            picked ? (self == .nameStart ? .nameWord : self).rawValue * 2 : rawValue * 2 + 1
        }
    }

    /// The root's rows, each with how well it matched and the words it was found by, which the menu's own ranking has to
    /// find in it too. Past `limit`, one picked before (`picks`, `favourites`) stays before those it leads.
    public static func entries(for query: String, in list: [Emoji], picks: Frecency = Frecency(), favourites: Set<String> = []) -> [MenuEntry] {
        let typed = words(query).map { (word: $0, letters: Array($0)) }, phrase = typed.map(\.word).joined(separator: " "), letters = Array(phrase)
        var all = ranked(for: query, in: list)
        if all.count > limit {
            let kept = all.enumerated().map { i, found -> (order: Int, index: Int) in
                let key = "emoji:\(found.emoji.emoji)"
                return (found.match.order(picked: picks.picks[key] != nil || favourites.contains(key)), i)
            }.sorted { $0 < $1 }.prefix(limit)
            all = kept.map(\.index).sorted().map { all[$0] }
        }
        return all.map { e, match in
            let found = e.keyWords.filter { w in typed.contains { nearly($0.word, $0.letters, w) } }
            // Our own words as typed: the menu's ranking keeps "i'm" one word.
            let own = e.own.keys.contains { $0.hasPrefix(phrase) } ? [query] : e.own.keys.filter { nearly(phrase, letters, $0) }.sorted()
            var row = entry(e, found: own + found)
            row.emojiMatch = match
            return row
        }
    }

    /// The emoji the words find, none under two characters: the one so named; those our own list gives the words, in its
    /// order; those holding each word whole, in the name and then in a keyword; then those holding words that start so,
    /// the same way. Ties are in gemoji's order. When none, the emoji a typo finds (`nearly`). At the root the cap takes
    /// the first 30; the emoji grid lists them all (EmojiGrid).
    public static func matches(for query: String, in list: [Emoji]) -> [Emoji] { ranked(for: query, in: list).map(\.emoji) }

    private static func ranked(for query: String, in list: [Emoji]) -> [(emoji: Emoji, match: Match)] {
        let typed = words(query), phrase = typed.joined(separator: " ")
        guard query.trimmingCharacters(in: .whitespaces).count >= MenuNavigator.minimumQuery, !typed.isEmpty else { return [] }
        /// By match, then by the place on our own list, then as listed.
        func sorted(_ match: (Emoji) -> (Match, place: Int)?) -> [(emoji: Emoji, match: Match)] {
            list.enumerated().compactMap { i, e in match(e).map { (e, $0.0, $0.place, i) } }
                .sorted { ($0.1.rawValue, $0.2, $0.3) < ($1.1.rawValue, $1.2, $1.3) }.map { ($0.0, $0.1) }
        }
        func place(_ e: Emoji, _ holds: (String) -> Bool) -> Int? { e.own.compactMap { holds($0.key) ? $0.value : nil }.min() }
        func spelled(_ e: Emoji, whole: Bool) -> Bool? {
            var named = true
            for t in typed {
                func holds(_ w: String) -> Bool { whole ? w == t : w.hasPrefix(t) }
                if e.nameWords.contains(where: holds) { continue }
                guard e.keyWords.contains(where: holds) else { return nil }
                named = false
            }
            return named
        }
        let found = sorted { e in
            if e.nameWords == typed { return (.name, 0) }
            if let place = e.own[phrase] { return (.own, place) }
            let starts = spelled(e, whole: false)
            // "hand" is a keyword of folded hands: its name has the word too.
            if let named = spelled(e, whole: true) { return (named || starts == true ? .nameWord : .keyWord, 0) }
            if starts == true { return (.nameStart, 0) }
            if let place = place(e, { $0.hasPrefix(phrase) }) { return (.ownStart, place) }
            return starts == nil ? nil : (.keyStart, 0)
        }
        guard found.isEmpty, typed.contains(where: { $0.count >= FuzzyRanker.typoLetters }) else { return found }
        let letters = typed.map { (word: $0, letters: Array($0)) }, whole = Array(phrase)
        func near(_ words: [String]) -> Bool { letters.allSatisfy { t in words.contains { nearly(t.word, t.letters, $0) } } }
        // Tiered as the spelled ones are: a name of as many words as typed, our own words, a name, then a keyword.
        return sorted { e in
            let named = near(e.nameWords)
            if named, e.nameWords.count == typed.count { return (.name, 0) }
            if let place = place(e, { nearly(phrase, whole, $0) }) { return (.own, place) }
            return named ? (.nameWord, 0) : near(e.nameWords + e.keyWords) ? (.keyWord, 0) : nil
        }
    }

    /// Whether `own` starts with the typed word, or, from four letters, starts within a typo of it: one edit, two from
    /// eight letters (FuzzyRanker.edits). The first letter, or a swap of the first two, is taken as typed.
    static func nearly(_ typed: String, _ letters: [Character], _ own: String) -> Bool {
        if own.hasPrefix(typed) { return true }
        let allowed = FuzzyRanker.allowed(letters.count)
        guard letters.count >= FuzzyRanker.typoLetters, let first = own.first, first == letters[0] || first == letters[1] else { return false }
        return FuzzyRanker.edits(letters, toStartOf: Array(own.prefix(letters.count + allowed))[...], within: allowed) != nil
    }

    /// The emoji's row: "🔥  fire", typed where Sven was on Return, with the words that found it.
    static func entry(_ e: Emoji, home: MenuBranch? = nil, found: [String] = []) -> MenuEntry {
        MenuEntry(title: "\(e.emoji)  \(e.name)", target: .emoji(e.emoji), home: home, inSearch: home == nil,
                  keywords: found.isEmpty ? nil : found.joined(separator: " "))
    }

    /// Whether each typed word starts one of `own`.
    static func covers(_ typed: [String], _ own: [String]) -> Bool { typed.allSatisfy { t in own.contains { $0.hasPrefix(t) } } }

    /// Lower-case words; gemoji's aliases join theirs with underscores ("heart_eyes").
    static func words(_ s: String) -> [String] {
        s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}
