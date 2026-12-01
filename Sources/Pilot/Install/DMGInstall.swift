import AppKit
import OSLog
import PilotCore
import Security

let dmgLog = Logger(subsystem: "dev.banozz.pilot", category: "dmg")

/// DMG install (spec dmg-install): a downloaded disk image read, its one signed app checked and, in later tasks, copied
/// into Applications. Every mount is Pilot's own, read-only and hidden, on a private mount point, and every path ends in
/// its eject, errors and timeouts included. The decision itself is PilotCore's DMGPlan.
enum DMGInstall {
    /// Sandbox E2E's PILOT_SANDBOX_DMG, set only by the sandbox host: `<folder>/Downloads` is watched, `<folder>/Applications`
    /// is the install target, `<folder>/mnt` holds the mounts, `<folder>/running.json` lists the running apps and
    /// `<folder>/verdict.json` stands in for codesign and spctl for the apps it names. Nil on a real Mac. A test run without
    /// it has no DMG install at all (`available`), so no test reaches ~/Downloads or /Applications.
    nonisolated(unsafe) static var standIn: URL?

    /// Whether DMG install may act here: always in the app, only with the stand-in in a test run.
    static var available: Bool { !isTestRun || standIn != nil }
    static var downloads: URL { standIn?.appending(path: "Downloads", directoryHint: .isDirectory) ?? URL.downloadsDirectory }
    static var applications: URL {
        standIn?.appending(path: "Applications", directoryHint: .isDirectory) ?? URL(filePath: "/Applications", directoryHint: .isDirectory)
    }
    /// Where Pilot's own mounts go: never /Volumes. Its mount points start `pilot-`, so the mount watch knows them.
    static var mounts: URL {
        standIn?.appending(path: "mnt", directoryHint: .isDirectory) ?? PilotFolder.caches.appending(path: "dmg", directoryHint: .isDirectory)
    }
    static let ownMountPrefix = "pilot-"

    static let hdiutil = "/usr/bin/hdiutil", diskutil = "/usr/sbin/diskutil"
    static let quarantineKey = "com.apple.quarantine"

    // MARK: Reading

    /// What Pilot read in one image, and its decision.
    struct Reading: Sendable {
        let file: URL
        let decision: DMGPlan.Decision
        /// The one app the decision is about, when there is one.
        let app: DMGPlan.App?
        let contents: DMGPlan.Contents?
    }

    /// The image's quarantine value, its mark of a download; nil for one built or copied here.
    static func quarantine(_ url: URL) -> String? {
        let path = url.path(percentEncoded: false)
        let size = getxattr(path, quarantineKey, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard getxattr(path, quarantineKey, &bytes, size, 0, 0) == size else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Every attached image's file and its mount points, from `hdiutil info`.
    static func attached() async -> [String: [String]] {
        guard let data = try? await ChildProcess.data(hdiutil, ["info", "-plist"], timeout: .seconds(20)),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let images = info["images"] as? [[String: Any]] else { return [:] }
        var found: [String: [String]] = [:]
        for image in images {
            guard let path = image["image-path"] as? String else { continue }
            let entities = image["system-entities"] as? [[String: Any]] ?? []
            found[path, default: []] += entities.compactMap { $0["mount-point"] as? String }
        }
        return found
    }

    /// The header, read without attaching: `isencrypted` first and alone for an encrypted image (nothing more can be read
    /// without its password), then `imageinfo`'s licence flag. A stand-in's `imageinfo.json` (`{"<file>": {"licence": true}}`)
    /// answers for the files it names, as no licence image can be built here.
    static func header(_ file: URL) async throws -> DMGPlan.Header {
        let path = file.path(percentEncoded: false)
        let encrypted = try await plist(hdiutil, ["isencrypted", "-plist", path])["encrypted"] as? Bool ?? false
        if encrypted { return DMGPlan.Header(licence: false, encrypted: true) }
        if let standIn, let data = try? Data(contentsOf: standIn.appending(path: "imageinfo.json")),
           let named = (try? JSONSerialization.jsonObject(with: data) as? [String: [String: Bool]])?[file.lastPathComponent] {
            return DMGPlan.Header(licence: named["licence"] ?? false, encrypted: false)
        }
        let properties = try await plist(hdiutil, ["imageinfo", "-plist", path])["Properties"] as? [String: Any]
        return DMGPlan.Header(licence: properties?["Software License Agreement"] as? Bool ?? false, encrypted: false)
    }

    private static func plist(_ tool: String, _ arguments: [String]) async throws -> [String: Any] {
        let data = try await ChildProcess.data(tool, arguments, timeout: .seconds(30))
        return try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] ?? [:]
    }

    /// `file` read and decided, writing nothing: the header first, then, only when it does not already ask, Pilot's own
    /// mount for the contents, ejected before this returns.
    static func plan(_ file: URL) async throws -> Reading {
        if let early = DMGPlan.decide(quarantined: quarantine(file) != nil,
                                      attached: await attached()[file.path(percentEncoded: false)] != nil,
                                      header: try await header(file)) {
            return Reading(file: file, decision: early, app: nil, contents: nil)
        }
        return try await mounted(file) { volume in try await read(volume) }.reading(file)
    }

    /// The contents' decision, before it becomes a Reading.
    struct Read: Sendable {
        let contents: DMGPlan.Contents
        let decision: DMGPlan.Decision
        func reading(_ file: URL) -> Reading {
            Reading(file: file, decision: decision, app: contents.apps.count == 1 ? contents.apps.first : nil, contents: contents)
        }
    }

    /// The volume's top level decided: its real `.app` folders (lstat, so the usual Applications link never counts, and
    /// nothing hidden), its installers, each app's checks and the copy already installed under its name.
    static func read(_ volume: URL) async throws -> Read {
        let names = try FileManager.default.contentsOfDirectory(atPath: volume.path(percentEncoded: false))
            .filter { !$0.hasPrefix(".") }.sorted()
        var apps: [DMGPlan.App] = [], installers: [String] = []
        for name in names {
            var info = stat()
            guard lstat(volume.appending(path: name).path(percentEncoded: false), &info) == 0,
                  info.st_mode & S_IFMT != S_IFLNK else { continue }
            let ext = (name as NSString).pathExtension.lowercased()
            if ext == "pkg" || ext == "mpkg" { installers.append(name) }
            if ext == "app", info.st_mode & S_IFMT == S_IFDIR { apps.append(try await app(volume.appending(path: name, directoryHint: .isDirectory))) }
        }
        let contents = DMGPlan.Contents(apps: apps, installers: installers)
        return Read(contents: contents, decision: DMGPlan.decide(contents, canWrite: apps.count != 1 || canWrite(apps[0].name)))
    }

    /// One app's verdict, team and version, and the installed copy under its name.
    private static func app(_ url: URL) async throws -> DMGPlan.App {
        let name = url.deletingPathExtension().lastPathComponent
        let version = Self.version(url)
        let (accepted, team) = try await verdict(url, name: name, version: version)
        let target = applications.appending(path: url.lastPathComponent, directoryHint: .isDirectory)
        var installed: DMGPlan.Installed?
        if FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) {
            let old = Self.version(target)
            installed = DMGPlan.Installed(team: try await installedTeam(target, name: name, version: old), version: old,
                                          running: running(target, name: name))
        }
        return DMGPlan.App(name: name, accepted: accepted, team: team, version: version, installed: installed)
    }

    /// The app's short version, else its build.
    static func version(_ app: URL) -> String? {
        let info = NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist")) as? [String: Any]
        return (info?["CFBundleShortVersionString"] ?? info?["CFBundleVersion"]) as? String
    }

    /// Both checks, in children with a timeout: codesign's strict deep verify and Gatekeeper's assessment; the team from
    /// the signature. A stand-in's `verdict.json` answers for the apps it names, by `"<name> <version>"` before `"<name>"`.
    private static func verdict(_ app: URL, name: String, version: String?) async throws -> (accepted: Bool, team: String?) {
        if let named = standInVerdict(name, version) { return (named.accepted, named.team) }
        let path = app.path(percentEncoded: false)
        let signed = (try? await ChildProcess.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", path], timeout: .seconds(180))) != nil
        let assessed = signed ? (try? await ChildProcess.run("/usr/sbin/spctl", ["--assess", "--type", "execute", path], timeout: .seconds(60))) != nil : false
        return (signed && assessed, team(app))
    }

    /// The installed copy's team: the stand-in's verdict for its name and version when it names one, else its signature.
    private static func installedTeam(_ app: URL, name: String, version: String?) async throws -> String? {
        if let named = standInVerdict(name, version) { return named.team }
        return team(app)
    }

    private static func standInVerdict(_ name: String, _ version: String?) -> (accepted: Bool, team: String?)? {
        guard let standIn, let data = try? Data(contentsOf: standIn.appending(path: "verdict.json")),
              let all = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { return nil }
        guard let named = version.flatMap({ all["\(name) \($0)"] }) ?? all[name] else { return nil }
        return (named["accepted"] as? Bool ?? false, named["team"] as? String)
    }

    /// The signature's Team ID, read in-process from the bundle on disk; nil for an unsigned or ad-hoc app.
    static func team(_ app: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Whether the installed copy is running: the stand-in's `running.json` names (`[{"name"}]`), else an app NSWorkspace
    /// lists from that bundle.
    static func running(_ app: URL, name: String) -> Bool {
        if let standIn {
            guard let data = try? Data(contentsOf: standIn.appending(path: "running.json")),
                  let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return false }
            return list.contains { $0["name"] as? String == name }
        }
        let path = app.resolvingSymlinksInPath().path(percentEncoded: false)
        return NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.resolvingSymlinksInPath().path(percentEncoded: false) == path }
    }

    /// Whether Pilot can put `<name>.app` in place without asking for more rights: the install folder writable, and any copy
    /// there a real folder (no link) this user owns, so it can go to the Trash. Pilot never escalates by itself.
    static func canWrite(_ name: String) -> Bool {
        let folder = applications.path(percentEncoded: false)
        guard access(folder, W_OK) == 0 else { return false }
        var info = stat()
        let target = applications.appending(path: "\(name).app").path(percentEncoded: false)
        guard lstat(target, &info) == 0 else { return true }
        return info.st_mode & S_IFMT == S_IFDIR && info.st_uid == getuid()
    }

    // MARK: Installing

    /// An item and where the Trash put it, so undo can bring it back (and Finder's Put Back works for a real Trash).
    struct Moved: Codable, Sendable, Equatable {
        let from: String
        let to: String
    }

    /// One install: the app put in place (its inode, so undo trashes only that copy), the copy it replaced and the image,
    /// each with where the Trash put it. `dmgLeft` says why the image stayed where it was.
    struct Done: Codable, Sendable, Equatable {
        let name: String
        let version: String?
        let app: String
        let inode: UInt64
        let replaced: Moved?
        var dmg: Moved?
        var dmgLeft: String?
    }

    /// Why an install stopped part way; what it says was put back.
    struct Failed: Error, CustomStringConvertible {
        let description: String
    }

    /// `file` installed when its decision is install: read on Pilot's own mount, the app copied from that same mount, the
    /// mount ejected, then the image to the Trash. Any other decision writes nothing and is answered as it is. `expected`
    /// is the app an Allow showed: a different one on this mount refuses, so what runs is what was asked. `overriding` is the
    /// asks a confirmed Replace… answered (another developer, an older version): those install too.
    static func install(_ file: URL, expected: DMGPlan.App? = nil, overriding: Set<DMGPlan.Reason> = []) async throws -> (Reading, Done?) {
        guard let quarantine = quarantine(file) else { return (Reading(file: file, decision: .skip(.notDownloaded), app: nil, contents: nil), nil) }
        if let early = DMGPlan.decide(quarantined: true, attached: await attached()[file.path(percentEncoded: false)] != nil,
                                      header: try await header(file)) {
            return (Reading(file: file, decision: early, app: nil, contents: nil), nil)
        }
        let (read, placed) = try await mounted(file) { volume in
            try await place(from: volume, quarantine: quarantine, expected: expected, overriding: overriding)
        }
        guard var done = placed else { return (read.reading(file), nil) }
        await binImage(file, into: &done)
        try record(done)
        return (read.reading(file), done)
    }

    /// The volume read again and, when it decides install, its one app put in place.
    static func place(from volume: URL, quarantine: String, expected: DMGPlan.App?, overriding: Set<DMGPlan.Reason> = []) async throws -> (Read, Done?) {
        let read = try await read(volume)
        let goes = switch read.decision {
        case .install: true
        case .ask(let reason): overriding.contains(reason)
        case .skip: false
        }
        guard goes, let app = read.contents.apps.first else { return (read, nil) }
        if let expected, expected != app { throw Failed(description: "\(app.name) changed since it was asked about, so nothing was installed") }
        return (read, try await put(volume.appending(path: "\(app.name).app", directoryHint: .isDirectory), app: app, quarantine: quarantine))
    }

    /// The app copied to a hidden staging name beside its place (same volume), the image's quarantine written on it, any
    /// copy there sent to the Trash, then the staging copy renamed into place: the app never sits at its place unquarantined,
    /// and a failure puts back what was there and bins the staging copy.
    private static func put(_ source: URL, app: DMGPlan.App, quarantine: String) async throws -> Done {
        let target = applications.appending(path: "\(app.name).app", directoryHint: .notDirectory)
        let staging = applications.appending(path: ".\(app.name).app.pilot-\(UUID().uuidString.prefix(8))", directoryHint: .notDirectory)
        let files = FileManager.default
        do {
            _ = try await ChildProcess.run("/usr/bin/ditto", [source.path(percentEncoded: false), staging.path(percentEncoded: false)], timeout: .seconds(600))
            guard setxattr(staging.path(percentEncoded: false), quarantineKey, quarantine, quarantine.utf8.count, 0, 0) == 0 else {
                throw Failed(description: "the quarantine mark was not written on \(app.name), so it was not installed")
            }
        } catch {
            if files.fileExists(atPath: staging.path(percentEncoded: false)) { _ = try? await FileOps.systemTrash(staging) }
            throw error
        }
        var replaced: Moved?
        if files.fileExists(atPath: target.path(percentEncoded: false)) {
            do { replaced = Moved(from: target.path(percentEncoded: false), to: try await FileOps.systemTrash(target).path(percentEncoded: false)) } catch {
                _ = try? await FileOps.systemTrash(staging)
                throw Failed(description: "the installed \(app.name) did not go to the Trash (\(error)), so it was left as it was")
            }
        }
        do { try files.moveItem(at: staging, to: target) } catch {
            if let replaced { try? files.moveItem(at: URL(filePath: replaced.to), to: target) }
            _ = try? await FileOps.systemTrash(staging)
            throw Failed(description: "\(app.name) was not put in place (\(error.localizedDescription)); the copy that was there is back")
        }
        var info = stat()
        _ = lstat(target.path(percentEncoded: false), &info)
        dmgLog.notice("dmg: installed \(app.name, privacy: .public) \(app.version ?? "", privacy: .public)\(replaced == nil ? "" : ", the old copy to the Trash", privacy: .public)")
        return Done(name: app.name, version: app.version, app: target.path(percentEncoded: false), inode: UInt64(info.st_ino), replaced: replaced)
    }

    /// The image to the Trash once its mount is gone; one that stays (still mounted, or the Trash refused) is left where it
    /// is, with why.
    static func binImage(_ file: URL, into done: inout Done) async {
        guard await attached()[file.path(percentEncoded: false)] == nil else {
            done.dmgLeft = "\(file.lastPathComponent) is still open, so it stays where it is"
            return
        }
        do { done.dmg = Moved(from: file.path(percentEncoded: false), to: try await FileOps.systemTrash(file).path(percentEncoded: false)) } catch {
            done.dmgLeft = "\(file.lastPathComponent) stays where it is: \(error)"
        }
    }

    // MARK: Undo

    /// The last install, for `pilot dmg undo`: one record, replaced by the next install.
    static var undoFile: URL { PilotFolder.support.appending(path: "dmg-install-undo.json") }

    static func record(_ done: Done) throws {
        try FileManager.default.createDirectory(at: PilotFolder.support, withIntermediateDirectories: true)
        try JSONEncoder().encode(done).write(to: undoFile, options: .atomic)
    }

    static var last: Done? { (try? Data(contentsOf: undoFile)).flatMap { try? JSONDecoder().decode(Done.self, from: $0) } }

    /// Takes back the last install: the app it put in place to the Trash (only that very copy, by its inode), and the copy
    /// it replaced back from the Trash. The image stays in the Trash, where Put Back finds it.
    static func undo() async throws -> (Done, trashed: Moved) {
        guard let done = last else { throw Failed(description: "no install to undo") }
        var info = stat()
        guard lstat(done.app, &info) == 0, UInt64(info.st_ino) == done.inode else {
            throw Failed(description: "\(done.name) at \(done.app) is not the copy Pilot installed, so nothing was undone")
        }
        if let replaced = done.replaced, !FileManager.default.fileExists(atPath: replaced.to) {
            throw Failed(description: "the replaced \(done.name) is no longer in the Trash, so nothing was undone")
        }
        let trashed = Moved(from: done.app, to: try await FileOps.systemTrash(URL(filePath: done.app)).path(percentEncoded: false))
        if let replaced = done.replaced {
            do { try FileManager.default.moveItem(at: URL(filePath: replaced.to), to: URL(filePath: replaced.from)) } catch {
                throw Failed(description: "\(done.name) went to the Trash, but the replaced copy did not come back: \(error.localizedDescription)")
            }
        }
        try? FileManager.default.removeItem(at: undoFile)
        dmgLog.notice("dmg: undid \(done.name, privacy: .public)")
        return (done, trashed)
    }

    // MARK: Mounting

    /// `body` on Pilot's own mount of `file`: read-only, hidden from Finder, at a private mount point, ejected however the
    /// body ends (an error, a timeout or a cancel included) before this returns.
    static func mounted<T: Sendable>(_ file: URL, _ body: (URL) async throws -> T) async throws -> T {
        try FileManager.default.createDirectory(at: mounts, withIntermediateDirectories: true)
        let point = mounts.appending(path: "\(ownMountPrefix)\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            _ = try await ChildProcess.run(diskutil, ["image", "attach", "--readOnly", "--nobrowse", "--mountPoint",
                                                      point.path(percentEncoded: false), file.path(percentEncoded: false)], timeout: .seconds(120))
            let result = try await body(point)
            await eject(point)
            return result
        } catch {
            await eject(point)
            throw error
        }
    }

    /// Ejects the volume at `point` (and its image), forced on a second try; true once it is gone. A point that is no
    /// mount (an attach that never mounted) is left alone.
    @discardableResult
    static func eject(_ point: URL) async -> Bool {
        let path = point.path(percentEncoded: false)
        guard isMountPoint(path) else { return true }
        for arguments in [["eject", path], ["unmount", "force", path]] {
            do {
                _ = try await ChildProcess.run(diskutil, arguments, timeout: .seconds(60))
                if !isMountPoint(path) { return true }
            } catch {
                dmgLog.error("dmg: \(arguments.joined(separator: " "), privacy: .public) failed, \(String(describing: error), privacy: .public)")
            }
        }
        return !isMountPoint(path)
    }

    /// Whether a volume is mounted right at `path`.
    static func isMountPoint(_ path: String) -> Bool {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return false }
        let on = withUnsafeBytes(of: info.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return on == (path.hasSuffix("/") ? String(path.dropLast()) : path)
    }
}

/// DMG install's switch and its two watches (spec dmg-install T3). Off until it is turned on (ADR 0020); while on, one
/// watch runs, by the mode: `download` watches ~/Downloads for a finished `.dmg` that arrived after the switch went on;
/// `open` watches mounts for a quarantined disk image the person opened. Neither runs in the settings process, under the
/// launch probe, or in a test run without the sandbox's stand-in.
@MainActor
final class DMGAutoInstall {
    static let shared = DMGAutoInstall()
    static let onKey = "dmgInstall.on", whenKey = "dmgInstall.when"

    enum When: String, CaseIterable, Sendable {
        /// When a download finishes: Downloads watched.
        case download
        /// When I open the DMG: mounts watched.
        case open
    }

    private let defaults: UserDefaults
    var isOn: Bool { didSet { defaults.set(isOn, forKey: Self.onKey); sync() } }
    var when: When { didSet { defaults.set(when.rawValue, forKey: Self.whenKey); sync() } }

    private var downloadsWatch: Watch?, mountWatch: Watch?
    var watchesDownloads: Bool { downloadsWatch != nil }
    var watchesMounts: Bool { mountWatch != nil }
    /// The launch asked for the watch: the switch turned on later starts it then.
    private var started = false
    /// Downloads' `.dmg` files by name and inode: those there when the watch started (never swept), and those handled or
    /// being handled since.
    private var seen: Set<String> = []
    /// Volumes the mount watch has taken, kept while they stay mounted, so a second notice for one mount (macOS's and the
    /// sandbox's, or a repeat) does nothing.
    private var volumes: Set<String> = []

    init(defaults: UserDefaults = .pilot()) {
        self.defaults = defaults
        isOn = defaults.object(forKey: Self.onKey) as? Bool ?? false
        when = (defaults.string(forKey: Self.whenKey)).flatMap(When.init(rawValue:)) ?? .download
    }

    /// The launch (and the sandbox host, which never launches): the watch the settings pick starts.
    func start() {
        started = true
        sync()
    }

    private func sync() {
        let live = started && isOn && DMGInstall.available
        if live && when == .download { startDownloads() } else { downloadsWatch?.cancel(); downloadsWatch = nil }
        if live && when == .open { startMounts() } else { mountWatch?.cancel(); mountWatch = nil; volumes = [] }
    }

    // MARK: The download mode

    private func startDownloads() {
        guard downloadsWatch == nil else { return }
        let folder = DMGInstall.downloads
        seen = Set(Self.images(in: folder).map(\.key))
        downloadsWatch = FolderWatch.start(folder, only: Self.mayBeImage) { [weak self] in self?.downloadsChanged() }
        dmgLog.notice("dmg: watching \(folder.lastPathComponent, privacy: .public) since now, \(self.seen.count) image(s) already there left alone")
    }

    /// A `.dmg` name, or one of a browser's partials for one.
    nonisolated static func mayBeImage(_ name: String) -> Bool {
        (Downloads.final(name) ?? name).lowercased().hasSuffix(".dmg")
    }

    /// The `.dmg` files in `folder`, each keyed by name and inode, so a file renamed onto a name is a new one.
    private static func images(in folder: URL) -> [(url: URL, key: String)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.filter { $0.lowercased().hasSuffix(".dmg") }.compactMap { name in
            var info = stat()
            let url = folder.appending(path: name)
            guard lstat(url.path(percentEncoded: false), &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            return (url, "\(name):\(info.st_ino)")
        }
    }

    private func downloadsChanged() {
        guard downloadsWatch != nil else { return }
        for (url, key) in Self.images(in: DMGInstall.downloads) where !seen.contains(key) && !Self.hasPartial(url) {
            seen.insert(key)
            Task { await self.finished(url, key: key) }
        }
    }

    /// Whether a browser still writes this name: Safari's `.download`, Chrome's `.crdownload` or Firefox's `.part` beside it.
    private static func hasPartial(_ url: URL) -> Bool {
        Downloads.partials.contains { FileManager.default.fileExists(atPath: url.path(percentEncoded: false) + ".\($0)") }
    }

    /// A new `.dmg` whose size holds across two reads a second apart is finished, and handled; one still growing waits
    /// for its next write.
    private func finished(_ url: URL, key: String) async {
        let size = { (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? Int) ?? -1 }
        let first = size()
        try? await Task.sleep(for: .seconds(1))
        guard downloadsWatch != nil, first > 0, size() == first, !Self.hasPartial(url) else {
            seen.remove(key)
            return
        }
        do {
            let (reading, done) = try await DMGInstall.install(url)
            handled(reading, done)
        } catch {
            dmgLog.error("dmg: \(url.lastPathComponent, privacy: .public) not installed: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: The open mode

    private func startMounts() {
        guard mountWatch == nil else { return }
        mountWatch = Watch.observing(NSWorkspace.didMountNotification, on: NSWorkspace.shared.notificationCenter) { note in
            guard let volume = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            MainActor.assumeIsolated { DMGAutoInstall.shared.mounted(volume) }
        }
        dmgLog.notice("dmg: watching mounts")
    }

    private func mounted(_ volume: URL) {
        let path = volume.standardizedFileURL.path(percentEncoded: false).trimmingSuffix("/")
        let mine = DMGInstall.mounts.path(percentEncoded: false).trimmingSuffix("/")
        // Pilot's own mounts are never a person's open; in the sandbox only its stand-in mounts count, never a real one.
        if (path as NSString).lastPathComponent.hasPrefix(DMGInstall.ownMountPrefix) { return }
        if DMGInstall.standIn != nil, !path.hasPrefix(mine + "/") { return }
        volumes = volumes.filter(DMGInstall.isMountPoint)
        guard mountWatch != nil, volumes.insert(path).inserted else { return }
        Task { await self.opened(URL(filePath: path, directoryHint: .isDirectory)) }
    }

    /// A volume the person opened: acted on only when it is a disk image's and carries quarantine (`MNT_QUARANTINE`, which
    /// a quarantined image's mount gets and a plain one's does not: T3's probe). The download mode's rules: a licence or a
    /// password asks too, as Pilot never takes macOS's answer to those as its own. An ask leaves the volume open.
    private func opened(_ volume: URL) async {
        let path = volume.path(percentEncoded: false).trimmingSuffix("/")
        var info = statfs()
        guard statfs(path, &info) == 0, info.f_flags & UInt32(MNT_QUARANTINE) != 0 else { return }
        guard let image = await DMGInstall.attached().first(where: { $0.value.contains(path) })?.key else { return }
        let file = URL(filePath: image)
        do {
            if let early = DMGPlan.decide(quarantined: true, attached: false, header: try await DMGInstall.header(file)) {
                return handled(DMGInstall.Reading(file: file, decision: early, app: nil, contents: nil), nil, volume: volume)
            }
            try await installOpened(file, volume: volume)
        } catch {
            dmgLog.error("dmg: \(file.lastPathComponent, privacy: .public) not installed: \(String(describing: error), privacy: .public)")
        }
    }

    /// An opened volume's app put in place, read from that volume, never mounting again; an install ejects it, which closes
    /// Finder's window, then sends the image to the Trash.
    @discardableResult
    private func installOpened(_ file: URL, volume: URL, expected: DMGPlan.App? = nil, overriding: Set<DMGPlan.Reason> = []) async throws -> DMGInstall.Done? {
        // The image's own mark when it reads; else a mark of Pilot's, so Gatekeeper still checks the first launch.
        let quarantine = DMGInstall.quarantine(file) ?? "0083;\(String(Int(Date.now.timeIntervalSince1970), radix: 16));Pilot;"
        let (read, placed) = try await DMGInstall.place(from: volume, quarantine: quarantine, expected: expected, overriding: overriding)
        guard var done = placed else {
            handled(read.reading(file), nil, volume: volume)
            return nil
        }
        if await DMGInstall.eject(volume) { await DMGInstall.binImage(file, into: &done) } else {
            done.dmgLeft = "\(file.lastPathComponent) is still open, so it stays where it is"
        }
        try? DMGInstall.record(done)
        handled(read.reading(file), done, volume: volume)
        return done
    }

    // MARK: Outcomes

    /// An ask no one has answered: the image, why, its app, and in the open mode the volume the person opened.
    struct Waiting {
        let file: URL
        let reason: DMGPlan.Reason
        let app: DMGPlan.App?
        let volume: URL?
    }

    /// The asks still waiting, oldest first; an answer, a newer outcome for the image or the image gone drops one.
    private var asks: [Waiting] = []
    var waiting: [Waiting] {
        asks.removeAll { !FileManager.default.fileExists(atPath: $0.file.path(percentEncoded: false)) }
        return asks
    }

    /// How a tip shows: a HUD tip on a Mac, an ask's staying up until it is closed or replaced; the sandbox host prints it.
    static var showTip: @MainActor (String, HUD.TipAction, _ seconds: TimeInterval) -> Void = { HUD.tip($0, seconds: $2, action: $1) }

    /// What a watch's install or ask comes to: an install's tip with Open, or an ask's tip with the one button that moves
    /// it on, and the ask kept for `pilot dmg`. Never a modal or a notification; a missed ask leaves the image untouched.
    private func handled(_ reading: DMGInstall.Reading, _ done: DMGInstall.Done?, volume: URL? = nil) {
        let file = reading.file.lastPathComponent
        dmgLog.notice("dmg: \(file, privacy: .public) \(reading.decision.words, privacy: .public) (\(self.when.rawValue, privacy: .public) mode)")
        asks.removeAll { $0.file == reading.file }
        switch reading.decision {
        case .skip: return
        case .install:
            guard let done else { return }
            let app = URL(filePath: done.app)
            Self.showTip("Installed \(done.name)" + (done.dmgLeft == nil ? "" : "; \(file) stays where it is"),
                         HUD.TipAction(title: "Open") { NSWorkspace.shared.openApplication(at: app, configuration: .init()) }, 6)
        case .ask(let reason):
            asks.append(Waiting(file: reading.file, reason: reason, app: reading.app, volume: volume))
            Self.showTip(Self.words(reason, file: file, app: reading.app), button(reason, reading, volume: volume), .infinity)
        }
    }

    /// An ask's words.
    static func words(_ reason: DMGPlan.Reason, file: String, app: DMGPlan.App?) -> String {
        let name = app?.name ?? file, version = app?.version.map { " \($0)" } ?? ""
        switch reason {
        case .licence: return "\(file) has a licence agreement, so Pilot left it to you"
        case .encrypted: return "\(file) needs its password, so Pilot left it to you"
        case .pkg: return "\(file) holds an installer, so Pilot left it to you"
        case .noApp: return "\(file) holds no app, so Pilot left it to you"
        case .severalApps: return "\(file) holds several apps, so Pilot left it to you"
        case .signature: return "\(file) failed its signature check, so Pilot did not install it"
        case .cannotWrite: return "Pilot can't put \(name) in Applications without more rights"
        case .running: return "\(name) is open"
        case .otherDeveloper: return "\(name)\(version) is from another developer than the installed one"
        case .older: return "\(name)\(version) is older than the installed\(app?.installed?.version.map { " \($0)" } ?? " copy")"
        }
    }

    /// An ask's one button. Quit and install and Replace… go through the confirm step; the rest open the image the normal
    /// way (Open in Finder, so macOS itself handles a licence or a password), or in the open mode bring its window forward.
    private func button(_ reason: DMGPlan.Reason, _ reading: DMGInstall.Reading, volume: URL?) -> HUD.TipAction {
        let file = reading.file
        switch reason {
        case .running:
            return HUD.TipAction(title: "Quit and install") { [weak self] in self?.quitAndInstall(reading, volume: volume) }
        case .otherDeveloper, .older:
            return HUD.TipAction(title: "Replace…") { [weak self] in self?.replace(reading, reason, volume: volume) }
        default:
            if let volume { return HUD.TipAction(title: "Show") { NSWorkspace.shared.open(volume) } }
            return HUD.TipAction(title: "Open in Finder") { NSWorkspace.shared.open(file) }
        }
    }

    /// Replace…, confirmed: the same app installed over the other developer's or the newer copy.
    private func replace(_ reading: DMGInstall.Reading, _ reason: DMGPlan.Reason, volume: URL?) {
        guard let app = reading.app else { return }
        let detail = "The installed \(app.name)\(app.installed?.version.map { " \($0)" } ?? "") goes to the Trash; \(reading.file.lastPathComponent) installs"
        InstallModule.confirm("Replace \(app.name) with\(app.version.map { " \($0)" } ?? " this copy")", detail) { [weak self] in
            Task { await self?.again(reading.file, volume: volume, expected: app, overriding: [reason]) }
        }
    }

    /// Quit and install, confirmed: the running copy asked to quit, the image installed once it has, then the app opened.
    private func quitAndInstall(_ reading: DMGInstall.Reading, volume: URL?) {
        guard let app = reading.app else { return }
        let target = DMGInstall.applications.appending(path: "\(app.name).app").resolvingSymlinksInPath().path(percentEncoded: false)
        InstallModule.confirm("Quit \(app.name) and install\(app.version.map { " \($0)" } ?? "")", "\(app.name) quits, \(reading.file.lastPathComponent) installs, then it opens again") { [weak self] in
            Task { @MainActor in
                let running = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.resolvingSymlinksInPath().path(percentEncoded: false) == target }
                running.forEach { $0.terminate() }
                for _ in 0..<60 where running.contains(where: { !$0.isTerminated }) { try? await Task.sleep(for: .milliseconds(250)) }
                guard running.allSatisfy(\.isTerminated) else {
                    return Self.showTip("\(app.name) did not quit, so nothing was installed", HUD.TipAction(title: "OK") {}, 6)
                }
                if let done = await self?.again(reading.file, volume: volume, expected: nil, overriding: []) {
                    NSWorkspace.shared.openApplication(at: URL(filePath: done.app), configuration: .init(), completionHandler: nil)
                }
            }
        }
    }

    /// An image read and installed again after an answer, by its mode's path; its outcome shows as any other.
    @discardableResult
    private func again(_ file: URL, volume: URL?, expected: DMGPlan.App?, overriding: Set<DMGPlan.Reason>) async -> DMGInstall.Done? {
        do {
            if let volume { return try await installOpened(file, volume: volume, expected: expected, overriding: overriding) }
            let (reading, done) = try await DMGInstall.install(file, expected: expected, overriding: overriding)
            handled(reading, done)
            return done
        } catch {
            dmgLog.error("dmg: \(file.lastPathComponent, privacy: .public) not installed: \(String(describing: error), privacy: .public)")
            Self.showTip("\(file.lastPathComponent) was not installed: \(error)", HUD.TipAction(title: "Open in Finder") { NSWorkspace.shared.open(file) }, 8)
            return nil
        }
    }
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String { count > 1 && hasSuffix(suffix) ? String(dropLast(suffix.count)) : self }
}
