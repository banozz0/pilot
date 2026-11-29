import AppKit
import Darwin
import os
import PilotCore
import Security

private let settingsLog = Logger(subsystem: "dev.banozz.pilot", category: "settings")

/// The settings window in its own process (settings-process spec, ADR 0019): the main app spawns a second copy of its own
/// binary in the settings role (`--role=settings`, SettingsRole) with posix_spawn, never through LaunchServices, which would
/// reach this running Pilot. The child arms nothing, writes no store, talks to the main app over pilot.sock, and ends when
/// its window closes, handing back every page it built. One at a time. Off by default until every page is wired
/// (`settings.ownProcess`, T7); the in-process window stays the default.
@MainActor
final class SettingsProcess {
    static let shared = SettingsProcess()

    /// The hidden switch: every route that opens the window spawns the settings process only while it is on.
    static let switchKey = "settings.ownProcess"
    private static let defaults = UserDefaults.pilot()
    static var isOn: Bool {
        get { defaults.bool(forKey: switchKey) }
        set { defaults.set(newValue, forKey: switchKey) }
    }

    /// The agents' seam (settings-process notes, Agent seam): an offscreen window, a close after some seconds, one verb
    /// line through the mirror's setter, a sentinel key in the child's throwaway store. A test run's only.
    struct Seam {
        var offscreen = false
        var closeAfter: Double?
        var linkCheck: String?
        var sentinel: String?
        /// `<key>=<value>`, changed through the child's own store as a page's control changes it (SettingsRole.press).
        var press: String?
        /// A store edited through the child's own store as its page edits it (SettingsRole.edit), and Record pressed.
        var edit: String?
        var record = false

        /// The flags `pilot open` takes for it, and the ones the child takes (the sentinel goes as PILOT_STORE_SENTINEL).
        static let openFlags = ["offscreen", "close-after", "link-check", "sentinel", "press", "edit", "record"]
        static let childFlags = ["offscreen", "close-after", "link-check", "press", "edit", "record"]

        /// The child's words for it.
        var arguments: [String] {
            (offscreen ? ["--offscreen"] : []) + (closeAfter.map { ["--close-after", String($0)] } ?? [])
                + (linkCheck.map { ["--link-check", $0] } ?? []) + (press.map { ["--press", $0] } ?? [])
                + (edit.map { ["--edit", $0] } ?? []) + (record ? ["--record"] : [])
        }
    }

    /// The child's pid, 0 for none; read by the socket's accept off the main actor (isOwnChild).
    nonisolated private static let child = OSAllocatedUnfairLock(initialState: pid_t(0))
    private var exitWatch: DispatchSourceProcess?

    /// The running child's pid, nil for none.
    var pid: pid_t? {
        let pid = Self.child.withLock { $0 }
        return pid > 0 ? pid : nil
    }

    /// Every route that opens the window comes here first (AppWindowController.open): true when the settings process took
    /// it. Never in the settings process itself, which shows the window.
    func takes(_ place: AppPlace?) -> Bool {
        guard !PilotFolder.readOnly, Self.isOn else { return false }
        do { try open(place) } catch { settingsLog.error("settings: not spawned, \(error.localizedDescription, privacy: .public); the window opens here") ; return false }
        return true
    }

    /// Spawns the child on `place`, or brings the running one forward (its page stays: moving it is T7's).
    @discardableResult
    func open(_ place: AppPlace?, seam: Seam = Seam()) throws -> pid_t {
        if let pid {
            NSRunningApplication(processIdentifier: pid)?.activate()
            settingsLog.notice("settings: process \(pid) already open, brought forward")
            return pid
        }
        guard let socket = ControlSocket.served else { throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "no control socket served"]) }
        let environment = ProcessInfo.processInfo.environment
        // In a test run the bundle is xctest's: the slot's built Pilot stands in (Agent seam).
        let binary = isTestRun ? environment["PILOT_SETTINGS_BINARY"].map { URL(filePath: $0) } : Bundle.main.executableURL
        guard let binary else { throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "no settings binary (PILOT_SETTINGS_BINARY)"]) }

        var arguments = [binary.path(percentEncoded: false), "--role=settings", "--page", place?.page.rawValue ?? AppPage.home.rawValue]
        if let section = place?.section { arguments += ["--tab", section.rawValue] }
        arguments += seam.arguments
        // The child's environment: this one's, less the test run's and the loader's, with libmalloc's space-efficient mode
        // (LSEnvironment never reaches a spawned child) and the socket to talk to.
        var childEnvironment = environment.filter { key, _ in
            !key.hasPrefix("PILOT_SANDBOX") && !key.hasPrefix("PILOT_SETTINGS_") && !key.hasPrefix("DYLD_") && !key.hasPrefix("XCTest")
                && !["PILOT_STORE", "PILOT_STORE_SENTINEL", "PILOT_SOCKET"].contains(key)
        }
        childEnvironment[MallocMode.variable] = "1"
        childEnvironment["PILOT_SOCKET"] = socket.path(percentEncoded: false)
        // A test run's child store is named by the run, a dev build's sits beside its own; the real child's is its own
        // throwaway suite (SettingsRole.throwawaySuite).
        let childStore = isTestRun ? environment["PILOT_SETTINGS_CHILD_STORE"].map { URL(filePath: $0) }
            : PilotStore.folder?.appending(path: "settings-child")
        if let childStore {
            childEnvironment["PILOT_STORE"] = childStore.path(percentEncoded: false)
            // It reads this run's own folder, as the real one reads the main app's.
            childEnvironment["PILOT_STORE_SUPPORT"] = PilotFolder.support.path(percentEncoded: false)
            if isTestRun, let sentinel = seam.sentinel { childEnvironment["PILOT_STORE_SENTINEL"] = sentinel }
            // Each child starts on an empty suite, as the real one does: a defaults.plist an earlier child left at the
            // same path makes CFPreferences drop every later write to a key it holds, the seed's and the pages' both, so
            // the bar's items never reached the main app (T2's open finding, 2026-11-29).
            try? FileManager.default.removeItem(at: childStore.appending(path: "defaults.plist"))
        }

        let pid = try Self.spawn(arguments, environment: childEnvironment.map { "\($0.key)=\($0.value)" })
        Self.child.withLock { $0 = pid }
        watchExit(pid)
        settingsLog.notice("settings: spawned process \(pid) on \(arguments[3], privacy: .public)")
        return pid
    }

    /// The child gets only stdin, stdout and stderr (never the socket's listener or a client's connection, which would make
    /// it hold the main app's server open), and every signal at its default: the main app ignores SIGTERM, and an ignored
    /// signal survives exec.
    private static func spawn(_ arguments: [String], environment: [String]) throws -> pid_t {
        var pid = pid_t()
        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment.map { strdup($0) } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var attributes: posix_spawnattr_t?
        var files: posix_spawn_file_actions_t?
        posix_spawnattr_init(&attributes)
        posix_spawn_file_actions_init(&files)
        defer { posix_spawnattr_destroy(&attributes); posix_spawn_file_actions_destroy(&files) }
        var defaults = sigset_t(), none = sigset_t()
        sigfillset(&defaults)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        for fd: Int32 in 0...2 { posix_spawn_file_actions_addinherit_np(&files, fd) }
        let status = posix_spawn(&pid, arguments[0], &files, &attributes, argv, envp)
        guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: status) ?? .EINVAL) }
        return pid
    }

    /// The child's exit, reaped: the next open spawns a new one.
    private func watchExit(_ pid: pid_t) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            var status: Int32 = 0
            waitpid(pid, &status, 0)
            MainActor.assumeIsolated {
                Self.child.withLock { if $0 == pid { $0 = 0 } }
                // A hover's try-on the child started ends with it.
                if Look.shared.trialID != nil { Look.shared.endTrial() }
                self?.exitWatch?.cancel()
                self?.exitWatch = nil
                settingsLog.notice("settings: process \(pid) ended, status \(status)")
            }
        }
        exitWatch = source
        source.resume()
    }

    /// Whether the peer behind a socket connection is the child this Pilot spawned: its pid, and its code signed as
    /// Pilot's own (identifier and team), checked by the kernel's audit token so a reused pid cannot pass.
    nonisolated static func isOwnChild(_ peer: audit_token_t) -> Bool {
        var audit = peer
        // audit_token_to_pid's field (libbsm, which Pilot does not link): the pid is the token's sixth word.
        let pid = pid_t(bitPattern: audit.val.5)
        guard pid > 0, child.withLock({ $0 }) == pid else { return false }
        let bytes = Data(bytes: &audit, count: MemoryLayout<audit_token_t>.size)
        var code: SecCode?
        guard let requirement, SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: bytes] as CFDictionary, [], &code) == errSecSuccess,
              let code else { return false }
        let valid = SecCodeCheckValidity(code, [], requirement) == errSecSuccess
        if !valid { settingsLog.error("settings: process \(pid) is the child's pid but not signed as Pilot; not trusted") }
        return valid
    }

    /// Pilot's designated requirement: its identifier, under Apple's anchor, the Developer ID team's leaf.
    nonisolated static let signature = #"identifier "dev.banozz.pilot" and anchor apple generic and certificate leaf[subject.OU] = "GL73UM2KWK""#
    /// Compiled once; a SecRequirement is immutable.
    nonisolated(unsafe) private static let requirement: SecRequirement? = {
        var compiled: SecRequirement?
        return SecRequirementCreateWithString(signature as CFString, [], &compiled) == errSecSuccess ? compiled : nil
    }()
}

extension SettingsSchema {
    /// `settings.ownProcess`, on no page (its page name opens nothing, so the window's search never lists it): the command
    /// and T7 flip it.
    func registerSettingsProcess() {
        register([.bool(SettingsProcess.switchKey, "Settings open in their own process", page: "hidden", standard: false,
                         read: { SettingsProcess.isOn }, write: { SettingsProcess.isOn = $0 })])
    }
}
