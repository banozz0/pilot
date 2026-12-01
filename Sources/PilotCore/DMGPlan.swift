import Foundation

/// DMG install's decision (spec dmg-install): what a downloaded disk image holds, and whether Pilot installs its app, asks
/// first or leaves it alone. Pure: the app reads the image, mounts it and runs the checks (DMGInstall); this only decides.
/// Pilot installs one signed app and nothing else; anything off asks, and an ask writes nothing.
public enum DMGPlan {
    /// Why Pilot asks rather than installs; `rawValue` is the word `pilot dmg plan` answers.
    public enum Reason: String, Sendable, Equatable, CaseIterable {
        case licence, encrypted, pkg
        case noApp = "no app"
        case severalApps = "several apps"
        case signature
        case cannotWrite = "cannot write"
        case running
        case otherDeveloper = "other developer"
        case older
    }

    /// Why Pilot leaves an image alone without asking.
    public enum Skip: String, Sendable, Equatable {
        /// No com.apple.quarantine: built or copied here, not downloaded (Pilot's own release DMG, say).
        case notDownloaded = "not downloaded"
        /// The download mode only: someone already opened it.
        case attached
    }

    public enum Decision: Sendable, Equatable {
        case install
        case ask(Reason)
        case skip(Skip)

        /// `install`, `ask (<reason>)` or `skip (<why>)`.
        public var words: String {
            switch self {
            case .install: "install"
            case .ask(let reason): "ask (\(reason.rawValue))"
            case .skip(let why): "skip (\(why.rawValue))"
            }
        }

        /// Whether it installs: an install, or an ask a confirmed answer took (Replace… for another developer or an older
        /// version); a skip never does.
        public func proceeds(overriding: Set<Reason> = []) -> Bool {
            switch self {
            case .install: true
            case .ask(let reason): overriding.contains(reason)
            case .skip: false
            }
        }
    }

    /// The copy already installed under the app's name.
    public struct Installed: Sendable, Equatable {
        public let team: String?
        public let version: String?
        public let running: Bool
        public init(team: String?, version: String?, running: Bool) { self.team = team; self.version = version; self.running = running }
    }

    /// One app at the image's top level, with its checks' verdict.
    public struct App: Sendable, Equatable {
        public let name: String
        /// Both checks passed: codesign's strict deep verify and Gatekeeper's assessment.
        public let accepted: Bool
        public let team: String?
        public let version: String?
        public let installed: Installed?
        public init(name: String, accepted: Bool, team: String?, version: String?, installed: Installed?) {
            self.name = name; self.accepted = accepted; self.team = team; self.version = version; self.installed = installed
        }
    }

    /// What the image's header says, read before any attach: either flag means ask, never attach (a licence's prompt would
    /// block the mount; a password is macOS's to ask).
    public struct Header: Sendable, Equatable {
        public let licence: Bool
        public let encrypted: Bool
        public init(licence: Bool, encrypted: Bool) { self.licence = licence; self.encrypted = encrypted }
    }

    /// The image's top level once mounted: its real `.app` folders (no link, nothing hidden) and whether an installer is there.
    public struct Contents: Sendable, Equatable {
        public let apps: [App]
        public let installers: [String]
        public init(apps: [App], installers: [String]) { self.apps = apps; self.installers = installers }
    }

    /// The decision before mounting: a header that asks, or nil to mount and read the contents.
    public static func decide(quarantined: Bool, attached: Bool, header: Header) -> Decision? {
        guard quarantined else { return .skip(.notDownloaded) }
        if attached { return .skip(.attached) }
        return decide(header: header)
    }

    /// The header's own asks, the same in both modes: the open mode has its mount already, so only these apply before it is
    /// read.
    public static func decide(header: Header) -> Decision? {
        if header.licence { return .ask(.licence) }
        if header.encrypted { return .ask(.encrypted) }
        return nil
    }

    /// The decision once mounted. Trust comes before the installed copy: an app that fails its checks is never offered a
    /// Quit and install. A replace needs the same developer, both Team IDs present, and a version that is not older (Q2).
    public static func decide(_ contents: Contents, canWrite: Bool) -> Decision {
        if !contents.installers.isEmpty { return .ask(.pkg) }
        guard let app = contents.apps.first else { return .ask(.noApp) }
        guard contents.apps.count == 1 else { return .ask(.severalApps) }
        guard app.accepted else { return .ask(.signature) }
        guard canWrite else { return .ask(.cannotWrite) }
        guard let installed = app.installed else { return .install }
        if installed.running { return .ask(.running) }
        guard let team = app.team, team == installed.team else { return .ask(.otherDeveloper) }
        if let old = installed.version, let new = app.version, isOlder(new, than: old) { return .ask(.older) }
        return .install
    }

    /// Whether version `a` comes before `b`, part by part as numbers ("1.10" after "1.9"); a part that is not a number
    /// compares as text.
    public static func isOlder(_ a: String, than b: String) -> Bool {
        a.compare(b, options: .numeric) == .orderedAscending
    }
}
