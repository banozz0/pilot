import AppKit

/// Which web apps run, and asking one to quit: NSWorkspace in the app, a fake in tests.
public protocol RunningWebApps: Sendable {
    func isRunning(_ bundleID: String) -> Bool
    func quit(_ bundleID: String)
}

public struct WorkspaceRunningApps: RunningWebApps {
    public init() {}
    public func isRunning(_ bundleID: String) -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }
    public func quit(_ bundleID: String) { NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.terminate() } }
}

/// A web app is rebuilt only once it has quit: its binary is replaced under it (card agent-bo-95422813).
public enum WebAppRebuild {
    /// What happened to one app: rebuilt, or why not.
    public struct Outcome: Sendable, Equatable {
        public let name: String
        public let failure: String?
    }

    /// Settings › Web apps → Rebuild and Rebuild all, off the main thread (codesign and the keychain lookup block): the
    /// running ones are asked to quit together, then each is rebuilt once it has gone.
    @concurrent
    public static func all(_ apps: [InstalledWebApp], running: any RunningWebApps = WorkspaceRunningApps(),
                           template: URL = WebAppStamper.bundledTemplate, identity: @Sendable () -> String = SigningIdentity.resolve,
                           wait: Duration = .seconds(5)) async -> [Outcome] {
        apps.filter { running.isRunning($0.bundleID) }.forEach { running.quit($0.bundleID) }
        let signer = identity()
        var outcomes: [Outcome] = []
        for app in apps {
            do {
                try await whenQuit(app.bundleID, name: app.name, apps: running, wait: wait) {
                    try WebAppStamper.rebuild(app, template: template, signingIdentity: signer)
                }
                outcomes.append(Outcome(name: app.name, failure: nil))
            } catch let still as StillRunning {
                outcomes.append(Outcome(name: app.name, failure: still.message))
            } catch {
                outcomes.append(Outcome(name: app.name, failure: "\(app.name) was not rebuilt: \(error.localizedDescription)"))
            }
        }
        return outcomes
    }

    /// After a Pilot update (bug 2026-11-01): each web app stamped from another template is rebuilt with this one, as
    /// Rebuild does, but one that is running is left alone, never quit, until it has quit. `only` narrows it to one bundle
    /// id. Nothing happens without a bundled template (swift run, tests) or with every app current.
    @concurrent
    public static func refreshStale(in folder: URL = WebAppStamper.applicationsFolder, only: String? = nil,
                                    running: any RunningWebApps = WorkspaceRunningApps(), template: URL = WebAppStamper.bundledTemplate,
                                    identity: @Sendable () -> String = SigningIdentity.resolve) async -> [Outcome] {
        guard let digest = try? WebAppStamper.digest(template) else { return [] }
        let stale = WebAppDirectory.list(in: folder).filter {
            (only == nil || $0.bundleID == only) && WebAppStamper.recordedDigest($0) != digest && !running.isRunning($0.bundleID)
        }
        guard !stale.isEmpty else { return [] }
        let signer = identity()
        return stale.map { app in
            do {
                try WebAppStamper.rebuild(app, template: template, signingIdentity: signer)
                return Outcome(name: app.name, failure: nil)
            } catch {
                return Outcome(name: app.name, failure: "\(app.name) was not updated: \(error.localizedDescription)")
            }
        }
    }

    public struct StillRunning: Error, Equatable {
        public let name: String
        public var message: String { "\(name) is still running. Quit it and press Rebuild again." }
    }

    /// Asks a running app to quit and waits up to `wait` for it, then builds; one that stays running is not touched.
    public static func whenQuit(_ bundleID: String, name: String, apps: any RunningWebApps, wait: Duration = .seconds(5),
                                isolation: isolated (any Actor)? = #isolation, build: () throws -> Void) async throws {
        if apps.isRunning(bundleID) {
            apps.quit(bundleID)
            let deadline = ContinuousClock.now + wait
            while apps.isRunning(bundleID), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
            guard !apps.isRunning(bundleID) else { throw StillRunning(name: name) }
        }
        try build()
    }
}

/// A web app changed after it was made (spec pilot-web-apps T2): its page's Save and `pilot webapp set`. Name, address,
/// icon and every WebAppSettings key; the app is quit if it runs and stamped again in place, keeping its bundle id and so
/// its data store and logins.
public enum WebAppEdit {
    /// Why an edit was not made, in words for the page and the command.
    public struct Refused: Error, Equatable, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
    }

    /// What the icon becomes: as it is, the site's own fetched again, a chosen image's, or none.
    public enum Icon: Sendable, Equatable { case keep, site, image(Data), none }

    /// The app's own keys, before the settings'.
    public static let appKeys = ["name", "url", "icon"]
    public static var keys: [String] { appKeys + WebAppSettings.keys }

    /// `spec` with its name or address, or one setting, set from words as the command gives them.
    public static func set(_ key: String, _ text: String, in spec: WebAppSpec) throws(Refused) -> WebAppSpec {
        var spec = spec
        switch key {
        case "name":
            let name = text.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { throw Refused("name: say what the app is called") }
            spec.name = name
        case "url": spec = try address(text, for: spec)
        default: spec.settings = try setting(key, text, in: spec.settings)
        }
        return spec
    }

    /// A new address on the app's own site; another site would give it another bundle id and leave its logins behind.
    public static func address(_ text: String, for spec: WebAppSpec) throws(Refused) -> WebAppSpec {
        guard let parsed = try? WebAppSpec(name: spec.name, url: text.trimmingCharacters(in: .whitespaces)) else {
            throw Refused("url: \(text) is not an http or https address")
        }
        var next = spec
        next.url = parsed.url
        guard next.bundleID == spec.bundleID else {
            throw Refused("url: \(parsed.url.host ?? text) is another site than \(spec.url.host ?? ""); a web app keeps its site, so its logins stay. Make a new web app for it.")
        }
        return next
    }

    /// One setting from words: true/false (on/off, yes/no) for a switch, a whole number, text, or a list (a JSON array or
    /// words split by commas). A value the setting does not take is refused, never read as its default.
    public static func setting(_ key: String, _ text: String, in settings: WebAppSettings) throws(Refused) -> WebAppSettings {
        var dict = settings.plist
        guard let current = dict[key] else {
            throw Refused("no setting \(key); there are \(keys.joined(separator: ", "))")
        }
        let value: Any
        if CFGetTypeID(current as CFTypeRef) == CFBooleanGetTypeID() {
            switch text.lowercased() {
            case "true", "on", "yes", "1": value = true
            case "false", "off", "no", "0": value = false
            default: throw Refused("\(key) is true or false, not \(text)")
            }
        } else if current is NSNumber {
            guard let number = Int(text) else { throw Refused("\(key) is a whole number, not \(text)") }
            value = number
        } else if current is [Any] {
            let list = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String]
                ?? text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            value = list
        } else {
            value = text
        }
        dict[key] = value
        let next = WebAppSettings(infoPlist: [WebAppKey.settings: dict])
        if let problem = check(next) { throw Refused(problem) }
        return next
    }

    /// An icon as words say it: site, none, or an image file's path (PNG, JPEG, WebP or ICNS), drawn off the main thread
    /// (iconutil runs).
    @concurrent
    public static func icon(_ text: String) async throws(Refused) -> Icon {
        switch text {
        case "site": return .site
        case "none": return .none
        default:
            let file = URL(filePath: (text as NSString).expandingTildeInPath)
            let data: Data?
            do { data = try SiteIcon.icns(fromFile: file) } catch {
                throw Refused("icon: \(file.lastPathComponent) does not read: \(error.localizedDescription)")
            }
            guard let data else { throw Refused("icon: \(file.lastPathComponent) is not an image") }
            return .image(data)
        }
    }

    /// The first value a setting with a fixed choice does not take, said; nil when every one is fine.
    public static func check(_ settings: WebAppSettings) -> String? {
        if WindowSize.size(settings.windowSize) == nil {
            return "window.size is \(WindowSize.presets.map(\.id).joined(separator: ", ")) or <width>x<height>, not \(settings.windowSize)"
        }
        if settings.windowTop != "pilot", WindowTop(rawValue: settings.windowTop) == nil {
            return "window.top is pilot, \(WindowTop.allCases.map(\.rawValue).joined(separator: ", ")), not \(settings.windowTop)"
        }
        if !["window", "popover"].contains(settings.mode) { return "mode is window or popover, not \(settings.mode)" }
        if settings.sleepAfter < -1 { return "sleep.after is minutes, 0 for never or -1 for automatic, not \(settings.sleepAfter)" }
        return nil
    }

    /// Quits the app if it runs, then stamps it again as `spec` with `icon`, renamed when its name changed, off the main
    /// thread (codesign and the keychain lookup block). Returns the app as it reads back.
    @concurrent
    public static func save(_ app: InstalledWebApp, as spec: WebAppSpec, icon: Icon = .keep,
                            running: any RunningWebApps = WorkspaceRunningApps(), template: URL = WebAppStamper.bundledTemplate,
                            identity: @Sendable () -> String = SigningIdentity.resolve, wait: Duration = .seconds(5)) async throws -> InstalledWebApp {
        // Refused before the app is asked to quit.
        guard spec.bundleID == app.bundleID else { throw Refused("\(spec.url.host ?? "") is another site. A web app keeps its own site, so your logins stay") }
        if let problem = check(spec.settings) { throw Refused(problem) }
        let iconData: Data?
        switch icon {
        case .keep: iconData = WebAppStamper.icon(of: app)
        case .none: iconData = nil
        case .image(let data): iconData = data
        case .site:
            guard let fetched = await SiteIcon.fetchICNS(for: spec.url) else {
                throw Refused("\(spec.url.host ?? "The site") gave no icon, so the app keeps the one it has")
            }
            iconData = fetched
        }
        let fileName = spec.name == app.name ? app.location.lastPathComponent : spec.appFileName
        let signer = identity()
        var stamped: URL?
        do {
            try await WebAppRebuild.whenQuit(app.bundleID, name: app.name, apps: running, wait: wait) {
                stamped = try WebAppStamper.restamp(app, as: spec, icon: iconData, fileName: fileName, template: template, signingIdentity: signer)
            }
        } catch let still as WebAppRebuild.StillRunning {
            throw Refused(still.message)
        }
        guard let stamped, let back = WebAppDirectory.read(stamped) else { throw Refused("\(spec.name) was made, but Pilot can't read it back") }
        return back
    }
}
