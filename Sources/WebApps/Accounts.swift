import Foundation

/// Another account of a web app's site (spec pilot-web-apps T7): the same site stamped again under an account label, so
/// its bundle id, and with it its data store and logins, are its own. Settings come from the app it copies. A URL bind
/// opens one app for the site, as WebAppDirectory.app(for:) picks it (by name among apps of one host).
public enum Accounts {
    /// The copy of `app` for `label`: "<Name> (<label>)", the same site, browser, extra hosts and settings.
    public static func spec(copying app: InstalledWebApp, label: String) throws(AccountRefusal) -> WebAppSpec {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else { throw .emptyLabel }
        guard var spec = try? WebAppSpec(name: name(copying: app, label: label), url: app.url.absoluteString) else {
            throw .badSite(app.url.absoluteString)
        }
        spec.externalBrowser = app.spec.externalBrowser
        spec.sameSiteHosts = app.spec.sameSiteHosts
        spec.settings = app.spec.settings
        spec.account = label
        return spec
    }

    /// The copy's name, from the name without its account: a copy of "Gmail (Work)" is "Gmail (Home)", never
    /// "Gmail (Work) (Home)".
    public static func name(copying app: InstalledWebApp, label: String) -> String {
        var base = app.name
        if let account = app.spec.account, base.hasSuffix(" (\(account))") { base = String(base.dropLast(account.count + 3)) }
        return "\(base) (\(label.trimmingCharacters(in: .whitespacesAndNewlines)))"
    }

    /// The copy of `app` for `label`, checked against the web apps in `folder`, where it is stamped: what the verb and the
    /// Modes section both make.
    public static func checked(copying app: InstalledWebApp, label: String, in folder: URL) throws(AccountRefusal) -> WebAppSpec {
        let spec = try spec(copying: app, label: label)
        if let refusal = refusal(spec, apps: WebAppDirectory.list(in: folder), folder: folder) { throw refusal }
        return spec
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
    case badSite(String)
    case sharesLogins(with: String)
    case nameTaken(String)

    public var description: String {
        switch self {
        case .emptyLabel: "say the account's label, e.g. Work"
        case .badSite(let url): "\(url) is not a site a web app can open"
        case .sharesLogins(let name): "that label gives \(name)'s bundle id, so it would share \(name)'s logins; pick another label"
        case .nameTaken(let file): "\(file) is already there; pick another label"
        }
    }
}
