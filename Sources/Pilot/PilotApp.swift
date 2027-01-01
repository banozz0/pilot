import PilotCore
import SwiftUI

/// Ahead of SwiftUI: the keys-back role (KeysBack) is no app, so LaunchServices never hands it an open.
@main
enum PilotMain {
    @MainActor static func main() {
        KeysBack.runIfAsked()
        // A canvas's window in its own process (spec canvas T3): no scene, Engine or store of the app's.
        CanvasRole.runIfAsked()
        PilotApp.main()
    }
}

struct PilotApp: App {
    /// First of all, declared first so it runs before the Engine below opens a store (settings-process T9).
    private let role = LaunchRole.current
    /// A setup that waits for this start is taken in before any store opens (SetupChange).
    private let changed = SetupChange.makeWaiting(LaunchRole.current)
    /// Next, still before the Engine's stores read a setting: an install from before keeps its switches (ADR 0020).
    private let snapshot = DefaultsSnapshot.take(role: LaunchRole.current)
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var engine = Engine()
    /// Decided once at launch: onboarding opens by itself only while Accessibility is missing or a run is unfinished.
    private let needsOnboarding: Bool

    init() {
        MallocMode.forgetForChildren()
        needsOnboarding = role == .app && !LaunchProbe.isOn && OnboardingWindow.opensAtLaunch()
    }

    var body: some Scene {
        Window("Welcome to Pilot", id: "onboarding") {
            OnboardingView().environment(engine)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(needsOnboarding ? .presented : .suppressed)
        // Without this, SwiftUI opens the first scene for every pilot:// URL nothing claims: the Welcome window.
        .handlesExternalEvents(matching: [])

        // While the app window is open Pilot has its own menu bar: Cmd+, opens the window from there too.
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Open Pilot…") { AppWindowController.shared.open() }.keyboardShortcut(",")
            }
        }
    }
}

/// Info.plist's LSEnvironment starts Pilot in libmalloc's space-efficient mode (story 142): memory Pilot frees goes back
/// to macOS instead of staying in its footprint. Measured in a test process on 2026-10-11: 158 against 69 MB after every
/// page of the app window was shown and the window freed, 79 against 19 MB after a Vision read, the same CPU.
enum MallocMode {
    static let variable = "MallocSpaceEfficient"

    /// libmalloc reads it once, as the process starts; off the environment then, so the shells and tools Pilot starts
    /// keep the Mac's default.
    static func forgetForChildren() { unsetenv(variable) }
}

/// What this launch is, from `--role=<name>`: the app, or a dev-only role that starts nothing. Read before any store
/// opens, and the throwaway store's checks with it (settings-process T9): a release build that finds PILOT_STORE exits 2,
/// and a run's store writes its sentinel. A role this build does not take exits 2 too, never falling through to a launch.
enum LaunchRole: String {
    case app
    /// Opens the stores (the Engine), writes the sentinel and exits 0: T9's proof of where a built Pilot writes.
    case probeExit = "probe-exit"
    /// The settings window in its own process, spawned by the main app (SettingsRole, settings-process T1).
    case settings

    static let current: LaunchRole = {
        _ = LaunchProbe.isOn   // a probe a build may not run exits 2 here, before any store opens (off-until-onboarding T4)
        _ = UserDefaults.runStore
        guard let word = CommandLine.arguments.first(where: { $0.hasPrefix("--role=") }) else {
            if !isTestRun { leaveToRunningApp() }
            return .app
        }
        let name = String(word.dropFirst("--role=".count))
        guard let role = LaunchRole(rawValue: name), role != .app, role == .settings || isTestRun || PilotStore.isDevBuild else {
            log.error("launch: no role \(name, privacy: .public) in this build")
            FileHandle.standardError.write(Data("launch: no role \(name) in this build\n".utf8))
            exit(2)
        }
        // The settings process's stores start as the main app's, before the Engine opens one (settings-process T2).
        if role == .settings { SettingsSeed.load() }
        return role
    }()

    /// One app per store: another Pilot already answering on this store's socket keeps it, and this one exits before it
    /// opens a store, a window or a tap. A second app on Sven's store (a worktree build, or MacOS/pilot run as a command on
    /// this case-insensitive disk) put up its own bars and Dock over the running one's, and its onboarding rewrote
    /// Accessibility's row for its own signature, which left the running Pilot untrusted with its taps armed (2026-12-04).
    /// A Pilot still quitting (an update's relaunch) gets a few seconds to let go of the socket first.
    private static func leaveToRunningApp() {
        let path = ControlSocket.path
        for _ in 0..<50 {
            guard ControlSocket.answers(at: path) else { return }
            usleep(100_000)
        }
        let line = "launch: another Pilot already runs on \(path.path); this one exits"
        log.error("\(line, privacy: .public)")
        FileHandle.standardError.write(Data((line + "\n").utf8))
        exit(0)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var sigterm: DispatchSourceSignal?
    private let services = PilotServices()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if LaunchRole.current == .probeExit {
            UserDefaults.runStore?.synchronize()
            exit(0)
        }
        // The settings process starts nothing of the app's below (settings-process T1).
        if SettingsRole.isOn { return MainActor.assumeIsolated { SettingsRole.run() } }
        MemoryLog.started(.process)
        GlassFocus.install()
        PasteGuard.install()
        if !LaunchProbe.isOn, !AccessTrust.isGiven { NSApp.activate() }
        AXTimeout.applyEverywhere()
        // The themes' display faces, for Pilot only; then Reduce transparency, Increase contrast and the wallpaper's
        // brightness, followed live (card agent-bo-95422890).
        DisplayFaces.registerInBackground()
        Look.shared.followSystem()
        MemoryLog.started(.look)
        CursorSets.shared.start()  // the saved cursor set, re-applied at login, wake and display changes (P84)
        CursorEffects.shared.start()  // the saved trail and halos; with none on, nothing is made (P84)
        MemoryLog.started(.cursors)
        // A folder in Extensions whose extension.json does not read: one line each at launch, off the main thread; every
        // reader skips it. A folder without one is no extension and is never logged.
        Task.detached(priority: .utility) {
            for broken in Extension.find().broken {
                dlog.notice("extension: \(broken.folder, privacy: .public) skipped: \(broken.problem.reason, privacy: .public)")
            }
        }
        Engine.shared?.launch()
        // Sparkle's daily check, in a release bundle only (SH6); it asks the user first, on the second launch.
        PilotUpdates.shared.start()
        // The bar items in the macOS menu bar, as the store places them (cards agent-bo-95422833, 910 and 911).
        if let engine = Engine.shared { MenuBarStatusItems.shared.start(engine.barSources) }
        MemoryLog.started(.menuBarItems)
        // Setup's Extras downloads a quit cut off start again, and show on Pilot's item as they run (Sven, 2026-10-29).
        ExtrasDownloads.shared.resume()
        // A speech model or Kokoro download pressed in Settings, cut off the same way, goes on too.
        SpeechModels.shared.resume()
        KokoroModel.shared.resume()
        // Nothing about this Mac is read while the screen is locked or asleep (card agent-bo-95422839).
        // The sampler, the bars' timed readings, the secure-input check and the clipboard's poll all wait for an unlock.
        let engine: [any ScreenPausing] = Engine.shared.map { [$0.barSources.readings, $0.secureInput, $0.secureHotKeys, $0.hyperInFields, $0.shelf.pictures] } ?? []
        ScreenEvents.shared.start(pausing: [SystemSampler.shared, ClipboardHistory.shared, WallpaperSettings.shared, WidgetDesk.shared, TalkMarkupVoice.shared, TalkMarkup.shared] + engine)
        // Captures › Start by voice: the microphone opens only while its switch is on.
        TalkMarkupVoice.shared.start()
        // Desktop › Wallpapers's Change on its own (story 160): a timer only while an interval is set.
        WallpaperSettings.shared.schedule()
        // Themes in the settings process reads the theme folders and makes none: a fresh install's are made here.
        do { try ThemeCoordinator.makeFolders() } catch { looklog.error("theme folders not made: \(String(describing: error), privacy: .public)") }
        // Wallpapers' My folder: a theme's collection that lists its files one by one lists the folder.
        ThemeCoordinator.adoptMyFolders(atLaunch: true)
        // A theme's collection naming pictures its pack has since renamed lists the pack's pictures now (wallpaper-paths).
        ThemeCoordinator.healOwnedStalePictures()
        // Defaults › Folders' GIFs folder, handed to Stickers before the menu first lists it.
        _ = PilotFolders.shared
        MemoryLog.started(.wallpaper)
        // Pictures waiting in Your folder designs' To add join Your designs, off the main thread (T61).
        FolderDesigns.addWaiting()
        // Stats' 1 hour and Today (card agent-bo-95422992): a reading a minute all day, paused with the rest while locked.
        SystemSampler.shared.loadMinutes()
        MemoryLog.started(.stats)
        // Each screen's brightness route and level, read off the main thread (story 144): at launch only while Brightness
        // keys follow the window is on, else at the model's first use (off-until-onboarding T4).
        if Engine.shared?.settings.brightnessKeys == true { ScreenBrightness.start() }
        // One volume for every speaker, followed while its switch is on.
        OneVolume.shared.launch(on: Engine.shared?.settings.oneVolume == true)
        // Display membership observes wake and reconfiguration from its first read on (off-until-onboarding T4); it never
        // changes a desktop automatically.
        // A screen's rotation, put back when macOS applies another set of screens' layout (Sven 2026-10-24).
        SetupDisplays.shared.followRotations()
        MemoryLog.started(.displays)
        // A mouse plugged in gets the pointer speed, once Pilot has set one (System › Mouse, Q442).
        PointerSpeed.start()
        SystemSampler.shared.historyFollowsReaders()  // the minute history, from the first Stats reader shown (off-until-onboarding T4)
        // Other apps' notifications as Pilot's cards, off by default: nothing runs until the setting is on.
        PilotNotifications.shared.startLive(presenter: NotificationPanels())
        MemoryLog.started(.notifications)
        // DMG install's watch, by its mode, only while its switch is on (spec dmg-install T3); never under the launch probe.
        DMGInstallSwitch.shared.start()
        // A kill or a logout sends SIGTERM; route it through terminate so the Caps Lock remap is undone.
        signal(SIGTERM, SIG_IGN)
        sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        // terminate runs from the run loop, never inside this main-queue callout: a quit that waits (.terminateLater)
        // spins a nested loop, and from inside a callout the main queue never drains again, so its replies never come.
        sigterm?.setEventHandler {
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { NSApp.terminate(nil) }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        sigterm?.resume()
        // Finder's Convert with Pilot… (Info.plist NSServices, card agent-bo-95423211).
        if !LaunchProbe.isOn {
            NSApp.servicesProvider = services
            NSUpdateDynamicServices()
        }
        // The pilot command's socket (ADR 0013).
        ControlSocket.serve()
        MemoryLog.started(.socket)
        SetupChange.finish()
        // Web apps an older Pilot made get this one's web app, each once it is not running (bug 2026-11-01).
        InstallModule.updateWebApps()
        // The starts report's lines, once the launch settles (off-until-onboarding T4).
        Starts.launchFinished()
        MemoryLog.launched()
        // The spare settings process, soon after the launch's own work, so the first open costs only the window's draw
        // (settings-process T3; 10 s, speed spec T15).
        if SettingsProcess.spareWanted { SettingsProcess.shared.startSpare(after: SettingsProcess.firstSpare) }
        // The first launcher open's app list, read off the main thread while nobody waits for it.
        if !LaunchProbe.isOn { AppsModule.readAhead() }
    }

    /// pilot://press?layer=capslock|lctl|rctl|lopt|ropt|lcmd|rcmd|chord|plain&key=k[&tap=1][&shift=1][&ctrl=1][&alt=1|left|right][&cmd=…][&app=Finder]&token=… posts the keys itself (the manual test
    /// protocol; with app, only once that app is frontmost; the token always, LinkToken); pilot://run?action=windows.close[&app=Finder] runs an action by id
    /// (a command, keystroke, non-web URL, terminal, Wi-Fi, Bluetooth, power, session, lock, theme by name or Undo theme action with the
    /// link token, LinkToken);
    /// pilot://observers prints the observers to the log; pilot://reload-binds reads the bind store's file again;
    /// pilot://bind?action=…&key=…[&shift=1][&ctrl=1][&alt=1] or &unbind=1 or &reset=1 changes one bind (Engine.bind);
    /// pilot://alert?text=… shows a tip, the alert Hammerspoon's hammerspoon://fence showed for scripts;
    /// pilot://open[?page=tiling] opens the app window, on that page (Setup also takes &section=wifi and the like); pilot://install?package=formula:hello asks to install a
    /// package (confirm first) and pilot://installed?package=… and pilot://removed?package=… are the
    /// visible terminal's success hooks (InstallModule);
    /// pilot://import?pack=…|file=… opens Export and import with that file's binds to preview (story 58);
    /// pilot://bar?move=cpu&side=left&index=2, ?add=… or ?remove=… edits the top bar as the Menu bar page's strip does,
    /// ?edit=1 opens that page; no link token needed: it only changes bar.items (BarRoute, card agent-bo-95423017).
    /// pilot://view?file=<path>&token=… opens a picture in the image viewer, as `pilot files open` does (the token always:
    /// a page must not put Sven's pictures on his screen).
    /// PNG, JPEG, HEIC, GIF, WebP, TIFF and BMP files (Finder's Open With, a default Sven picked, a drop on the Dock icon)
    /// open in the image viewer, one window for the open's pictures (ImageViewer, Q158, Q161); other files are not Pilot's.
    func application(_ application: NSApplication, open urls: [URL]) {
        // A launch probe opens nothing: a link or file LaunchServices hands it was never meant for it.
        if LaunchProbe.isOn { return LaunchProbe.skipped("open of \(urls.count) link(s) or file(s)") }
        // The pictures of one open, together: one viewer steps through them (Q161), never a window a picture.
        let pictures = urls.filter { $0.isFileURL && ViewerImages.viewable($0) }
        if !pictures.isEmpty, ImageViewer.show(pictures) == nil { log.error("not opened: \(pictures.count) picture(s)") }
        for url in urls where !pictures.contains(url) {
            if url.isFileURL {
                // Not a picture: Pilot opens no other file, so say where to pick the app that should.
                log.error("not opened: \(url.lastPathComponent, privacy: .private)")
                HUD.tip("Pilot can only open pictures. Pick an app for \(url.pathExtension.isEmpty ? "this file" : ".\(url.pathExtension) files") in \(AppPlace(.openWith).path).")
                continue
            }
            switch url.host {
            case "view":
                guard LinkToken.standard.matches(url.queryValue("token")), let path = url.queryValue("file") else {
                    log.error("view: no token or file in \(LinkToken.redact(url.absoluteString), privacy: .private)")
                    continue
                }
                if ImageViewer.show(URL(fileURLWithPath: (path as NSString).expandingTildeInPath)) == nil { HUD.tip("Pilot cannot show that picture.") }
            // `&tab=page` with `extension=<id>` opens that extension's page (story 161).
            case "open" where url.queryValue("tab") == "page" && url.queryValue("extension") != nil:
                AppWindowController.shared.openExtensionPage(url.queryValue("extension")!)
            case "open": AppWindowController.shared.open(AppPlace.linked(url), setup: SetupSection.linked(url), extension: url.queryValue("extension"))
            case "import":
                BindImport.shared.open(url)
                AppWindowController.shared.open(.exportImport)
            case "press": Engine.shared?.testPress(url)
            case "run": Engine.shared?.runAction(url)
            case "observers": Engine.shared?.printObservers()
            case "reload-binds": Engine.shared?.binds.load()
            case "bind": Engine.shared?.bind(url)
            case "install": InstallModule.install(url)
            case "installed": InstallModule.recordInstalled(url)
            case "removed": InstallModule.recordRemoved(url)
            case "bar": BarItemsStore.shared.route(url)
            case "alert":
                let text = url.queryValue("text") ?? ""
                log.notice("alert: \(text, privacy: .public)")
                if !text.isEmpty { HUD.tip(text) }
            default: log.error("unknown url \(LinkToken.redact(url.absoluteString), privacy: .public)")
            }
        }
    }

    /// Pilot lives in the menu bar: the last window going (a HUD panel hidden at launch, Cmd+W on the app window) never
    /// quits it. SwiftUI said no here only while a MenuBarExtra scene existed; without it its default quit Pilot the
    /// moment its first panel went, about 150 ms after launch (lane 1's P1 after card agent-bo-95422912).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Pilot never opens an empty document by itself: not at a login launch, not on a Dock click.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    /// Opening Pilot.app while it runs (a double-click, Spotlight, `open -a Pilot`) opens its window; while Welcome is
    /// open it brings Welcome forward instead, as the app window waits until onboarding is done (first run, 2026-10-28).
    /// A launch probe opens nothing on a reopen: Sven's Pilot's open reached a probe under the same bundle id and it put up
    /// a settings window (incident 2026-12-07).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if LaunchProbe.isOn {
            LaunchProbe.skipped("reopen")
            return false
        }
        if OnboardingWindow.bringForward() { return false }
        AppWindowController.shared.open()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Any quit of the settings process (Cmd+Q, Pilot › Quit Pilot, Dock › Quit) quits all of Pilot, once what its pages
        // changed last has reached the main app (Sven, 2026-12-06); Cmd+W and the close button close only the window.
        if SettingsRole.isOn {
            MainActor.assumeIsolated { SettingsRole.quit() }
            return .terminateLater
        }
        // A recording running or closing is finished first, so quitting never loses it (story 192); with the dock's
        // switch on, Sven's Dock auto-hide goes back first (spec pilot-dock); the settings processes but the one that asked
        // for this quit end first, so a reopen never goes to one about to end (SettingsProcess.endForQuit). All at once,
        // then quit; at most 10 s.
        let recorder = Recorder.shared, dock = Engine.shared?.dock, settings = SettingsProcess.shared
        let recording = recorder.isActive || recorder.closing != nil, docked = dock?.isOn == true
        let children = settings.quitBegins()
        if recording || docked || children {
            var replied = false, waiting = (recording ? 1 : 0) + (docked ? 1 : 0) + (children ? 1 : 0)
            let reply = { @MainActor in
                guard !replied else { return }
                replied = true
                Engine.shared?.quit()
                SystemSampler.shared.saveMinutes()
                sender.reply(toApplicationShouldTerminate: true)
            }
            let done = { @MainActor in
                waiting -= 1
                if waiting == 0 { reply() }
            }
            if recording { recorder.stop(then: done) }
            if docked, let dock { Task { @MainActor in await dock.restoreForQuit(); done() } }
            if children {
                // Back through the run loop, never the main queue: a quit begun inside a main-queue callout never drains it.
                nonisolated(unsafe) let done = done
                settings.endForQuit {
                    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { MainActor.assumeIsolated { done() } }
                    CFRunLoopWakeUp(CFRunLoopGetMain())
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { MainActor.assumeIsolated { reply() } }
            return .terminateLater
        }
        Engine.shared?.quit()
        SystemSampler.shared.saveMinutes()
        return .terminateNow
    }
}
