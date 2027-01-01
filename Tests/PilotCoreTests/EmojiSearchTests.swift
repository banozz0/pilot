import Testing
import Foundation
@testable import PilotCore

/// Card agent-bo-95422931: emoji found by name or keyword at the menu's root, ranked by frecency.
@Suite("Emoji search")
struct EmojiSearchTests {
    static let packaging = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Packaging")
    static let shipped = Self.packaging.appending(path: "emoji.json")
    static let all: [Emoji] = (try? EmojiSearch.parse(Data(contentsOf: shipped))) ?? []

    static func emoji(_ rows: [MenuEntry]) -> [String] {
        rows.compactMap { if case .emoji(let e) = $0.target { e } else { nil } }
    }

    @Test("The bundled list parses to gemoji's 1870 emoji, and gemoji's MIT and CLDR's Unicode notices ship beside it")
    func bundled() throws {
        #expect(Self.all.count == 1870)
        let licence = try String(contentsOf: Self.packaging.appending(path: "gemoji-LICENSE.txt"), encoding: .utf8)
        #expect(licence.contains("Copyright (c) 2019 GitHub, Inc.") && licence.contains("Permission is hereby granted, free of charge"))
        let cldr = try String(contentsOf: Self.packaging.appending(path: "CLDR-LICENSE.txt"), encoding: .utf8)
        #expect(cldr.contains("UNICODE LICENSE V3") && cldr.contains("Copyright ©"))
    }

    /// What people type, and the emoji that has to be among the first three (Sven, 2026-12-31).
    static let meant: [(String, String)] = [
        ("like", "👍"), ("sexy", "🌶️"), ("sexy", "🔥"), ("sexy", "😏"), ("lol", "😂"), ("love", "❤️"), ("luv", "❤️"), ("fire", "🔥"), ("money", "💰"),
        ("party", "🎉"), ("tired", "😴"), ("sad", "😢"), ("angry", "😡"), ("ok", "👌"), ("sorry", "🙏"), ("thanks", "🙏"), ("thx", "🙏"),
        ("thanx", "🙏"), ("thank you", "🙏"), ("cool", "😎"), ("gross", "🤢"), ("drunk", "🥴"), ("workout", "💪"), ("gym", "💪"),
        ("hungry", "🤤"), ("breakfast", "🍳"), ("coffee", "☕"), ("beer", "🍺"), ("yes", "✅"), ("no", "❌"), ("bruh", "🤦"), ("slay", "💅"),
        ("goat", "🐐"), ("dead", "💀"), ("wtf", "🤨"), ("omg", "😱"), ("funny", "😂"), ("cute", "🥰"), ("cringe", "🤢"), ("let's go", "🎉"), ("i'm dead", "💀"),
        ("good night", "🌙"), ("gm", "☀️"), ("bday", "🎂"), ("holiday", "✈️"), ("ship it", "🚀"), ("broke", "💸"), ("hangover", "🤕"),
        ("likess", "👍"), ("sexxy", "🌶️"), ("birthdya", "🎂"),
    ]

    @Test("A word finds the emoji people mean by it, in the grid and at the root", arguments: meant)
    func meaning(_ typed: String, _ emoji: String) {
        #expect(EmojiSearch.matches(for: typed, in: Self.all).prefix(3).map(\.emoji).contains(emoji))
        #expect(Self.listed(typed).prefix(3).contains(emoji))
    }

    @Test("like shows 👍 first, whole words before word starts, and an exact name before our own words")
    func order() {
        #expect(EmojiSearch.matches(for: "like", in: Self.all).first?.emoji == "👍")
        #expect(Self.listed("like").first == "👍")
        #expect(EmojiSearch.matches(for: "fish", in: Self.all).prefix(2).map(\.emoji) == ["🐟", "🍣"], "our own list starts on 🍣")
        let car = EmojiSearch.matches(for: "car", in: Self.all).map(\.emoji)
        #expect(car.firstIndex(of: "🚗") ?? .max < car.firstIndex(of: "🥕") ?? 0, "carrot only starts with car")
    }

    @Test("At the root an emoji picked before leads those that match as well, never a better match")
    func picked() {
        var picks = Frecency()
        for e in ["💯", "😂", "🙏"] { picks.record("emoji:\(e)", at: .now) }
        #expect(Self.listed("like", picks: picks).prefix(2) == ["💯", "👍"])
        #expect(Self.listed("fire", picks: picks).prefix(2) == ["🔥", "💯"])
        let cry = Self.listed("cry", picks: picks)
        #expect(cry.first == "😭" && cry.contains("😂"))
        #expect(Self.listed("hand", picks: picks).first == "🙏", "folded hands")
        #expect(!Self.listed("face").contains("😭"), "the test needs one past the root's cut")
        picks.record("emoji:😭", at: .now)
        #expect(Self.listed("face", picks: picks).prefix(2).contains("😭"), "a pick is kept past the cut")
    }

    @Test("A name, a keyword or two words find the emoji; one letter finds none")
    func matches() {
        #expect(Self.emoji(EmojiSearch.entries(for: "fire", in: Self.all)).first == "🔥")
        #expect(Self.emoji(EmojiSearch.entries(for: "burn", in: Self.all)).contains("🔥"))
        #expect(Self.emoji(EmojiSearch.entries(for: "red heart", in: Self.all)).first == "❤️")
        #expect(EmojiSearch.entries(for: "f", in: Self.all).isEmpty)
        #expect(EmojiSearch.entries(for: "zzqx", in: Self.all).isEmpty)
        #expect(EmojiSearch.entries(for: "a", in: Self.all).isEmpty)
    }

    /// The emoji the root lists for `query`, in the menu's order.
    static func listed(_ query: String, picks: Frecency = Frecency()) -> [String] {
        var nav = MenuNavigator(entries: [], frecency: picks)
        nav.query = query
        nav.provide(.emoji, EmojiSearch.entries(for: query, in: all, picks: picks))
        return emoji(nav.rows)
    }

    @Test("At the root the name comes first, a keyword-only hit stays listed, and a picked emoji comes first")
    func ranked() {
        #expect(Self.listed("fire").first == "🔥", "the menu's own ranking keeps the name above heart on fire")
        #expect(Self.listed("burn").contains("🔥"))
        #expect(Self.listed("fi").count > 1)
        #expect(Self.listed("fi").first != "🔥", "the test needs another emoji first before the pick")
        var picks = Frecency()
        picks.record("emoji:🔥", at: .now)
        #expect(Self.listed("fi", picks: picks).first == "🔥")
    }

    @Test("An app named like an emoji stays above it")
    func appsFirst() {
        let app = MenuEntry(title: "Rocket", target: .app("com.example.rocket"), home: .apps)
        var nav = MenuNavigator(entries: [app])
        nav.query = "rocket"
        nav.provide(.emoji, EmojiSearch.entries(for: "rocket", in: Self.all))
        #expect(nav.rows.first?.target == .app("com.example.rocket"))
        #expect(Self.emoji(nav.rows).contains("🚀"))
    }

    @Test("An emoji row is a pick under emoji:<the emoji>, and Return runs it")
    func pick() throws {
        let fire = try #require(EmojiSearch.entries(for: "fire", in: Self.all).first)
        #expect(fire.target.key == "emoji:🔥")
        var nav = MenuNavigator(entries: [])
        nav.query = "fire"
        nav.provide(.emoji, [fire])
        #expect(nav.handle(.return) == .run(fire))
    }
}
