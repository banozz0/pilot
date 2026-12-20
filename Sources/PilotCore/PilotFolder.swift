import Foundation
import OSLog

private let storeLog = Logger(subsystem: "dev.banozz.pilot", category: "store")

/// Any test run, a render run that moved the home (CFFIXED_USER_HOME) too.
public let isTestRun = NSClassFromString("XCTestCase") != nil

/// A test run, unless it is a render run that moved the home (CFFIXED_USER_HOME): its stores keep to throwaway places.
public let isIsolatedTestRun = isTestRun && ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == nil
/// The agents' sandbox host (SandboxHost, PILOT_SANDBOX): it never draws Pilot's own windows on the Mac it runs on.
public let isSandboxHost = isTestRun && ProcessInfo.processInfo.environment["PILOT_SANDBOX"] != nil

/// A run's throwaway store (settings-process T9): `PILOT_STORE=<dir>` puts every store of a test run or a dev build
/// (Info.plist `PilotDevBuild`, which `PILOT_DEV=1 Scripts/build-app.sh` writes) in that folder: the defaults at
/// `<dir>/defaults.plist`, Application Support at `<dir>/support`, the socket at `<dir>/pilot.sock` and the caches inside.
/// CFFIXED_USER_HOME moves Application Support but never CFPreferences on this Mac, so a built Pilot run by exec needs
/// this to keep off the real `dev.banozz.pilot` domain. A release build that finds it set fails closed: it logs and exits 2
/// at the first store it would open, never falling back onto the real store.
public enum PilotStore {
    /// PILOT_STORE's folder in a run that may take one; nil when it is not set.
    public static let folder: URL? = {
        guard let path = ProcessInfo.processInfo.environment["PILOT_STORE"], !path.isEmpty else { return nil }
        guard isTestRun || isDevBuild else { refuse() }
        return URL(filePath: path, directoryHint: .isDirectory)
    }()

    /// A build of Sven's own, never one users get: `PILOT_DEV=1` or `CONFIG=debug` in Scripts/build-app.sh writes it.
    public static var isDevBuild: Bool { Bundle.main.object(forInfoDictionaryKey: "PilotDevBuild") as? Bool == true }

    /// A release build's answer to PILOT_STORE: out with status 2, before any store opens.
    public static func refuse() -> Never {
        let line = "store: PILOT_STORE refused in a release build"
        storeLog.error("\(line, privacy: .public)")
        FileHandle.standardError.write(Data((line + "\n").utf8))
        exit(2)
    }
}

/// Pilot's own folder, where every store keeps its file: `~/Library/Application Support/Pilot`, and in a test run a
/// throwaway folder of the run's own, so no test reads or rewrites Sven's binds, history, token or extensions (Home
/// settles rewrote binds.json on every run, 2026-10-10). A render run keeps the real path: it lives in the moved home.
/// With PILOT_STORE, `<dir>/support` (PilotStore).
public enum PilotFolder {
    /// A settings process under PILOT_STORE reads the main app's folder (PILOT_STORE_SUPPORT) as it does outside one.
    public static let support = PilotStore.folder.map { store in
        (readOnly ? ProcessInfo.processInfo.environment["PILOT_STORE_SUPPORT"].map { URL(filePath: $0, directoryHint: .isDirectory) } : nil)
            ?? store.appending(path: "support", directoryHint: .isDirectory)
    }
        ?? (isIsolatedTestRun
            ? FileManager.default.temporaryDirectory.appending(path: "dev.banozz.pilot.test.\(UUID().uuidString)", directoryHint: .isDirectory)
            : URL.applicationSupportDirectory.appending(path: "Pilot", directoryHint: .isDirectory))

    /// Pilot's caches: `~/Library/Caches/dev.banozz.pilot`, and in a test run or under PILOT_STORE a folder inside the
    /// run's own support folder (a sandbox run once wrote the real one).
    public static let caches = isIsolatedTestRun || PilotStore.folder != nil
        ? support.appending(path: "Caches", directoryHint: .isDirectory)
        : URL.cachesDirectory.appending(path: "dev.banozz.pilot", directoryHint: .isDirectory)

    /// The home Pilot reads others' files under: the real one, and in a test run a home inside the run's throwaway
    /// folder, so a sandbox host or a test never reaches Sven's configs or ~/Library.
    public static let home = isIsolatedTestRun ? support.appending(path: "home", directoryHint: .isDirectory)
        : URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)

    /// The settings process (`--role=settings`, settings-process T1) reads the main app's stores and saves none of them:
    /// each store that saves on the window's path checks this, and a change reaches the main app only as a verb.
    public static let readOnly = CommandLine.arguments.contains("--role=settings") || CommandLine.arguments.contains("--role=canvas")

    /// In the settings process, where a save goes instead of the file: the main app writes it and reloads the store
    /// (settings-process T2, `store-write`). Set once at the role's start; nil drops the save.
    nonisolated(unsafe) public static var readOnlyWrite: (@Sendable (URL, Data) -> Void)?

    /// In the main app, told of each store file written, so the settings process reads it again (StoreSync).
    nonisolated(unsafe) public static var didWrite: (@Sendable (URL) -> Void)?

    /// `url`'s path inside Pilot's folder ("binds.json", "Speech/vocabulary.json"), nil for a file outside it: the name a
    /// store goes by between the two processes, so a file of the same name elsewhere is never taken for it.
    public static func relative(_ url: URL) -> String? {
        let root = support.standardizedFileURL.path(percentEncoded: false), path = url.standardizedFileURL.path(percentEncoded: false)
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
    }

    /// In the settings process, a write into Pilot's folder that no store hands over is refused here, with a line in
    /// the log: true when `url` may not be written (settings-process T2, the review's fail-closed fence).
    public static func refuses(_ url: URL, _ what: String) -> Bool {
        guard readOnly else { return false }
        storeLog.notice("store: \(what, privacy: .public) not written: the settings process writes nothing in Pilot's folder (\(relative(url) ?? url.lastPathComponent, privacy: .public))")
        return true
    }

    /// In the settings process, an action that is the main app's alone (it changes the Mac or other apps' files as well as
    /// Pilot's): true, with a line in the log, when it may not run here.
    public static func mainAppOnly(_ what: String) -> Bool {
        guard readOnly else { return false }
        storeLog.notice("store: \(what, privacy: .public) not run: it runs in Pilot itself, not the settings process")
        return true
    }

    /// A folder made where a store keeps its files; the settings process makes none (the main app made it, or will).
    public static func makeFolder(_ url: URL, attributes: [FileAttributeKey: Any]? = nil) throws {
        guard !readOnly else { return }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: attributes)
    }

    /// `refuses` as a throw, for a writer whose caller shows its error: the page says it runs in Pilot itself.
    public static func refuse(_ url: URL, _ what: String) throws {
        if refuses(url, what) { throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: mainAppsOnly]) }
    }

    /// `refuse` for a writer whose folder is usually the person's own (Notes in Documents): only a write inside Pilot's
    /// folder is refused.
    public static func refuseInside(_ url: URL, _ what: String) throws {
        if readOnly, relative(url) != nil { try refuse(url, what) }
    }

    /// What a control the settings process refuses says on its page.
    public static let mainAppsOnly = "This runs in Pilot itself, not in the settings window's process."

    /// A store's save: its folder made and the file written whole, or in the settings process handed to the main app.
    public static func write(_ data: Data, to url: URL) throws {
        if readOnly { return readOnlyWrite?(url, data) ?? () }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        didWrite?(url)
    }
}
