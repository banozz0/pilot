import Foundation

/// Another account of a web app's site (spec pilot-web-apps T7): the same site stamped again under an account label, so
/// its bundle id, and with it its data store and logins, are its own. Settings come from the app it copies; a URL bind
/// still opens the first app for the site (WebAppDirectory.app(for:)).
public enum Accounts {
    /// The copy of `app` for `label`: "<Name> (<label>)", the same site, browser, extra hosts and settings.
    public static func spec(copying app: InstalledWebApp, label: String) throws(AccountRefusal) -> WebAppSpec {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else { throw .emptyLabel }
        guard var spec = try? WebAppSpec(name: "\(baseName(app)) (\(label))", url: app.url.absoluteString) else { throw .emptyLabel }
        spec.externalBrowser = app.spec.externalBrowser
        spec.sameSiteHosts = app.spec.sameSiteHosts
        spec.settings = app.spec.settings
        spec.account = label
        return spec
    }

    /// The name without its account: a copy of a copy is "Gmail (Home)", never "Gmail (Work) (Home)".
    static func baseName(_ app: InstalledWebApp) -> String {
        guard let account = app.spec.account, app.name.hasSuffix(" (\(account))") else { return app.name }
        return String(app.name.dropLast(account.count + 3))
    }

    /// Why `spec` may not be stamped into `folder` beside `apps`, or nil: a bundle id another app has would share its
    /// logins ("Work" and "work!" slug alike), and a file already at its path would be replaced.
    public static func refusal(_ spec: WebAppSpec, apps: [InstalledWebApp], folder: URL) -> AccountRefusal? {
        if let same = apps.first(where: { $0.bundleID == spec.bundleID }) { return .sharesLogins(with: same.name) }
        let target = folder.appending(path: spec.appFileName)
        if FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) { return .nameTaken(spec.appFileName) }
        return nil
    }
}

public enum AccountRefusal: Error, Equatable, CustomStringConvertible {
    case emptyLabel
    case sharesLogins(with: String)
    case nameTaken(String)

    public var description: String {
        switch self {
        case .emptyLabel: "say the account's label, e.g. Work"
        case .sharesLogins(let name): "that label gives \(name)'s bundle id, so it would share \(name)'s logins; pick another label"
        case .nameTaken(let file): "\(file) is already there; pick another label"
        }
    }
}
