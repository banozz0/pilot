import AppKit
import PilotCore

/// Hyper+Ctrl+Space, Omarchy's background key (story 146, card agent-bo-95423316): the next or previous image on the
/// focused window's screen, or on every screen (Desktop › Wallpapers, story 160), from the folders and images picked there.
/// The images are listed only on a press, never watched; the theme and Ghostty's colours stay as they are. A workspace
/// with its own folders gets its last image back on its screen when it is switched to (Sven 2026-10-19, Q333).
@MainActor
enum WallpaperSwitch {
    nonisolated static let shapes = ImageShapes()

    /// Production composition alone supplies this adapter. Fixture composition never calls it or desktop APIs.
    static func themeEffects() -> ThemeCoordinator.WallpaperEffects {
        .init(read: {
            let settings = WallpaperSettings.shared
            let displays = NSScreen.screens.compactMap { screen -> ThemeWallpaperState.Display? in
                guard let id = DisplayIdentity.uuid(of: screen) else { return nil }
                let workspace = settings.shownWorkspace(id)
                return .init(id: id, workspace: workspace, portrait: shape(of: screen) == .portrait, image: current(on: screen)?.path, pinned: pinned(id, settings), identity: screen.displayIdentity)
            }
            let state = settings.themeState(displays: displays)
            return .init(sources: state.sources, displays: state.displays, preferences: state.preferences.merging(["cycling": .bool(queued > 0)]) { _, new in new })
        }, write: { change in
            switch (change.target, change.after) {
            case (.sources, .sources(let paths)): WallpaperSettings.shared.themeSources(paths)
            case (.display(let id), .image(let path)):
                // It replaces the `before` the theme read a moment ago, with no read of its own (speed spec T7).
                guard let screen = screen(id), let path, case .image(let before) = change.before,
                      show(URL(fileURLWithPath: path), on: screen, replacing: before.map { URL(fileURLWithPath: $0) }, quiet: true) else { throw ThemeFailure("wallpaper assignment failed") }
                NotificationCenter.default.post(name: changed, object: nil)
            default: throw ThemeFailure("invalid wallpaper effect")
            }
        }, name: { screen($0)?.localizedName }, target: { target in
            // read().value(target), reading only this screen.
            let settings = WallpaperSettings.shared
            switch target {
            case .sources: return .sources(settings.sources)
            case .display(let id):
                guard let screen = screen(id), !pinned(id, settings) else { throw ThemeFailure("wallpaper display unavailable or personally overridden") }
                return .image(current(on: screen)?.path)
            }
        })
    }

    /// A screen the person keeps for themselves: its workspace or its own folders choose its pictures, never a theme.
    private static func pinned(_ id: String, _ settings: WallpaperSettings) -> Bool {
        settings.ownWorkspace(on: id) != nil || settings.folders == .perScreen && !settings.ownSources(id).isEmpty
    }

    static func step(forward: Bool) {
        step(forward: forward, everyScreen: WallpaperSettings.shared.scope == .everyScreen)
    }

    /// `quiet`: no HUD, for the timer.
    static func step(forward: Bool, everyScreen: Bool, quiet: Bool = false, settings: WallpaperSettings = .shared) {
        let screens = everyScreen ? NSScreen.screens : Screens.focusedScreen.map { [$0] } ?? []
        step(forward: forward, screens: screens, quiet: quiet, settings: settings)
    }

    /// One step on each of `screens`, each from its own current image and its own folders while each screen has its own;
    /// the Wallpaper block's buttons pass one screen.
    /// Steps run one after another, each from the image the one before set, so quick presses never pick the same image.
    /// From a picture of another folder it goes on from the last one it had of these. `settling`: to that one (`settle`).
    static func step(forward: Bool, screens: [NSScreen], quiet: Bool = false, settling: Bool = false, settings: WallpaperSettings = .shared) {
        guard !screens.isEmpty else { return }
        // The ledger's collection lists a renamed pack's pictures now, so the step's pick is the theme's (wallpaper-paths).
        ThemeCoordinator.healOwnedStalePictures()
        let order = settings.order, seed = settings.seed, fit = settings.fitShape
        let displays = screens.map { DisplayIdentity.uuid(of: $0) }
        let lists = displays.map(settings.urls(for:))
        let workspaces = displays.map { $0.flatMap(settings.ownWorkspace(on:)) }
        enqueue {
            let listed = await Task.detached { WallpaperSettings.imageLists(lists, order: order, seed: seed) }.value
            do { try ThemeCoordinator.prepareWallpaperCycle() }
            catch { looklog.error("wallpaper cycle deferred: \(String(describing: error), privacy: .public)"); return }
            var last: (url: URL, place: Int, count: Int)?
            for (screen, (urls, workspace)) in zip(screens, zip(lists, workspaces)) {
                let shape = shape(of: screen), current = current(on: screen), images = listed[urls] ?? []
                let kept = [current].compactMap(\.self) + (DisplayIdentity.uuid(of: screen).map(settings.lastPictures) ?? []).map { URL(filePath: $0) }
                let pick = await Task.detached { () -> (url: URL, place: Int, count: Int)? in
                    let had = WallpaperCycle.last(kept, in: images)
                    if settling, let had { return (url: had, place: 0, count: images.count) }
                    return WallpaperCycle.step(images, shape: shapes.shape, screen: shape, fit: fit, current: had, forward: forward)
                }.value
                guard let pick else {
                    // One short line, never every path (wallpaper-paths: three raw paths filled Sven's screen).
                    let name = urls.count == 1 ? WallpaperSettings.chipName(urls[0].path) : "the \(urls.count) picked sources"
                    if !quiet { HUD.tip("There are no wallpapers in \(name). Pick others in Desktop › Wallpapers") }
                    return
                }
                guard displays.map(settings.urls(for:)) == lists,
                      displays.map({ $0.flatMap(settings.ownWorkspace(on:)) }) == workspaces,
                      settings.order == order, settings.seed == seed, settings.fitShape == fit,
                      Self.current(on: screen) == current else { return }
                // A cycle of one lands on the picture showing: the tip still answers, and nothing is set again.
                if WallpaperCycle.moves(to: pick.url, from: current) {
                    guard ThemeCoordinator.cycleWallpaper(display: DisplayIdentity.uuid(of: screen),
                        before: current?.path, after: pick.url.path, show: { show(pick.url, on: screen, replacing: current, quiet: quiet) }) else { return }
                    if let workspace { settings.shown(pick.url, workspace: workspace) }
                    looklog.notice("wallpaper \(pick.place)/\(pick.count) on \(screen.localizedName, privacy: .public): \(pick.url.lastPathComponent, privacy: .public)")
                }
                last = pick
            }
            NotificationCenter.default.post(name: changed, object: nil)
            guard !quiet, let last else { return }
            let screensNote = screens.count > 1 ? " · \(screens.count) screens" : ""
            HUD.tip("\(last.url.deletingPathExtension().lastPathComponent) · \(last.place) of \(last.count)\(screensNote)", seconds: 2)
        }
    }

    /// Browse all's pick and a picture dropped on a screen (P90, Sven 2027-01-01): `url` on each of `screens`, by number, from
    /// any folder. In the settings process Pilot sets it, as it does a step.
    static func set(_ url: URL, on screens: [UInt32], settings: WallpaperSettings = .shared) {
        if PilotFolder.readOnly { return StoreSync.request("page-press", ["wallpaper-set", url.path] + screens.map(String.init)) }
        assign(url, to: NSScreen.screens.filter { WallpaperScreen.number($0).map(screens.contains) ?? false }, chosen: true, settings: settings, how: "picked")
    }

    /// The Carousel's pick (spec desktop-controls T8): `url` on the screen with display UUID `display`, else on
    /// `fallback`, and on every other screen too while `wallpaper.scope` is every screen (Sven Q778). No Allow: only the
    /// wallpaper changes.
    static func pick(_ url: URL, display: String?, fallback: NSScreen?, settings: WallpaperSettings = .shared) {
        let screen = screen(display) ?? fallback ?? NSScreen.main
        assign(url, to: screen.map { settings.scope.screens(NSScreen.screens, picked: $0) } ?? [], chosen: false, settings: settings, how: "carousel pick")
    }

    /// `url` on each of `screens`, queued behind any step, through the scheduler's ledger seam as a step is, so a theme that
    /// owns a screen keeps owning it and the next cycle steps on from the pick. While the workspace shown on a screen cycles
    /// its own folders, also as that workspace's image. `chosen`: ThemeCoordinator.cycleWallpaper's.
    private static func assign(_ url: URL, to screens: [NSScreen], chosen: Bool, settings: WallpaperSettings, how: String) {
        guard !screens.isEmpty else { return HUD.tip("There is no screen to put the wallpaper on") }
        enqueue {
            for screen in screens {
                let display = DisplayIdentity.uuid(of: screen), current = current(on: screen)
                guard WallpaperCycle.moves(to: url, from: current) else { continue }
                guard ThemeCoordinator.cycleWallpaper(display: display, before: current?.path, after: url.path, chosen: chosen,
                                                      show: { show(url, on: screen, replacing: current, quiet: false) }) else {
                    return HUD.tip("\(url.deletingPathExtension().lastPathComponent) could not be set as your wallpaper")
                }
                picked(url, on: screen, workspace: display.flatMap(settings.ownWorkspace(on:)), settings: settings, how: how, screens: screens.count)
            }
        }
    }

    /// Each screen on the picture it had from its folders now, the one it shows while it is one of them, else its first:
    /// My folder picked with no theme in use. In the settings process Pilot does it.
    static func settle() {
        if PilotFolder.readOnly { return StoreSync.request("page-press", ["wallpaper-settle"]) }
        step(forward: true, screens: NSScreen.screens, quiet: true, settling: true)
    }

    /// After a gallery or Carousel pick lands: the workspace's image while it cycles its own, the log, the Wallpaper
    /// block's refresh and the tip saying where it went.
    private static func picked(_ url: URL, on screen: NSScreen, workspace: String?, settings: WallpaperSettings, how: String, screens: Int = 1) {
        if let workspace { settings.shown(url, workspace: workspace) }
        looklog.notice("wallpaper \(how, privacy: .public) on \(screen.localizedName, privacy: .public): \(url.lastPathComponent, privacy: .public)")
        NotificationCenter.default.post(name: changed, object: nil)
        let place = screens > 1 ? "\(screens) screens" : workspace.map { Engine.shared?.presets.contents.title(for: $0) ?? WorkspacePreset.unnamed($0) } ?? screen.localizedName
        HUD.tip("\(url.deletingPathExtension().lastPathComponent) · \(place)", seconds: 2)
    }

    /// Sets `url` on `screen` and keeps it as the screen's current; false, logged and tipped unless `quiet`, when macOS
    /// refuses it.
    private static func show(_ url: URL, on screen: NSScreen, replacing current: URL?, quiet: Bool) -> Bool {
        do {
            try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [:])
        } catch {
            looklog.error("wallpaper \(url.path, privacy: .public): \(String(describing: error), privacy: .public)")
            if !quiet { HUD.tip("macOS refused \(url.lastPathComponent)") }
            return false
        }
        if let number = WallpaperScreen.number(screen) { set.record(url, replacing: current, on: number) }
        if let display = DisplayIdentity.uuid(of: screen) { WallpaperSettings.shared.shown(url.path, replacing: current?.path, on: display) }
        return true
    }

    /// The tiler shows `workspace` on the screen with this display UUID, `previous` before it, while each workspace can
    /// have its own folders. One with its own gets the image it last showed back on that screen, or the first of its
    /// cycle the first time or once that file is gone; one without, after one with, gets the screen's own image back as
    /// global has it (Sven 2026-10-19, "use same as global"), or the screen's next one when that is unknown or gone.
    /// Queued behind any step under way, so the switch itself waits for nothing; nothing is set when the image already
    /// shows, and nothing at all between two workspaces without their own.
    static func workspaceShown(_ workspace: String, after previous: String?, display: String?, settings: WallpaperSettings = .shared) {
        let own = settings.cyclesOwn(workspace), leaving = previous.map(settings.cyclesOwn) ?? false
        guard own || leaving,
              let screen = screen(display) ?? Screens.focusedScreen
        else { return }
        let key = display ?? DisplayIdentity.uuid(of: screen)
        let last = own ? settings.workspaceImages[workspace].map { URL(filePath: $0) } : key.flatMap { screenImages[$0] }
        enqueue {
            let current = current(on: screen)
            // The screen's own image, kept while workspaces with their own show there.
            if own, !leaving, let key, let current { screenImages[key] = current }
            if let last, !WallpaperCycle.moves(to: last, from: current) { return }
            guard let last, await Task.detached(operation: { FileManager.default.fileExists(atPath: last.path) }).value else {
                if own { settings.forget(workspace: workspace) }
                return step(forward: true, screens: [screen], quiet: true, settings: settings)
            }
            guard show(last, on: screen, replacing: current, quiet: true) else { return }
            looklog.notice("wallpaper workspace \(workspace, privacy: .public) on \(screen.localizedName, privacy: .public): \(last.lastPathComponent, privacy: .public)")
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// The settings process's half of the `wallpaper` event (look-wallpaper, Sven 2026-12-02): the main app set them, so
    /// its shared folders go into this process's settings and each screen's image is kept as one Pilot set, as macOS's
    /// read trails it here too; then Look's preview and Wallpaper rows read again.
    static func adopt(_ fields: [String: JSONValue]) {
        let settings = WallpaperSettings.shared
        if let sources = fields["sources"]?.items.compactMap(\.string), sources != settings.sources { settings.themeSources(sources) }
        for (display, image) in fields["displays"]?.fields ?? [:] {
            guard let path = image.string, let screen = screen(display), let number = WallpaperScreen.number(screen) else { continue }
            let now = current(on: screen)
            if now?.path != path { set.record(URL(fileURLWithPath: path), replacing: now, on: number) }
        }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// The screen with this display UUID, when it is connected.
    private static func screen(_ display: String?) -> NSScreen? {
        display.flatMap { d in NSScreen.screens.first { DisplayIdentity.uuid(of: $0) == d } }
    }

    /// Each screen's own image by its display UUID, kept when a workspace with its own folders takes the screen over, for
    /// the switch back to one without; in memory only.
    private static var screenImages: [String: URL] = [:]

    /// Runs `body` once the step under way has finished, so steps and switches never set a screen at once.
    private static func enqueue(_ body: @escaping @MainActor () async -> Void) {
        let before = stepping
        queued += 1
        stepping = Task {
            await before?.value
            await body()
            queued -= 1
        }
    }
    private static var queued = 0

    /// The step under way, which the next one waits for.
    private static var stepping: Task<Void, Never>?
    /// What Pilot set on each screen, while macOS's own read still trails it.
    private static var set = SetWallpapers()

    /// `screen`'s wallpaper now: the one Pilot just set while macOS still reads the one before.
    static func current(on screen: NSScreen) -> URL? {
        let read = NSWorkspace.shared.desktopImageURL(for: screen)
        guard let number = WallpaperScreen.number(screen) else { return read }
        return set.current(on: number, read: read)
    }

    /// Posted once a step has set its images, so the Wallpaper block reads the screens again.
    static let changed = Notification.Name("dev.banozz.pilot.wallpaperChanged")

    static func shape(of screen: NSScreen) -> WallpaperCycle.Shape {
        screen.frame.height > screen.frame.width ? .portrait : .landscape
    }
}
