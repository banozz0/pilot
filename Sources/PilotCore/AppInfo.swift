import Foundation

/// What an app's Info.plist says, read and let go. Bundle keeps every bundle it opens with its whole Info.plist until Pilot
/// quits: 124 apps cost 3.6 MB and 64 ms for their names, 1.1 MB and 21 ms this way (2026-12-24). It also answers with
/// what it kept after the app was updated.
public enum AppInfo {
    public static func plist(at app: URL) -> [String: Any]? {
        guard let info = CFBundleCopyInfoDictionaryInDirectory(app as CFURL) as? [String: Any], info[idKey] is String else {
            // An app it cannot read as a plain folder: an iPhone app's wrapper.
            return Bundle(url: app)?.infoDictionary
        }
        return info
    }

    /// The app's bundle id.
    public static func id(at app: URL) -> String? { plist(at: app)?[idKey] as? String }

    public static let idKey = "CFBundleIdentifier"
}
