import AppKit
import OSLog
import PilotCore
import ServiceManagement

private let startsLog = Logger(subsystem: "dev.banozz.pilot", category: "starts")

/// `PILOT_LAUNCH_PROBE=1` (off-until-onboarding T4): a dev build exec'd from a shell with `PILOT_STORE` launches as the app
/// does, its stores in that folder, and touches nothing outside it: no activation, no menu-bar icon, no window or tip, no
/// cursor applied or restored, no web app rebuilt, no rotation put back, no pointer speed, no login item, no Sparkle, no
/// Finder services, and never `Engine.start()`, so no tap, no Caps Lock mapping and no Accessibility starter, whatever
/// the launching terminal is trusted for. It proves what starts without Accessibility, and the footprint, through
/// `pilot status --part starts` on the store's socket. A release build, or one without PILOT_STORE, exits 2, and so does
/// any probe while Sven's Pilot runs (incident 2026-12-07: his Pilot's open went to a probe and the two read as one app).
enum LaunchProbe {
    static let isOn: Bool = {
        guard ProcessInfo.processInfo.environment["PILOT_LAUNCH_PROBE"] == "1" else { return false }
        guard !isTestRun, PilotStore.isDevBuild, PilotStore.folder != nil else {
            refuse("launch: PILOT_LAUNCH_PROBE needs a dev build and PILOT_STORE")
        }
        let running = NSWorkspace.shared.runningApplications.map {
            Running(pid: $0.processIdentifier, bundleID: $0.bundleIdentifier, path: $0.bundleURL?.path(percentEncoded: false))
        }
        if let svens = svensPilot(among: running, me: getpid()) {
            refuse("launch: PILOT_LAUNCH_PROBE refused: Sven's Pilot runs (pid \(svens.pid), \(svens.path ?? svens.bundleID ?? "?")); "
                + "a probe starts only while it is quit")
        }
        startsLog.notice("launch: probe, stores in \(PilotStore.folder?.path ?? "", privacy: .public)")
        return true
    }()

    private static func refuse(_ line: String) -> Never {
        startsLog.error("\(line, privacy: .public)")
        FileHandle.standardError.write(Data((line + "\n").utf8))
        exit(2)
    }

    /// A running app as the refusal reads it.
    struct Running {
        let pid: pid_t
        let bundleID: String?
        let path: String?
    }

    /// Sven's Pilot among the running apps: Pilot's own bundle id, or a copy run from /Applications/Pilot.app; never the
    /// probe itself.
    static func svensPilot(among apps: [Running], me: pid_t) -> Running? {
        apps.first { app in
            app.pid != me && (app.bundleID == "dev.banozz.pilot"
                || app.path.map { URL(filePath: $0, directoryHint: .isDirectory).standardizedFileURL.path(percentEncoded: false) }
                    == "/Applications/Pilot.app/")
        }
    }

    /// One line for a launch step the probe leaves out.
    static func skipped(_ what: String) { startsLog.notice("probe: \(what, privacy: .public) skipped") }
}

/// One thing Pilot starts: a tap, a timer, an observer, a monitor, a child or a store. `wanted` is the decision the
/// settings make, the same expression the starter's gate reads; `running` is the starter's own state (a tap made, a
/// timer scheduled, an observer held, a child running), never a copy of the decision.
@MainActor
struct Starter {
    let id: String
    /// The feature inventory's row ("21 Clipboard"), or "infra" for what runs for Pilot itself.
    let feature: String
    /// The setting it follows, as `pilot get` names it; nil with none.
    let setting: String?
    let needsAccessibility: Bool
    let wanted: @MainActor () -> Bool
    let running: @MainActor () -> Bool
}

/// The starts report (off-until-onboarding T4, the spec's How "off" is proved): every starter, read through
/// `pilot status --part starts`, and one line each under the log category `starts` once the launch settles.
@MainActor
enum Starts {
    /// Set once didFinishLaunching is through: what runs for Pilot itself with no handle to read counts as running then.
    private(set) static var launched = false

    /// The switch of a tool that runs only once opened: the list of the ones turned off (spec extras-page).
    private static let hiddenTools = SmallToolSettings.hiddenKey

    // swiftlint:disable:next function_body_length
    static func rows(_ e: Engine) -> [Starter] {
        let look = Look.shared, settings = e.settings, dmg = DMGInstallSwitch.shared
        let keys: @MainActor () -> Bool = { e.wantsTap }, binds: @MainActor () -> Bool = { e.pilotSwitch.isOn }
        let pointerSpeed: @MainActor () -> Bool = { UserDefaults.pilot().bool(forKey: PointerSpeed.Keys.applied) }
        func row(_ id: String, _ feature: String, _ setting: String?, ax: Bool = false,
                 wanted: @escaping @MainActor () -> Bool, running: @escaping @MainActor () -> Bool) -> Starter {
            Starter(id: id, feature: feature, setting: setting, needsAccessibility: ax, wanted: wanted, running: running)
        }
        return [
            // 1 to 5, 12 to 14: the key tap and what rides on it.
            row("keys.tap", "1 Hyper key", "switch.on|launcher.on", ax: true, wanted: keys, running: { e.bindsArmed }),
            row("keys.mapping", "1 Hyper key", "switch.on|launcher.on", ax: true, wanted: keys, running: { !e.mappingWritten.isEmpty }),
            row("keys.hyper", "1 Hyper key", "hyper.on", ax: true, wanted: { e.hyperSwitch.isOn && keys() }, running: { e.bindsArmed && e.hyperSwitch.isOn }),
            row("binds.keys", "2 Key binds", "switch.on", ax: true, wanted: binds, running: { e.pointersArmed }),
            row("launcher", "3 Launcher", "launcher.on", ax: true, wanted: { SessionSwitch.launcher.isOn }, running: { e.bindsArmed && SessionSwitch.launcher.isOn }),
            row("overlay", "4 Overlay", "overlay.enabled", ax: true, wanted: { settings.overlayEnabled && keys() }, running: { e.bindsArmed && settings.overlayEnabled }),
            row("keys.quickTapEscape", "5 Quick tap Escape", "quickTapEscape", ax: true, wanted: { settings.quickTapEscape && keys() },
                running: { e.bindsArmed && settings.quickTapEscape }),
            row("keys.passwordFields", "1 Hyper key", PilotSettings.hyperInFieldsKey, ax: true, wanted: { e.hyperWorksInFields && keys() },
                running: { e.bindsArmed && e.secureHotKeys.takesHyper }),
            row("tiling.tiler", "6 Tiling", "tiling.on", ax: true, wanted: { settings.tiling }, running: { e.observers.tiler.isRunning }),
            row("tiling.focusFollowsMouse", "7 Focus follows mouse", "tiling.focusFollowsMouse", ax: true,
                wanted: { settings.tiling && settings.focusFollowsMouse }, running: { e.focusFollowsMouse.armed }),
            // The border draws on focus reads; it holds nothing of its own (observation tracking only).
            row("look.windowBorder", "8 Window border", "look.windowBorder", ax: true, wanted: { look.windowBorder }, running: { false }),
            row("defocus.screens", "9 Defocus", "look.defocusPreset", ax: true, wanted: { DefocusController.shared.on },
                running: { DefocusController.shared.followsScreens }),
            row("defocus.shakeTap", "9 Defocus", "look.defocusShake", ax: true, wanted: { binds() && look.defocusShake },
                running: { DefocusController.shared.listening }),
            // The press tap goes in with the binds whatever the modifier: Hyper+right-click on a file rides on it.
            row("binds.mouseTap", "10 Drag to move", "switch.on", ax: true, wanted: binds, running: { e.mouseTap.isRunning }),
            row("binds.swipe", "11 Swipe workspaces", "windows.swipeWorkspaces", ax: true, wanted: { binds() && settings.swipeWorkspaces },
                running: { e.swipe.isRunning }),
            // HyperScroll's tap is its own file's (a thread of its own fixes it): what Engine asked of it, not the tap.
            row("binds.hyperScroll", "12 Hyper+scroll", "switch.on", ax: true, wanted: binds, running: { e.pointersArmed }),
            row("binds.selectionPill", "13 Selection pill", "switch.on", ax: true, wanted: { binds() && settings.pillBlocked == nil },
                running: { SelectionTools.shared.tapMade }),
            row("binds.mouseButtons", "14 Mouse buttons", "switch.on", ax: true, wanted: { binds() && !e.binds.store.mouseBinds.isEmpty },
                running: { e.mouseButtons.running }),
            // 15 to 20: the bars, the dock, the desktop.
            row("topBar", "15 Top bar", "topBar.on", wanted: { e.topBar.isOn }, running: { e.topBar.observing }),
            // The loop ends itself once a round finds no extension with a bar item.
            row("menuBar.extensions", "16 Menu-bar items", nil, wanted: { !ExtensionBar.shared.items.isEmpty }, running: { ExtensionBar.shared.isRunning }),
            row("dock", "17 Dock", "dock.on", wanted: { e.dock.isOn }, running: { e.dock.isOn && !e.dock.busy }),
            row("dock.visualizer", "17 Dock", "dock.visualizer", wanted: { e.dock.isOn && e.dock.settings.visualizer }, running: { e.dock.visualizer.tapping }),
            row("widgets", "18 Desktop widgets", hiddenTools, ax: true,
                wanted: { SmallToolSettings.shared.isOn(.desktopWidgets) && !WidgetDesk.shared.placements.isEmpty }, running: { WidgetDesk.shared.armed }),
            row("nowPlaying", "19 Now playing", nil, wanted: { false }, running: { NowPlaying.shared.isWatching }),
            row("notifications", "20 Notifications as cards", "notifications.enabled", wanted: { NotificationSettings.shared.enabled },
                running: { PilotNotifications.shared.active }),
            // 21 to 28: the tools.
            row("clipboard.poll", "21 Clipboard", "clipboard.recording", ax: true, wanted: { SessionSwitch.clipboard.isOn },
                running: { ClipboardHistory.shared.isRecording }),
            row("clipboard.store", "21 Clipboard", "clipboard.recording", ax: true, wanted: { SessionSwitch.clipboard.isOn },
                running: { ClipboardHistory.shared.store != nil }),
            row("files.imageText", "22 Image text in Files", "files.imageText", wanted: { ImageTextSettings.shared.enabled },
                running: { ImageTextReader.shared.isRunning }),
            row("files.index", "23 File search", nil, wanted: { false }, running: { FileIndex.shared.isRunning }),
            row("menu.bookmarks", "24 Bookmarks in the launcher", "menu.bookmarks", wanted: { BrowserSettings.shared.bookmarks }, running: { false }),
            row("menu.browserHistory", "25 Browser history", "menu.browserHistory", wanted: { BrowserSettings.shared.history }, running: { false }),
            row("snippets", "26 Snippets", "snippets.on", wanted: { SnippetLibrary.shared.isOn }, running: { SnippetLibrary.shared.isWatching }),
            row("reminders", "27 Reminders", nil, wanted: { !ReminderScheduler.shared.list.upcoming.isEmpty }, running: { ReminderScheduler.shared.isArmed }),
            row("stats.history", "28 Stats history", nil, wanted: { SystemSampler.shared.readerShown }, running: { SystemSampler.shared.watchesHistory }),
            row("shelf.pictures", "29 Window shelf pictures", "shelf.pictures", ax: true, wanted: { settings.tiling && ShelfPictures.shared.mode != .off },
                running: { ShelfPictures.shared.capturing }),
            row("captures", "30 Captures", nil, wanted: { false }, running: { Recorder.shared.isActive }),
            row("captures.talkByVoice", "30 Captures", "capture.talkByVoice", wanted: { CaptureSettingsStore.shared.settings.talkByVoice },
                running: { TalkMarkupVoice.shared.isListening }),
            // The look every 10 minutes while the tool is used (SpeechUpkeep), or its helper at work.
            row("dictation.prepare", "31 Dictation", "dictation.tapKey", wanted: { e.speech.inUse(.dictation) },
                running: { e.speech.looksAfter.contains(.dictation) || SpeechModels.shared.active?.helperRunning == true }),
            row("dictation.key", "31 Dictation", "dictation.tapKey", ax: true, wanted: { settings.dictationKey != .off && keys() },
                running: { e.bindsArmed && settings.dictationKey != .off }),
            row("readAloud.prepare", "32 Read aloud", hiddenTools, wanted: { e.speech.inUse(.readAloud) },
                running: { e.speech.looksAfter.contains(.readAloud) || KokoroModel.shared.helperRunning }),
            // 33 to 41: the look, the displays, the system.
            row("cursor.drawn", "33 Cursor drawn", "look.cursorDrawn", wanted: { CursorSets.shared.drawn && !LaunchProbe.isOn }, running: { CursorSets.shared.observing }),
            row("cursor.effects", "34 Cursor effects", "look.cursorTrail|cursorRing|cursorRipple|cursorSpotlight",
                wanted: { let c = CursorEffects.shared; return c.trail != .off || c.ring || c.ripple || c.spotlight },
                running: { CursorEffects.shared.drawing }),
            row("wallpaper.rotation", "35 Wallpaper rotation", "wallpaper.interval", wanted: { WallpaperSettings.shared.interval > 0 },
                running: { WallpaperSettings.shared.isScheduled }),
            row("displays.brightness", "36 Brightness keys follow the window", "displays.brightnessKeys", wanted: { settings.brightnessKeys },
                running: { ScreenBrightness.following }),
            // Follows its first read: a bar's Displays item, Setup's Displays or `pilot displays` refresh it.
            row("displays.connections", "37 Display connections and rotations", nil, wanted: { DisplayConnections.shared.isObserving },
                running: { DisplayConnections.shared.isObserving }),
            row("displays.rotations", "37 Display connections and rotations", nil, wanted: { !LaunchProbe.isOn && SetupDisplays.shared.keepsTurn },
                running: { SetupDisplays.shared.followsRotations }),
            // Read from the store, never through PointerSpeed.shared, which reads the Mac as it is made.
            row("pointerSpeed", "38 Pointer speed", "pointerSpeed.applied", wanted: { pointerSpeed() && !LaunchProbe.isOn },
                running: { pointerSpeed() && PointerSpeed.shared.following }),
            row("launchAtLogin", "39 Launch at login", "launchAtLogin", wanted: { settings.launchAtLogin },
                // The login item is the bundle id's: a probe shares it with the installed Pilot, so it reads none of its own.
                running: { !isTestRun && !LaunchProbe.isOn && SMAppService.mainApp.status == .enabled }),
            row("webApps", "40 Web apps", hiddenTools, wanted: { SmallToolSettings.shared.isOn(.webApps) && InstallModule.webAppsFound }, running: { InstallModule.followsWebApps }),
            row("themes.apps", "41 Themes in app configs", nil, wanted: { false }, running: { false }),
            row("extensions", "42 Extensions", nil, wanted: { false }, running: { false }),
            row("secureInput", "43 Secure-input check", nil, ax: true, wanted: keys, running: { e.secureInput.timer != nil }),
            // Engine.wantsObservers' switches: Tiling, Window border, Defocus, the dock, and a Focused app item placed in the
            // top bar or the menu bar (the bar's items, a blob no setting key holds).
            row("windows.observers", "44 Window observers", "tiling.on|look.windowBorder|look.defocusPreset|dock.on|bar.items", ax: true,
                wanted: { e.wantsObservers }, running: { e.observers.isObserving }),
            row("quickNotes", "45 Quick notes", nil, wanted: { false }, running: { false }),
            row("ai", "46 AI", "ai.provider", wanted: { false }, running: { false }),
            // DMG install's two watches, one per mode (spec dmg-install T3): Downloads, or the mounts a person opens.
            row("dmg.downloads", "47 DMG install", "dmgInstall.on|dmgInstall.when",
                wanted: { dmg.isOn && dmg.when == .download && DMGInstall.available && !LaunchProbe.isOn }, running: { dmg.watchesDownloads }),
            row("dmg.mounts", "47 DMG install", "dmgInstall.on|dmgInstall.when",
                wanted: { dmg.isOn && dmg.when == .open && DMGInstall.available && !LaunchProbe.isOn }, running: { dmg.watchesMounts }),
            row("sound.oneVolume", "48 One volume", PilotSettings.oneVolumeKey, wanted: { settings.oneVolume && !LaunchProbe.isOn },
                running: { OneVolume.shared.following }),
            // The extras a person opens (extras-page T4): nothing until a press, then the open ring's panel, a canvas's process,
            // the terminal's shell, kept 15 min once hidden.
            row("rings", "49 Rings", hiddenTools, wanted: { false }, running: { e.rings.isOpen }),
            row("canvas", "50 Canvas", hiddenTools, wanted: { false }, running: { CanvasProcess.shared.isRunning }),
            row("terminalDrop", "51 Terminal drop", hiddenTools, wanted: { false }, running: { TerminalDrop.shared.surface != nil }),
            // Nothing until a press, but for the zoom box, whose key the tap reads.
            row("keepAwake", "52 Keep awake", nil, wanted: { false }, running: { KeepAwake.shared.isOn }),
            row("keyboardLock", "53 Keyboard lock", nil, wanted: { false }, running: { e.keyboardLock.isLocked }),
            row("zoomBox", "54 Zoom box", ZoomBoxKey.modifierKey, ax: true, wanted: { settings.zoomModifier != .off && keys() },
                running: { e.bindsArmed && settings.zoomModifier != .off }),
            row("bitwarden", "55 Bitwarden", nil, wanted: { false }, running: { BitwardenFillAction.holdsSession }),
            // Infrastructure: runs for Pilot itself, whatever is on (the spec's 18).
            row("infra.socket", "infra", nil, wanted: { true }, running: { ControlSocket.isServing }),
            row("infra.linkToken", "infra", nil, wanted: { true }, running: { false }),
            row("infra.sparkle", "infra", nil, wanted: { PilotUpdates.shared.route == .sparkle && !LaunchProbe.isOn }, running: { PilotUpdates.shared.automaticChecks != nil }),
            row("infra.accessibilityPoll", "infra", nil, wanted: { !LaunchProbe.isOn && !e.gate.isTrusted }, running: { e.gate.isPolling }),
            row("infra.screenEvents", "infra", nil, wanted: { true }, running: { launched }),
            row("infra.sigterm", "infra", nil, wanted: { true }, running: { launched }),
            row("infra.services", "infra", nil, wanted: { !LaunchProbe.isOn }, running: { launched && !LaunchProbe.isOn }),
            row("infra.look", "infra", nil, wanted: { true }, running: { launched }),
            row("infra.axTimeout", "infra", nil, wanted: { true }, running: { false }),
            row("infra.menuBarIcon", "infra", nil, wanted: { !LaunchProbe.isOn }, running: { MenuBarStatusItems.shared.isStarted }),
            row("infra.extensionsCheck", "infra", nil, wanted: { true }, running: { false }),
            row("infra.extrasResume", "infra", nil, wanted: { true }, running: { false }),
            row("infra.speechResume", "infra", nil, wanted: { true }, running: { false }),
            row("infra.folderDesigns", "infra", nil, wanted: { true }, running: { false }),
            row("infra.themeWallpaperAdopt", "infra", nil, wanted: { true }, running: { false }),
            row("infra.yabaiFloats", "infra", nil, ax: true, wanted: { true }, running: { false }),
            row("infra.statsDayFile", "infra", nil, wanted: { true }, running: { false }),
            row("infra.pilotFolders", "infra", nil, wanted: { true }, running: { false }),
            // The idle settings process an open adopts (settings-process T3): 60 s after launch, never under the probe.
            row("settings.spare", "infra", SettingsProcess.switchKey, wanted: { SettingsProcess.spareWanted },
                running: { SettingsProcess.shared.sparePid != nil }),
        ]
    }

    /// `pilot status --part starts`: one object per starter, in the inventory's order.
    static func report(_ e: Engine) -> JSONValue {
        .array(rows(e).map { s in
            .object(["id": .string(s.id), "feature": .string(s.feature), "switch": s.setting.map(JSONValue.string) ?? .null,
                     "needsAccessibility": .bool(s.needsAccessibility), "wanted": .bool(s.wanted()), "running": .bool(s.running())])
        })
    }

    /// One line per starter, once the launch has settled (and again for Accessibility's once the engine starts):
    /// `start: <id> started`, or `skipped` with why.
    static func log(_ e: Engine, accessibilityOnly: Bool = false) {
        for s in rows(e) where !accessibilityOnly || s.needsAccessibility {
            let prepares = s.id.hasSuffix(".prepare")
            let line: String = if s.running() { "started" }
                else if prepares && !s.wanted() { "skipped (off, unused for a week, or no model here)" }
                else if !prepares && s.setting == hiddenTools { "not running (starts as it is opened)" }
                else if !s.wanted() { "skipped (\(s.setting ?? "nothing asks for it") off)" }
                else if s.needsAccessibility && !e.started { "skipped (no engine: Accessibility\(LaunchProbe.isOn ? ", probe" : ""))" }
                else if s.feature == "infra" { "ran once at launch" }
                else { "not running (waits for its first use)" }
            startsLog.notice("start: \(s.id, privacy: .public) \(line, privacy: .public)")
        }
    }

    /// didFinishLaunching is through: the report's lines a moment later, once the launch's own tasks have run.
    static func launchFinished() {
        launched = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if let engine = Engine.shared { log(engine) }
        }
    }
}
