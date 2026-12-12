/// How Hyper+Space's launcher is laid out (`launcher.look`, Sven 2026-12-11): Hub, a home of favourites, suggestions and
/// every app and action under a big search box, an action bar under it and Cmd+K's actions in a panel over its corner, the
/// layout people coming from other launchers expect; or Column, Pilot's own (LineMenu). Both draw the same rows, keys and
/// actions; a search finds the same in both.
public enum LauncherLook: String, CaseIterable, Sendable {
    case hub, column

    public static let key = "launcher.look"

    /// What a store that holds none reads (a test run, a render), the schema's default too. Pilot's first launch on a
    /// store saves one: Hub where Pilot never ran, Column where it ran before (DefaultsSnapshot.keepLauncherLook).
    public static let standard: LauncherLook = .column

    /// The look a saved word names: today's, or an earlier build's (`wide` was Hub, `line` Column; Sven 2026-12-11),
    /// which DefaultsSnapshot rewrites once. Nil for anything else.
    public static func named(_ word: String) -> LauncherLook? {
        Self(rawValue: word) ?? ["wide": .hub, "line": .column][word]
    }

    public static func saved(_ word: String?) -> LauncherLook { word.flatMap(named) ?? standard }

    public var label: String {
        switch self {
        case .hub: "Hub"
        case .column: "Column"
        }
    }
}
