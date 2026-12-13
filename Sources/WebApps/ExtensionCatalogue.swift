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
    /// Pinned 2026-12-13 to each project's latest GitHub release, SHA-256 checked against the download (`shasum -a 256`)
    /// and GitHub's own asset digest. A new version is a new entry: version, URL and hash together.
    public static let entries = [
        ExtensionEntry(id: "dark-reader", name: "Dark Reader", version: "4.9.137",
                       url: URL(string: "https://github.com/darkreader/darkreader/releases/download/v4.9.137/darkreader-chrome-mv3.zip")!,
                       sha256: "029070f4935db942e1ccba2ede0ae54049918b9a8d70741d192195f0c8fac65b", licence: "MIT", sites: [],
                       note: "Dark pages on a site that has no dark mode of its own."),
        ExtensionEntry(id: "ublock-origin-lite", name: "uBlock Origin Lite", version: "2026.1210.1510",
                       url: URL(string: "https://github.com/uBlockOrigin/uBOL-home/releases/download/2026.1210.1510/uBOLite_2026.1210.1510.safari.zip")!,
                       sha256: "d6f9cb5c2a72015495d78e7ea241a753765397fb5c3054438d134506aea62b5b", licence: "GPL-3.0", sites: [],
                       note: "A content blocker with its own lists. About 200 MB more per app (Pake's figure)."),
        ExtensionEntry(id: "refined-github", name: "Refined GitHub", version: "26.12.12",
                       url: URL(string: "https://github.com/refined-github/refined-github/releases/download/26.12.12/refined-github-26.12.12-for-local-testing-only.zip")!,
                       sha256: "501ab65b8bfd05a388a16c704ba81a65a52e05b8c49dd4c63d3cd93e5c3de96a", licence: "MIT", sites: ["github.com"],
                       note: "Many small fixes to GitHub's pages."),
    ]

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
