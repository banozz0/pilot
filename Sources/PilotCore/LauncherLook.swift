/// How Hyper+Space's launcher is laid out (`launcher.look`, Sven 2026-12-11): Wide, a big search box over a list of
/// results with their kinds, an action bar under it and Cmd+K's actions in a panel over its corner, the layout people
/// coming from other launchers expect; or Line, Pilot's own (LineMenu). Both draw the same rows, keys and actions.
public enum LauncherLook: String, CaseIterable, Sendable {
    case wide, line

    public static let key = "launcher.look"

    /// What a store that holds none reads (a test run, a render), the schema's default too. Pilot's first launch on a
    /// store saves one: Wide where Pilot never ran, Line where it ran before (DefaultsSnapshot.keepLauncherLook).
    public static let standard: LauncherLook = .line

    public static func saved(_ word: String?) -> LauncherLook { word.flatMap(Self.init(rawValue:)) ?? standard }

    public var label: String {
        switch self {
        case .wide: "Wide"
        case .line: "Line"
        }
    }
}
