import AppKit
import Darwin
import os
import PilotCore
import PilotTiler
import Security

private let settingsLog = Logger(subsystem: "dev.banozz.pilot", category: "settings")

/// The settings window in its own process (settings-process spec, ADR 0019): the main app spawns a second copy of its own
/// binary in the settings role (`--role=settings`, SettingsRole) with posix_spawn, never through LaunchServices, which would
/// reach this running Pilot. The child arms nothing, writes no store, talks to the main app over pilot.sock, and ends when
/// its window closes, handing back every page it built. One at a time. On by default since T3 (`settings.ownProcess`);
/// off, the window opens in this process as before.
///
/// The spare (T3, Sven's answer B, 2026-11-27): one idle settings process, started 10 s after launch and again right after
/// each close, that an open adopts, so the open costs the window's draw and not a process start. It seeded its stores and
/// read the listed store files at its start, so it is let go as soon as what its pages show changes (a listed store
/// written, a shown setting moved), and the next one starts once `quiet` passes with no other change (speed spec T15); an
/// open still adopts it only while the main app's defaults and those files are as they were then. A spare that ends by
/// itself is replaced once, then not again until a window closes or takes one, so a build that cannot start never loops.
/// It waits light, about 12 MB, and builds its window and Home only once an open looks likely (`mayOpen`): the launcher
/// or the bar's Pilot menu opened, or the pointer came to Pilot's icon in the dock. Not opened within `staysWarm`, a
/// fresh light one takes its place (Sven, 2026-12-24: a warm one held 45 MB all day; it replaces Q715).
///
/// The swap (Sven, 2026-12-04, Q470): a window out of use for 15 min asks for a fresh process (`swap`), which
/// takes its page, frame and tiler slot, and then closes, handing back everything it grew.
@MainActor
final class SettingsProcess {
    static let shared = SettingsProcess()

    /// The switch: every route that opens the window spawns the settings process only while it is on. Unset reads on, so
    /// an install from before T3 takes it too (the snapshot writes no value for it).
    static let switchKey = "settings.ownProcess"
    private static let defaults = UserDefaults.pilot()
    static var isOn: Bool {
        get { defaults.object(forKey: switchKey) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: switchKey)
            if !newValue { shared.letSpareGo("the switch went off") }
        }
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

    /// The children running, spare or window, two while a swap hands the window over (the old one's last writes go after
    /// the new one started); read by the socket's accept off the main actor (isOwnChild).
    nonisolated private static let children = OSAllocatedUnfairLock(initialState: Set<pid_t>())
    private var exitWatches: [pid_t: DispatchSourceProcess] = [:]
    /// The child showing the window, nil for none: an idle spare is not one. Its close starts the next spare. Set by a
    /// test to its stand-in.
    var pid: pid_t?

    private struct Spare {
        let pid: pid_t
        /// The write end of its stdin: the open's words go here, and closing it with none sent ends the spare.
        let input: FileHandle
        /// What its pages show, as the main app held it when the spare started (shown()).
        let shown: [String: JSONValue]
        /// Told to build its window and Home (warmSpare).
        var warmed = false
    }

    /// Why a spare that read `base` no longer shows `now`, nil while it does.
    private static func moved(_ now: [String: JSONValue], since base: [String: JSONValue]) -> String? {
        let keys = now.filter { base[$0.key] != $0.value }.keys.sorted()
        return keys.isEmpty ? nil : "changed since it started: \(keys.joined(separator: ", "))"
    }
    private var spare: Spare?

    /// How long after the last sign of an open a warmed spare waits before a light one takes its place.
    var staysWarm: Duration = .seconds(30)
    /// Until when an open is likely, nil once it is not; `cooling` waits for it.
    private var likelyUntil: ContinuousClock.Instant?
    private var cooling: Task<Void, Never>?

    /// The launch's first spare, from Pilot's start (PilotApp; the sandbox host's PILOT_SANDBOX_SPARE).
    static let firstSpare: Duration = .seconds(10)
    /// How long no change must come before a let-go spare's replacement starts: a burst of writes starts one (T15).
    var quiet: Duration = .seconds(5)
    /// What starts a spare once a quiet passes: startSpare, or a test's stand-in.
    lazy var startsSpare: () throws -> Void = { [unowned self] in try self.startSpare() }
    /// The replacement waiting for its quiet.
    private var refill: Task<Void, Never>?
    /// A spare that ended by itself was replaced since a window last closed: the next is not.
    private var replacedEnded = false
    /// Why no spare is ready, and since when: a cold open's line says it.
    private var noSpare = (why: "none started yet", at: Date())
    /// The main app's defaults, looked at again after they change while a spare runs or one waits (lookAgain).
    private var defaultsWatch: NSObjectProtocol?
    private var lookPending = false
    /// What the pages show, as the last look read it while a replacement waits for its quiet.
    private var lastLook: [String: JSONValue]?

    /// The idle spare's pid, nil for none.
    var sparePid: pid_t? { spare?.pid }
    /// Whether a spare should be ready: the switch on, and never under the launch probe. The starts report reads it too.
    static var spareWanted: Bool { isOn && !LaunchProbe.isOn }

    /// Every route that opens the window comes here first (AppWindowController.open): true when the settings process took
    /// it. Never in the settings process itself, which shows the window.
    func takes(_ place: AppPlace?, setup: SetupSection? = nil, widget: String? = nil) -> Bool {
        guard !PilotFolder.readOnly, Self.isOn else { return false }
        do { try open(place, setup: setup, widget: widget) } catch { settingsLog.error("settings: not spawned, \(error.localizedDescription, privacy: .public); the window opens here") ; return false }
        return true
    }

    /// Shows the window on `place`, at System's `setup` card or with the Dock page's `widget` picked if one: the open child brought forward and moved to `place`
    /// when it names one (an `open` event; Sven, 2026-12-19: Keep awake's bar menu row left it on Home), the spare
    /// adopted, or a new child spawned.
    @discardableResult
    func open(_ place: AppPlace?, setup: SetupSection? = nil, widget: String? = nil, seam: Seam = Seam()) throws -> pid_t {
        let began = Date()
        MemoryLog.used(.settingsOpened)
        ReportStore.standard.settle()
        // The open's id, which the child's drawn line names too (speed spec T1): one open, both processes' lines.
        Self.opens += 1
        let id = "\(getpid())-\(Self.opens)"
        let placeWords = ["--page", place?.page.rawValue ?? AppPage.home.rawValue] + (place?.section.map { ["--tab", $0.rawValue] } ?? [])
            + (setup.map { ["--setup", $0.rawValue] } ?? []) + (widget.map { ["--widget", $0] } ?? [])
        // An open means the window is in use, which an idle swap is not for: a swap waiting for its new window ends, and the
        // old one keeps the window and takes the open (an open there reached only the old one, which then closed; speed
        // spec T16, R21).
        if let swapping {
            settingsLog.notice("settings: open \(id, privacy: .public) while process \(swapping.pid) takes the window over: process \(swapping.old) keeps it")
            pid = swapping.old
            swapEnded("an open came first")
        }
        if let pid {
            if place != nil { ControlWatch.shared.emit(.open, ["words": .array(placeWords.map(JSONValue.string))]) }
            TilerOwnWindows.broughtForward(pid)
            NSRunningApplication(processIdentifier: pid)?.activate()
            settingsLog.notice("settings: process \(pid) already open, brought forward\(place == nil ? "" : " to \(placeWords[1])", privacy: .public)")
            return pid
        }
        // The open came: the spare after this window starts light.
        likelyUntil = nil
        var seam = seam
        // A test run's children are offscreen whatever asked for them: with the switch on, a plain `pilot open` on a
        // sandbox host spawns one too, and it must never draw on the Mac it runs on.
        if isTestRun { seam.offscreen = true }
        let words = placeWords + seam.arguments + ["--open-id", id]
        if let pid = adopt(words, sentinel: seam.sentinel, began: began) { return pid }
        let pid = try launch(words, sentinel: seam.sentinel, input: nil)
        self.pid = pid
        // Why it was cold: what let the spare go, or kept one from starting, and how long before.
        let cold = "no spare: \(noSpare.why), \(Self.ms(since: noSpare.at)) ms before" + (refill != nil ? ", the next waiting for quiet" : "")
        settingsLog.notice("settings: spawned process \(pid) on \(words[1], privacy: .public) (open \(id, privacy: .public), \(cold, privacy: .public)) in \(Self.ms(since: began)) ms")
        return pid
    }

    /// The opens this process asked for, for each one's id.
    private static var opens = 0
    private static func ms(since: Date) -> Int { Int(Date().timeIntervalSince(since) * 1000) }

    /// The window's process `old`, out of use for 15 min, swapped for a fresh one (SettingsRole.recycle; Sven, 2026-12-04,
    /// Q470): a child spawned on `page` and `tab` ("-" for none) with window `window`'s frame, placed
    /// in that window's spot in the tiler; answered once the new window drew and follows the main app, and `old` closes
    /// then. Not so within `swapWait`, or an open came first, the new one goes and `old` stays.
    func swap(from old: pid_t, page: String, tab: String, window: UInt32, frame: String) async throws(ControlError) -> JSONValue {
        guard old == pid, swapping == nil else { throw ControlError(.denied, "only the open window's process swaps, one at a time") }
        let words = ["--page", page] + (tab == "-" ? [] : ["--tab", tab]) + ["--recycle", String(window), "--frame", frame]
            + (isTestRun ? ["--offscreen"] : [])
        let new: pid_t
        // A spare never runs while a window is open (startSpare): the swap spawns its own.
        do { new = try launch(words, sentinel: nil, input: nil) }
        catch { throw ControlError(.notReady, "no settings process: \(error.localizedDescription)") }
        pid = new
        TilerOwnWindows.handOver(window, to: new)
        settingsLog.notice("settings: process \(new) takes over idle process \(old)'s window on \(page, privacy: .public)")
        let failed = await withCheckedContinuation { ended in
            let timeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(Self.swapWait))
                if !Task.isCancelled { self?.swapEnded("process \(new) did not draw within \(Int(Self.swapWait)) s") }
            }
            swapping = (new, old, ended, timeout)
        }
        if let failed {
            TilerOwnWindows.handOver(nil, to: new)
            kill(new, SIGTERM)
            pid = old
            throw ControlError(.notReady, failed)
        }
        return .object(["pid": .number(Double(new))])
    }

    /// The new process's window drew and its watch follows the main app (`page-press swapped`, from it alone).
    func swapped(by peer: pid_t) throws(ControlError) {
        guard swapping?.pid == peer else { throw ControlError(.denied, "no swap waits on process \(peer)") }
        swapEnded(nil)
    }

    /// A swap's new process and the old one, the old one's answer waiting on it (swapped), and that wait's end.
    private var swapping: (pid: pid_t, old: pid_t, ended: CheckedContinuation<String?, Never>, timeout: Task<Void, Never>)?
    static let swapWait: TimeInterval = 10

    /// The swap ends: nil once the new window drew, else why it did not take the window.
    private func swapEnded(_ failed: String?) {
        guard let waiting = swapping else { return }
        swapping = nil
        waiting.timeout.cancel()
        waiting.ended.resume(returning: failed)
    }

    /// The spare, started now unless one runs or a window is open; a test run's is offscreen.
    @discardableResult
    func startSpare(offscreen: Bool = false) throws -> pid_t {
        if let spare { return spare.pid }
        if quitting { throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "Pilot is quitting"]) }
        if let pid { throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "process \(pid) shows the window"]) }
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // This end gives EPIPE, never SIGPIPE, if the spare is gone (a signal would end the main app, its key tap with it),
        // and closes in every other child, or the spare would never see its end.
        _ = fcntl(ends[1], F_SETNOSIGPIPE, 1)
        for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        let input = FileHandle(fileDescriptor: ends[1], closeOnDealloc: true)
        defer { close(ends[0]) }
        let pid = try launch(["--spare"] + (offscreen || isTestRun ? ["--offscreen"] : []), sentinel: nil, input: ends[0])
        spareStarted(pid, input: input)
        watchDefaults()
        settingsLog.notice("settings: spare \(pid) started \(Self.ms(since: SettingsRole.started)) ms after this process")
        return pid
    }

    /// The spare is `pid`, its stdin's write end `input`; a test's is its stand-in.
    func spareStarted(_ pid: pid_t, input: FileHandle) {
        spare = Spare(pid: pid, input: input, shown: Self.shown())
        refill?.cancel()
        refill = nil
        lastLook = nil
        if likelyUntil != nil { warmSpare("an open is still likely") }
    }

    /// The window may open soon: the spare builds it now, and so does one that starts meanwhile. Called again (each of
    /// the launcher's views), it only waits longer. `sign` is what the log says of it.
    func mayOpen(_ sign: String) {
        guard Self.spareWanted, !PilotFolder.readOnly, !quitting, pid == nil else { return }
        likelyUntil = .now + staysWarm
        warmSpare(sign)
        guard cooling == nil else { return }
        cooling = Task { @MainActor [weak self] in
            while let until = self?.likelyUntil, until > .now { try? await Task.sleep(until: until) }
            self?.cool()
        }
    }

    private func warmSpare(_ sign: String) {
        guard let spare, !spare.warmed else { return }
        self.spare?.warmed = true
        // A spare already gone refuses it: its exit is watched (watchExit).
        try? spare.input.write(contentsOf: Self.line(SettingsRole.warmWords))
        settingsLog.notice("settings: spare \(spare.pid) told to warm, \(sign, privacy: .public)")
    }

    /// No open came: a light spare takes the warmed one's place. A new process, since a window torn down leaves most of
    /// its memory in malloc's zones, which only an exit gives back.
    private func cool() {
        (likelyUntil, cooling) = (nil, nil)
        guard spare?.warmed == true else { return }
        letSpareGo("no open came while it was warm")
        startIfWanted()
    }

    /// One line on a spare's stdin.
    private static func line(_ words: [String]) -> Data { ((try? JSONEncoder().encode(words)) ?? Data()) + Data([0x0A]) }

    /// The spare `after` from now, unless one runs or a window is open by then.
    func startSpare(after: Duration) {
        Task { @MainActor in
            try? await Task.sleep(for: after)
            startIfWanted()
        }
    }

    /// Whether a spare may start now: wanted, Pilot not quitting, none running and no window open.
    private var spareMayStart: Bool { Self.spareWanted && !quitting && spare == nil && pid == nil }

    private func startIfWanted() {
        guard spareMayStart else { return }
        do { try startsSpare() } catch { failed(error) }
    }

    private func failed(_ error: any Error) {
        noSpare = ("its start failed: \(error.localizedDescription)", Date())
        settingsLog.error("settings: no spare, \(error.localizedDescription, privacy: .public)")
    }

    /// What a spare's pages show changed (a listed store written, a shown setting moved): the spare goes, and the next one
    /// starts once `quiet` passes with no other change (speed spec T15). While a window is open its close starts one.
    func changed(_ why: String) {
        letSpareGo(why)
        if spareMayStart { refillAfterQuiet() }
    }

    /// The next spare once `quiet` passes; each change in it starts the wait again.
    private func refillAfterQuiet() {
        refill?.cancel()
        refill = Task { @MainActor [weak self] in
            try? await Task.sleep(for: self?.quiet ?? .zero)
            guard let self, !Task.isCancelled else { return }
            refill = nil
            startIfWanted()
        }
    }

    /// A spare that ended by itself is replaced once, then not again until a window closes.
    func spareEnded() {
        guard !replacedEnded else { return letSpareGo("it ended by itself") }
        replacedEnded = true
        changed("it ended by itself")
    }

    /// A setting the pages show, changed with no window open (a `pilot set`, the bar's menu, a theme's Apply), lets the
    /// spare go too: its defaults are looked at again a second after they change, while a spare runs or one waits for its
    /// quiet (a shown setting that moved then starts the wait again). Keys no page shows change in plain use: each change
    /// costs a look, at most one a second (1.4 ms in a debug sandbox).
    private func watchDefaults() {
        guard defaultsWatch == nil else { return }
        defaultsWatch = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: Self.defaults, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.defaultsChanged() }
        }
    }

    private func defaultsChanged() {
        guard spare != nil || refill != nil, !lookPending else { return }
        lookPending = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.lookAgain()
        }
    }

    private func lookAgain() {
        lookPending = false
        guard spare != nil || refill != nil else { return }
        let began = ContinuousClock.now, now = Self.shown()
        // What the bench reads: how often a look runs and its main-thread time.
        SpeedCounts.add("spare looks")
        SpeedCounts.add("spare look µs", Int((ContinuousClock.now - began) / .microseconds(1)))
        let base = spare?.shown ?? lastLook ?? now
        lastLook = now
        if let moved = Self.moved(now, since: base) { changed(moved) }
    }

    /// The spare takes the open: the words, one JSON line on its stdin, with when the open began (so its drawn line counts
    /// this check too). Nil when it cannot (none, a sentinel that needs its own start, what its pages show changed since it
    /// started, or gone): it is let go and the open spawns a child.
    private func adopt(_ words: [String], sentinel: String?, began: Date) -> pid_t? {
        guard let spare else { return nil }
        let moved = Self.moved(Self.shown(), since: spare.shown)
        guard sentinel == nil, moved == nil else {
            letSpareGo(sentinel != nil ? "a sentinel needs its own start" : moved ?? "")
            return nil
        }
        self.spare = nil
        defer { try? spare.input.close() }
        do { try spare.input.write(contentsOf: Self.line(words + ["--opened-at", String(began.timeIntervalSince1970)])) } catch {
            settingsLog.error("settings: spare \(spare.pid) took no open (\(error.localizedDescription, privacy: .public)); a new process opens")
            return nil
        }
        pid = spare.pid
        settingsLog.notice("settings: spare \(spare.pid) took the open on \(words[1], privacy: .public) (open \(words.last ?? "?", privacy: .public)) in \(Self.ms(since: began)) ms")
        return spare.pid
    }

    /// The spare goes: its stdin closed with nothing on it, so it exits by itself.
    func letSpareGo(_ why: String) {
        guard let spare else { return }
        self.spare = nil
        noSpare = ("let go, \(why)", Date())
        try? spare.input.close()
        settingsLog.notice("settings: spare \(spare.pid) let go, \(why, privacy: .public)")
    }

    /// What the pages show from the main app's defaults: every setting the schema knows (secrets left out) and the blobs a
    /// page saves whole. Keys no page shows (where the notes panel was left, recent apps) change in plain use and would
    /// let every spare go; the file stores let it go as they are written (StoreSync.written).
    static func shown() -> [String: JSONValue] {
        let schema = SettingsSchema.live
        var shown: [String: JSONValue] = [:]
        // Not the rings' own: their file lets the spare go as it is written, and asking here would read it at every launch
        // (extras-page T3).
        for (key, setting) in schema.keys where setting.kind != .secret && !SmallTool.rings.settings.contains(key) { shown[key] = try? schema.get(key) }
        // A device hidden from the top bar since the spare started: its System page would still show it.
        for (list, ids) in HiddenRows.shared.ids { shown[HiddenRows.key(list)] = .array(ids.sorted().map(JSONValue.string)) }
        // So would the sidebar, Voice and Abilities a tool switched since: from its tip, a key it got or `pilot`.
        shown[SmallToolSettings.hiddenKey] = .array(SmallToolSettings.shared.hidden.map(\.id).sorted().map(JSONValue.string))
        shown[AbilitySettings.addedKey] = .array(AbilitySettings.shared.added.sorted().map(JSONValue.string))
        // And Look, Files, Your menu and the Binds editor a list changed since.
        shown.merge(StoreSync.listsNow()) { $1 }
        // The palette Apply wrote (Look.setNativePalette): a pack edited and applied again under its own id changes its
        // colours and no setting (speed spec T15).
        for key in StoreSync.blobKeys + ["look.appliedPalette"] { shown[key] = defaults.data(forKey: key).map { .string($0.base64EncodedString()) } ?? .null }
        return shown
    }

    /// One child spawned with `words` after its role; `input` becomes its stdin (a spare's), else it shares this one's.
    private func launch(_ words: [String], sentinel: String?, input: Int32?) throws -> pid_t {
        guard let socket = ControlSocket.served else { throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "no control socket served"]) }
        let environment = ProcessInfo.processInfo.environment
        // In a test run the bundle is xctest's: the slot's built Pilot stands in (Agent seam).
        let binary = isTestRun ? environment["PILOT_SETTINGS_BINARY"].map { URL(filePath: $0) } : Bundle.main.executableURL
        guard let binary else { throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "no settings binary (PILOT_SETTINGS_BINARY)"]) }

        let arguments = [binary.path(percentEncoded: false), "--role=settings"] + words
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
            if isTestRun, let sentinel { childEnvironment["PILOT_STORE_SENTINEL"] = sentinel }
            // Each child starts on an empty suite, as the real one does: a defaults.plist an earlier child left at the
            // same path makes CFPreferences drop every later write to a key it holds, the seed's and the pages' both, so
            // the bar's items never reached the main app (T2's open finding, 2026-11-29).
            try? FileManager.default.removeItem(at: childStore.appending(path: "defaults.plist"))
        }
        let pid = try Self.spawn(arguments, environment: childEnvironment.map { "\($0.key)=\($0.value)" }, input: input)
        track(pid)
        return pid
    }

    /// A child counted and its exit watched; a test tracks its own stand-in.
    func track(_ pid: pid_t) {
        Self.children.withLock { _ = $0.insert(pid) }
        watchExit(pid)
    }

    /// The settings process that asked for this quit (`page-press quit|relaunch`): it ends after this app (SettingsRole
    /// .ending), so the quit never waits on it.
    var quitAsker: pid_t?

    /// Set by this app's quit: no spare starts after it.
    private(set) var quitting = false

    /// This app's quit begins: no spare starts from now on. Whether children but the asker run, to end first (endForQuit).
    func quitBegins() -> Bool {
        quitting = true
        return !othersToEnd.isEmpty
    }

    /// This instance's children still running (each watched until it exits), the asker left out.
    private var othersToEnd: Set<pid_t> { Set(exitWatches.keys).subtracting(quitAsker.map { [$0] } ?? []) }

    /// This app's quit: every other child ends first, so a reopen made the moment this pid is gone (Pilot's own relaunch,
    /// or the reopen of System Settings' Quit & Reopen) never goes to a child about to end (LaunchServices hands an open
    /// to a live process of the bundle, and a posix_spawned child is one). SIGTERM ends a child at once (its role keeps
    /// the signal's default, `spawn`); at most `quitWait`, then `done`, off the main thread. The wait never needs the main
    /// queue: a quit can start inside a main-queue callout (Uninstall's end runs in a Task), where it never drains (332a4327).
    func endForQuit(then done: @escaping @Sendable () -> Void) {
        quitting = true
        letSpareGo("Pilot quits")
        let others = othersToEnd
        guard !others.isEmpty else { return done() }
        settingsLog.notice("settings: ending \(others.count) process(es) before Pilot quits")
        for child in others { kill(child, SIGTERM) }
        DispatchQueue.global(qos: .userInitiated).async {
            let until = Date() + Self.quitWait
            var left = others
            while !left.isEmpty, Date() < until {
                // 0 while it runs; its pid once it has ended (reaped here, so watchExit's own waitpid returns at once), or
                // -1 when watchExit reaped it first.
                left = left.filter { child in var status: Int32 = 0; return waitpid(child, &status, WNOHANG) == 0 }
                if !left.isEmpty { usleep(20_000) }
            }
            done()
        }
    }
    nonisolated static let quitWait: TimeInterval = 1.5

    /// The child gets only stdin (a spare's own pipe), stdout and stderr (never the socket's listener or a client's
    /// connection, which would make it hold the main app's server open), and every signal at its default: the main app
    /// ignores SIGTERM, and an ignored signal survives exec.
    private static func spawn(_ arguments: [String], environment: [String], input: Int32?) throws -> pid_t {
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
        if let input { posix_spawn_file_actions_adddup2(&files, input, 0) } else { posix_spawn_file_actions_addinherit_np(&files, 0) }
        for fd: Int32 in 1...2 { posix_spawn_file_actions_addinherit_np(&files, fd) }
        let status = posix_spawn(&pid, arguments[0], &files, &attributes, argv, envp)
        guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: status) ?? .EINVAL) }
        return pid
    }

    /// The child's exit, reaped. A window's close starts the next spare; a spare's own end starts one once (spareEnded).
    private func watchExit(_ pid: pid_t) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            var status: Int32 = 0
            waitpid(pid, &status, 0)
            MainActor.assumeIsolated {
                guard let self else { return }
                Self.children.withLock { _ = $0.remove(pid) }
                self.exitWatches.removeValue(forKey: pid)?.cancel()
                // A mouse catch a child started ends with it, the main app's taps off (Binds › Mouse, speed spec T14).
                MouseLearnVerb.ended(pid)
                if self.spare?.pid == pid { self.spareEnded() }
                if self.swapping?.pid == pid { self.swapEnded("process \(pid) ended before it drew") }
                guard self.pid == pid else { return settingsLog.notice("settings: process \(pid) ended, status \(status)") }
                self.pid = nil
                MemoryLog.used(.settingsClosed)
                // Pilot's own footprint once a window was used: the after-use reading (speed spec T31, lean-check's "after use").
                let footprint = Diagnostics.footprintMB().map { String(format: "%.1f MB", $0) } ?? "unread"
                settingsLog.notice("settings: window process \(pid) ended, status \(status); Pilot's footprint \(footprint, privacy: .public)")
                // A hover's try-on the child started ends with it.
                if Look.shared.trialID != nil { Look.shared.endTrial() }
                self.replacedEnded = false
                self.startSpare(after: .zero)
            }
        }
        exitWatches[pid] = source
        source.resume()
    }

    /// Whether the peer behind a socket connection is the child this Pilot spawned: its pid, and its code signed as
    /// Pilot's own (identifier and team), checked by the kernel's audit token so a reused pid cannot pass.
    nonisolated static func isOwnChild(_ peer: audit_token_t) -> Bool {
        var audit = peer
        // audit_token_to_pid's field (libbsm, which Pilot does not link): the pid is the token's sixth word.
        let pid = pid_t(bitPattern: audit.val.5)
        guard pid > 0, children.withLock({ $0.contains(pid) }) else { return false }
        let bytes = Data(bytes: &audit, count: MemoryLayout<audit_token_t>.size)
        var code: SecCode?
        guard let requirement, SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: bytes] as CFDictionary, [], &code) == errSecSuccess,
              let code else { return false }
        let valid = SecCodeCheckValidity(code, [], requirement) == errSecSuccess
        if !valid { settingsLog.error("settings: process \(pid) is the child's pid but not signed as Pilot; not trusted") }
        return valid
    }

    /// Pilot's designated requirement: this app's own identifier (`dev.banozz.pilot`, or `dev.banozz.pilot.dev` for a build
    /// of agents' runs, build-app.sh), under Apple's anchor, the Developer ID team's leaf. A test run's host is the test
    /// runner, whose identifier no child carries: it trusts the agents' build PILOT_SETTINGS_BINARY names (speed spec T1's
    /// R18, the seed).
    nonisolated static let signature =
        #"identifier "\#(isTestRun ? "dev.banozz.pilot.dev" : Bundle.main.bundleIdentifier ?? "dev.banozz.pilot")" and anchor apple generic and certificate leaf[subject.OU] = "GL73UM2KWK""#
    /// Compiled once; a SecRequirement is immutable.
    nonisolated(unsafe) private static let requirement: SecRequirement? = {
        var compiled: SecRequirement?
        return SecRequirementCreateWithString(signature as CFString, [], &compiled) == errSecSuccess ? compiled : nil
    }()
}

extension SettingsSchema {
    /// `settings.ownProcess`, on no page (its page name opens nothing, so the window's search never lists it), on by
    /// default since T3: the command flips it.
    func registerSettingsProcess() {
        register([.bool(SettingsProcess.switchKey, "Settings open in their own process", page: "hidden", standard: true,
                         read: { SettingsProcess.isOn }, write: { SettingsProcess.isOn = $0 })])
    }
}
