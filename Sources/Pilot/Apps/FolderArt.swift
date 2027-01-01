import Foundation
import PilotCore

/// A folder design's full-size art as a download (smaller DMG, Sven 2026-12-10): the app bundles each design's 256 px
/// preview and 64 px small drawing, and `plain`'s 1024 px art (a picture of your own is fitted into it, offline); every
/// other design's 1024 px HEIC is fetched the first time the design is applied, checked, and kept in
/// Application Support/Pilot/Folder art/<id>.heic.
/// - Hosted where the repo already keeps it, raw.githubusercontent.com at the very commit this Pilot was built from
///   (Info.plist's PilotCommit), never a branch or a tag: a commit's files never change, so an older Pilot fetches the
///   bytes it pins long after the art is redrawn, and nothing is uploaded beyond the commit itself.
/// - The pins (FolderArtPins.swift, written by Scripts/folder-art-pins.py) are compiled into Pilot, under its own
///   signature: each file's byte count and SHA-256. A download that differs is refused, and so is a kept copy, read again
///   on every use, which is then fetched afresh.
/// - Written to a temporary file in the folder and renamed into place, so a half-written file never sits where a read
///   looks. A failure leaves every folder as it was (FolderDesigns.apply resolves the art before touching any).
enum FolderArt {
    struct Pin: Sendable {
        let bytes: Int
        let sha256: String
    }

    struct Failure: Error, CustomStringConvertible {
        let message: String
        init(_ message: String) { self.message = message }
        var description: String { message }

        static let offline = Failure("You're offline. This design downloads the first time you use it, so try again when you're online")
    }

    /// Application Support/Pilot/Folder art.
    static var folder: URL { PilotFolder.support.appending(path: "Folder art", directoryHint: .isDirectory) }

    /// The sandbox host's stand-in for GitHub (PILOT_SANDBOX_FOLDER_ART): a folder URL the art is read from, a file or an
    /// http one. A test run without it fetches nothing.
    nonisolated(unsafe) static var standIn: URL?

    /// Where `id`'s art is fetched from: the stand-in, else the repo at the commit this Pilot was built from.
    static func source(_ id: String) -> URL? {
        if let standIn { return standIn.appending(path: "\(id).heic") }
        guard !isTestRun, let commit = Bundle.main.infoDictionary?["PilotCommit"] as? String, commit.count == 40 else { return nil }
        return URL(string: "https://raw.githubusercontent.com/\(ExtensionCatalogue.repo)/\(commit)/Packaging/folder-designs/\(id).heic")
    }

    /// Whether `data` is exactly the pinned file.
    static func matches(_ data: Data, _ pin: Pin) -> Bool { data.count == pin.bytes && ExtensionCatalogue.sha256(data) == pin.sha256 }

    /// The kept copy of `id`'s art, only while it still matches its pin.
    static func cached(_ id: String, in folder: URL = folder) -> Data? {
        guard let pin = pins[id], let data = try? Data(contentsOf: folder.appending(path: "\(id).heic")), matches(data, pin) else { return nil }
        return data
    }

    /// `id`'s art on this Mac, fetched and checked when it is not: done at once for a bundled design or a kept copy that
    /// matches its pin. Off the main thread: it reads, hashes and writes files.
    @concurrent static func ensure(_ id: String) async throws(Failure) {
        guard let pin = pins[id], BundledJSON.url(id, "heic", in: "folder-designs") == nil, cached(id) == nil else { return }
        if PilotFolder.refuses(folder, "a folder design's download") { throw Failure(PilotFolder.mainAppsOnly) }
        guard let url = source(id) else { throw Failure("This build of Pilot doesn't know where to download the design from") }
        folderLog.notice("folders: downloading \(id, privacy: .public), \(pin.bytes) bytes")
        let data = try await fetch(url)
        guard matches(data, pin) else { throw Failure("The downloaded design is not the file Pilot expected, so Pilot didn't use it") }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appending(path: "\(id).heic"), options: .atomic)
        } catch {
            throw Failure("The design could not be saved: \(error.localizedDescription)")
        }
    }

    /// The bytes at `url`; an answer other than 200, or no connection, says so.
    private static func fetch(_ url: URL) async throws(Failure) -> Data {
        if url.isFileURL {
            guard let data = try? Data(contentsOf: url) else { throw Failure("The design's picture is not at \(url.path(percentEncoded: false))") }
            return data
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let answer: (Data, URLResponse)
        do { answer = try await session.data(from: url) } catch {
            let offline: Set<URLError.Code> = [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                                               .timedOut, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff]
            throw offline.contains((error as? URLError)?.code ?? .unknown) ? .offline : Failure("The design could not be downloaded: \(error.localizedDescription)")
        }
        let status = (answer.1 as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure("The design could not be downloaded (HTTP \(status))") }
        return answer.0
    }
}
