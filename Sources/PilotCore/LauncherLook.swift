/// How Hyper+Space's launcher is laid out (`launcher.look`, Sven 2026-12-11): Wide, a big search box over a list of
/// results with their kinds, an action bar under it and Cmd+K's actions in a panel over its corner, the layout people
/// coming from other launchers expect; or Line, Pilot's own (LineMenu). Both draw the same rows, keys and actions.
public enum LauncherLook: String, CaseIterable, Sendable {
    case wide, line

    public static let key = "launcher.look"

    /// The look a store gets at the first launch that finds none saved: Wide where Pilot never ran, Line where it ran
    /// before, so an install from before keeps Line (DefaultsSnapshot saves it once).
    public static func first(ranBefore: Bool) -> LauncherLook { ranBefore ? .line : .wide }

    /// A store that holds none (a test run, a render) reads Line.
    public static func saved(_ word: String?) -> LauncherLook { word.flatMap(Self.init(rawValue:)) ?? .line }

    public var label: String {
        switch self {
        case .wide: "Wide"
        case .line: "Line"
        }
    }
}
