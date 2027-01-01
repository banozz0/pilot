import CryptoKit
import Foundation
import Security

/// Stamps one web app: the PilotWebApp template binary in a fresh bundle whose Info.plist names the site,
/// signed so macOS keeps one identity across re-stamps (story 86).
public enum WebAppStamper {
    /// Where Scripts/build-app.sh puts the template inside Pilot.app.
    public static var bundledTemplate: URL { Bundle.main.bundleURL.appending(path: "Contents/Helpers/\(WebAppSpec.executable)") }
    public static var applicationsFolder: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications") }

    /// Install → Web App: fetches the site's icon and stamps the app into ~/Applications, signed as Pilot is.
    public static func install(_ spec: WebAppSpec, template: URL = bundledTemplate,
                               into folder: URL = applicationsFolder) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try stamp(spec, template: template, into: folder, icon: await SiteIcon.fetchICNS(for: spec.url),
                         signingIdentity: SigningIdentity.resolve())
    }

    /// Builds `<folder>/<name>.app` (or `fileName`), replacing an earlier stamp of that name. `icon` is .icns data. Anything
    /// else there, an app Pilot did not stamp or one put there while the icon was fetched, is kept and the stamp refused.
    @discardableResult
    public static func stamp(_ spec: WebAppSpec, template: URL, into folder: URL, icon: Data?,
                             signingIdentity: String, fileName: String? = nil) throws -> URL {
        let fm = FileManager.default
        let fileName = fileName ?? spec.appFileName
        let staging = folder.appending(path: ".\(fileName).stamping")
        try? fm.removeItem(at: staging)
        defer { try? fm.removeItem(at: staging) }

        let contents = staging.appending(path: "Contents")
        try fm.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: contents.appending(path: "Resources"), withIntermediateDirectories: true)
        try fm.copyItem(at: template, to: contents.appending(path: "MacOS/\(WebAppSpec.executable)"))
        var info = spec.infoPlist(hasIcon: icon != nil)
        info[WebAppKey.template] = try digest(template)
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: contents.appending(path: "Info.plist"))
        try Data("APPL????".utf8).write(to: contents.appending(path: "PkgInfo"))
        if let icon { try icon.write(to: contents.appending(path: "Resources/\(WebAppSpec.iconName).icns")) }

        let signed = try run("/usr/bin/codesign", ["--force", "--sign", signingIdentity, "--identifier", spec.bundleID, staging.path])
        guard signed.status == 0 else { throw WebAppError.stampFailed("codesign: \(signed.output)") }

        let app = folder.appending(path: fileName)
        if fm.fileExists(atPath: app.path) {
            guard WebAppDirectory.read(app) != nil else {
                throw WebAppError.stampFailed("\(app.path) is not a web app made by Pilot, so Pilot left it alone. Pick another name")
            }
            _ = try fm.replaceItemAt(app, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: app)
        }
        return app
    }
}

extension WebAppStamper {
    /// Settings › Web apps → Rebuild (card agent-bo-95422813): the app stamped again with the newest template, from its
    /// own Info.plist (name, site, browser, extra hosts) and its own icon, in place and under its own file name. A site
    /// that would give another bundle id, or a data store other than the one the app has, is refused: its logins would
    /// stay behind. The icon is never fetched again.
    @discardableResult
    public static func rebuild(_ app: InstalledWebApp, template: URL = bundledTemplate, signingIdentity: String) throws -> URL {
        try restamp(app, as: app.spec, icon: icon(of: app), fileName: app.location.lastPathComponent, template: template,
                    signingIdentity: signingIdentity)
    }

    /// The icon the app has now, nil for none.
    public static func icon(of app: InstalledWebApp) -> Data? {
        try? Data(contentsOf: app.location.appending(path: "Contents/Resources/\(WebAppSpec.iconName).icns"))
    }

    /// The app stamped again from `spec` beside where it is, as `fileName` (spec pilot-web-apps T2: Rebuild, and an edit on
    /// its page). The bundle id and data store must stay the app's, or its logins would stay behind: another site is
    /// refused, as is a file name another app already holds. A new file name leaves no copy under the old one.
    @discardableResult
    public static func restamp(_ app: InstalledWebApp, as spec: WebAppSpec, icon: Data?, fileName: String, template: URL,
                               signingIdentity: String) throws -> URL {
        // The data store the app has now, as its Info.plist says, against the one the stamp would give it.
        let stored = (NSDictionary(contentsOf: app.location.appending(path: "Contents/Info.plist"))?[WebAppKey.dataStoreID] as? String)
        // No stored id means the app uses WebKit's default store; giving it one would leave its logins behind too.
        guard spec.bundleID == app.bundleID, stored == spec.dataStoreID.uuidString else {
            throw WebAppError.stampFailed("\(app.name) was not rebuilt, because it would lose its logins (its bundle id or data store would change)")
        }
        let folder = app.location.deletingLastPathComponent()
        let target = folder.appending(path: fileName)
        let moving = target.standardizedFileURL != app.location.standardizedFileURL
        // The app's own file spelled another way (only its case changed, on a case-insensitive disk) is no other app:
        // stamped where it is, then renamed, never removed, or the new stamp would go with it.
        if moving, let own = fileID(app.location), let there = fileID(target), own.isEqual(there) {
            try stamp(spec, template: template, into: folder, icon: icon, signingIdentity: signingIdentity, fileName: app.location.lastPathComponent)
            try FileManager.default.moveItem(at: app.location, to: target)
            return target
        }
        // The stamp replaces an earlier web app at its path: never another one, whose own copy would be gone.
        if moving, FileManager.default.fileExists(atPath: target.path) {
            let other = WebAppDirectory.read(target)
            throw WebAppError.stampFailed("\(fileName) is already \(other.map { "the web app \($0.name)" } ?? "an app that Pilot did not make"), so Pilot left it alone. Pick another name")
        }
        let stamped = try stamp(spec, template: template, into: folder, icon: icon, signingIdentity: signingIdentity, fileName: fileName)
        if moving { try FileManager.default.removeItem(at: app.location) }
        return stamped
    }

    /// The disk's own id for a file, so two spellings of one path compare as one.
    private static func fileID(_ url: URL) -> NSObject? {
        (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
    }
}

extension WebAppStamper {
    /// The template's SHA-256, which every stamp records; signing writes into the copied binary, so it is never compared.
    public static func digest(_ template: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: template, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
    }

    /// The template digest the app's Info.plist records; nil for one stamped before Pilot recorded it.
    public static func recordedDigest(_ app: InstalledWebApp) -> String? {
        NSDictionary(contentsOf: app.location.appending(path: "Contents/Info.plist"))?[WebAppKey.template] as? String
    }
}

/// The certificate Pilot itself is signed with, so every stamp keeps one identity (SPEC.md, the Web apps line).
/// Falls back to the first Apple Development identity in the keychain when Pilot's own certificate is not a
/// keychain identity (a test runner, or a release on a stranger's Mac), and to ad hoc when there is none.
public enum SigningIdentity {
    public static func resolve() -> String {
        let listed = (try? run("/usr/bin/security", ["find-identity", "-v", "-p", "codesigning"]))?.output ?? ""
        let identities = listed.matches(of: /"([^"]+)"/).map { String($0.1) }
        if let own = ownCertificateName(), identities.contains(own) { return own }
        return identities.first { $0.hasPrefix("Apple Development") } ?? "-"
    }

    static func ownCertificateName() -> String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let certificates = (info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first else { return nil }
        return SecCertificateCopySubjectSummary(leaf) as String?
    }
}
