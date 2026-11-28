import PilotCore
import SwiftUI

@main
struct PilotApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var engine: Engine
    /// Decided once at launch: onboarding opens by itself only while Accessibility is missing or a run is unfinished.
    private let needsOnboarding: Bool

    init() {
        #if DEBUG
        FlowLaunch.refuseRealHome()  // before the Engine: its stores read and write Pilot's folder
        #endif
        let engine = Engine()
        _engine = State(initialValue: engine)
        MallocMode.forgetForChildren()
        #if DEBUG
        if FlowLaunch.isOn {
            // Granting Accessibility starts the engine (key taps, the Caps Lock remap, the tiler): never here.
            engine.gate.onGranted = {}
            // Welcome opens but is not raised: raising activates Pilot, which takes the front from the app in use.
            needsOnboarding = true
            return
        }
        #endif
        needsOnboarding = OnboardingWindow.opensAtLaunch()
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

#if DEBUG
/// The hidden-screen flows' Pilot (Tests/Flows/), in a debug build only, so no release has it. A flow wraps the debug binary
/// in a bundle with this id (its own settings domain) and a moved home (CFFIXED_USER_HOME, Pilot's folder with it). Such a
/// launch shows Pilot's windows and starts nothing else: no key or mouse tap, Caps Lock remap, cursor set, Dock, pointer
/// speed, tiler, menu bar item, socket, update check or login item, and its quit puts nothing back, so the installed Pilot
/// beside it keeps every one (spec setup-overhaul T52; T41's stray Pilot switched Dock auto-hide off on its quit). That holds
/// for the launch, a reopen and the quit; a press in its windows still does what the control does, so a flow presses only
/// what it checks.
enum FlowLaunch {
    static let bundleID = "dev.banozz.pilot.flow"
    static let isOn = Bundle.main.bundleIdentifier == bundleID

    /// A flow launch whose home is not moved stops at once: Pilot's folder would be the real one.
    static func refuseRealHome() {
        guard isOn else { return }
        let home = NSHomeDirectory()
        let real = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) }
        guard let real, home != real, PilotFolder.support.path.hasPrefix(home + "/") else {
            FileHandle.standardError.write(Data("flow launch refused: CFFIXED_USER_HOME must move the home (home \(home))\n".utf8))
            exit(78)
        }
    }
}
#endif

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var sigterm: DispatchSourceSignal?
    private let services = PilotServices()

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        // A flow launch starts none of this: every start below reaches the Mac beyond Pilot's own windows.
        if FlowLaunch.isOn { return log.notice("flow launch: windows only, home \(NSHomeDirectory(), privacy: .public)") }
        #endif
        GlassFocus.install()
        if !AXIsProcessTrusted() { NSApp.activate() }
        AXTimeout.applyEverywhere()
        // The themes' display faces, for Pilot only; then Reduce transparency, Increase contrast and the wallpaper's
        // brightness, followed live (card agent-bo-95422890).
        DisplayFaces.registerInBackground()
        Look.shared.followSystem()
        CursorSets.shared.start()  // the saved cursor set, re-applied at login, wake and display changes (P84)
        CursorEffects.shared.start()  // the saved trail and halos; with none on, nothing is made (P84)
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
        // Setup's Extras downloads a quit cut off start again, and show on Pilot's item as they run (Sven, 2026-10-29).
        ExtrasDownloads.shared.resume()
        // A speech model or Kokoro download pressed in Settings, cut off the same way, goes on too.
        SpeechModels.shared.resume()
        KokoroModel.shared.resume()
        // Nothing about this Mac is read while the screen is locked or asleep (card agent-bo-95422839).
        // The sampler, the bars' timed readings, the secure-input check and the clipboard's poll all wait for an unlock.
        let engine: [any ScreenPausing] = Engine.shared.map { [$0.barSources.readings, $0.secureInput, $0.shelf.pictures] } ?? []
        ScreenEvents.shared.start(pausing: [SystemSampler.shared, ClipboardHistory.shared, WallpaperSettings.shared, WidgetDesk.shared] + engine)
        // Look › Wallpaper's Change on its own (story 160): a timer only while an interval is set.
        WallpaperSettings.shared.schedule()
        // Use my wallpaper folder for every theme: a collection an earlier theme apply listed file by file shows as the folder.
        ThemeCoordinator.adoptOwnedWallpaperFolder()
        // Defaults › Folders' GIFs folder, handed to Stickers before the menu first lists it.
        _ = PilotFolders.shared
        // Pictures waiting in Your folder designs' To add join Your designs, off the main thread (T61).
        Task.detached(priority: .utility) { YourFolderDesigns.standard.addWaiting() }
        // Stats' 1 hour and Today (card agent-bo-95422992): a reading a minute all day, paused with the rest while locked.
        SystemSampler.shared.loadMinutes()
        // Each screen's brightness route and level, read off the main thread (story 144).
        ScreenBrightness.start()
        // Display membership only observes launch/wake/reconfiguration; it never changes a desktop automatically.
        DisplayConnections.shared.startObserving()
        // A screen's rotation, put back when macOS applies another set of screens' layout (Sven 2026-10-24).
        SetupDisplays.shared.followRotations()
        // A mouse plugged in gets the pointer speed, once Pilot has set one (System › Mouse, Q442).
        PointerSpeed.start()
        Task { await SystemSampler.shared.watch(every: SystemSampler.historyInterval, needs: .history) }
        // Other apps' notifications as Pilot's cards, off by default: nothing runs until the setting is on.
        PilotNotifications.shared.startLive(presenter: NotificationPanels())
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
        NSApp.servicesProvider = services
        NSUpdateDynamicServices()
        // The pilot command's socket (ADR 0013).
        ControlSocket.serve()
        // Web apps an older Pilot made get this one's web app, each once it is not running (bug 2026-11-01).
        InstallModule.updateWebApps()
    }

    /// pilot://press?layer=capslock|lctl|rctl|lopt|ropt|lcmd|rcmd|chord|plain&key=k[&tap=1][&shift=1][&ctrl=1][&alt=1|left|right][&cmd=…][&app=Finder]&token=… posts the keys itself (the manual test
    /// protocol; with app, only once that app is frontmost; the token always, LinkToken); pilot://run?action=windows.close[&app=Finder] runs an action by id
    /// (a command, keystroke, non-web URL, terminal, Wi-Fi, Bluetooth, power, session or lock action with the link token, LinkToken);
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
        // The pictures of one open, together: one viewer steps through them (Q161), never a window a picture.
        let pictures = urls.filter { $0.isFileURL && ViewerImages.viewable($0) }
        if !pictures.isEmpty, ImageViewer.show(pictures) == nil { log.error("not opened: \(pictures.count) picture(s)") }
        for url in urls where !pictures.contains(url) {
            if url.isFileURL {
                // Not a picture: Pilot opens no other file, so say where to pick the app that should.
                log.error("not opened: \(url.lastPathComponent, privacy: .private)")
                HUD.tip("Pilot opens pictures only. Pick the app for \(url.pathExtension.isEmpty ? "this file" : ".\(url.pathExtension) files") in \(AppPlace(.openWith).path).")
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
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        #if DEBUG
        if FlowLaunch.isOn { return false }  // both answers below activate Pilot, taking the front from the app in use
        #endif
        if OnboardingWindow.bringForward() { return false }
        AppWindowController.shared.open()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        #if DEBUG
        // Nothing started, so nothing goes back: below, the quit restores the Dock and the remap the installed Pilot owns.
        if FlowLaunch.isOn { return .terminateNow }
        #endif
        // A recording running or closing is finished first, so quitting never loses it (story 192); with the dock's
        // switch on, Sven's Dock auto-hide goes back first (spec pilot-dock). Both at once, then quit; at most 10 s.
        let recorder = Recorder.shared, dock = Engine.shared?.dock
        let recording = recorder.isActive || recorder.closing != nil, docked = dock?.isOn == true
        if recording || docked {
            var replied = false, waiting = (recording ? 1 : 0) + (docked ? 1 : 0)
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
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { MainActor.assumeIsolated { reply() } }
            return .terminateLater
        }
        Engine.shared?.quit()
        SystemSampler.shared.saveMinutes()
        return .terminateNow
    }
}
