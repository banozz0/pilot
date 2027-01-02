import Foundation
import Observation
import PilotCore

/// Desktop › Wallpapers (story 160, Sven 2026-10-10: "where do I even set which wallpapers cycle?"): the folders and images
/// Next wallpaper steps through (~/Pictures/Wallpapers until one is picked), by name or shuffled, on the screen in front
/// or every screen, and how often they change on their own; the same folders on every screen, or each screen its own
/// (Sven 2026-10-17), and each workspace its own if picked, shown on its screen when switched to (Sven 2026-10-19,
/// Q333); a timed step steps every screen from its own. Its own store, as FileSearchSettings is, so the page renders
/// without an engine. The timer runs only while an interval is set and waits while the screen is locked or asleep.
@Observable @MainActor
final class WallpaperSettings: ScreenPausing {
    static let shared = WallpaperSettings()

    /// The folders and image files, as paths; an empty list falls back to ~/Pictures/Wallpapers. With each screen its
    /// own, the shared ones a screen without folders of its own takes.
    private(set) var sources: [String] {
        didSet {
            keepReplaced(oldValue)
            defaults.set(sources, forKey: Self.sourcesKey)
        }
    }
    /// Every list of the person's folders something replaced, the newest last: a theme, Restore, My folder or anything else
    /// that sets `sources` keeps it here first, so none is ever lost.
    var keptSources: [[String]] { defaults.array(forKey: Self.keptSourcesKey) as? [[String]] ?? [] }

    /// Only the main app keeps: the settings process mirrors its list, and its copy of the kept ones may be older.
    private func keepReplaced(_ old: [String]) {
        let own = old.filter { !Self.isThemes($0) }
        guard !PilotFolder.readOnly, !Set(own).isSubset(of: sources), !keptSources.contains(own) else { return }
        defaults.set(keptSources + [own], forKey: Self.keptSourcesKey)
    }

    /// A picture a theme listed, in Pilot's own theme folders; a folder or a picture from anywhere else is the person's.
    private static func isThemes(_ path: String) -> Bool {
        WallpaperCycle.isImage(URL(filePath: path))
            && [PilotFolder.support.appending(path: "ThemeSystem").path, Bundle.main.bundlePath].contains { path.hasPrefix($0 + "/") }
    }

    /// Whether the shared list has folders the person added, beside a theme's pictures or alone.
    var hasOwnSources: Bool { !isStandard && sources.contains { !Self.isThemes($0) } }
    /// Own folders for nothing, each screen or each workspace (Q113, which merged Folders and Workspaces): nothing until
    /// changed.
    var ownFolders: WallpaperCycle.OwnFolders { didSet { defaults.set(ownFolders.rawValue, forKey: Self.ownFoldersKey) } }
    /// The same folders on every screen, or each screen its own (Sven 2026-10-17): `ownFolders` read for screens.
    var folders: WallpaperCycle.Folders {
        get { ownFolders == .eachScreen ? .perScreen : .shared }
        set { if newValue == .perScreen { ownFolders = .eachScreen } else if ownFolders == .eachScreen { ownFolders = .nothing } }
    }
    /// Each screen's own folders and images by its display identity (LiveDisplay.key; by UUID before identities), so
    /// they outlast a UUID macOS hands out anew; read only while `folders` is perScreen; a screen not here takes
    /// `sources`. Callers name a screen by its UUID.
    private(set) var screenSources: [String: [String]] { didSet { defaults.set(screenSources, forKey: Self.screenSourcesKey) } }
    /// Workspaces share the screen's folders, or each can have its own (Sven 2026-10-19, Q333): `ownFolders` read for
    /// workspaces.
    var workspaces: WallpaperCycle.Workspaces {
        get { ownFolders == .eachWorkspace ? .perWorkspace : .shared }
        set { if newValue == .perWorkspace { ownFolders = .eachWorkspace } else if ownFolders == .eachWorkspace { ownFolders = .nothing } }
    }
    /// Each workspace's own folders and images by its number, read only while `workspaces` is perWorkspace; a workspace
    /// not here takes its screen's.
    private(set) var workspaceSources: [String: [String]] { didSet { defaults.set(workspaceSources, forKey: Self.workspaceSourcesKey) } }
    /// The image each workspace with its own folders last showed, so going back shows it again rather than a new pick.
    private(set) var workspaceImages: [String: String] { didSet { defaults.set(workspaceImages, forKey: Self.workspaceImagesKey) } }
    /// The last picture each screen showed from My folder and from a theme (`mine`, `theme`), by its display identity as
    /// `screenSources`: changing between the two puts the screen back on the one it had (Sven 2027-01-01). Kept apart from
    /// the lists of folders, and by the main app alone.
    private(set) var screenPictures: [String: [String: String]] { didSet { defaults.set(screenPictures, forKey: Self.screenPicturesKey) } }
    /// The Carousel's favourite wallpapers by path (spec desktop-controls T8), in the order they were marked; F marks or
    /// unmarks the centre one and Tab shows only these.
    private(set) var favourites: [String] { didSet { defaults.set(favourites, forKey: Self.favouritesKey) } }
    /// The favourite themes by pack id, in the order they were marked (Sven, build 2564): F in the Carousel's Themes mode
    /// and Favourite on a Themes card mark or unmark one, and Tab shows only these there.
    private(set) var themeFavourites: [String] { didSet { defaults.set(themeFavourites, forKey: Self.themeFavouritesKey) } }
    /// Each screen only gets images of its own shape, unless none fit; off, every screen steps through every image, a
    /// wide one cropped to its middle on a portrait screen (Sven 2026-10-19, Q329). On until changed.
    var fitShape: Bool { didSet { defaults.set(fitShape, forKey: Self.fitShapeKey) } }
    var order: WallpaperCycle.Order { didSet { defaults.set(order.rawValue, forKey: Self.orderKey) } }
    /// Wallpapers' pick, My folder over The theme's (Sven 2026-11-14, first as one switch; two tiles
    /// since 2026-12-29, Q869): on, every theme apply sets My folder's images, wide and tall picked by each screen's shape,
    /// in place of the theme's own; off, a theme brings its own again. Off until changed, and only read while My folder has one.
    var themeFolderOn: Bool { didSet { defaults.set(themeFolderOn, forKey: Self.themeFolderOnKey) } }
    /// My folder: the folders, and any single images, that pick uses; one until more are picked together.
    var themeFolders: [String] { didSet { defaults.set(themeFolders, forKey: Self.themeFoldersKey) } }
    /// What a theme apply takes in place of the theme's own: My folder while it is picked.
    var themeOverride: [String]? { themeFolderOn && !themeFolders.isEmpty ? themeFolders : nil }
    /// The shuffle's seed: the same order until Shuffle again, so Previous goes back.
    private(set) var seed: UInt64 { didSet { defaults.set(String(seed), forKey: Self.seedKey) } }
    var scope: WallpaperCycle.Scope { didSet { defaults.set(scope.rawValue, forKey: Self.scopeKey) } }
    /// Minutes between steps on their own (WallpaperCycle.intervals); 0 never.
    var interval: Int {
        didSet {
            defaults.set(interval, forKey: Self.intervalKey)
            schedule()
        }
    }

    @ObservationIgnored private let defaults: UserDefaults
    /// What a timed step does: every screen one on; a test passes its own.
    @ObservationIgnored var tick: @MainActor () -> Void = { WallpaperSwitch.step(forward: true, everyScreen: true, quiet: true) }
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var paused = false
    /// The workspace the screen with this display UUID shows; the engine reads its tiler's, nil without one.
    @ObservationIgnored var shownWorkspace: @MainActor (String) -> String? = { _ in nil }
    private static let sourcesKey = "wallpaper.sources", keptSourcesKey = "wallpaper.keptSources",
                       orderKey = "wallpaper.order", seedKey = "wallpaper.seed",
                       scopeKey = "wallpaper.scope", intervalKey = "wallpaper.interval", ownFoldersKey = "wallpaper.ownFolders",
                       foldersKey = "wallpaper.folders",
                       screenSourcesKey = "wallpaper.screenSources", fitShapeKey = "wallpaper.fitShape",
                       workspacesKey = "wallpaper.workspaces", workspaceSourcesKey = "wallpaper.workspaceSources",
                       workspaceImagesKey = "wallpaper.workspaceImages", screenPicturesKey = "wallpaper.screenPictures", favouritesKey = "wallpaper.favourites", themeFavouritesKey = "theme.favourites",
                       themeFolderOnKey = "wallpaper.themeFolderOn", themeFoldersKey = "wallpaper.themeFolders",
                       // One folder, before it could be several.
                       themeFolderKey = "wallpaper.themeFolder"

    init(defaults: UserDefaults = .pilot()) {
        self.defaults = defaults
        sources = defaults.stringArray(forKey: Self.sourcesKey) ?? [WallpaperCycle.standardFolder.path]
        // Before Q113 two keys; both on carries over as each workspace's, as the round said.
        let screens = defaults.string(forKey: Self.foldersKey).flatMap(WallpaperCycle.Folders.init) == .perScreen
        let workspaces = defaults.string(forKey: Self.workspacesKey).flatMap(WallpaperCycle.Workspaces.init) == .perWorkspace
        ownFolders = defaults.string(forKey: Self.ownFoldersKey).flatMap(WallpaperCycle.OwnFolders.init)
            ?? (workspaces ? .eachWorkspace : screens ? .eachScreen : .nothing)
        screenSources = (defaults.dictionary(forKey: Self.screenSourcesKey) as? [String: [String]]) ?? [:]
        workspaceSources = (defaults.dictionary(forKey: Self.workspaceSourcesKey) as? [String: [String]]) ?? [:]
        workspaceImages = (defaults.dictionary(forKey: Self.workspaceImagesKey) as? [String: String]) ?? [:]
        screenPictures = (defaults.dictionary(forKey: Self.screenPicturesKey) as? [String: [String: String]]) ?? [:]
        favourites = defaults.stringArray(forKey: Self.favouritesKey) ?? []
        themeFavourites = defaults.stringArray(forKey: Self.themeFavouritesKey) ?? []
        fitShape = defaults.object(forKey: Self.fitShapeKey) as? Bool ?? true
        themeFolderOn = defaults.bool(forKey: Self.themeFolderOnKey)
        themeFolders = defaults.stringArray(forKey: Self.themeFoldersKey) ?? defaults.string(forKey: Self.themeFolderKey).map { [$0] } ?? []
        order = defaults.string(forKey: Self.orderKey).flatMap(WallpaperCycle.Order.init) ?? .name
        seed = defaults.string(forKey: Self.seedKey).flatMap(UInt64.init) ?? UInt64.random(in: 1...UInt64.max)
        scope = defaults.string(forKey: Self.scopeKey).flatMap(WallpaperCycle.Scope.init) ?? .focusedScreen
        interval = WallpaperCycle.intervals.contains(defaults.integer(forKey: Self.intervalKey)) ? defaults.integer(forKey: Self.intervalKey) : 0
    }

    /// What a press reads: the picked sources, or ~/Pictures/Wallpapers when none is left.
    var urls: [URL] { sources.isEmpty ? [WallpaperCycle.standardFolder] : sources.map { URL(filePath: $0) } }

    /// What a press on the screen with this display UUID reads: the shown workspace's own sources while each workspace
    /// can have its own and it has some, else the screen's own while each screen has its own and it has some, else the
    /// shared ones.
    func urls(for display: String?) -> [URL] {
        if let workspace = display.flatMap(ownWorkspace) { return workspaceOwn(workspace).map { URL(filePath: $0) } }
        guard folders == .perScreen, let own = display.map(ownSources), !own.isEmpty else { return urls }
        return own.map { URL(filePath: $0) }
    }

    /// The workspace the screen with this display UUID shows, when it cycles that workspace's own sources.
    func ownWorkspace(on display: String) -> String? {
        shownWorkspace(display).flatMap { cyclesOwn($0) ? $0 : nil }
    }

    /// Whether `workspace` shows its own sources: each workspace can have its own and it has some.
    func cyclesOwn(_ workspace: String) -> Bool { workspaces == .perWorkspace && !workspaceOwn(workspace).isEmpty }

    /// The folders of a list of sources, an image picked on its own as its folder, each once, in order: what the gallery
    /// browses (P90).
    nonisolated static func containingFolders(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.map { WallpaperCycle.isImage($0) ? $0.deletingLastPathComponent() : $0 }
            .map(\.standardizedFileURL).filter { seen.insert($0.path).inserted }
    }

    /// A folder by its path from home, an image by its file name.
    nonisolated static func chipName(_ path: String) -> String {
        WallpaperCycle.isImage(URL(filePath: path)) ? URL(filePath: path).lastPathComponent : AppConfigs.tilde(path, home: NSHomeDirectory())
    }

    /// The screen's own folders and images; empty when it takes the shared ones.
    func ownSources(_ display: String) -> [String] { screenSources.first(of: LiveDisplay.keys(forUUID: display)) ?? [] }

    /// The workspace's own folders and images; empty when it takes its screen's.
    func workspaceOwn(_ workspace: String) -> [String] { workspaceSources[workspace] ?? [] }

    /// The list an edit changes: the shared one, the screen's own or the workspace's own; one left with none takes the
    /// shared ones (a workspace, its screen's).
    func sources(for display: String?, workspace: String? = nil) -> [String] {
        workspace.map { workspaceOwn($0) } ?? display.map(ownSources) ?? sources
    }

    private func setSources(_ list: [String], for display: String?, workspace: String?) {
        if let workspace {
            workspaceSources[workspace] = list.isEmpty ? nil : list
            workspaceImages[workspace] = nil
        } else if let display {
            // Under the screen's identity, its UUID's entry from before identities gone.
            var own = screenSources
            own[display] = nil
            own[LiveDisplay.key(forUUID: display)] = list.isEmpty ? nil : list
            screenSources = own
        } else { sources = list }
    }

    /// Keeps the image a workspace with its own sources now shows, for the next time it is switched to.
    func shown(_ url: URL, workspace: String) {
        if workspaceImages[workspace] != url.path { workspaceImages[workspace] = url.path }
    }

    /// The screen with this display UUID shows `path` now, `replaced` before it: each is kept as the last of My folder or of
    /// a theme, whichever it is from. One from anywhere else is in neither, so it is not.
    func shown(_ path: String, replacing replaced: String?, on display: String) {
        guard !PilotFolder.readOnly else { return }
        let key = LiveDisplay.key(forUUID: display)
        var pictures = screenPictures
        for path in [replaced, path].compactMap(\.self) {
            let from = WallpaperCycle.holds(themeFolders, path) ? "mine" : Self.isThemes(path) ? "theme" : nil
            if let from { pictures[from, default: [:]][key] = path }
        }
        if pictures != screenPictures { screenPictures = pictures }
    }

    /// The last pictures the screen with this display UUID showed, My folder's and a theme's: a cycle takes the one it holds.
    func lastPictures(_ display: String) -> [String] {
        let keys = LiveDisplay.keys(forUUID: display)
        return ["mine", "theme"].compactMap { screenPictures[$0]?.first(of: keys) }
    }

    /// Marks the image at `path` a favourite, or unmarks it; true when it is one after.
    @discardableResult func toggleFavourite(_ path: String) -> Bool { Self.toggle(path, in: &favourites) }

    /// Marks the theme `id` a favourite, or unmarks it; true when it is one after.
    @discardableResult func toggleThemeFavourite(_ id: String) -> Bool {
        let on = Self.toggle(id, in: &themeFavourites)
        // Look's right-click Favourite in the settings process: this change alone, as the Carousel's Themes mode and a
        // deleted theme change the main app's list too.
        if let mainValue, let data = try? JSONEncoder().encode([id: on]) { mainValue(Self.themeFavouritesRoute, data) }
        return on
    }
    /// What a menu's Favourite or Remove from Favourites said as it opened.
    func setThemeFavourite(_ id: String, _ on: Bool) { if themeFavourites.contains(id) != on { toggleThemeFavourite(id) } }
    @ObservationIgnored var mainValue = MainApp.changeRoute
    static let themeFavouritesRoute = themeFavouritesKey
    /// The main app's: a theme favourite put on or taken off in the settings process.
    func adoptThemeFavourites(_ data: Data) throws {
        for (id, on) in try JSONDecoder().decode([String: Bool].self, from: data) where themeFavourites.contains(id) != on {
            Self.toggle(id, in: &themeFavourites)
        }
    }

    /// The settings window's: the theme favourites as the main app holds them.
    func takeThemeFavourites(_ now: [String]) { themeFavourites = now }

    /// A deleted theme leaves the favourites with it.
    func forgetThemeFavourite(_ id: String) { themeFavourites.removeAll { $0 == id } }

    @discardableResult private static func toggle(_ key: String, in list: inout [String]) -> Bool {
        if let at = list.firstIndex(of: key) { list.remove(at: at); return false }
        list.append(key)
        return true
    }

    /// Drops a workspace's last image once its file is gone, so its cycle starts again.
    func forget(workspace: String) { workspaceImages[workspace] = nil }

    /// Deleting a workspace closes its number (Sven's Q233): each one's folders and last image follow it.
    func renumber(_ r: WorkspaceRenumber) {
        workspaceSources = r.rekeyed(workspaceSources)
        workspaceImages = r.rekeyed(workspaceImages)
    }

    /// Every image of each of `lists`' sources in the cycle's order, a list several screens share listed once; read off
    /// the main thread. A theme pack's picture that is gone stands for the pack's pictures now, never for none.
    nonisolated static func imageLists(_ lists: [[URL]], order: WallpaperCycle.Order, seed: UInt64) -> [[URL]: [URL]] {
        Dictionary(Set(lists).map { list in
            let sources = WallpaperCycle.resolvingStalePictures(list.map(\.path)).map { URL(filePath: $0) }
            return (list, WallpaperCycle.ordered(WallpaperCycle.images(in: sources), order: order, seed: seed))
        }) { first, _ in first }
    }

    /// Adds picked folders and images, to the shared ones or to the screen's or workspace's own; one already there is
    /// skipped.
    func add(_ urls: [URL], display: String? = nil, workspace: String? = nil) {
        var list = sources(for: display, workspace: workspace)
        for path in urls.map(\.standardizedFileURL.path) where !list.contains(path) {
            list.append(path)
        }
        setSources(list, for: display, workspace: workspace)
    }

    func remove(_ path: String, display: String? = nil, workspace: String? = nil) {
        setSources(sources(for: display, workspace: workspace).filter { $0 != path }, for: display, workspace: workspace)
    }

    /// ~/Pictures/Wallpapers alone again; for a screen, the shared ones again; for a workspace, its screen's.
    func reset(display: String? = nil, workspace: String? = nil) {
        setSources(display == nil && workspace == nil ? [WallpaperCycle.standardFolder.path] : [], for: display, workspace: workspace)
    }

    var isStandard: Bool { sources == [WallpaperCycle.standardFolder.path] }

    /// Pack ownership changes only the shared collection. Personal folders, images and cycle controls stay intact.
    func themeSources(_ paths: [String]) { sources = paths }

    func themeState(displays: [ThemeWallpaperState.Display]) -> ThemeWallpaperState {
        func lists(_ values: [String: [String]]) -> JSONValue { .object(values.mapValues { .array($0.map(JSONValue.string)) }) }
        return ThemeWallpaperState(sources: sources, displays: displays, preferences: [
            "folders": .string(folders.rawValue), "screenSources": lists(screenSources),
            "workspaces": .string(workspaces.rawValue), "workspaceSources": lists(workspaceSources),
            "workspaceImages": .object(workspaceImages.mapValues(JSONValue.string)),
            "order": .string(order.rawValue), "seed": .string(String(seed)), "fitShape": .bool(fitShape),
            "scope": .string(scope.rawValue), "interval": .number(Double(interval))])
    }

    func shuffleAgain() { seed = UInt64.random(in: 1...UInt64.max) }

    /// Starts, restarts or stops the timer for the interval; the app calls it once at launch.
    func schedule() {
        timer?.invalidate()
        timer = nil
        guard interval > 0, !paused else { return }
        let every = TimeInterval(interval * 60)
        let timer = Timer(timeInterval: every, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        timer.tolerance = every / 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    var isScheduled: Bool { timer != nil }

    func pause() {
        paused = true
        schedule()
    }

    func resume() {
        paused = false
        schedule()
    }
}
