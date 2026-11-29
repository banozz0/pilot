import AppKit
import Darwin
import OSLog
import PilotCore

private let roleLog = Logger(subsystem: "dev.banozz.pilot", category: "settings")

/// Pilot in the settings role (settings-process T1, ADR 0019): `--role=settings --page <page> [--tab <part>]`, spawned by
/// the main app (SettingsProcess). It starts nothing of a launch (no tap, tiler, bars, dock, socket server, Sparkle, login
/// item or prepares), builds its pages on the unlaunched Engine, opens every store read-only (PilotFolder.readOnly) with
/// its defaults in a throwaway suite, reads and changes the main app's through the link, and exits when its window closes
/// or its parent ends.
///
/// The agents' seam, in a test run's child or a dev build only: `--offscreen` (the window borderless at x -20000, alpha 0,
/// mouse ignored, and the process an accessory that never activates), `--close-after <s>` (the window closes as Cmd+W
/// closes it) and `--link-check '<verb line>'` (one request through the mirror's setter, its answer logged).
@MainActor
enum SettingsRole {
    static let isOn = LaunchRole.current == .settings
    static let offscreen = isOn && arguments.has("offscreen")

    /// The role's own words, parsed as the pilot command's are.
    private static let arguments = ControlArguments(Array(CommandLine.arguments.dropFirst()), switches: ["offscreen"])

    /// The defaults suite of a settings process without PILOT_STORE: its own, deleted at its exit (`end`).
    nonisolated static let throwawaySuite = NSTemporaryDirectory() + "dev.banozz.pilot.settings.\(getpid())"

    /// The kernel's start of this process, so dyld and the runtime count in the open's time.
    nonisolated static let started: Date = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return Date() }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }()

    private static var firstDrawn = false
    private static var parentWatch: DispatchSourceProcess?
    private static var closeWatch: NSObjectProtocol?

    /// applicationDidFinishLaunching in the role: the place asked, the parent watched, the link up, the window shown.
    static func run() {
        let seams = SettingsProcess.Seam.childFlags.filter(arguments.has)
        if !seams.isEmpty, !(isTestRun || PilotStore.isDevBuild) {
            roleLog.error("settings: --\(seams.joined(separator: " --"), privacy: .public) taken only by a dev build")
            exit(2)
        }
        watchParent()
        let page = arguments.value("page").flatMap(AppPage.init(rawValue:)) ?? .home
        let place = arguments.value("tab").flatMap(AppSection.init(rawValue:)).map(AppPlace.init) ?? AppPlace(page)
        if let link = SettingsLink() {
            Task {
                await SettingsMirror.shared.start(link, page: place.page)
                SettingsForwarder.start()
                if let press = arguments.value("press") { await self.press(press) }
                if let line = arguments.value("link-check") { await check(line) }
            }
        } else {
            roleLog.error("settings: no PILOT_SOCKET, so no link to the main app")
        }
        closeWatch = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let closing = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let closing, closing === AppWindowController.shared.window else { return }
                roleLog.notice("settings: window closed, exiting")
                // Once the close is done with the window.
                RunLoop.main.perform(inModes: [.common]) { end(0) }
            }
        }
        // Offscreen there is no tiler to wait for, so a locked screen (Sven away, an agent's run) never holds the open.
        if offscreen { AppWindowController.shared.screenLocked = { false } }
        AppWindowController.shared.open(place)
        if let after = arguments.value("close-after").flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + after) { AppWindowController.shared.window?.close() }
        }
    }

    /// The first page drawn after the start (PageSwitchTiming), once: the open's whole cost, from the kernel's start.
    static func drawn(_ page: String) {
        guard isOn, !firstDrawn else { return }
        firstDrawn = true
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        // Read at the draw itself, as the probe read it: a `top` a moment later already counts the pages built ahead.
        let footprint = String(format: "%.1f MB", Double(ProcessCost.now().footprint) / 1_048_576)
        say(roleLog, "settings: start → \(page) drawn \(ms) ms, footprint \(footprint)")
    }

    /// One line to the unified log and to stderr, which a sandbox host's own log gathers.
    private static func say(_ log: Logger, _ text: String) {
        log.notice("\(text, privacy: .public)")
        FileHandle.standardError.write(Data("\(text) (pid \(getpid()))\n".utf8))
    }

    /// The parent's exit or crash ends this process too; a parent gone before the watch (adopted by launchd) ends it now.
    private static func watchParent() {
        let parent = getppid()
        guard parent > 1 else { end(0) }
        let source = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { roleLog.notice("settings: the main app ended, exiting"); end(0) } }
        parentWatch = source
        source.resume()
    }

    /// `--press <key>=<value>`: a setting changed through the child's own store, as a page's control changes it, so the
    /// forwarder carries it to the main app; then what runs in this process, from the starts report, a line.
    private static func press(_ words: String) async {
        let parts = words.split(separator: "=", maxSplits: 1).map(String.init)
        guard parts.count == 2, let setting = try? SettingsSchema.live.setting(parts[0]), let value = try? setting.value(parts[1]) else {
            return linkLog.error("press: not <key>=<value> of a setting")
        }
        let applied = (try? await setting.apply(value)).map(SettingsMirror.line) ?? "refused here"
        say(linkLog, "press: \(parts[0]) = \(applied) in the child's store")
        try? await Task.sleep(for: .seconds(1))
        guard let engine = Engine.shared else { return }
        let running = Starts.rows(engine).filter { $0.running() }.map(\.id)
        say(roleLog, "settings: starts running here: \(running.isEmpty ? "none" : running.joined(separator: ", "))")
    }

    /// `--link-check`: one verb line through the mirror's setter, its answer in the link's log.
    private static func check(_ line: String) async {
        guard let request = try? ControlLine.request(Data(line.utf8)) else {
            return linkLog.error("link-check: not a verb line")
        }
        let answer = await SettingsMirror.shared.send(request)
        say(linkLog, "link-check: \(request.verb) answered \(SettingsMirror.said(answer, result: true))")
    }

    /// Out, with the throwaway defaults suite gone (a PILOT_STORE run keeps its file for the checks).
    nonisolated static func end(_ status: Int32) -> Never {
        if PilotStore.folder == nil { try? FileManager.default.removeItem(atPath: throwawaySuite + ".plist") }
        exit(status)
    }
}
