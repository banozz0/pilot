import Foundation

/// Blocking ads, trackers and cookie banners in a web app (spec pilot-web-apps T10): a filter list downloaded from its
/// authors when its switch goes on, never bundled in Pilot, turned into WebKit content rules by Pilot's own converter.
/// The list is someone else's file, fetched over the network, so the converter takes two plain forms only, `||host^`
/// (block the host and its subdomains) and `##selector` (hide what matches on every page), and checks each: a host of
/// letters, digits, dots and dashes; a selector of plain ASCII with no braces or backslash and none of the extended
/// syntax other blockers add. Everything else is skipped and counted. The rules go to WebKit as JSON, which escapes them.
public enum ContentBlocking {
    public struct List: Sendable, Equatable {
        /// The setting's own word: ads, trackers, cookies.
        public let id: String
        public let name: String
        public let url: URL
    }

    /// One per switch, HTTPS only (Open question 5).
    public static let lists = [
        List(id: "ads", name: "EasyList", url: URL(string: "https://easylist.to/easylist/easylist.txt")!),
        List(id: "trackers", name: "EasyPrivacy", url: URL(string: "https://easylist.to/easylist/easyprivacy.txt")!),
        List(id: "cookies", name: "Fanboy's Cookiemonster", url: URL(string: "https://secure.fanboy.co.nz/fanboy-cookiemonster.txt")!),
    ]

    /// The lists an app's switches turn on.
    public static func enabled(_ settings: WebAppSettings) -> [List] {
        let on = ["ads": settings.blockAds, "trackers": settings.blockTrackers, "cookies": settings.blockCookies]
        return lists.filter { on[$0.id] == true }
    }

    /// A downloaded list older than this is fetched again at launch.
    public static let refreshAfter: TimeInterval = 7 * 24 * 3600
    /// A list bigger than this is refused (EasyList is about 2 MB).
    public static let maxListBytes = 16 << 20

    /// A download's body read as it comes, for lists and extensions alike: nil the moment it would pass `maxBytes`, or
    /// at once when its stated length (`expected`, -1 when unknown) already does, so a server sending more is never
    /// held whole.
    @inlinable public static func capped<Bytes: AsyncSequence>(_ bytes: Bytes, expected: Int64, maxBytes: Int) async throws -> Data?
    where Bytes.Element == UInt8 {
        guard expected <= Int64(maxBytes) else { return nil }
        var data = Data()
        data.reserveCapacity(Int(max(0, expected)))
        for try await byte in bytes {
            guard data.count < maxBytes else { return nil }
            data.append(byte)
        }
        return data
    }

    /// Rules per compiled WebKit list; a longer filter list is split (Safari's limit per content blocker is 150,000).
    public static let rulesPerList = 50_000

    /// One WebKit content rule, as WKContentRuleListStore reads it.
    public struct Rule: Codable, Equatable, Sendable {
        public struct Trigger: Codable, Equatable, Sendable {
            public let urlFilter: String
            enum CodingKeys: String, CodingKey { case urlFilter = "url-filter" }
        }
        public struct Action: Codable, Equatable, Sendable {
            public let type: String
            public let selector: String?
        }
        public let trigger: Trigger
        public let action: Action
    }

    public struct Converted: Equatable, Sendable {
        public var rules: [Rule] = []
        /// Lines of a form the converter does not take; comments and blank lines are not counted.
        public var skipped = 0
    }

    public static func convert(_ list: String) -> Converted {
        var out = Converted()
        for raw in list.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("[") { continue }
            if let rule = blockRule(line) ?? hidingRule(line) { out.rules.append(rule) } else { out.skipped += 1 }
        }
        return out
    }

    /// `||ads.example^`: every URL on that host or under it.
    static func blockRule(_ line: String) -> Rule? {
        guard line.hasPrefix("||"), line.hasSuffix("^") else { return nil }
        let host = line.dropFirst(2).dropLast().lowercased()
        guard host.wholeMatch(of: /[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+/) != nil else { return nil }
        let pattern = "^[^:]+://+([^:/]+\\.)?" + host.replacingOccurrences(of: ".", with: "\\.") + "[:/]"
        return Rule(trigger: .init(urlFilter: pattern), action: .init(type: "block", selector: nil))
    }

    /// Other blockers' extended selectors, which WebKit's CSS does not know.
    static let extendedSyntax = [":-abp-", ":has-text(", ":contains(", ":xpath(", ":style(", ":upward(", ":remove(",
                                 ":matches-", ":min-text-length(", ":watch-attr(", ":others(", ":if(", ":if-not(",
                                 ":nth-ancestor(", ":shadow"]

    /// `##.banner`: hide what matches, on every page.
    static func hidingRule(_ line: String) -> Rule? {
        guard line.hasPrefix("##") else { return nil }
        let selector = String(line.dropFirst(2))
        guard !selector.isEmpty, !selector.hasPrefix("+js("), !selector.hasPrefix("^"),
              selector.unicodeScalars.allSatisfy({ (0x20...0x7E).contains($0.value) && !"{}\\".unicodeScalars.contains($0) }),
              !extendedSyntax.contains(where: selector.contains) else { return nil }
        return Rule(trigger: .init(urlFilter: ".*"), action: .init(type: "css-display-none", selector: selector))
    }

    /// The rules in WebKit lists of at most `rulesPerList` each, as the JSON each is compiled from.
    public static func encoded(_ rules: [Rule]) -> [String] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return stride(from: 0, to: rules.count, by: rulesPerList).compactMap { start in
            let part = rules[start..<min(start + rulesPerList, rules.count)]
            return (try? encoder.encode(Array(part))).map { String(decoding: $0, as: UTF8.self) }
        }
    }

    /// Where an app's downloaded lists and compiled rules live, beside its extensions (ExtensionCatalogue).
    public static func folder(in power: URL) -> URL { power.appending(path: "Blocking", directoryHint: .isDirectory) }
}
