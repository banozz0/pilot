/// The menu-bar icon's text (stories 73 and 36): the focused workspace, a dash while the tiler is not running,
/// ! while Hyper waits for a password field (Engine.hyperWaits), off after it while Pilot steps back for the app in front
/// (StepBackApps), off alone while Pilot is switched off. The timer's countdown is
/// its own bar item since card agent-bo-95422911.
public enum MenuBarTitle {
    public static func text(isOn: Bool, workspace: String?, secureInput: Bool, steppedBack: Bool = false) -> String {
        !isOn ? "off" : steppedBack ? "\(workspace ?? "–") off" : secureInput ? "\(workspace ?? "–") !" : workspace ?? "–"
    }
}
