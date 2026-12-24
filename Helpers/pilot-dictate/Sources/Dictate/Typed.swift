import Foundation
import os

/// What Pilot types for a take, and what the take asks for besides (spec dictation-clean-up T1). `listen` says it as one
/// line, `typed <JSON object>`, before the take's `text` line, which stays the model's own words and still ends the take.
public struct Typed: Codable, Equatable, Sendable {
    /// What to type: Sven's Replacements, the tidy-up, the symbols and new lines applied. For a command on the last take,
    /// and for an ask that isn't about this take, the words as said (Replacements only), for when they must be typed.
    public var typed: String
    /// Only for a command on the last take: that take's whole new text, "" for "scratch that".
    public var change: String?
    /// Only when he meant his clipboard: [offset, length] in UTF-16 into `typed`, in order, over the words themselves,
    /// which stay in place. The helper never sees the clipboard.
    public var clipboard: [[Int]]?
    public var ask: Ask?

    /// An ask for an AI (T13). On this take, `typed` is his own words before it.
    public struct Ask: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case rewrite, prompt }
        public enum On: String, Codable, Sendable { case take, last, selection }
        public var kind: Kind
        public var on: On
        /// How he wants it ("shorter"); nil when he said nothing.
        public var wish: String?
        public init(kind: Kind, on: On, wish: String? = nil) { self.kind = kind; self.on = on; self.wish = wish }
    }

    public init(typed: String, change: String? = nil, clipboard: [[Int]]? = nil, ask: Ask? = nil) {
        self.typed = typed; self.change = change; self.clipboard = clipboard; self.ask = ask
    }

    public var line: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return "typed " + String(decoding: (try? encoder.encode(self)) ?? Data("{}".utf8), as: UTF8.self)
    }
}

/// What Pilot tells the helper for a take: one JSON line on stdin before it closes it, never an argument, which other
/// programs can read. No `last` when there is none or it is over ten minutes old. A switch left out is on, but for
/// `askAI`: an ask leaves the typed words, so only a Pilot that answers asks may turn it on.
public struct TakeContext: Decodable, Equatable, Sendable {
    /// The last take as it stands in its field.
    public var last: String?
    public var cleanUp = true, fixByVoice = true, askAI = false

    public init(last: String? = nil, cleanUp: Bool = true, fixByVoice: Bool = true, askAI: Bool = false) {
        self.last = last; self.cleanUp = cleanUp; self.fixByVoice = fixByVoice; self.askAI = askAI
    }

    enum CodingKeys: CodingKey { case last, cleanUp, fixByVoice, askAI }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        last = try c.decodeIfPresent(String.self, forKey: .last)
        cleanUp = try c.decodeIfPresent(Bool.self, forKey: .cleanUp) ?? true
        fixByVoice = try c.decodeIfPresent(Bool.self, forKey: .fixByVoice) ?? true
        askAI = try c.decodeIfPresent(Bool.self, forKey: .askAI) ?? false
    }

    /// nil for a line that is no context.
    public init?(line: String) {
        guard let read = try? JSONDecoder().decode(Self.self, from: Data(line.utf8)) else { return nil }
        self = read
    }
}

extension Typed {
    /// The answer for `said`, the model's words: Sven's Replacements first, so he can teach a misheard cue, then the rules.
    init(said: String, context: TakeContext = TakeContext(), replacements: [Replacement] = []) {
        self = Typed(rules: Replacement.applied(replacements, to: said), context: context)
    }

    /// The same, never waited for longer than 50 ms: past that the words stay as said.
    public static func inTime(said: String, context: TakeContext, replacements: [Replacement]) -> Typed {
        let answer = OSAllocatedUnfairLock<Typed?>(initialState: nil), done = DispatchSemaphore(value: 0)
        let rules = Thread {
            let typed = Typed(said: said, context: context, replacements: replacements)
            answer.withLock { $0 = typed }
            done.signal()
        }
        rules.qualityOfService = .userInitiated
        rules.start()
        _ = done.wait(timeout: .now() + .milliseconds(50))
        return answer.withLock { $0 } ?? Typed(typed: Replacement.applied(replacements, to: said))
    }

    /// The rules in their order: ums, an ask, symbols, commands, repeats and corrections, new lines, his clipboard last.
    init(rules words: String, context: TakeContext) {
        let plain = CleanUp.fillers(words)
        guard !plain.isEmpty else { self.init(typed: words); return }
        if context.askAI, let (ask, before) = Asks.found(in: context.cleanUp ? plain : words) {
            switch ask.on {
            case .take:
                var rest = context
                rest.askAI = false
                rest.last = nil
                self.init(rules: before, context: rest)
                self.ask = typed.isEmpty ? nil : ask
                return
            case .last where context.last?.isEmpty == false, .selection:
                self.init(typed: words, ask: ask)
                return
            case .last: break  // nothing to work on: the words are text
            }
        }
        let written = context.cleanUp ? Symbols.written(plain) : plain
        if context.fixByVoice, let last = context.last, !last.isEmpty, let change = SpokenCommands.later(last, written) {
            self.init(typed: words, change: change)
            return
        }
        var text = context.cleanUp ? written : words
        if context.fixByVoice { text = SpokenCommands.applied(to: text) }
        guard context.cleanUp else { self.init(typed: text); return }
        text = CleanUp.broken(CleanUp.tidied(text))
        let places = ClipboardWords.places(in: text)
        self.init(typed: text, clipboard: places.isEmpty ? nil : places)
    }
}

/// One of Sven's Replacements, out of vocabulary.json beside the models, applied as Pilot's DictationWords.replaced does
/// (a test pins both): whole words, any case, the longest heard form first, one pass.
public struct Replacement: Decodable, Equatable, Sendable {
    public var heard, written: String
    public init(heard: String, written: String) { self.heard = heard; self.written = written }

    public static func read(beside base: URL) -> [Replacement] {
        struct Taught: Decodable { let replacements: [Replacement]? }
        guard let data = try? Data(contentsOf: base.deletingLastPathComponent().appending(path: Dictate.wordsFile)) else { return [] }
        return (try? JSONDecoder().decode(Taught.self, from: data))?.replacements ?? []
    }

    static func applied(_ pairs: [Replacement], to text: String) -> String {
        func key(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased() }
        let written = Dictionary(pairs.map { (key($0.heard), $0.written) }.filter { !$0.0.isEmpty }, uniquingKeysWith: { first, _ in first })
        guard !written.isEmpty, !text.isEmpty else { return text }
        let heard = written.keys.sorted { $0.count > $1.count }.map { key in
            key.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"\s+"#)
        }
        let pattern = #"(?<![\p{L}\p{N}'’])(?:"# + heard.joined(separator: "|") + #")(?![\p{L}\p{N}])"#
        guard let pattern = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return text }
        return Rx(pattern).replacing(in: text) { written[key($0.text)] ?? $0.text }
    }
}
