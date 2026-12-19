import Foundation

/// Themes by name in Hyper+Space (spec launcher-themes-send-to T1; Makase's idea without its model, Sven 2026-12-19: "I
/// like the themes by name"): a theme whose title starts with the typed words lists a row that applies it as Look's Apply
/// does, and while a theme press is remembered, Undo theme puts the theme from before it back. Provided per query with
/// the settings rows (MenuNavigator.provideSettings), never as fixed entries that would fill Hub's home and the counts.
public enum ThemeSearch {
    /// `theme.apply:<pack id>` presses that theme; `theme.undo` presses the one that was on before the last press. Dynamic
    /// ids, so the menu's picks rank them and Cmd+K binds them like any action.
    public static let applyAction = "theme.apply:", undoAction = "theme.undo"

    /// The pack an action applies; nil for another action.
    public static func theme(inAction id: String) -> String? {
        guard id.hasPrefix(applyAction) else { return nil }
        let theme = String(id.dropFirst(applyAction.count))
        return theme.isEmpty ? nil : theme
    }

    /// A theme the launcher offers: its pack id and the title Look shows.
    public struct Theme: Equatable, Sendable {
        public let id: String, title: String
        public init(id: String, title: String) { self.id = id; self.title = title }
    }

    /// What Undo theme puts back: a theme by its title, or the default look (Restore default).
    public enum Undo: Equatable, Sendable {
        case theme(String), restore
    }

    /// The themes as the menu read them when it opened, and what Undo would put back (nil: nothing to undo).
    public struct Shelf: Equatable, Sendable {
        public var themes: [Theme]
        public var undo: Undo?
        public init(themes: [Theme] = [], undo: Undo? = nil) { self.themes = themes; self.undo = undo }
    }

    /// Fewer letters than this lists no theme: "no" would offer Nord.
    static let fewestLetters = 3

    /// The rows for a query: each theme whose title has a word starting with every typed word ("theme" on its own aside,
    /// so "theme nord" finds Nord), then Undo theme when a theme row lists or "undo" or "theme" is typed.
    public static func entries(for query: String, in shelf: Shelf) -> [MenuEntry] {
        let asked = SettingsSearch.Words(query), typed = asked.typed
        let words = typed.filter { $0 != "theme" && $0 != "themes" }
        let matched = words.joined().count < fewestLetters ? [] : shelf.themes.filter { theme in
            let own = SettingsSearch.Words.words(theme.title)
            return words.allSatisfy { word in own.contains { $0.hasPrefix(word) } }
        }
        var rows = matched.map { theme in
            MenuEntry(title: theme.title, target: .action(applyAction + theme.id), keywords: "theme", ownKind: .setting,
                      subtitle: "Apply theme", icon: .glyph("paintpalette", .accent))
        }
        guard let undo = shelf.undo else { return rows }
        guard !matched.isEmpty || typed.joined().count >= fewestLetters && asked.holds("undo theme") else { return rows }
        let back = switch undo { case .theme(let title): "Puts \(title) back"; case .restore: "Puts the default look back" }
        // The matched titles ride in its keywords, so the search that listed them keeps it too, under them.
        rows.append(MenuEntry(title: "Undo theme", target: .action(undoAction), keywords: (["undo"] + matched.map(\.title)).joined(separator: " "),
                              ownKind: .setting, subtitle: back, icon: .glyph("arrow.uturn.backward", .accent)))
        return rows
    }
}
