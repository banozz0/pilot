import PilotCore

/// What a small tool leaves running stops as it is switched off, and comes back as it is switched on, with no restart (spec
/// extras-page). Only the tools `tools.hidden` names come here, and only in the main app: a tool with a setting of its own
/// is stopped by whatever follows that setting. The others that only open run nothing once closed.
@MainActor
enum SmallToolEffects {
    static func run(_ tool: SmallTool, _ on: Bool) {
        switch tool {
        case .keepAwake:
            if !on, KeepAwake.shared.isOn { KeepAwake.shared.turnOff() }
            Engine.shared?.barSources.readings.followKeepAwake()
        case .keyboardLock: if !on { Engine.shared?.keyboardLock.unlock() }
        case .desktopWidgets: WidgetDesk.shared.switched(on: on)
        case .webApps: InstallModule.followWebApps(on)
        case .folderDesigns:
            FolderDesigns.addWaiting()
            if on { FolderDesigns.followTheme(Look.shared.packID) }
        case .bitwarden: if !on, BitwardenFillAction.holdsSession { BitwardenFillAction.forget(tip: false) }
        case .shakeToDim, .cursorEffects, .rings, .dictation, .readAloud, .canvas, .terminalDrop, .diskImages, .zoomBox, .lazygit: break
        }
    }
}
