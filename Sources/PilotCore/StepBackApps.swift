import Foundation

/// The apps Pilot steps back in (GLOSSARY: Step back): each shows another computer, which every key is for. By bundle id,
/// each read from the app itself or Apple's store record of it (2026-12-23).
public enum StepBackApps {
    public static let key = "stepBack.apps"

    /// The list until changed, each with its name for a Mac that lacks the app.
    public static let standard: [(id: String, name: String)] = [
        ("com.apple.ScreenSharing", "Screen Sharing"), ("com.microsoft.rdc.macos", "Windows App"),
        ("com.apple.RemoteDesktop", "Remote Desktop"), ("com.p5sys.jump.mac.viewer", "Jump Desktop (App Store)"),
        ("com.p5sys.jump.mac.viewer.web", "Jump Desktop"), ("com.edovia.screens.5", "Screens 5"), ("tv.parsec.www", "Parsec"),
        ("com.philandro.anydesk", "AnyDesk"), ("com.teamviewer.TeamViewer", "TeamViewer"),
    ]

    /// The list as stored, blanks and repeats dropped; the standard one when none is.
    public static func apps(_ stored: [String]?) -> [String] { stored.map(SelectionPill.cleaned) ?? standard.map(\.id) }

    public static func name(_ id: String) -> String? { standard.first { $0.id == id }?.name }
}
