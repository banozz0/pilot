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
    private static let anyName = Rx(#"(?i)\b(?:underscore|dash|hyphen|slash|backslash|dot|colon|sign|sine|sighn|symbol|paren\w*|par[aei]+ne?s?|parents?|bracket|brace|ampersand|asterisk|pipe|tilde|back ?tick|bac?k?tic|hashtag)\b|[A-Za-z]\.(?:env|gitignore|zshrc|npmrc)\b| (?:at|@) [a-z0-9][\w.-]*\.(?:\#(anyEnding))\b|~[a-z]|\$ [a-z]|- - [a-z]|[a-z]-[a-z]\b|\bmac os\b"#)

    // MARK: The model's own spellings

    private static let spellings: [(Rx, String)] = [
        (#"(?i)@ ?sign/"#, "@/"),
        (#"(?i)(?<!\S)~(?=[a-z][\w.-]*/)"#, "~/"),
        (#"(?i)(?<=slash )asterisk\.(?=[a-z]{1,5}\b)"#, "asterisk dot "),
        (#"(?i)\bmac os\b(?! x\b)"#, "macOS"),
        (#"(?i)([@%])sign\b"#, "$1 sign"),
        (#"(?i)(\b[a-z]\w* underscore \w+)(?: dot |\.)pi\b"#, "$1 dot py"),
    ].map { (Rx($0.0), $0.1) }

    /// "Add.gitignore", never "docs.gitignore"; "grep-r-i"; "- - dry - run".
    private static let dotFile = Rx(#"(?i)(?<![\w.])([a-z]+)(\.(?:env|gitignore|zshrc|npmrc))\b"#)
    private static let letterFlags = Rx("(?i)\\b(\(programs.joined(separator: "|")))((?:-[a-z])+)(?![\\w-])")
    private static let spacedFlag = Rx(#"(?i)(?<!\S)- - ([a-z]+(?: - [a-z]+)*)\b"#)

    /// The speech models' own ways to write what was said, as Whisper and Parakeet did in the plan's test clips. Only what
    /// can be nothing else: how they spell a symbol's name is for `tokens`, which keeps the words.
    private static func heard(_ text: String) -> String {
        var text = dotFile.replacing(in: text) { match in
            let word = match[1]!.lowercased()
            return orders.contains(word) || plain.contains(word) ? match[1]! + " " + match[2]! : match.text
        }
        text = letterFlags.replacing(in: text) { $0[1]! + $0[2]!.replacingOccurrences(of: "-", with: " -") }
        text = spacedFlag.replacing(in: text) { "--" + $0[1]!.replacingOccurrences(of: " - ", with: "-") }
        return spellings.reduce(text) { text, rule in
            let source = text as NSString
            return rule.0.regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: source.length), withTemplate: rule.1)
        }
    }

    // MARK: Emails and links

    private static let endings = "com org net io dev app co ai uk de eu fr nl mt sh gg edu gov"
    private static let domains = wordSet(endings)
    private static let anyEnding = endings.pieces.sorted { $0.count > $1.count }.joined(separator: "|")
    private static let word = #"[A-Za-z0-9]\w*"#
    private static let notMail = plain.union(wordSet("look hosted live running available lives found docs page site shop stock order register vote apply donate subscribe join book buy sale store sign signup start work pay price version meet find check visit see served deployed api server app sits stays landing demo now again login arrive download upload use browse search play watch read learn chat call talk wait go stay look looking copy message link list address email mail inbox newsletter form board list wrong broken down up online offline missing blocked invalid new old free open closed ready gone full set fine back people everyone everybody someone somebody anyone anybody friends customers users staff all others members"))
    private static let roles = wordSet("support info hello billing noreply no-reply")
    /// The words right before a name that announce its address: "email", "send it to", "my address is", "sign up as". Never
    /// "the message", and never "send the link to", where a verb can follow.
    private static let announced = Rx(#"(?i)(?:^|[\s,])(?:(?<!\b(?:the|a|an|my|your|his|her|our|their|this|that|any|no) )(?:e-?mail|mail|b?cc|contact|invite|ping|message|copy in)|write to"#
        + #"|(?:sen[dt]|sends|forward(?:ed)?|e-?mail(?:ed)?|mail(?:ed)?|reply|wrote|write)(?: (?:it|this|that|them))? to"#
        + #"|(?:e-?mail|address|inbox|contact)(?: (?:is|was|to|from)|:)|(?:sign|log)(?:ed|ing|ged|ging)? ?(?:in|up) (?:as|with)),? $"#)
    private static let copied = Rx(#"(?i)(?:^|[\s,])copy $"#), nextMail = Rx(whole: "(?i),? (?:and|or|not|but not|to|with|instead of)(?: (?:to|in))? ")
    private static let isAddress = Rx(#"(?i)^ (?:bounced\b|(?:is|was) (?:the|my|his|her|our|their|an?) (?:[\w-]+ )?(?:address|e-?mail|inbox)\b)"#)

    private static let scheme = Rx(#"(?i)\b(https?|h t t p s|h t t p),? colon,? (?:(?:forward )?slash,? (?:forward )?slash|//) ?"#)
    private static let www = Rx(#"(?i)\bw ?w ?w dot "#)
    private static let domain = Rx(#"(?i)(?<![\w@.])((?:https?://)?(?:www\.)?\#(word)(?: (?:dot|dash|hyphen) \#(word))*?) dot (\#(anyEnding))(?: dot (uk|au|mt|nz))?(?![\w'])"#)
    private static let dot = Rx("(?i) dot "), dash = Rx("(?i) (?:dash|hyphen) "), underscore = Rx("(?i) underscore "), plus = Rx("(?i) plus ")
    private static let plusSign = Rx(#"(?i) plus (?:sign|sine|sighn) (?=\w+ at )"#)
    private static let mail = Rx(#"(?i)(?<![\w.@])(\#(word)(?:(?:\.|(?<=\bno)-)\#(word))*(?: (?:dot|underscore|dash|hyphen|plus) \#(word))*(?: (?:\d+|\#(Numbers.pattern)))?) (?:at|@) (?:(?:sign|sine|sighn) )?(\#(word)(?:[.-]\#(word))*\.(?:\#(anyEnding)))(?!\w)"#)
    private static let joiner = Rx("(?i) (?:dot|underscore|dash|hyphen|plus) ")
    private static let gapInMail = Rx(#"(?<=[A-Za-z]) (?=\d)"#), numeralAtEnd = Rx("(?i)(?:^|(?<=[ _.+-]))\(Numbers.pattern)$")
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
        var lastMail = 0
        text = mail.replacing(in: text) { match in
            var name = match[1]!
            let number = numeralAtEnd.first(in: name)
            let simple = !joiner.matches(name) && !name.contains(".") && !name.contains("_")
            if simple {
                // One plain word before "at" ("stock at", "version 2 at") is an address only when it is a role, or where the
                // words right beside it announce one; what else the sentence says proves nothing ("a code to use at").
                let word = name.pieces[0].lowercased(), whole = match.before, before = String(whole[whole.lastSentence...])
                let numbered = number != nil || name.contains(where: \.isNumber)
                let next = lastMail > 0 && nextMail.matches(match.source.substring(with: NSRange(lastMail..<match.start)))
                guard !notMail.contains(word), roles.contains(word) || next || announced.matches(before)
                        || numbered && copied.matches(before) || before.isEmpty && isAddress.matches(match.after) else { return match.text }
            }
            lastMail = match.end
            if let number, number.start > 0 { name = number.before + Numbers.digits(number.text) }
            name = dash.replacing(in: underscore.replacing(in: dot.replacing(in: name, with: "."), with: "_"), with: "-")
            name = gapInMail.replacing(in: plus.replacing(in: name, with: "+"), with: "")
            return (name + "@" + match[2]!).lowercased()
        }
        return localhost.replacing(in: text) { "localhost:" + $0[1]! }
    }

    // MARK: Symbols

    private static let joins = ["underscore": "_", "dash": "-", "hyphen": "-", "slash": "/", "backslash": "\\", "dot": "."]
    private static let signs = ["at": "@", "hash": "#", "dollar": "$", "percent": "%", "plus": "+", "equals": "=", "equal": "=", "=": "=", "@": "@", "%": "%", "harsh": "#"]
    private static let alone = ["ampersand": "&", "asterisk": "*", "pipe": "|", "tilde": "~", "backtick": "`", "backtic": "`", "bactic": "`", "bacctic": "`", "hashtag": "#"]
    private static let signNames = wordSet("sign symbol sine sighn")
    private static let folders = wordSet("folder folders directory window page tab element process node account company view category evening menu item record component project")
    private static let opens = ["bracket": "[", "brace": "{"], paren = Rx(whole: "par[aei]+ne?s?|parents?|parenthes[ie]s")
    private static let openers = wordSet("open opening left"), closers = wordSet("close closing right")
    private static let shuts = ["(": ")", "[": "]", "{": "}"]
    /// Before a symbol's name these say he talks about it: "the dash", "one dot".
    private static let articles = wordSet("a an the this that these those each every one no another any some my your his her its our their which what and or")
    static let plain = articles.union(wordSet("i you he she we they it me him us them of in on at to for from by with as is are was were be been am has have had do does did will would can could should may might must if when while because but so than then there here not just only also very into over under between before after about within without"))
    private static let fileEndings = wordSet("swift py js ts tsx jsx json yaml yml md txt html css scss sh rb go rs c h cpp java kt sql toml lock env png jpg jpeg svg pdf csv log plist xml zip dmg app conf ini vue php gitignore")
    private static let roots = wordSet("usr etc tmp users home var bin opt dev api src source apps applications library volumes")
    private static let programs = wordSet("ls cd git rm cp mv cat grep rg find tar npm npx yarn pnpm bun node python python3 pip swift cargo docker curl ssh make brew gh sed awk head tail less sort uniq wc xargs echo jq kubectl chmod sudo tee diff ps kill claude codex pilot xcodebuild pytest go")
    /// Programs whose names are plain words as well: "make slash check strict".
    private static let english = wordSet("make find less sort cat head tail echo go node swift kill pilot claude")
    private static let runs = wordSet("run use type cd ls call try invoke enter")
    private static let dotFiles = wordSet("env gitignore zshrc bashrc npmrc eslintrc editorconfig")
    /// "em dash", "polka dot", "the trailing slash": a thing he talks about, never a symbol.
    private static let nouns = wordSet("em en polka mad connecting trailing leading extra missing double single second first last final long short little")
    /// "Slash commands", "dot notation": with no other symbol around, the name of a thing.
    private static let compounds = ["/": wordSet("command commands"), ".": wordSet("notation files product products character characters"), "\\": wordSet("path paths")]
    /// Beside them "fix slash login" and "dry dash run" are names.
    private static let codeTalk = wordSet("branch flag flags folder directory file files path repo repository module header script argument url endpoint variable slug config parameter rename checkout")
    /// Orders that take a package or a file after them: "Install at sign widgets".
    private static let orders = wordSet("install add remove uninstall update upgrade import require use run open edit read check see delete ask ping tell mention tag")

    /// A word, or a symbol said by name: its mark, the words it was said in, and how it sits.
    private struct Token {
        var text: String
        var said: [String]?
        /// nil leaves its name as words.
        var glue: Glue?
        var isSymbol: Bool { said != nil }
        /// The punctuation on the end of the symbol's last word, and a comma on its first.
        var mark: String { said.map { Symbols.mark($0.last!) } ?? "" }
    }

    /// How a symbol sits: joined to what is on its left, on its right, both or neither.
    private struct Glue: OptionSet {
        let rawValue: Int
        static let left = Glue(rawValue: 1), right = Glue(rawValue: 2)
        static let both: Glue = [.left, .right]
    }

    private static let numberedFlag = Rx(whole: #"[a-z]\d+"#)
    private static let marks = Rx(#"[.,?!;:)"”…]*$"#), nameShape = Rx(whole: #"(?:https?://|localhost:)?\w[\w.'’@/-]*"#)
    private static func mark(_ word: String) -> String {
        guard let last = word.last, !last.isLetter, !last.isNumber else { return "" }
        return marks.first(in: word)?.text ?? ""
    }

    /// Two-word names become one token.
    private static func tokens(_ words: [String]) -> [Token] {
        var out: [Token] = [], i = 0
        let low = words.map(CleanUp.bare)
        while i < words.count {
            let next = i + 1 < words.count && mark(words[i]).isEmpty ? low[i + 1] : ""
            func add(_ text: String, _ count: Int) { out.append(Token(text: text, said: Array(words[i..<(i + count)]))); i += count }
            let isOpener = openers.contains(low[i])
            if isOpener || closers.contains(low[i]), let open = opens[next] ?? (paren.matches(next) && !(i + 2 < low.count && folders.contains(low[i + 2])) ? "(" : nil) { add(isOpener ? open : shuts[open]!, 2) }
            else if let sign = signs[low[i]], signNames.contains(next) { add(sign, 2) }
            else if low[i] == "back", next == "tick" || next == "tic" { add("`", 2) }
            else if words[i] == "$" { add("$", 1) }
            else if low[i] == "forward", next == "slash" { add("/", 2) }
            else if let join = joins[low[i]] { add(join, 1) }
            else if let sign = alone[low[i]] { add(sign, 1) }
            else { out.append(Token(text: words[i])); i += 1 }
        }
        return out
    }

    private static func joined(_ text: String) -> String {
        var line = Line(tokens: tokens(text.pieces))
        guard line.tokens.contains(where: \.isSymbol) else { return text }
        line.spell()
        line.pair()
        line.settle()
        return line.built()
    }

    /// One text's tokens.
    private struct Line {
        var tokens: [Token]

        func isSymbol(_ i: Int) -> Bool { tokens.indices.contains(i) && tokens[i].isSymbol }
        func symbol(_ i: Int, _ text: String) -> Bool { isSymbol(i) && tokens[i].text == text }
        func text(_ i: Int) -> String { tokens.indices.contains(i) ? tokens[i].text : "" }
        func low(_ i: Int) -> String { CleanUp.bare(text(i)) }
        func isJoined(_ i: Int) -> Bool { isSymbol(i) && tokens[i].glue != nil }
        func stops(_ i: Int) -> Bool { !isSymbol(i) && !Symbols.mark(text(i)).isEmpty }

        /// Whether the word at `i` can be part of a code name.
        func isName(_ i: Int, after: Bool = false) -> Bool {
            guard tokens.indices.contains(i), !isSymbol(i) else { return false }
            let word = text(i), bare = CleanUp.bare(word)
            guard Symbols.nameShape.matches(word.strippedEnd([".", ",", "?", "!", ";", ":"])), !Symbols.plain.contains(bare), !word.contains("'") else { return false }
            return !(after && CleanUp.isVerb(bare))
        }

        /// A number word at `i` as its digits: "twenty" after -n.
        mutating func number(_ i: Int) {
            guard tokens.indices.contains(i), !isSymbol(i) else { return }
            let said = low(i), written = Numbers.digits(said)
            if written != said { tokens[i].text = written + Symbols.mark(text(i)) }
        }

        /// "slash v two" as /v2, and "hash sign f f six six zero zero" as #ff6600: code names said letter by letter.
        mutating func spell() {
            func join(_ range: Range<Int>, as text: String) {
                tokens.replaceSubrange(range, with: [Token(text: text + Symbols.mark(self.text(range.upperBound - 1)))])
            }
            var i = 0
            while i < tokens.count {
                defer { i += 1 }
                if symbol(i, "/"), low(i + 1) == "v", !stops(i + 1), !isSymbol(i + 2) {
                    let number = Numbers.digits(low(i + 2))
                    if number.startsDigit { join((i + 1)..<(i + 3), as: "v" + number) }
                } else if symbol(i, "#") {
                    var colour = "", k = i + 1
                    while k < tokens.count, !isSymbol(k), colour.count < 6 {
                        let piece = Numbers.digits(low(k))
                        guard piece.count == 1, piece.first!.isHexDigit else { break }
                        colour += piece; k += 1
                        if stops(k - 1) { break }
                    }
                    if colour.count == 3 || colour.count == 6 { join((i + 1)..<k, as: colour) }
                }
            }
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
                    tokens[i].glue = near && open != "{" ? .both : .right
                    tokens[end].glue = .left
                    if inside == 1 { number(i + 1) }
                }
            }
            let ticks = tokens.indices.filter { symbol($0, "`") }
            guard ticks.count % 2 == 0 else { return }
            let pairs = stride(from: 0, to: ticks.count, by: 2).map { (ticks[$0], ticks[$0 + 1]) }
            guard pairs.allSatisfy({ $1 - $0 > 1 }) else { return }
            for (a, b) in pairs { tokens[a].glue = .right; tokens[b].glue = .left }
        }

        /// Every other symbol, from left to right.
        mutating func settle() {
            for i in tokens.indices where isSymbol(i) && tokens[i].glue == nil { settle(i) }
            // "~" and "*" stay glued to a joiner after them only when that joiner found its word.
            for i in tokens.indices where isSymbol(i) && tokens[i].glue == .right && ["*", "~"].contains(tokens[i].text) && isSymbol(i + 1) {
                if tokens[i + 1].glue == nil {
                    let dotted = symbol(i + 1, "/") && symbol(i + 2, ".") && tokens[i + 2].glue != nil
                    tokens[i + 1].glue = isName(i + 2) || dotted ? .both : nil
                    if tokens[i + 1].glue == nil { tokens[i].glue = nil }
                } else if tokens[i + 1].glue == .right { tokens[i + 1].glue = .both }
            }
        }

        private func isEnding(_ word: String) -> Bool { Symbols.fileEndings.contains(word) || Symbols.domains.contains(word) }

        /// Whether the "dash", "slash" or "dot" at `i` joins a code name. The name itself says so (two symbols, or a part that
        /// looks like code), or the word beside it does ("the branch fix slash login", "is called", "cd src slash main");
        /// what else the sentence talks about proves nothing: "a quick dash home for the package".
        private func isCode(_ i: Int) -> Bool {
            var from = i - 1, to = i + 1
            while isSymbol(from - 1), from >= 2 { from -= isSymbol(from - 2) ? 1 : 2 }
            while isSymbol(to + 1), to + 2 < tokens.count, !stops(to) { to += isSymbol(to + 2) ? 1 : 2 }
            if (from...to).contains(where: { k in k != i && (isSymbol(k) ? tokens[k].mark.isEmpty : looksLikeCode(k)) }) { return true }
            if Symbols.codeTalk.contains(low(to + 1)), !stops(to) { return true }
            // "is called", "should be named", "rename the branch to".
            var k = from - 1
            while k >= 0, !stops(k), ["is", "be", "to", "called", "named", "it"].contains(low(k)) {
                if ["called", "named"].contains(low(k)) { return true }
                k -= 1
            }
            guard k >= 0, !stops(k), !isSymbol(k) else { return false }
            if Symbols.codeTalk.contains(low(k)) { return true }
            // A command: from its program on, no plain word.
            while k >= 0, !isSymbol(k), !stops(k), !Symbols.plain.contains(low(k)) {
                if Symbols.programs.contains(low(k)), !Symbols.english.contains(low(k)) { return true }
                k -= 1
            }
            return false
        }

        /// "v2", "store.go", "src/main", "retry_limit"; never "500", "p.m." or "and/or".
        private func looksLikeCode(_ i: Int) -> Bool {
            let word = text(i).strippedEnd(Self.ends)
            return word.contains("_") || Self.codeWord.matches(word) || word.contains(where: \.isNumber) && word.contains(where: \.isLetter) && !Self.measure.matches(word)
        }

        /// Settles the symbol at `i`, and those after it that belong to it.
        private mutating func settle(_ i: Int) {
            let sign = tokens[i].text, mark = tokens[i].mark
            let before = i > 0 && !isSymbol(i - 1) ? low(i - 1) : "", next = isSymbol(i + 1) ? "" : low(i + 1)
            // Commas on both sides, where he paused around the name.
            let pause = mark == "," && i > 0 && text(i - 1).hasSuffix(",")
            let leftName = isName(i - 1) && (!stops(i - 1) || pause) && !Symbols.nouns.contains(before)
            let rightName = isName(i + 1, after: true) && (mark.isEmpty || pause)
            let talks = Symbols.articles.contains(before)

            if Symbols.compounds[sign]?.contains(next) == true, !isJoined(i - 2), !isSymbol(i + 2) { return }
            if sign == ".", Symbols.dotFiles.contains(next), !isSymbol(i - 1) { tokens[i].glue = .right; return }
            if sign == ".", symbol(i + 1, "*") { tokens[i].glue = leftName ? .both : .right; tokens[i + 1].glue = .left; return }
            if sign == "@", symbol(i + 1, "/"), isName(i + 2) { tokens[i].glue = .right; tokens[i + 1].glue = .both; return }
            if sign == "\\", ["n", "t", "r"].contains(next), !talks, !isSymbol(i - 1), !CleanUp.verbs.contains(low(i + 2)), low(i + 2) != "stands" { tokens[i].glue = .right; return }
            if sign == "%", ["s", "d", "f"].contains(next), !before.startsDigit, mark.isEmpty { tokens[i].glue = .right; return }
            if sign == "+", before == "chmod", rightName { tokens[i].glue = .right; return }
            if sign == ".", !isSymbol(i - 1), !isSymbol(i + 2), !isEnding(next),
               (max(0, i - 4)..<i).contains(where: { Symbols.articles.contains(low($0)) }) { return }
            if sign == "-", symbol(i + 1, "-"), mark.isEmpty, isLongFlag(i) { return }
            if !mark.isEmpty, !pause, sign != "%", sign != "*" { return }
            if sign == ".", symbol(i + 1, "."), !talks, symbol(i + 2, "/") {
                tokens[i].glue = i > 0 && isJoined(i - 1) ? .both : .right; tokens[i + 1].glue = .both
                return
            }
            if talks { return }

            switch sign {
            case "_", "-", "/", "\\", ".":
                let joined = isJoined(i - 1), numbered = sign == "-" && Symbols.numberedFlag.matches(next), short = next.count == 1 || numbered
                let flagBefore = symbol(i - 2, "-") && tokens[i - 2].glue?.contains(.left) == false && before.count == 1
                let longFlag = joined && (max(0, i - 4)..<i).filter { symbol($0, "-") }.count >= 2
                // "dash r dash i": a letter after a letter flag is one too, even "i" or "a".
                if sign == "-", short, mark.isEmpty, rightName && (!joined && leftName && before.count != 1 && isCode(i) || longFlag) || flagBefore {
                    tokens[i].glue = .right
                    if numbered { tokens[i + 1].text.insert(" ", at: text(i + 1).index(after: text(i + 1).startIndex)) }  // "-n20"
                    number(i + 2)
                } else if sign == "-", Symbols.programs.contains(before) || flagBefore, rightName, next.count <= 3 { tokens[i].glue = .right }
                else if leftName || joined, rightName || isSymbol(i + 1) && ["*", "~", "_", "-", "{", "["].contains(text(i + 1))
                            || sign == "/" && symbol(i + 1, ".") && isName(i + 2, after: true) {
                    tokens[i].glue = joined || sign == "_" || sign == "." && isEnding(next) || isCode(i) ? .both : nil
                }
                else if rightName {
                    let follows = isSymbol(i + 2) && ["/", "\\", ".", "_", "-"].contains(text(i + 2)) && !stops(i + 1)
                    if ["/", ".", "_"].contains(sign), follows, isName(i + 3, after: true) { tokens[i].glue = .right }
                    else if sign == "/", Symbols.roots.contains(next) || Symbols.runs.contains(before) { tokens[i].glue = .right }
                }
            case "@":
                tokens[i].glue = rightName ? (leftName && !Symbols.orders.contains(before) ? .both : .right) : nil
            case "#":
                // "team hash sign jobs" after a link is its place on the page.
                let onPage = leftName && text(i - 1).contains(".") && text(i - 1).contains("/") || isJoined(i - 2) && symbol(i - 2, "/") && leftName
                tokens[i].glue = rightName ? (onPage ? .both : .right) : next.startsDigit ? .right : nil
            // "$ npm install" is a prompt.
            case "$" where Symbols.programs.contains(next) || next == "dollar": break
            case "$": tokens[i].glue = (rightName || next.startsDigit) && !before.startsDigit ? .right : nil
            case "%": tokens[i].glue = before.startsDigit ? .left : nil
            case "*":
                tokens[i].glue = isSymbol(i + 1) && [".", "/"].contains(text(i + 1)) ? .right
                    : i + 1 < tokens.count && !stops(i - 1) && (before.last?.isNumber == true || before.count == 1) ? [] : nil
            case "~": tokens[i].glue = symbol(i + 1, "/") ? .right : nil
            case "&":
                if symbol(i + 1, "&") { tokens[i].glue = .right; tokens[i + 1].glue = .left; return }
                tokens[i].glue = before.count == 1 && next.count == 1 ? .both : leftName && rightName ? [] : nil
            case "+", "=":
                if sign == "=", symbol(i + 1, "=") {
                    tokens[i].glue = .right; tokens[i + 1].glue = .left
                    number(i + 2)
                    return
                }
                guard mark.isEmpty, rightName || next.startsDigit, leftName || before.startsDigit else { return }
                let setting = text(i - 1) == text(i - 1).uppercased() && text(i - 1).contains(where: \.isLetter) || symbol(i - 2, "-")
                tokens[i].glue = sign == "=" && setting ? .both : []
            case "|":
                let command = (max(0, i - 8)..<i).contains { Symbols.programs.contains(low($0)) }
                tokens[i].glue = command && Symbols.programs.contains(next) ? [] : nil
            default: break
            }
        }

        /// Whether "dash dash" at `i` opens a long flag, which it then settles. Said with pauses ("dash dash force, dash with,
        /// dash lease") it loses them, when every one stands before another dash.
        private mutating func isLongFlag(_ i: Int) -> Bool {
            let name = i + 2
            guard tokens.indices.contains(name), !isSymbol(name), !["a", "the", "an"].contains(low(name)) else { return false }
            tokens[i].glue = .right; tokens[i + 1].glue = .both
            var last = name
            while text(last).hasSuffix(","), symbol(last + 1, "-"), tokens[last + 1].mark.isEmpty, !isSymbol(last + 2), low(last + 2).count > 1,
                  !Symbols.articles.contains(low(last + 2)) {
                last += 2
            }
            guard last > name else { return true }
            for k in stride(from: name, to: last, by: 2) { tokens[k].text = tokens[k].text.strippedEnd([","]); tokens[k + 1].glue = .both }
            if i > 0, !isSymbol(i - 1), Symbols.programs.contains(low(i - 2)) || Symbols.programs.contains(low(i - 1)) { tokens[i - 1].text = text(i - 1).strippedEnd([","]) }
            return true
        }

        // MARK: Writing it

        private static let codeWord = Rx(#"\w{2,}\.\w|\w\.\w{2,}|^[~.]?/|/.*[/.]"#), measure = Rx(whole: #"(?i)\d+(?:am|pm|st|nd|rd|th|k|m|s|x|%|kg|km|cm|mm|gb|mb)"#)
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
                        if signs.contains("_") || signs.contains("@") || chain[0].text == "-"
                            || k == 0 && opensSentence || Self.acronym.matches(name) { body[k] = piece.text.lowercased() }
                        if name.lowercased() == "readme" { body[k] = piece.text.uppercased() }
                    }
                }
                out.append(body.joined()); chain = []
            }
            for (i, token) in tokens.enumerated() {
                if token.isSymbol, tokens[i].glue == nil { flush(); out += token.said!; joinsNext = false; continue }
                let joins = joinsNext || token.isSymbol && tokens[i].glue!.contains(.left)
                if !joins { flush(); opensSentence = out.last.map { ".?!".contains($0.last ?? " ") } ?? true }
                if joins, token.isSymbol, let last = chain.last, !last.symbol, last.text.hasSuffix(",") {
                    chain[chain.count - 1].text = last.text.strippedEnd([","])
                }
                chain.append((token.text, token.isSymbol))
                let paused = isSymbol(i + 1) && tokens[i + 1].glue?.contains(.left) == true || !"*)]}`%".contains(token.text)
                if token.isSymbol, !token.mark.isEmpty, token.mark != "," || !paused { chain.append((token.mark, true)) }
                joinsNext = token.isSymbol && tokens[i].glue!.contains(.right)
            }
            flush()
            return out.joined(separator: " ")
        }
    }
}
