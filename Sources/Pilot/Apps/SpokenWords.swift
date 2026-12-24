import SwiftUI

/// One word of a take's words so far, under an id it keeps while the model keeps it, so SwiftUI draws it once.
struct SpokenWord: Identifiable, Equatable {
    let id: Int
    var text: String
    /// How wide it is drawn, measured once.
    var width: CGFloat
}

/// A take's words so far as they stand on screen. Each pass of the model writes the whole take anew; here its words are
/// matched with the ones there, so a word stays where it is when others come or go before it, and a changed one is
/// swapped in place. Compared by place alone, one word more at the front made every word after it fade in again (93 of
/// 164 words on Parakeet Ultra, 2026-12-24; Sven: "it lags a lot and sometimes repeats").
struct SpokenWords: Equatable {
    private(set) var all: [SpokenWord] = []
    /// How many of them are in view, from the first.
    private(set) var shown = 0
    private var lastID = 0
    /// The spellings each word left, by id, and the one of them the last pass went back to.
    private var left: [Int: Set<String>] = [:], doubted: [Int: String] = [:]
    /// The last pass was passed over.
    private var slipped = false
    /// The words in view that the last pass left out.
    private var gone: [SpokenWord] = []

    var inView: ArraySlice<SpokenWord> { all.prefix(shown) }

    mutating func showNext() { shown = min(shown + 1, all.count) }
    mutating func showAll() { shown = all.count }

    /// The model's latest words. A pass that lost over 40 % of them ("I" for a whole sentence), or that only lost some and
    /// changed none, is a slip of its and is passed over once.
    mutating func take(_ pass: [String], width: (String) -> CGFloat) {
        let old = Self.match(all.map(\.text), pass), doubtedBefore = doubted
        let kept = Set(old.compactMap { $0 }), dropped = (0..<shown).filter { !kept.contains($0) }.map { all[$0] }
        let onlyLost = !dropped.isEmpty && zip(old, pass).allSatisfy { from, text in from.map { Self.bare(all[$0].text) == Self.bare(text) } ?? false }
        if !slipped, onlyLost || pass.count * 10 < all.count * 6 { slipped = true; return }
        slipped = false
        var words: [SpokenWord] = [], last = 0, back = gone[...]
        (doubted, gone) = ([:], dropped)
        for (place, text) in pass.enumerated() {
            guard let from = old[place] else {
                // One the last pass left out is there again at once: only a new word fades in.
                if let at = back.firstIndex(where: { Self.bare($0.text) == Self.bare(text) }) {
                    words.append(SpokenWord(id: back[at].id, text: text, width: width(text)))
                    back = back[(at + 1)...]
                    last = place + 1
                    continue
                }
                lastID += 1
                words.append(SpokenWord(id: lastID, text: text, width: width(text)))
                continue
            }
            var word = all[from]
            if word.text != text {
                // Corrected at once; back to a spelling it left only when two passes in a row say so: "Okay" and "OK" took turns.
                if left[word.id]?.contains(text) == true, doubtedBefore[word.id] != text { doubted[word.id] = text } else {
                    if from < shown { left[word.id, default: []].insert(word.text) }
                    word = SpokenWord(id: word.id, text: text, width: width(text))
                }
            }
            if from < shown { last = place + 1 }
            words.append(word)
        }
        // A word that came in among those in view shows with them.
        (all, shown) = (words, last)
    }

    /// For each word of `new`, the place in `old` of the word it is: the cheapest way from one to the other, where a half
    /// word made whole costs little and another word less than one gone and one come.
    static func match(_ old: [String], _ new: [String]) -> [Int?] {
        var places = [Int?](repeating: nil, count: new.count), same = 0
        while same < min(old.count, new.count), old[same] == new[same] || bare(old[same]) == bare(new[same]) {
            places[same] = same
            same += 1
        }
        let from = old.dropFirst(same).map(bare), to = new.dropFirst(same).map(bare)
        guard !from.isEmpty, !to.isEmpty else { return places }
        func change(_ a: String, _ b: String) -> Int { a == b ? 0 : !a.isEmpty && !b.isEmpty && (a.hasPrefix(b) || b.hasPrefix(a)) ? 4 : 15 }
        let row = to.count + 1
        var costs = [Int](repeating: 0, count: (from.count + 1) * row)
        for j in 1..<row { costs[j] = j * 10 }
        for i in 1...from.count {
            costs[i * row] = i * 10
            for j in 1..<row {
                costs[i * row + j] = min(costs[(i - 1) * row + j] + 10, costs[i * row + j - 1] + 10,
                                         costs[(i - 1) * row + j - 1] + change(from[i - 1], to[j - 1]))
            }
        }
        var i = from.count, j = to.count
        while i > 0, j > 0 {
            let cost = costs[i * row + j]
            // Of two ways that cost the same, the one where the last word is the new one: he goes on speaking.
            if cost == costs[i * row + j - 1] + 10 { j -= 1 }
            else if cost == costs[(i - 1) * row + j] + 10 { i -= 1 }
            else {
                places[same + j - 1] = same + i - 1
                (i, j) = (i - 1, j - 1)
            }
        }
        return places
    }

    /// A word without its capitals and signs.
    private static func bare(_ word: String) -> String { String(word.lowercased().filter { $0.isLetter || $0.isNumber }) }

    /// A word in view and the line it is on, counted from the first one drawn.
    struct Placed: Identifiable, Equatable {
        let word: SpokenWord
        let line: Int
        /// Its place among all of them.
        let place: Int
        var id: Int { word.id }
    }

    /// The last `count` lines of the words in view, broken where `width` is full. Only these are drawn, so a long take costs
    /// what a short one does (one more word: 10.4 ms of the main thread at 200 words, 0.5 to 2 ms this way, 2026-12-24).
    func lines(_ count: Int, width: CGFloat, spacing: CGFloat) -> [Placed] {
        var line = 0, used: CGFloat = 0, placed: [(line: Int, place: Int)] = []
        for (place, word) in inView.enumerated() {
            if used > 0, used + spacing + word.width > width { (line, used) = (line + 1, 0) }
            used += (used > 0 ? spacing : 0) + word.width
            placed.append((line, place))
        }
        let first = max(0, line - count + 1)
        return placed.drop { $0.line < first }.map { Placed(word: all[$0.place], line: $0.line - first, place: $0.place) }
    }
}

/// The words so far in a popup, a view per word: a new one fades and rises in, the ones before it stay as they were. The
/// newest two are quieter, since the next pass may still change them; a pause brings them up.
struct SpokenWordsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let words: SpokenWords
    let width: CGFloat
    /// How many words had come when it last went quiet.
    @State private var quiet = 0

    static let spacing: CGFloat = 3.5
    /// Two in view, one leaving off the top.
    static let lines = 3

    var body: some View {
        let placed = words.lines(Self.lines, width: width, spacing: Self.spacing)
        WordLines(spacing: Self.spacing) {
            ForEach(placed) { item in
                Text(item.word.text).lineLimit(1).fixedSize()
                    .opacity(item.place < max(words.shown - 2, quiet > words.shown ? 0 : quiet) ? 1 : 0.56)
                    .layoutValue(key: WordLines.Line.self, value: item.line)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 5)), removal: .identity))
            }
        }
        // Reduce motion: the words are there, nothing slides.
        .transaction { if reduceMotion { $0.animation = nil } }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(words.inView.map(\.text).joined(separator: " "))
        .task(id: words.shown) {
            guard (try? await Task.sleep(for: .seconds(0.6))) != nil else { return }
            withAnimation(.easeOut(duration: 0.16)) { quiet = words.shown }
        }
    }
}

/// Its children in lines, each on the one it names.
private struct WordLines: Layout {
    struct Line: LayoutValueKey { static let defaultValue = 0 }
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: CGFloat((subviews.map { $0[Line.self] }.max() ?? -1) + 1) * height(subviews))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let height = height(subviews)
        var x = bounds.minX, line = 0
        for view in subviews {
            if view[Line.self] != line { (line, x) = (view[Line.self], bounds.minX) }
            view.place(at: CGPoint(x: x, y: bounds.minY + CGFloat(line) * height), proposal: .unspecified)
            x += view.sizeThatFits(.unspecified).width + spacing
        }
    }

    /// Every word is one line of the same face.
    private func height(_ subviews: Subviews) -> CGFloat { subviews.first?.sizeThatFits(.unspecified).height ?? 0 }
}
