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
    /// `--spare` (SettingsProcess, T3): started with no page, it waits for an open's words on stdin.
    static let isSpare = isOn && arguments.has("spare")

    private static let switches: Set<String> = ["offscreen", "record", "spare"]
    /// The role's own words, parsed as the pilot command's are; a spare's are its start's and then the open's.
    private static var arguments = ControlArguments(Array(CommandLine.arguments.dropFirst()), switches: switches)
    /// When the open a spare took began in the main app: its drawn line counts from there.
    private static var openedAt: Date? { arguments.value("opened-at").flatMap(Double.init).map(Date.init(timeIntervalSince1970:)) }
    /// `--recycle <window> --frame <NSStringFromRect>` (recycle, Q470): this process takes over an idle one's window, at its frame
    /// and just above it, without taking the front.
    static var takesOver: (window: Int, frame: NSRect)? {
        guard let window = arguments.value("recycle").flatMap(Int.init), let frame = arguments.value("frame").map(NSRectFromString),
              !frame.isEmpty else { return nil }
        return (window, frame)
    }
    /// `PILOT_ROLE_IDLE=<s>` (dev and test runs only): the window's 15 min out of use before the trim and the swap.
    static let idleSeam: TimeInterval? = isOn && seamsAllowed ? ProcessInfo.processInfo.environment["PILOT_ROLE_IDLE"].flatMap(Double.init) : nil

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

    /// applicationDidFinishLaunching in the role: the parent watched, then the place asked, or for a spare the open's words.
    static func run() {
        watchParent()
        if isSpare { waitForOpen() } else { show() }
    }

    /// The place asked, the link up, the window shown.
    private static func show() {
        let seams = SettingsProcess.Seam.childFlags.filter(arguments.has)
        if !seams.isEmpty, !seamsAllowed {
            roleLog.error("settings: --\(seams.joined(separator: " --"), privacy: .public) taken only by a dev build")
            exit(2)
        }
        StoreSync.install()
        let place = place(arguments)
        if let link = SettingsLink() {
            Task {
                await SettingsMirror.shared.start(link, page: place.page)
                linked = true
                swapReady()
                SettingsForwarder.start()
                if let press = arguments.value("press") { await self.press(press) }
                if let store = arguments.value("edit") { await self.edit(store) }
                if arguments.has("record") { await record() }
                if let line = arguments.value("link-check") { await check(line) }
                // A swap's process has nothing of the run's to act again.
                if takesOver == nil { await acts() }
            }
        } else {
            roleLog.error("settings: no PILOT_SOCKET, so no link to the main app")
        }
        watchClose(AppWindowController.shared) {
            roleLog.notice("settings: window closed, exiting")
            // Once the close is done with the window (a held store saves at the page's close).
            RunLoop.main.perform(inModes: [.common]) { finish() }
        }
        // Offscreen there is no tiler to wait for, so a locked screen (Sven away, an agent's run) never holds the open.
        DockPageFocus.shared.take(arguments)
        AppWindowController.shared.open(place, setup: setup(arguments))
        if offscreen { PageBench.run() }
        if let after = arguments.value("close-after").flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + after) { AppWindowController.shared.window?.close() }
        }
    }

    /// `closed` once `controller`'s app window closes, told by the controller itself, whenever its window was made.
    static func watchClose(_ controller: AppWindowController, then closed: @escaping @MainActor () -> Void) {
        controller.windowCloses = closed
    }

    /// The place an open's words name (`--page`, `--tab`; `--setup` is its System card): the start's, a spare's, or an
    /// `open` event's while the window shows.
    static func place(_ words: ControlArguments) -> AppPlace {
        let page = words.value("page").flatMap(AppPage.init(rawValue:)) ?? .home
        return words.value("tab").flatMap(AppSection.init(rawValue:)).map(AppPlace.init) ?? AppPlace(page)
    }

    /// The System section an open's words name (`--setup`), nil for none.
    static func setup(_ words: ControlArguments) -> SetupSection? { words.value("setup").flatMap(SetupSection.init(rawValue:)) }

    /// The window's close and a quit end alike: what the pages saved last goes to the main app first (the forwarder's
    /// pause, a queued `store-write`), then, for a quit of all Pilot, `page-press quit` (or `relaunch`); at most 1.5 s,
    /// then out (past the cap the main app keeps running). A quit the main app took then waits for the main app to end
    /// (`ending`), at most `mainAppQuitWait`. The caps run off the main queue, so a main thread held (a quit's wait
    /// entered from a main-queue job) still ends the process.
    static func finish() {
        if offscreen { sayStarts() }
        Task { @MainActor in
            await sendLast()
            var answered = false
            if let mainAppPress {
                say(roleLog, "settings: asking Pilot to \(mainAppPress[0])")
                answered = await SettingsLink()?.send(ControlRequest(verb: "page-press", args: mainAppPress)).ok == true
            }
            guard ending(asked: mainAppPress, answered: answered) == .withMainApp else { end(0) }
            waitsForMainApp.withLock { $0 = true }
            say(roleLog, "settings: waiting for Pilot to end first")
            DispatchQueue.global().asyncAfter(deadline: .now() + mainAppQuitWait) { end(0) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { if !waitsForMainApp.withLock({ $0 }) { end(0) } }
    }

    /// What the pages changed last, sent and answered: the process may end once it returns. The block's edits first: each
    /// waits for the tiler before it saves its settings and sends its verbs.
    static func sendLast(_ block: PilotBlockStore? = Engine.shared?.pilotBlock) async {
        await block?.settled()
        await SettingsForwarder.drain()
        await StoreSync.drain()
    }

    /// The main app's part of a quit (`quit`), sent once this one has sent what changed: `["quit"]`, or `["relaunch",
    /// <reason>]` for a Quit & Reopen, or `["close-for-setup"]`. A close alone sends none.
    private static var mainAppPress: [String]?

    /// How this process ends once its last writes went: at once, or after the main app has ended.
    enum Ending: Equatable { case now, withMainApp }

    /// The end for `asked` (the main app's part of a quit, nil for a close), `answered` when the main app took it. A quit
    /// the main app took ends this process only once the main app has gone (watchParent): macOS's own Quit & Reopen
    /// (System Settings, after Screen Recording is turned on) quits this process, waits for it to end and then opens
    /// Pilot, and an open made while the main app was still quitting went to it and no Pilot came back (Sven's 1.4.6 VM
    /// check, 2026-12-07).
    nonisolated static func ending(asked: [String]?, answered: Bool) -> Ending {
        asked != nil && answered ? .withMainApp : .now
    }

    /// Set once the main app took the quit: the drain's cap no longer ends this process, the main app's end does.
    nonisolated private static let waitsForMainApp = OSAllocatedUnfairLock(initialState: false)
    /// The longest the main app's own quit may take (a recording finished, the Dock put back: at most 10 s), and then some.
    nonisolated private static let mainAppQuitWait: TimeInterval = 12

    /// A quit (applicationShouldTerminate, which replies `.terminateLater`: Cmd+Q, Pilot › Quit Pilot, Dock › Quit): the
    /// window closes as Cmd+W closes it, so its pages save, and the close ends the process; with no window, the same end
    /// at once. Then the main app quits too: a quit here quits all of Pilot (Sven, 2026-12-06). With another `press` (a Quit &
    /// Reopen, PermissionDragPanel.relaunch; a setup's change, SetupChange.close) the main app relaunches itself instead, so
    /// its `open` waits on the main app's pid, never this one's.
    static func quit(_ press: [String] = ["quit"]) {
        mainAppPress = press
        roleLog.notice("settings: \(press[0], privacy: .public) of all Pilot, sending what changed first")
        if let window = AppWindowController.shared.window, window.isVisible { window.close() } else { finish() }
    }

    /// Milliseconds since the open began: the kernel's start, or for a spare the open it took, in the main app.
    static var sinceOpen: Int { Int(Date().timeIntervalSince(openedAt ?? started) * 1000) }

    /// The first page drawn after the start (PageSwitchTiming), once: the open's whole cost (`sinceOpen`).
    static func drawn(_ page: String) {
        guard isOn, !firstDrawn else { return }
        firstDrawn = true
        let ms = sinceOpen
        // The open's id joins this line to the main app's (speed spec T1); what this process counted since its start.
        let open = arguments.value("open-id").map { " (open \($0))" } ?? ""
        // A spare's window built before its open, whole or still building as the open came (warm), or not begun (light).
        let built = !isSpare ? "" : warmed ? ", warm" : warming ? ", half warm" : ", light"
        say(roleLog, "settings: \(isSpare ? "spare" : "start") → \(page) drawn \(ms) ms\(built)\(open), footprint \(footprint()); counted \(SpeedCounts.since([:]))")
        swapReady()
    }

    /// The mirror's start returned: its watch follows the main app.
    private static var linked = false

    /// A swap's process, drawn and following the main app: the idle one it replaces may close (SettingsProcess.swap), and
    /// an open from then on comes here, where the watch hears it (speed spec T16; an open before ends the swap). Called as
    /// each of the two comes, so it says it once.
    private static func swapReady() {
        guard takesOver != nil, firstDrawn, linked else { return }
        Task { _ = await SettingsLink()?.send(ControlRequest(verb: "page-press", args: ["swapped"])) }
    }

    /// The window out of use for 15 min (PageDeck's trim; Sven, 2026-12-04, Q470: "Swap to a fresh process"): a fresh
    /// settings process opens on this page and part, at this frame, just above this window and in its place in the tiler,
    /// and this one closes once that one has drawn and follows the main app, handing back all it grew. Not while it is key or Pilot is in front, a
    /// sheet or a try-on shows, the screen is locked, or it is minimised, full screen or on another Space: the trim alone runs
    /// then, and `again` (the next wait) once more, as after a refused swap. A swap's own
    /// window, never key, never leaves use, so it swaps only once it was used.
    static func recycle(else again: @escaping @MainActor () -> Void) {
        let controller = AppWindowController.shared
        guard let window = controller.window else { return again() }
        // The first that holds, named in the log (Sven's window was refused twice on build 3436 and the line could not say why).
        let held = [(!window.isVisible, "not visible"), (window.isKeyWindow, "key"), (NSApp.isActive, "Pilot's settings in front"),
                    (controller.screenLocked(), "screen locked"), (window.attachedSheet != nil, "a sheet"),
                    (window.isMiniaturized, "minimised"), (window.styleMask.contains(.fullScreen), "full screen"),
                    (!offscreen && !window.isOnActiveSpace, "on another Space"), (Look.shared.trialID != nil, "a try-on")]
            .first { $0.0 }?.1
        if let held {
            say(roleLog, "settings: out of use, not swapped (\(held)), footprint \(footprint())")
            return again()
        }
        let model = AppWindowController.shared.model
        let words = ["swap", model.page.rawValue, model.sections[model.page]?.rawValue ?? "-", String(window.windowNumber),
                     NSStringFromRect(window.frame)]
        say(roleLog, "settings: out of use, swapping on \(model.page.rawValue), footprint \(footprint())")
        Task {
            do {
                let answer = try await MainApp.press("page-press", words)
                say(roleLog, "settings: process \(answer.fields["pid"].map(SettingsMirror.line) ?? "?") took the window over, closing")
                window.close()
            } catch {
                say(roleLog, "settings: not swapped, \(error.localizedDescription)")
                again()
            }
        }
    }

    /// Read at the moment itself, as the probe read it: a `top` a moment later already counts the pages built ahead.
    private static func footprint() -> String { ProcessCost.now().megabytes }

    /// A spare's window and Home built before its open (speed spec T24: an open 358 to under 80 ms, 12 MB to 35 to 40), once
    /// the main app says one is likely (SettingsProcess.mayOpen; Sven, 2026-12-24): the window made on Home and never
    /// ordered in, Home built a few pieces a frame as on screen. No other page is built (PageDeck.warm):
    /// System built here too settled the spare at 56 MB against Home's 33. The open orders it in
    /// (AppWindowController.present). Unlinked until then: the link, the forwarder and the store writes start at the open,
    /// as a cold spare's, so a page's write while it builds is refused.
    private static func warm() {
        guard !warming else { return }
        warming = true
        let began = Date()
        let window = AppWindowController.shared
        window.prepare()
        Task {
            // Home whole, or the open came first; at most 10 s, so a build that never ends wakes nothing all day.
            while window.prepared, PageSwitchTiming.deck?.shownWhole != true, Date().timeIntervalSince(began) < 10 {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard window.prepared else { return }
            guard PageSwitchTiming.deck?.shownWhole == true else { return say(roleLog, "settings: spare not warm in 10 s") }
            warmed = true
            let ms = Int(Date().timeIntervalSince(began) * 1000)
            // Read two seconds on: the build's own peak (94 MB in a sandbox spare) holds about a second, then 35 MB and 33.
            try? await Task.sleep(for: .seconds(2))
            say(roleLog, "settings: spare warm in \(ms) ms, footprint \(footprint())")
        }
    }
    /// A spare asked to build its window (`warm`), and its Home whole before its open.
    private static var warming = false, warmed = false

    /// What a waiting spare hears on its stdin, a JSON line each: `warmWords`, any number of times, then an open's words.
    enum Heard: Equatable { case warm, open([String]), end }
    nonisolated static let warmWords = ["warm"]

    /// Reads `input` until an open or its end, and nothing after either: the main app closes it right behind the open's
    /// words, and that end must not end the window it just opened.
    nonisolated static func hear(_ input: FileHandle, _ heard: (Heard) -> Void) {
        var read = Data()
        while true {
            while let end = read.firstIndex(of: 0x0A) {
                guard let words = try? JSONDecoder().decode([String].self, from: read[..<end]) else { return heard(.end) }
                guard words == warmWords else { return heard(.open(words)) }
                heard(.warm)
                read.removeSubrange(...end)
            }
            let chunk = input.availableData
            if chunk.isEmpty { return heard(.end) }
            read.append(chunk)
        }
    }

    /// A spare's wait, its stores built and nothing drawn: stdin's end with no open is the main app letting it go (or
    /// ending). Read off the main thread, where a blocking read stalls nothing.
    private static func waitForOpen() {
        say(roleLog, "settings: spare ready in \(Int(Date().timeIntervalSince(started) * 1000)) ms, footprint \(footprint())")
        Thread.detachNewThread {
            hear(.standardInput) { heard in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        switch heard {
                        case .warm: warm()
                        case .open(let words):
                            arguments = ControlArguments(Array(CommandLine.arguments.dropFirst()) + words, switches: switches)
                            show()
                        case .end: end(0)
                        }
                    }
                }
            }
        }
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
        source.setEventHandler {
            MainActor.assumeIsolated {
                roleLog.notice("settings: the main app ended, exiting")
                end(0)
            }
        }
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
        if quitsAfterSeam { return pressQuit() }
        try? await Task.sleep(for: .seconds(1))
        sayStarts()
    }

    /// What runs in this process, from the starts report, a line.
    private static func sayStarts() {
        guard let engine = Engine.shared else { return }
        let running = Starts.rows(engine).filter { $0.running() }.map(\.id)
        say(roleLog, "settings: starts running here: \(running.isEmpty ? "none" : running.joined(separator: ", "))")
    }

    /// `--edit <store>`: one edit to a store kept in a file or a blob, made through the store as its page makes it, so the
    /// save goes to the main app (StoreSync); the link's log has the answer.
    private static func edit(_ store: String) async {
        guard let engine = Engine.shared else { return }
        switch store {
        case "binds": try? engine.binds.set("apps.terminal", to: Key("u"))
        case "rings": engine.rings.store.change { $0.rings.append(Ring(id: "probe", name: "Probe", slices: [nil])) }
        case "aliases": _ = AliasBook.shared.set("pz", for: "apps.terminal", title: "Terminal")
        case "quicklinks": QuicklinkBook.shared.links.append(Quicklink(name: "Probe", keyword: "pq", url: "https://example.com/?q={query}"))
        case "snippets": SnippetLibrary.shared.snippets.append(Snippet(name: "Probe", keyword: ";pz", text: "probe"))
        case "presets": engine.presets.save(WorkspacePreset(name: "Probe", apps: [], layout: nil), to: "7")
        case "widgets":
            guard let widget = ReadyWidgets.widget(ReadyWidgets.clock) else { return }
            let placed = WidgetStore.live.placements()
            _ = try? WidgetStore.live.save(placed + [Widget.Placement.new(widget, after: placed.count)])
        // An item switched on or off, kept in the bar's blob alone (no setting key holds it).
        case "bar":
            let on = BarItemsStore.shared.settings.entries.first { $0.kind == .memory }?.on ?? false
            BarItemsStore.shared.settings.set(.memory, on: !on)
        case "dock": engine.dock.settings.magnify = engine.dock.settings.magnify == .large ? .small : .large
        // The Dock page's Add divider and New from this dock, as its buttons make them.
        case "dock-divider": engine.dock.settings.addDivider(after: nil, among: engine.dock.shownPins)
        case "dock-set": try? engine.dock.settings.makeSet("Probe", from: engine.dock.shownPins)
        // Voice › Words' Add, and AI › Setup's Add command.
        case "vocabulary": DictationVocabulary.shared.learn("Probe")
        case "ai-commands": _ = AICommandBook.shared.save(CustomAICommand(id: "", title: "Probe", prompt: "Say it back", provider: nil, output: .copy))
        // System › Displays as it opens: the screens read, the checkpoint left as the main app saved it.
        case "displays": await DisplayConnections.shared.refresh()
        // A display's switch turned on, as the page's does: refused before any display call.
        case "display-on": await DisplayConnections.shared.setConnected(true, id: 0)
        // Install's record, as its pilot://installed link makes it when the link reaches this process.
        case "installed": if let probe = Package(key: "formula:probe-tool") { try? InstalledStore.standard.record(probe, at: Date()) }
        // Open with's editor and a key's app.
        case "editor": EditorChoice.shared.pick = "com.apple.TextEdit"
        case "role": AppRolePicks.shared.set(.terminal, "com.apple.Terminal")
        // Clipboard's tags, Never record from and Clear history, as the page makes them.
        case "clip-tag":
            await RemoteClipboard.shared.refresh()
            guard var tag = RemoteClipboard.shared.tags.first else { return linkLog.error("edit: no clipboard tag") }
            tag.name = "probe-renamed"
            ClipboardHistory.shared.editTag(tag)
        case "clip-ignore":
            var settings = ClipboardHistory.shared.settings
            settings.ignoredApps.append("com.apple.TextEdit")
            ClipboardHistory.shared.apply(settings)
        case "clip-clear": ClipboardHistory.shared.clear()
        case "clip-delete-tag":
            await RemoteClipboard.shared.refresh()
            guard let tag = RemoteClipboard.shared.tags.first else { return linkLog.error("edit: no clipboard tag") }
            ClipboardHistory.shared.deleteTag(tag.id)
        default: return linkLog.error("edit: no store \(store, privacy: .public)")
        }
        say(linkLog, "edit: \(store) changed in the child's store")
        if quitsAfterSeam { return pressQuit() }
        // The forwarder reads a blob's change after its pause.
        try? await Task.sleep(for: .milliseconds(600))
    }

    /// The agents' seams run only in a test run's child or a dev build.
    private static let seamsAllowed = isTestRun || PilotStore.isDevBuild

    /// `PILOT_ROLE_ACTS=<act>,…` (dev and test runs only): page calls made as the page makes them, a second apart:
    /// `try:<theme>` and `end-try` (Look's hover and its leave), `chat:<words>` (Widgets' Create with AI); the controls the
    /// main app runs for this window (dead buttons): `theme-apply:<id>`, `theme-restore` (Look's Apply and Restore),
    /// `theme-save:<id>` (Look's Save draft over the pack as it is),
    /// `ext-get:<id>` (Extensions' Get), `clean:<fixture folder>` (Move ticked to Trash over that folder's list, every row
    /// ticked), `setup-again`, `home` (Home's fix button, pressed), `tiler-fix`, `uninstall:<row id>` (the panel's run), `ai`
    /// (the AI page, opened in this window), `page:<page>` (a page this window keeps), `leave` (the window out of use, as
    /// another app's taking the front leaves it), `wait:<s>`; `look` and `state` say what this window shows.
    private static func acts() async {
        guard seamsAllowed, let list = ProcessInfo.processInfo.environment["PILOT_ROLE_ACTS"] else { return }
        for act in list.split(separator: ",").map(String.init) {
            let parts = act.split(separator: ":", maxSplits: 1).map(String.init)
            switch parts[0] {
            case "try" where parts.count == 2: Look.shared.tryOn(id: parts[1], pack: nil)
            case "end-try": Look.shared.endTrial()
            case "chat" where parts.count == 2: AIChatPanel.shared.show(typing: parts[1])
            case "theme-apply" where parts.count == 2: await themePress(parts[1])
            case "theme-restore": await themePress(nil)
            // Look's Save draft, as the editor saves an edit: the pack as it is, over its revision.
            case "theme-save" where parts.count == 2:
                do {
                    let owner = try ThemeCoordinator.production()
                    let saved = try await owner.saveDraft(try owner.store.draft(parts[1]), replacing: try owner.store.load(parts[1]).revision)
                    say(linkLog, "acts: theme-save saved \(saved.pack.id) at revision \(saved.revision.prefix(12))")
                } catch { say(linkLog, "acts: theme-save refused: \(error)") }
            case "look": say(linkLog, "acts: look shows pack \(Look.shared.packID ?? "none") (theme \(Look.shared.themeID)), trying \(Look.shared.trialID ?? "none"), Theme's line \"\(Look.shared.themeAnswer)\"")
            case "ext-get" where parts.count == 2:
                let model = ExtensionCatalogueModel.shared
                await model.open()
                guard let entry = model.entries().first(where: { $0.id == parts[1] }) else { linkLog.error("acts: no catalogue entry \(parts[1], privacy: .public)"); break }
                say(linkLog, "acts: ext-get said \(await model.install(entry) ?? "nothing (busy)")")
            case "clean" where parts.count == 2: await clean(parts[1])
            case "setup-again": if let engine = Engine.shared { OnboardingWindow.again(engine: engine) }
            // A button of the drawn Binds, by its name, on the key it has picked.
            case "binds-press" where parts.count == 2: say(linkLog, "acts: binds-press \(await DrawnBinds.press(parts[1]))")
            case "home":
                let rows = SettingsMirror.shared.problems
                let fix = rows.first.flatMap { HomeFix.of($0, go: { AppWindowController.shared.open($0) }, restartTiler: HomeFix.restartTiler(Engine.shared)) }
                say(linkLog, "acts: home shows \(rows.count > 1 ? "\(rows.count) things need you" : rows.first?.title ?? "no problem"), its button \(fix?.title ?? "none")")
                fix?.run()
            case "tiler-fix": HomeFix.of(HomeProblems.Problem(kind: .tiler, title: ""), go: { _ in }, restartTiler: HomeFix.restartTiler(Engine.shared))?.run()
            case "uninstall" where parts.count == 2:
                do { say(linkLog, "acts: uninstall answered \(SettingsMirror.line(try await MainApp.press("uninstall", ["--trash", parts[1]])))") }
                catch { say(linkLog, "acts: uninstall refused: \(error.localizedDescription)") }
            // The offscreen window, always key, left for another app's: out of use from now (PageDeck's trim and swap).
            case "leave": AppWindowController.shared.model.isKey = false
            case "wait" where parts.count == 2: try? await Task.sleep(for: .seconds(Double(parts[1]) ?? 0))
            case "ai": AppWindowController.shared.open(AppPlace(.ai))
            case "mouse": AppWindowController.shared.open(AppPlace(.mouse))
            // Any page this window keeps, by its name: a page change (Themes's answer goes with it).
            case "page" where parts.count == 2:
                guard let page = AppPage(rawValue: parts[1]) else { linkLog.error("acts: no page \(parts[1], privacy: .public)"); break }
                AppWindowController.shared.open(AppPlace(page))
            // Look's follow switch for Zed and Delete…, the Conflicts sheet's Put back, General › Terminal's Remove: the
            // presses that wait on Pilot's answer without holding this window.
            case "theme-follow-zed-off":
                do { say(linkLog, "acts: theme follow said zed on \(try await ThemeCoordinator.production().stageFollows(.zed, on: false).zedOn)") }
                catch { say(linkLog, "acts: theme follow refused: \(error)") }
            case "theme-delete" where parts.count == 2:
                do { say(linkLog, "acts: theme delete said hidden \(try await ThemeCoordinator.production().delete(parts[1]))") }
                catch { say(linkLog, "acts: theme delete refused: \(error)") }
            case "conflicts-restore":
                let conflicts = ShortcutConflicts.shared
                do { try await conflicts.pressed(off: false, binds: [:]); say(linkLog, "acts: conflicts put back, problem \(conflicts.problem ?? "none")") }
                catch { say(linkLog, "acts: conflicts refused: \(error)") }
            case "terminal-remove":
                do { try TerminalDrop.shared.removePack() } catch { say(linkLog, "acts: terminal remove refused: \(error)") }
                try? await Task.sleep(for: .seconds(1))
                say(linkLog, "acts: terminal row reads \(ExtrasDownloads.shared.terminal.map { String(describing: $0) } ?? "nothing")")
            // Launcher › Abilities' Try, and a menu branch's open (`root` for none).
            case "ability-try" where parts.count == 2:
                say(linkLog, "acts: ability-try \(parts[1]) row shows \(await Engine.shared?.runFromPage(parts[1]) ?? "nothing: it ran")")
            case "menu" where parts.count == 2: PilotMenu.shared.toggle(branch: MenuBranch.allCases.first { $0.rawValue == parts[1] })
            // Widgets' Trust this widget, Duplicate to edit and Uninstall, as the page's model makes them.
            case "widget-trust" where parts.count == 2: WidgetsPageModel.shared.reload(); WidgetsPageModel.shared.trust(parts[1]); await widgetNote()
            case "widget-duplicate" where parts.count == 2:
                guard let widget = WidgetStore.live.widget(parts[1]) else { linkLog.error("acts: no widget \(parts[1], privacy: .public)"); break }
                WidgetsPageModel.shared.duplicate(widget); await widgetNote()
            case "widget-uninstall" where parts.count == 2: WidgetsPageModel.shared.uninstall(parts[1]); await widgetNote()
            // New widget's Save, as the builder saves its spec.
            case "widget-build" where parts.count == 2:
                var spec = WidgetSpec()
                spec.title = parts[1]
                do { say(linkLog, "acts: widget-build saved \(try await WidgetBuilderSheet.write(spec, base: parts[1].lowercased(), into: .live).id)") }
                catch { say(linkLog, "acts: widget-build refused: \(error)") }
            // General › Uninstall…'s panel on one row, ticked alone, then Move to Trash.
            case "uninstall-panel" where parts.count == 2:
                let model = UninstallModel()
                await model.load()
                model.ticked = [parts[1]]
                await model.moveToTrash { say(linkLog, "acts: uninstall-panel closed, nothing left to show") }
                say(linkLog, "acts: uninstall-panel phase \(model.phase)")
            case "state": sayState()
            default: linkLog.error("acts: no act \(act, privacy: .public)")
            }
            say(linkLog, "acts: \(act) done in the child")
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// The Widgets page's note once its press is answered.
    private static func widgetNote() async {
        try? await Task.sleep(for: .seconds(1.5))
        say(linkLog, "acts: widgets page says \(WidgetsPageModel.shared.note ?? "nothing")")
    }

    /// Look's Apply or Restore, as its press makes it.
    private static func themePress(_ id: String?) async {
        let look = Look.shared
        look.showTheme("")
        do { look.themeAnswered(try await ThemeCoordinator.production().press(id)); say(linkLog, "acts: theme press said \(look.themeAnswer)") }
        catch { look.themeRefused(error); say(linkLog, "acts: theme press refused; Look shows: \(look.themeAnswer)") }
    }

    /// Move ticked to Trash over a sandbox Clean folder's list (Sandbox E2E's PILOT_SANDBOX_CLEAN): every row ticked.
    private static func clean(_ folder: String) async {
        let home = folder + "/home"
        guard let text = try? String(contentsOfFile: home + "/.config/mole/clean-list.txt", encoding: .utf8) else { return linkLog.error("acts: no clean list in \(folder, privacy: .public)") }
        let list = CleanList.parse(text, home: home)
        let previewer = CleanPreviewer(list: { _ in list }, run: { _ in "" })
        _ = await previewer.preview(caller: "acts")
        let ids = list.rows.map(\.id)
        let outcome = await CleanModule.trash(ids, from: previewer, store: .standard)
        say(linkLog, "acts: clean \(ids.joined(separator: " ")) said \(outcome.map { $0.summary + $0.failed.map { "; \($0.row.id): \($0.why)" }.joined() } ?? "no list")")
    }

    /// What this window shows of the main app's running state (Home's tiles and cards, Workspaces, General's rows).
    private static func sayState() {
        guard let engine = Engine.shared else { return }
        let tiler = engine.observers.tiler, today = engine.today
        say(linkLog, "acts: state page \(AppWindowController.shared.model.page.rawValue), tiler focused \(tiler.focused ?? "none"), occupied \(tiler.occupied.map(\.name).joined(separator: " ")), "
            + "Tiling switch \(engine.tilingSwitch.isOn ? "on" : "off"), Workspaces card \(tiler.isAnswering ? "running" : "Stopped"), "
            + "Hyper \(engine.hyperSwitch.isOn ? "on" : "off"), Key binds \(engine.pilotSwitch.isOn ? "on" : "off"), keyboard \(engine.bindsArmed ? "running" : "stopped"), "
            + "\(AccessPage.current.name) \(engine.gate.isTrusted ? "granted" : "not granted"), secure input \(engine.secureInput.isActive ? "on" : "off"), "
            + "today \(today.total(now: .now)) presses, login item \(String(describing: LoginItem.shared.status)), keep awake \(KeepAwake.shared.isOn ? "on" : "off")")
    }

    /// `PILOT_ROLE_QUIT=1` with `--press` or `--edit`: Cmd+Q right after the change, inside the forwarder's 200 ms pause and
    /// with the `store-write` still queued, so the drain on quit is what carries it; then `page-press quit`, which a sandbox
    /// host logs and never acts on, so the child waits `mainAppQuitWait` for it before it ends.
    private static let quitsAfterSeam = ProcessInfo.processInfo.environment["PILOT_ROLE_QUIT"] == "1" && seamsAllowed

    /// From the run loop, as a Cmd+Q key event reaches it, never from inside a main-queue job.
    private static func pressQuit() {
        say(roleLog, "settings: Cmd+Q right after the change")
        RunLoop.main.perform(inModes: [.default]) { NSApp.terminate(nil) }
    }

    /// `--record`: the binds editor's Record pressed, then Esc a second later: the main app's tap waits, then lets go.
    private static func record() async {
        Engine.shared?.recordKey { key in say(linkLog, "record: \(key.label) came back") }
        try? await Task.sleep(for: .seconds(1))
        Engine.shared?.recordKey(nil)
        say(linkLog, "record: stopped after 1 s")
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
