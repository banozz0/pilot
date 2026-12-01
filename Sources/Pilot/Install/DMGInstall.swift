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
