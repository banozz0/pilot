import CryptoKit
import Foundation

/// One browser extension a web app can load (spec pilot-web-apps T11, T12): downloaded by the web app from its authors'
/// release, never redistributed by Pilot, and loaded only when the download's SHA-256 is the one pinned here.
public struct ExtensionEntry: Sendable, Equatable, Identifiable {
    /// The id `extensions` lists in an app's settings.
    public let id: String
    public let name: String
    public let version: String
    /// The release's own download, pinned to its version.
    public let url: URL
    /// Lowercase hex.
    public let sha256: String
    public let licence: String
    /// The sites it is offered to (with their subdomains); empty offers it to every web app.
    public let sites: [String]
    /// What it costs or does, said on its switch.
    public let note: String
}

public enum ExtensionCatalogue {
    /// T12 fills it: Dark Reader, uBlock Origin Lite, Refined GitHub.
    public static let entries: [ExtensionEntry] = []

    public static func entry(_ id: String) -> ExtensionEntry? { entries.first { $0.id == id } }

    /// The entries a web app on this host is offered.
    public static func offered(to host: String) -> [ExtensionEntry] {
        let host = SameSite.normalized(host)
        return entries.filter { entry in entry.sites.isEmpty || entry.sites.contains { host == $0 || host.hasSuffix("." + $0) } }
    }

    /// A download is loaded only when it is exactly the pinned file.
    public static func matches(_ data: Data, _ entry: ExtensionEntry) -> Bool {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == entry.sha256.lowercased()
    }

    /// The largest download a web app takes (uBlock Origin Lite is about 9 MB).
    public static let maxBytes = 32 << 20

    /// A web app's own folder for what it downloads (lists, extensions): Application Support/<bundle id>.
    public static func power(bundleID: String) -> URL {
        URL.applicationSupportDirectory.appending(path: bundleID, directoryHint: .isDirectory)
    }

    public static func folder(in power: URL) -> URL { power.appending(path: "Extensions", directoryHint: .isDirectory) }

    /// What the web app last made of each extension it was asked to load, by id: "loaded", or why not. The web app
    /// writes it; its page in Pilot reads it, so a refused download is said there.
    public static func status(in power: URL) -> [String: String] {
        (try? Data(contentsOf: statusFile(in: power))).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    public static func statusFile(in power: URL) -> URL { folder(in: power).appending(path: "status.json") }
}
