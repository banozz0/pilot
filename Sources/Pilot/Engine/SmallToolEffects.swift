import PilotCore

/// What a small tool leaves running stops as it is switched off, and comes back as it is switched on, with no restart (spec
/// extras-page). Only the tools `tools.hidden` names come here, and only in the main app: a tool with a setting of its own
/// is stopped by whatever follows that setting. The others that only open run nothing once closed.
@MainActor
enum SmallToolEffects {
    static func run(_ tool: SmallTool, _ on: Bool) {
        switch tool {
        case .desktopWidgets: WidgetDesk.shared.switched(on: on)
        case .webApps: InstallModule.followWebApps(on)
        case .shakeToDim, .cursorEffects, .rings, .dictation, .readAloud, .canvas, .terminalDrop, .diskImages, .zoomBox, .finderCut: break
        }
    }
}
