import Foundation

/// "Rewrite what I just said, shorter" and "Turn the selected text into a prompt" (spec dictation-clean-up T13): a closed
/// list, never a model. An ask names what it works on, starts its own sentence and ends the take; one short sentence
/// after it may say how. "Rewrite this function so it returns early" names no such thing, so it is typed. The sentences
/// are Tests/DictateTests/Resources/asks.json.
enum Asks {
    /// The ask that ends `take`, and the words before it; nil when the take is text.
    static func found(in take: String) -> (ask: Typed.Ask, before: String)? {
        let take = take.trimmingCharacters(in: .whitespacesAndNewlines)
        for (kind, rule) in rules {
            guard let match = rule.first(in: take) else { continue }
            let how = [match["how"], match["then"]].compactMap { $0.map { thanks.replacing(in: $0, with: "").stripped([" ", ",", ":", ".", "?", "!", "\n"]) } }.filter { !$0.isEmpty }
            if kind == .rewrite, let first = how.first, place.matches(first) { continue }
            let before = match.before.trimmingCharacters(in: .whitespacesAndNewlines)
            let on: Typed.Ask.On = match["selection"] != nil ? .selection : before.isEmpty ? .last : .take
            return (Typed.Ask(kind: kind, on: on, wish: how.isEmpty ? nil : how.joined(separator: ". ")), ended(before))
        }
        return nil
    }

    /// "The build is broken, rewrite what I just said": the comma was the ask's.
    private static func ended(_ text: String) -> String {
        text.hasSuffix(",") || text.hasSuffix(";") ? text.strippedEnd([",", ";", " "]) + "." : text
    }

    private static let target = #"(?:(?<itself>what\s+i(?:'ve|\s+have)?\s+just\s+said|(?:the\s+)?last\s+thing\s+i\s+said|my\s+last\s+(?:sentence|sentences|words|message|dictation|take)|everything\s+i\s+just\s+said|all\s+(?:of\s+)?that\s+i\s+just\s+said)"#
        + #"|(?<selection>(?:(?:the\s+|my\s+)?(?:selected|highlighted)\s+(?:text|words|paragraph|sentence|part)|(?:the\s+|my\s+)selection|(?:the\s+)?(?:text|part)\s+i(?:'ve|\s+have)?\s+(?:just\s+)?(?:selected|highlighted))))"#
    private static let front = #"(?:(?<=^)|(?<=[.?!,;]\s)|(?<=\n))(?:(?:okay|ok|now|please|actually|pilot|so|and|then|right|can\s+you|could\s+you|i'd\s+like\s+you\s+to|i\s+want\s+you\s+to)[,.]?\s+)*"#
    private static let manner = #"(?:as|in|into|so|to|for|but|with|without|using|like|more|less|fewer|much|a\s+(?:bit|little|lot)|shorter|longer|simpler|clearer|friendlier|nicer|politer|warmer|calmer|softer|firmer|better|properly|politely|briefly|formally|half|twice)"#
    private static let stop = #"(?:[.?!]\s+(?<then>(?:(?:and\s+)?(?:make|keep|sound|leave|be|use|no|not|just|only|don't|under|max|maximum|one|two|three|bullet|ask|mention|include|focus)|\#(manner))\b[^.?!]{0,60}))?(?:[.?!,]?\s*(?:please|thanks|thank\s+you))?\s*[.?!]*\s*$"#
    private static let how = #"(?<how>(?:,|:)?\s+(?:\#(manner)|and\s+make)\b[^.?!]*|(?:,|:)\s*[^.?!]{2,80})?"#

    private static let orders: [(Typed.Ask.Kind, String)] = [
        (.prompt, #"(?:turn|make|convert|change|rewrite|transform)\s+\#(target)(?:\s+(?:into|as|to))?\s+(?:(?:a|an|the|one)\s+)?(?:(?:good|better|clear|clean|proper|solid|short|detailed|coding|real)\s+)*prompt(?<how>(?:,|\s)[^.?!]*)?"#),
        (.prompt, #"(?:make|write|build|create)\s+(?:me\s+)?(?:a|the)\s+(?:\w+\s+)?prompt\s+(?:out\s+of|from)\s+\#(target)(?<how>(?:,|\s)[^.?!]*)?"#),
        (.rewrite, #"(?:rewrite|rephrase|reword)\s+\#(target)\#(how)"#),
        (.rewrite, #"make\s+\#(target)\s+(?<how>(?:sound\s+)?(?:more|less|much|a\s+(?:bit|little|lot)|shorter|longer|simpler|clearer|friendlier|nicer|politer|warmer|calmer|softer|firmer|better|polite|formal|friendly|short|brief|casual|professional)\b[^.?!]*)"#),
    ]
    private static let rules: [(kind: Typed.Ask.Kind, rule: Rx)] = orders.map { ($0.0, Rx("(?i)\(front)\($0.1)\(stop)")) }

    private static let thanks = Rx(#"(?i)(?:^|[\s,.])\s*(?:please|thanks|thank\s+you)\s*[.?!]*$"#)
    /// "Rewrite what I just said in the README": a place, not a manner.
    private static let place = Rx(#"(?i)^(?:in|into|to|for|with|as) (?:the|this|that|our|my) (?!style|tone|voice|manner|same|form|past|third|first|present|passive|active)"#)
}
