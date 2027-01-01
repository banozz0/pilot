import Foundation

/// The actions that came in a setup file from another Mac and run a command (spec setup-on-every-mac, Sven's pick): each
/// does nothing, wherever it is pressed, until it is turned on in Pilot › Your setup.
public enum ArrivedOff {
    /// The setting that lists them, by action id. Only pilot-setup writes it, while Pilot is shut.
    public static let key = "setup.off"

    /// Whether `id` is off. One listed without words is off with any typed after it; one listed with words is off with those
    /// alone, so what this Mac already had stays on.
    public static func holds(_ id: String, in off: Set<String>) -> Bool { !off.isEmpty && (off.contains(id) || off.contains(plain(id))) }

    /// `id` without what was typed for it: a quicklink's search, a script's values, an extension's text.
    public static func plain(_ id: String) -> String {
        if let link = Quicklink.parse(id) { return Quicklink.prefix + link.id.uuidString }
        if let file = ScriptCommand.file(inAction: id) { return ScriptCommand.prefix + file }
        return Extension.command(inAction: id)?.actionID ?? id
    }
}
