import Foundation

/// Symbols, emails and links said in words (spec dictation-clean-up T10): "retry underscore limit" is retry_limit, "lena at
/// example dot com" is lena@example.com. Fixed rules, never a model, in English; what only talks about a symbol ("the
/// dash between them") stays as said. The model writes numbers and code words right by itself, so those have no rule.
/// The sentences are Tests/DictateTests/Resources/symbols.json.
enum Symbols {
    static func written(_ text: String) -> String {
        guard anyName.matches(text) else { return text }
        return joined(links(heard(text)))
    }

    /// Any symbol's name, or a sign the rules below read: without one there is nothing to do.
    private static let anyName = Rx(#"(?i)\b(?:underscore|dash|hyphen|slash|backslash|dot|colon|sign|sine|sighn|symbol|paren\w*|par[ei]+ns?|parents?|bracket|brace|ampersand|asterisk|pipe|tilde|back ?tick|bac?k?tic|hashtag|at)\b|[A-Za-z]\.(?:env|gitignore|zshrc|npmrc)\b"#)

    // MARK: The model's own spellings

    private static let spellings: [(Rx, String)] = [
        (#"(?i)\b(open|close) (?:par[ei]+ns?|parents?)\b"#, "$1 paren"),
        (#"(?i)\b(plus|equals|hash|dollar|percent|at) (?:sine|sighn)\b"#, "$1 sign"),
        (#"(?i)@ ?sign\b"#, "at sign"),
        (#"(?i)% ?sign\b"#, "percent sign"),
        (#"(?i)\bback ?tick\b|\bbac?k?tic\b"#, "backtick"),
        (#"(?<=[A-Za-z])\.(env|gitignore|zshrc|npmrc)\b"#, " .$1"),
        (#"(?i)(\b[a-z]\w* underscore \w+) dot pi\b"#, "$1 dot py"),
        (#"(?i)\b(dash|hyphen) ([a-z])(\d+)\b"#, "$1 $2 $3"),
    ].map { (Rx($0.0), $0.1) }

    /// The speech model's own spellings of the symbol names, as it wrote them in the plan's test clips.
    private static func heard(_ text: String) -> String {
        spellings.reduce(text) { text, rule in
            let source = text as NSString
            return rule.0.regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: source.length), withTemplate: rule.1)
        }
    }

    // MARK: Emails and links

    private static let endings = "com org net io dev app co ai uk de eu fr nl mt sh gg edu gov"
    private static let domains = wordSet(endings)
    private static let anyEnding = endings.pieces.sorted { $0.count > $1.count }.joined(separator: "|")
    private static let word = #"[A-Za-z0-9]\w*"#
    private static let notMail = wordSet("look hosted live running available lives it us me found docs page site are is find check visit see served deployed him them api server app sits stays and or landing demo here now again login arrive")
    private static let roles = wordSet("support info sales hello billing team admin contact office help press jobs noreply news accounts feedback")
    private static let mailCues = wordSet("copy invite ask email mail to is contact cc from and or write ping message as address via bcc in")

    private static let scheme = Rx(#"(?i)\b(https?|h t t p s|h t t p),? colon,? (?:(?:forward )?slash,? (?:forward )?slash|//) ?"#)
    private static let www = Rx(#"(?i)\bw ?w ?w dot "#)
    private static let domain = Rx(#"(?i)(?<![\w@.])((?:https?://)?(?:www\.)?\#(word)(?: (?:dot|dash|hyphen) \#(word))*?) dot (\#(anyEnding))(?: dot (uk|au|mt|nz))?(?![\w'])"#)
    private static let dot = Rx("(?i) dot "), dash = Rx("(?i) (?:dash|hyphen) "), underscore = Rx("(?i) underscore "), plus = Rx("(?i) plus ")
    private static let plusSign = Rx(#"(?i) plus sign (?=\w+ at )"#)
    private static let numeral = "(?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|(?:twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)(?:[ -](?:one|two|three|four|five|six|seven|eight|nine))?)"
    private static let mail = Rx(#"(?i)(?<![\w.@])(\#(word)(?:\.\#(word))*(?: (?:dot|underscore|dash|hyphen|plus) \#(word))*(?: (?:\d+|\#(numeral)))?) at (?:sign )?(\#(word)(?:[.-]\#(word))*\.(?:\#(anyEnding)))(?!\w)"#)
    private static let wordBefore = Rx(#"([A-Za-z]+)[,:]? $"#)
    private static let joiner = Rx("(?i) (?:dot|underscore|dash|hyphen|plus) ")
    private static let gapInMail = Rx(#"(?<=[A-Za-z]) (?=\d)"#), numeralAtEnd = Rx("(?i)(?:^|(?<=[ _.+-]))\(numeral)$")
    private static let localhost = Rx(#"(?i)\blocalhost colon (\d+)"#)

    private static func links(_ text: String) -> String {
        var text = scheme.replacing(in: text) { $0[1]!.lowercased().replacingOccurrences(of: " ", with: "") + "://" }
        text = www.replacing(in: text, with: "www.")
        // A domain is made only at the dot before its ending: in "anna dot reed at …" the part before "at" is none.
        text = domain.replacing(in: text) { match in
            let head = dash.replacing(in: dot.replacing(in: match[1]!, with: "."), with: "-")
            if plain.contains(head.lowercased()) { return match.text }
            return (head + "." + match[2]! + (match[3].map { "." + $0 } ?? "")).lowercased()
        }
        text = plusSign.replacing(in: text, with: " plus ")
        text = mail.replacing(in: text) { match in
            var name = match[1]!
            let number = numeralAtEnd.first(in: name)
            let simple = !joiner.matches(name) && !name.contains(".") && !name.contains("_")
            if simple {
                // One plain word before "at" is an address only when it is a role, opens the take or follows a word that
                // announces one; with a number after it, always.
                let cue = wordBefore.first(in: match.before)?[1]?.lowercased()
                let last = name.pieces.last!.lowercased()
                let numbered = name.contains(" ")
                if numbered ? plain.union(notMail).contains(name.pieces[0].lowercased())
                    : !(roles.contains(last) || match.start == 0 || cue.map(mailCues.contains) == true) || notMail.union(plain).contains(last) { return match.text }
            }
            if let number, number.start > 0 { name = number.before + digits(number.text) }
            name = dash.replacing(in: underscore.replacing(in: dot.replacing(in: name, with: "."), with: "_"), with: "-")
            name = gapInMail.replacing(in: plus.replacing(in: name, with: "+"), with: "")
            return (name + "@" + match[2]!).lowercased()
        }
        return localhost.replacing(in: text) { "localhost:" + $0[1]! }
    }

    // MARK: Numbers inside a code name

    private static let units = Dictionary(uniqueKeysWithValues: "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen".pieces.enumerated().map { ($0.element, $0.offset) })
    private static let tens = Dictionary(uniqueKeysWithValues: "twenty thirty forty fifty sixty seventy eighty ninety".pieces.enumerated().map { ($0.element, ($0.offset + 2) * 10) })

    /// "forty two" as 42; the words when they are no number.
    private static func digits(_ words: String) -> String {
        let parts = words.lowercased().split { " -".contains($0) }.map(String.init)
        let values = parts.compactMap { units[$0] ?? tens[$0] }
        return values.count == parts.count && !values.isEmpty ? String(values.reduce(0, +)) : words
    }

    // MARK: Symbols

    private static let joins = ["underscore": "_", "dash": "-", "hyphen": "-", "slash": "/", "backslash": "\\", "dot": "."]
    private static let signs = ["at": "@", "hash": "#", "dollar": "$", "percent": "%", "plus": "+", "equals": "=", "equal": "="]
    private static let alone = ["ampersand": "&", "asterisk": "*", "pipe": "|", "tilde": "~", "backtick": "`", "hashtag": "#"]
    private static let opens = ["paren": "(", "parenthesis": "(", "parentheses": "(", "bracket": "[", "brace": "{"]
    private static let shuts = ["(": ")", "[": "]", "{": "}"]
    /// Before a symbol's name these say he talks about it: "the dash", "one dot".
    private static let articles = wordSet("a an the this that these those each every one no another any some my your his her its our their which what and or")
    private static let plain = articles.union(wordSet("i you he she we they it me him us them of in on at to for from by with as is are was were be been am has have had do does did will would can could should may might must if when while because but so than then there here not just only also very into over under between before after about"))
    private static let fileEndings = wordSet("swift py js ts tsx jsx json yaml yml md txt html css scss sh rb go rs c h cpp java kt sql toml lock env png jpg jpeg svg pdf csv log plist xml zip dmg app conf ini vue php gitignore")
    private static let roots = wordSet("usr etc tmp users home var bin opt dev api src source apps applications library volumes")
    private static let programs = wordSet("ls cd git rm cp mv cat grep rg find tar npm npx yarn pnpm bun node python python3 pip swift cargo docker curl ssh make brew gh sed awk head tail less sort uniq wc xargs echo jq kubectl chmod sudo tee diff ps kill claude codex pilot xcodebuild pytest go")
    private static let runs = wordSet("run use type cd ls call try invoke enter")
    private static let dotFiles = wordSet("env gitignore zshrc bashrc npmrc eslintrc editorconfig")
    private static let folders = wordSet("config ssh claude codex github vscode local cache git")
    /// "em dash", "polka dot", "the trailing slash": a thing he talks about, never a symbol.
    private static let nouns = wordSet("em en polka connecting trailing leading extra missing double single second first last final long short little")
    /// Orders that take a package or a file after them: "Install at sign widgets".
    private static let orders = wordSet("install add remove uninstall update upgrade import require use run open edit read check see delete ask ping tell mention tag")

    /// A word, or a symbol said by name: its mark, the words it was said in, and whether a pause stood around it.
    private struct Token {
        var text: String
        var said: [String]?
        var isSymbol: Bool { said != nil }
        /// The punctuation on the end of the symbol's last word, and a comma on its first.
        var mark: String { said.map { Symbols.mark($0.last!) } ?? "" }
        static func word(_ text: String) -> Token { Token(text: text) }
    }

    /// How a symbol sits: joined to what is on its left, on its right, both or neither; nil leaves its name as words.
    private struct Glue: OptionSet {
        let rawValue: Int
        static let left = Glue(rawValue: 1), right = Glue(rawValue: 2)
        static let both: Glue = [.left, .right]
    }

    private static let marks = Rx(#"[.,?!;:)"”…]*$"#), nameShape = Rx(whole: #"(?:https?://|localhost:)?\w[\w.'’@/-]*"#)
    private static func mark(_ word: String) -> String {
        guard let last = word.last, !last.isLetter, !last.isNumber else { return "" }
        return marks.first(in: word)?.text ?? ""
    }
    private static let edges: Set<Character> = [".", ",", "?", "!", ";", ":", "\"", "(", ")", "…", "“", "”"]
    private static func bare(_ word: String) -> String { word.stripped(edges).lowercased().replacingOccurrences(of: "’", with: "'") }

    /// Two-word names become one token.
    private static func tokens(_ words: [String]) -> [Token] {
        var out: [Token] = [], i = 0
        let low = words.map(bare)
        while i < words.count {
            let next = i + 1 < words.count && mark(words[i]).isEmpty ? low[i + 1] : ""
            func add(_ text: String, _ count: Int) { out.append(Token(text: text, said: Array(words[i..<(i + count)]))); i += count }
            if let open = opens[next], ["open", "opening", "left", "close", "closing", "right"].contains(low[i]) {
                add(["open", "opening", "left"].contains(low[i]) ? open : shuts[open]!, 2)
            } else if let sign = signs[low[i]], next == "sign" || next == "symbol" { add(sign, 2) }
            else if low[i] == "forward", next == "slash" { add("/", 2) }
            else if let join = joins[low[i]] { add(join, 1) }
            else if let sign = alone[low[i]] { add(sign, 1) }
            else { out.append(.word(words[i])); i += 1 }
        }
        return out
    }

    private static func joined(_ text: String) -> String {
        var line = Line(tokens(text.pieces))
        guard line.tokens.contains(where: \.isSymbol) else { return text }
        line.spell()
        line.pair()
        line.settle()
        return line.built()
    }

    /// One text's tokens and how each symbol sits.
    private struct Line {
        var tokens: [Token]
        var glue: [Glue?]

        init(_ tokens: [Token]) { self.tokens = tokens; glue = Array(repeating: nil, count: tokens.count) }

        func isSymbol(_ i: Int) -> Bool { tokens.indices.contains(i) && tokens[i].isSymbol }
        func symbol(_ i: Int, _ text: String) -> Bool { isSymbol(i) && tokens[i].text == text }
        func text(_ i: Int) -> String { tokens.indices.contains(i) ? tokens[i].text : "" }
        func low(_ i: Int) -> String { Symbols.bare(text(i)) }
        func isJoined(_ i: Int) -> Bool { isSymbol(i) && glue[i] != nil }
        func stops(_ i: Int) -> Bool { !isSymbol(i) && !Symbols.mark(text(i)).isEmpty }

        /// Whether the word at `i` can be part of a code name.
        func isName(_ i: Int, after: Bool = false) -> Bool {
            guard tokens.indices.contains(i), !isSymbol(i) else { return false }
            let word = text(i), bare = Symbols.bare(word)
            guard Symbols.nameShape.matches(word.strippedEnd([".", ",", "?", "!", ";", ":"])), !Symbols.plain.contains(bare), !word.contains("'") else { return false }
            return !(after && (CleanUp.verbs.contains(bare) || bare.count > 4 && bare.hasSuffix("ed")))
        }

        /// A number word at `i` as its digits: "twenty" after -n.
        mutating func number(_ i: Int) {
            guard tokens.indices.contains(i), !isSymbol(i) else { return }
            let said = low(i), written = Symbols.digits(said)
            if written != said { tokens[i].text = written + Symbols.mark(text(i)) }
        }

        /// "slash v two" as /v2, and "hash sign f f six six zero zero" as #ff6600: code names said letter by letter.
        mutating func spell() {
            func join(_ range: Range<Int>, as text: String) {
                tokens.replaceSubrange(range, with: [.word(text + Symbols.mark(self.text(range.upperBound - 1)))])
            }
            var i = 0
            while i < tokens.count {
                defer { i += 1 }
                if symbol(i, "/"), low(i + 1) == "v", !stops(i + 1), !isSymbol(i + 2) {
                    let number = Symbols.digits(low(i + 2))
                    if number.startsDigit { join((i + 1)..<(i + 3), as: "v" + number) }
                } else if symbol(i, "#") {
                    var colour = "", k = i + 1
                    while k < tokens.count, !isSymbol(k), colour.count < 6 {
                        let piece = Symbols.digits(low(k))
                        guard piece.count == 1, piece.first!.isHexDigit else { break }
                        colour += piece; k += 1
                        if stops(k - 1) { break }
                    }
                    if colour.count == 3 || colour.count == 6 { join((i + 1)..<k, as: colour) }
                }
            }
            glue = Array(repeating: nil, count: tokens.count)
        }

        /// Brackets and backticks, which count only in pairs.
        mutating func pair() {
            for (open, shut) in Symbols.shuts {
                for i in tokens.indices where symbol(i, open) {
                    var depth = 0
                    let end = (i..<tokens.count).first { k in
                        if symbol(k, open) { depth += 1 } else if symbol(k, shut) { depth -= 1; return depth == 0 }
                        return false
                    }
                    guard let end, i == 0 || isSymbol(i - 1) || !Symbols.articles.contains(low(i - 1)) else { continue }
                    let inside = end - i - 1
                    let near = isName(i - 1) && !stops(i - 1) && inside <= 2
                    glue[i] = near && open != "{" ? .both : .right
                    glue[end] = .left
                    if inside == 1 { number(i + 1) }
                }
            }
            let ticks = tokens.indices.filter { symbol($0, "`") }
            guard ticks.count % 2 == 0 else { return }
            let pairs = stride(from: 0, to: ticks.count, by: 2).map { (ticks[$0], ticks[$0 + 1]) }
            guard pairs.allSatisfy({ $1 - $0 > 1 }) else { return }
            for (a, b) in pairs { glue[a] = .right; glue[b] = .left }
        }

        /// Every other symbol, from left to right.
        mutating func settle() {
            var i = 0
            while i < tokens.count {
                guard isSymbol(i), glue[i] == nil else { i += 1; continue }
                i += settle(i)
            }
            // "~" and "*" stay glued to a joiner after them only when that joiner found its word.
            for i in tokens.indices where isSymbol(i) && glue[i] == .right && ["*", "~"].contains(tokens[i].text) && isSymbol(i + 1) {
                if glue[i + 1] == nil {
                    let dotted = symbol(i + 1, "/") && symbol(i + 2, ".") && glue[i + 2] != nil
                    glue[i + 1] = isName(i + 2) || dotted ? .both : nil
                    if glue[i + 1] == nil { glue[i] = nil }
                } else if glue[i + 1] == .right { glue[i + 1] = .both }
            }
        }

        /// Settles the symbol at `i`; how many tokens it took.
        private mutating func settle(_ i: Int) -> Int {
            let sign = tokens[i].text, mark = tokens[i].mark
            let before = i > 0 && !isSymbol(i - 1) ? low(i - 1) : "", next = isSymbol(i + 1) ? "" : low(i + 1)
            let hasBoth = i > 0 && i + 1 < tokens.count
            // Commas on both sides, where he paused around the name.
            let pause = mark == "," && i > 0 && text(i - 1).hasSuffix(",")
            let leftName = isName(i - 1) && (!stops(i - 1) || pause) && !Symbols.nouns.contains(before)
            let rightName = isName(i + 1, after: true) && (mark.isEmpty || pause)
            let talks = i > 0 && !isSymbol(i - 1) && Symbols.articles.contains(before)

            if sign == ".", Symbols.dotFiles.contains(next), !isSymbol(i - 1) { glue[i] = .right; return 1 }
            if sign == ".", symbol(i + 1, "*") { glue[i] = leftName && !talks ? .both : .right; glue[i + 1] = .left; return 2 }
            if sign == "@", symbol(i + 1, "/"), isName(i + 2) { glue[i] = .right; glue[i + 1] = .both; return 2 }
            if sign == "\\", ["n", "t", "r"].contains(next), !Symbols.articles.contains(before), !isSymbol(i - 1), !["means", "stands", "is", "was"].contains(low(i + 2)) { glue[i] = .right; return 1 }
            if sign == "%", ["s", "d", "f"].contains(next), !before.startsDigit, mark.isEmpty { glue[i] = .right; return 1 }
            if sign == "+", before == "chmod", rightName { glue[i] = .right; return 1 }
            if sign == ".", !isSymbol(i - 1), !isSymbol(i + 2), !Symbols.fileEndings.contains(next), !Symbols.domains.contains(next),
               (max(0, i - 4)..<i).contains(where: { Symbols.articles.contains(low($0)) }) { return 1 }
            if sign == "-", symbol(i + 1, "-"), mark.isEmpty, let end = pausedFlag(i) {
                glue[i] = .right; glue[i + 1] = .both
                return end - i
            }
            if !mark.isEmpty, !pause, sign != "%", sign != "*" { return 1 }
            if sign == ".", symbol(i + 1, "."), !talks, symbol(i + 2, "/") {
                glue[i] = i > 0 && isJoined(i - 1) ? .both : .right; glue[i + 1] = .both
                return 2
            }
            if talks { return 1 }

            switch sign {
            case "_", "-", "/", "\\", ".":
                let joined = isJoined(i - 1), short = next.count == 1
                let flagBefore = symbol(i - 2, "-") && glue[i - 2]?.contains(.left) == false && glue[i - 2] != nil && before.count == 1
                let longFlag = joined && (max(0, i - 4)..<i).filter { symbol($0, "-") }.count >= 2
                // "dash r dash i": a letter after a letter flag is one too, even "i" or "a".
                if sign == "-", short, mark.isEmpty, rightName && (!joined && leftName && before.count != 1 || longFlag) || flagBefore {
                    glue[i] = .right
                    number(i + 2)
                } else if sign == "-", Symbols.programs.contains(before) || flagBefore, rightName, next.count <= 3 { glue[i] = .right }
                else if leftName || joined, rightName || isSymbol(i + 1) && ["*", "~", "_", "-", "{", "["].contains(text(i + 1))
                            || sign == "/" && symbol(i + 1, ".") && isName(i + 2, after: true) { glue[i] = .both }
                else if !leftName, rightName {
                    let follows = isSymbol(i + 2) && ["/", "\\", ".", "_", "-"].contains(text(i + 2)) && !stops(i + 1)
                    if ["/", ".", "_"].contains(sign), follows, isName(i + 3, after: true) { glue[i] = .right }
                    else if sign == "/", Symbols.roots.contains(next) || Symbols.runs.contains(before) { glue[i] = .right }
                }
            case "@":
                glue[i] = rightName ? (leftName && !Symbols.orders.contains(before) ? .both : .right) : nil
            case "#":
                // "team hash sign jobs" after a link is its place on the page.
                let onPage = leftName && text(i - 1).contains(".") && text(i - 1).contains("/") || isJoined(i - 2) && symbol(i - 2, "/") && leftName
                glue[i] = rightName ? (onPage ? .both : .right) : next.startsDigit ? .right : nil
            case "$": glue[i] = rightName || next.startsDigit ? .right : nil
            case "%": glue[i] = before.startsDigit ? .left : nil
            case "*":
                glue[i] = isSymbol(i + 1) && [".", "/"].contains(text(i + 1)) ? .right
                    : hasBoth && (before.last?.isNumber == true || before.count == 1) ? [] : nil
            case "~": glue[i] = symbol(i + 1, "/") ? .right : nil
            case "&":
                if symbol(i + 1, "&") { glue[i] = .right; glue[i + 1] = .left; return 2 }
                glue[i] = before.count == 1 && next.count == 1 ? .both : leftName && rightName ? [] : nil
            case "+", "=":
                if sign == "=", symbol(i + 1, "=") {
                    glue[i] = .right; glue[i + 1] = .left
                    number(i + 2)
                    return 2
                }
                guard hasBoth, !isSymbol(i - 1), mark.isEmpty, rightName || next.startsDigit, leftName || before.startsDigit else { return 1 }
                let setting = text(i - 1) == text(i - 1).uppercased() && text(i - 1).contains(where: \.isLetter) || symbol(i - 2, "-")
                glue[i] = sign == "=" && setting ? .both : []
            case "|":
                let command = (max(0, i - 8)..<i).contains { Symbols.programs.contains(low($0)) }
                glue[i] = command && Symbols.programs.contains(next) ? [] : nil
            default: break
            }
            return 1
        }

        /// "dash dash force, dash with, dash lease": a long flag said with pauses. The pauses go when every one of them
        /// stands before another dash; nil when this is no long flag.
        private mutating func pausedFlag(_ i: Int) -> Int? {
            let name = i + 2
            guard tokens.indices.contains(name), !isSymbol(name), !["a", "the", "an"].contains(low(name)) else { return nil }
            var last = name
            while text(last).hasSuffix(","), symbol(last + 1, "-"), tokens[last + 1].mark.isEmpty, !isSymbol(last + 2), low(last + 2).count > 1,
                  !Symbols.articles.contains(low(last + 2)) {
                last += 2
            }
            guard last > name else { return 2 + i }
            for k in stride(from: name, to: last, by: 2) { tokens[k].text = tokens[k].text.strippedEnd([","]); glue[k + 1] = .both }
            if i > 0, !isSymbol(i - 1), Symbols.programs.contains(low(i - 2)) || Symbols.programs.contains(low(i - 1)) { tokens[i - 1].text = text(i - 1).strippedEnd([","]) }
            return last - i
        }

        // MARK: Writing it

        private static let codeMark = Rx(#"[_\-/.\\@]"#), acronym = Rx(whole: "JSON|YAML|HTML|CSS|SQL|API|XML|CSV|PDF|ID|URL")
        private static let ends: Set<Character> = [".", ",", "?", "!", ";", ":"]

        /// The text again, each run of joined tokens at a time, so its case can be settled.
        func built() -> String {
            var out: [String] = [], chain: [(text: String, symbol: Bool)] = [], opensSentence = false, joinsNext = false
            func flush() {
                guard !chain.isEmpty else { return }
                let signs = chain.filter { $0.symbol && $0.text.count == 1 }.map(\.text).joined()
                let parts = chain.filter { !$0.symbol }.map { $0.text.strippedEnd(Self.ends) }
                var body = chain.map(\.text)
                if Self.codeMark.matches(signs) {
                    let shouts = parts.count > 1 && parts.allSatisfy { $0 == $0.uppercased() }
                    for (k, piece) in chain.enumerated() where !piece.symbol && !shouts {
                        let name = piece.text.strippedEnd(Self.ends)
                        if signs.contains("_") || signs.contains("@") || signs.contains("-") && !signs.contains("/") && !signs.contains(".")
                            || k == 0 && opensSentence || Self.acronym.matches(name) { body[k] = piece.text.lowercased() }
                        if name.lowercased() == "readme" { body[k] = piece.text.uppercased() }
                    }
                }
                out.append(body.joined()); chain = []
            }
            for (i, token) in tokens.enumerated() {
                if token.isSymbol, glue[i] == nil { flush(); out += token.said!; joinsNext = false; continue }
                let joins = joinsNext || token.isSymbol && glue[i]!.contains(.left)
                if !joins { flush(); opensSentence = out.last.map { ".?!".contains($0.last ?? " ") } ?? true }
                if joins, token.isSymbol, let last = chain.last, !last.symbol, last.text.hasSuffix(","), !")]}".contains(token.text) {
                    chain[chain.count - 1].text = last.text.strippedEnd([","])
                }
                chain.append((token.text, token.isSymbol))
                if token.isSymbol, !token.mark.isEmpty, token.mark != "," || "*)]}`%".contains(token.text) { chain.append((token.mark, true)) }
                joinsNext = token.isSymbol && glue[i]!.contains(.right)
            }
            flush()
            return out.joined(separator: " ")
        }
    }
}
