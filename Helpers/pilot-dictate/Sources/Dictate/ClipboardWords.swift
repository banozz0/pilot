import Foundation

/// Where "my clipboard" stands for what Sven copied (spec dictation-clean-up T11): a closed list, never a model. The
/// helper never sees the clipboard: it answers with the place, and Pilot fills it in. Anywhere else, as in "clear my
/// clipboard" or "my clipboard history", it is words. The sentences are Tests/DictateTests/Resources/clipboard.json.
enum ClipboardWords {
    /// [offset, length] in UTF-16, in order, over the words that stand for the copied text.
    static func places(in text: String) -> [[Int]] {
        guard mention.matches(text) else { return [] }
        var found: [NSRange] = []
        func add(_ rule: Rx, unless not: (Rx.Match) -> Bool = { _ in false }) {
            for match in rule.matches(in: text) where !not(match) {
                guard let range = names.lazy.map({ match.range($0) }).first(where: { $0.location != NSNotFound }) else { continue }
                if !found.contains(where: { NSIntersectionRange($0, range).length > 0 }) { found.append(range) }
            }
        }
        add(paste)
        add(announced) { asks.matches(sentence($0).all) && !gettingWhen.matches($0.text + $0.after) }
        add(alone) { listed.matches(sentence($0).all) }  // "my keyboard, my clipboard and my mouse"
        add(request)
        add(given) { !order.matches(sentence($0).before) }
        add(contents) { match in
            let before = sentence(match).before
            return !(aboutContents.matches(before) || checks.matches(before) && match.after.hasPrefix(" for ") || leadOnly.matches(before) && thenOrder.matches(match.after))
        }
        // "Put the branch name in my clipboard" says where it should go, not what to use.
        add(thing) { match in
            let before = sentence(match).before
            return !aboutThing.matches(before) || places.matches(before) && bareIn.matches(match["clip"]!) && !onward.matches(match.after)
        }
        return found.sorted { $0.location < $1.location }.map { [$0.location, $0.length] }
    }

    /// The group over the words, one name for each way a rule can go.
    private static let names = ["clip", "clipb", "clipc", "clipd", "clipe", "clipf"]
    private static let clip = "my clipboard", mention = Rx("(?i)\\bmy clipboard\\b")
    private static let opening = #"(?:(?<=^)|(?<=[.?!,;:]\s)|(?<=\n))"#
    private static let lead = #"(?:(?:and|then|okay|ok|now|please|just|pilot),?\s+)*"#

    /// "Paste my clipboard here", opening a sentence or a clause.
    private static let paste = Rx(#"(?i)\#(opening)\#(lead)(?<clip>(?:paste|insert)(?:\s+in)?\s+\#(clip)(?:\s+(?:here|in here|there|in|below))?)(?=\s*(?:[.,;:?!…]|$)|\s(?:and|then|but|so)\b)"#)
    /// After a word that announces it: "the error says my clipboard".
    private static let announced = Rx(#"(?i)\b(?:is|are|was|were|called|named|says|said|(?<!\bi )say|reads|this|here's|here is|following|error|message|follows|quote|link|address|command|output|got|get|getting|gives|returns|prints|wrote|writes|with this|(?:answer(?:s|ed)?|respond(?:s|ed)?|repl(?:y|ies|ied)|came\s+back|comes\s+back)\s+with)[,:]?\s+(?<clip>(?:(?<=\b(?:says|reads|prints|returns) )(?:paste|insert)\s+)?\#(clip))(?=\s*(?:[.,;:?!…)]|$)|\s(?:and|but|so|then|when|which|because|after|instead)\b)"#)
    /// On its own between pauses.
    private static let alone = Rx(#"(?i)(?:(?<=^)|(?<=[.?!:,;]\s)|(?<=[-–—]\s)|(?<=\n))(?<clip>\#(clip))(?=\s*(?:[.,;:?!…]|$))"#)
    /// What a request is about: "Summarise my clipboard in one line".
    private static let request = Rx(#"(?i)(?:\b(?:summari[sz]e|explain|translate|compare|check out|look up|add|run|git\s+checkout|checkout|review|proofread|debug|what\s+does|(?:search|look|grep|check|checks|test|tests)(?:\s+[\w']+){0,3}\s+for|(?:rename|change|set|switch)(?:\s+[\w']+){1,4}\s+to|(?:compare|compares|diff|match|matches|replace|fail|fails|failed|failing|starts|ends)(?:\s+[\w']+){0,6}\s+with))\s+(?<clip>\#(clip))(?=\s*(?:[.,;:?!…]|$)|\s(?:in|into|to|with|and|for|against|but|so|when|everywhere|again|on|from|then|if|please|line|instead|mean|like)\b)"#)

    private static let after = #"(?=\s*(?:[.,;:?!…]|$)|\s(?!(?:history|manager|app|is|are|was|has|keeps?|settings?|items?)\b)\w)"#
    /// "Turn my clipboard into a table", "insert my clipboard as the description": an order that says what becomes of it.
    private static let given = Rx(#"(?i)\b(?:(?:turn|convert|make|format|split|break)\s+(?<clip>\#(clip))(?=\s+(?:into|to)\b)|(?:use|insert|paste|add|set|treat|take)\s+(?<clipb>\#(clip))(?=\s+(?:as|for)\b)|(?:check|read|scan|look\s+through|go\s+through)\s+(?<clipc>\#(clip))(?=\s+for\b)|(?:send|post|forward|mail|email)\s+(?<clipd>\#(clip))(?=\s+(?:to|in)\b)|paste\s+(?<clipe>\#(clip))(?=\s+(?:below|under|above|into|at|after|before)\b)|(?:rewrite|rephrase|reword|shorten|sort|simplify|parse|polish|reformat|(?:reply|respond)\s+to|(?:write|draft)\s+(?:[\w']+\s+){1,4}(?:answer|reply|response)\s+to)\s+(?<clipf>\#(clip))\#(after))"#)
    private static let order = Rx(orderStart + "$")
    /// "What's on my clipboard", "the contents of my clipboard": all of it stands for the text.
    private static let contents = Rx(#"(?i)\b(?<clip>(?:(?:what's|what\s+is|whatever's|whatever\s+is|what\s+i(?:'ve\s+got|\s+have|\s+got)|everything|whatever\s+i\s+have)\s+(?:(?:currently|now)\s+)?(?:in|on)|(?:the\s+)?contents?\s+of)\s+\#(clip))\#(after)"#)
    /// "The link in my clipboard": a thing with a name keeps it, "Open the link" and then the text.
    private static let thing = Rx(#"(?i)\b(?:the|this|that|these|those)\s+(?:[\w'-]+\s+){1,4}?(?<clip>(?:(?:(?:that|which)\s+is|(?:that|which)\s+i\s+have|that's|i\s+have|i've\s+got|i\s+got|i(?:'ve)?\s+(?:just\s+)?(?:copied|put))\s+)?(?:in|on|from)\s+\#(clip))\#(after)"#)
    /// The words a request may open with, then what it asks for. Looking at the clipboard itself ("tell me what's on my
    /// clipboard") is none for `contents`.
    private static let orderStart = #"(?i)(?:^|[,;:]\s|\b(?:and|then|so|but)\s)\#(lead)(?:(?:can|could|would|will)\s+you\s+(?:please\s+)?|(?:i\s+want\s+you|i\s+need\s+you|i'd\s+like\s+you|i\s+want|try|remember)\s+to\s+|let's\s+|go\s+and\s+)?"#
    private static let orders = "use|have\\s+a\\s+look|look\\s+at|take|translate|explain|summari[sz]e|review|run|write|send|post|add|put|turn|convert|make|compare|fix|debug|test|parse|format|reformat|rewrite|rephrase|search|look\\s+up|load|fetch|reply|answer|insert|paste|clean|sort|count|extract|create|build|draft|apply|install|call|email|save|change|rename|replace|proofread|shorten|simplify|correct|describe|include|start|validate|refactor|optimi[sz]e|break\\s+down|walk|base|double-check|give|analy[sz]e|reply|quote|import|expand|continue|finish|port|drop|set|combine|merge|split|group|index|feed|treat|work|comment|document|execute|implement|print|store|append|forward|share|lint"
    private static let aboutContents = Rx(orderStart + "(?:\(orders))\\b[^.?!]*$")
    private static let checks = Rx(orderStart + "(?:check|read|scan|search)\\s+$")
    private static let aboutThing = Rx(orderStart + "(?:\(orders)|open|check|read|look|go|visit|follow|find|tell|see|try|download|click|trace|investigate|figure|verify)\\b[^.?!]*$")
    private static let places = Rx(orderStart + "(?:put|save|store|add|paste|insert|drop|set|append|write|print|have|leave|place)\\b[^.?!]*$")
    private static let bareIn = Rx("(?i)^(?:in|on)\\b"), onward = Rx("(?i)^\\s+(?:to|into|as|at|under|below|above|after|before)\\b")
    /// "Whatever is on my clipboard, turn it into a table."
    private static let thenOrder = Rx("(?i)^,\\s+(?:please\\s+)?(?:\(orders))\\b")

    private static let leadOnly = Rx(whole: "(?i)" + lead)
    private static let asks = Rx("(?i)^(?:what|where|which|why|how|whose|who)\\b")
    private static let gettingWhen = Rx("(?i)^getting my clipboard (?:when|after)\\b")
    private static let listed = Rx("(?i)\\bmy (?!clipboard)\\w+(?: \\w+)?,(?: and)? my clipboard|my clipboard,(?: and)? my \\w+")

    /// The sentence a match stands in, and the part of it before the match.
    private static func sentence(_ match: Rx.Match) -> (all: String, before: String) {
        let before = match.before
        let cut = [". ", "? ", "! ", "\n"].compactMap { before.range(of: $0, options: .backwards)?.upperBound }.max() ?? before.startIndex
        return (String(before[cut...]) + match.source.substring(from: match.start), String(before[cut...]))
    }
}
