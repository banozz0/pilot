import Foundation

/// When a hidden web app goes to sleep (spec pilot-web-apps T6): its windows drop their pages, so the page process exits
/// and its memory goes; each window keeps its address and loads it again when it shows. An asleep app shows no badge
/// and posts no notifications, so an app that may notify stays awake unless its own setting says otherwise.
public enum IdlePolicy {
    /// Automatic's wait (Open question 3, decided 2026-12-13).
    public static let automaticMinutes = 30

    /// Seconds hidden before the app sleeps, or nil for never: `sleep.after` minutes, 0 never, -1 (or any other
    /// negative) automatic, which is 30 minutes unless the site may notify.
    public static func seconds(sleepAfter: Int, mayNotify: Bool) -> TimeInterval? {
        switch sleepAfter {
        case 0: nil
        case ..<0: mayNotify ? nil : TimeInterval(automaticMinutes * 60)
        default: TimeInterval(sleepAfter * 60)
        }
    }

    /// Idle: no window on screen (each closed, hidden or minimised, or the whole app hidden) and no popover shown.
    public static func isIdle(appHidden: Bool, windowsOnScreen: Int, popoverShown: Bool) -> Bool {
        !popoverShown && (appHidden || windowsOnScreen == 0)
    }

    /// The Modes section's line for a setting.
    public static func summary(sleepAfter: Int, mayNotify: Bool) -> String {
        guard let seconds = seconds(sleepAfter: sleepAfter, mayNotify: mayNotify) else {
            return sleepAfter == 0 ? "Never sleeps" : "Stays awake, because the site may send notifications"
        }
        return "Sleeps after \(Int(seconds) / 60) min, with no badges or alerts while it sleeps"
    }
}
