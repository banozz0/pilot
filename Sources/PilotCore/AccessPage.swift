import Foundation

/// The Privacy & Security page that lets Pilot see keys and move windows, under the name this macOS gives it, and how an
/// app gets onto it. macOS 27.0 renamed Accessibility for apps that are no assistive tool, and 27.3 renamed it again,
/// refuses a dropped app and asks several times (support.apple.com/en-us/149699). The one place that decides by version:
/// every text that names the page reads `current`.
public enum AccessPage: Sendable, CaseIterable {
    case accessibility, deviceControl, protectionOverride

    public init(major: Int, minor: Int) {
        self = major < 27 ? .accessibility : (major, minor) < (27, 3) ? .deviceControl : .protectionOverride
    }

    /// The page of the macOS Pilot runs on.
    public static let system: AccessPage = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return AccessPage(major: v.majorVersion, minor: v.minorVersion)
    }()

    /// The page the texts name: the system's. `PILOT_MACOS=27.3` shows another macOS's in a test run or a dev build, words
    /// only: what Pilot asks macOS always goes by `system`.
    public static let current: AccessPage = {
        guard isTestRun || PilotStore.isDevBuild, let asked = ProcessInfo.processInfo.environment["PILOT_MACOS"] else { return system }
        let parts = asked.split(separator: ".").compactMap { Int($0) }
        return parts.isEmpty ? system : AccessPage(major: parts[0], minor: parts.count > 1 ? parts[1] : 0)
    }()

    public var name: String {
        switch self {
        case .accessibility: "Accessibility"
        case .deviceControl: "Device Control and Data Access"
        case .protectionOverride: "System & App Protection Override"
        }
    }

    /// Every name the page has had but this one, which a search finds it by too.
    public var otherNames: [String] { Self.allCases.filter { $0 != self }.map(\.name) }

    /// Whether the privacy lists take an app dragged into them. On 27.3 they refuse it, by several apps' reports.
    public var takesDrag: Bool { self != .protectionOverride }

    /// What to do once the page is open, a line each, where dragging Pilot in no longer works; empty where it does.
    public var steps: [String] {
        guard !takesDrag else { return [] }
        return ["Click + under the list and choose Pilot. If it isn't under Recently Requested, click Choose App… and pick it in Applications.",
                "Click Override System Protections, the grey button on the left. Choose Apps, the blue one, isn't enough for Pilot.",
                "macOS shows five warnings, the same ones for every app. Click OK beside each one, then Allow \(name).",
                "Enter your password or use Touch ID, then click Modify Settings."]
    }
}
