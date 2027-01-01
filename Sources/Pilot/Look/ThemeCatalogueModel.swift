import AppKit
import Foundation
import Observation
import PilotCore

/// Themes › Catalogue's state (public-repo-catalogue T22, Sven's variant C): the catalogue's theme packs from the index the
/// Extensions page keeps (ExtensionCatalogueModel, read ten minutes), where each stands in your themes, each tile's card
/// picture, and its Get, Update, Apply and Remove while they run. `pilot theme catalogue|get` read and install through it
/// too, so the command proves what the tab does. A pack is data: Get applies nothing; the theme in use is never updated
/// or removed (apply another or Restore default first), as `theme delete` refuses it.
@MainActor @Observable
final class ThemeCatalogueModel {
    static let shared = ThemeCatalogueModel()

    /// Where a catalogue theme stands: not in your themes, there as the catalogue has it, there with other files (an
    /// older copy or one you edited), or one of the themes Pilot ships, which is never installed or removed.
    enum Standing: Equatable {
        case get, installed, update, builtIn

        /// The command's word.
        var word: String {
            switch self {
            case .get: "install"
            case .installed: "installed"
            case .update: "update"
            case .builtIn: "built-in"
            }
        }

        /// The command's button: Extensions' words ("Install", "Installed", "Update"); "Built in" for a shipped one.
        var label: String {
            switch self {
            case .get: ExtensionCatalogue.Standing.install.label
            case .installed: ExtensionCatalogue.Standing.installed.label
            case .update: ExtensionCatalogue.Standing.update.label
            case .builtIn: "Built in"
            }
        }
    }

    /// The digest of each catalogue theme's pack in your themes, by id.
    private(set) var installed: [String: String] = [:]
    /// The catalogue themes Pilot ships, and those of them the app holds palette-only (Apply fetches their wallpapers).
    private(set) var builtIn: Set<String> = []
    private(set) var pictured: Set<String> = []
    /// The theme applied now, nil for none.
    private(set) var applied: String?
    /// The tiles working now, each with what it says ("Getting 2 of 5…"), and why a tile's last press failed.
    private(set) var busy: [String: String] = [:]
    private(set) var failures: [String: String] = [:]

    /// What `id`'s tile says while it works. In the window's own process a Get runs in the main app, so its words are the
    /// main app's ("Getting 2 of 5…"), from the progress feed the window follows (speed spec T12). The feed is read only
    /// while a tile works, so while none does no change of the main app's redraws the gallery.
    func working(_ id: String) -> String? {
        guard let mine = busy[id] else { return nil }
        return PilotFolder.readOnly ? WatchFeeds.progress(id) ?? mine : mine
    }
    @ObservationIgnored let catalogue: ExtensionCatalogueModel
    /// Each tile's card, by theme id: its own, observed by its tile alone (`card(_:)`).
    @ObservationIgnored private var cards: [String: Card] = [:]
    /// Counts the tab's closes, so a picture that lands after one is dropped.
    @ObservationIgnored private var generation = 0

    init(catalogue: ExtensionCatalogueModel = .shared) { self.catalogue = catalogue }

    /// One tile's card picture, made small as it shows and let go when the tab closes. Its own object, read by its tile's
    /// picture alone, so a picture that lands redraws that picture and nothing else: not the gallery, not a desk (speed
    /// spec T11).
    @MainActor @Observable
    final class Card {
        fileprivate(set) var image: NSImage?
    }

    /// The tile `id`'s card, made the first time it is asked for.
    func card(_ id: String) -> Card {
        if let card = cards[id] { return card }
        let card = Card()
        cards[id] = card
        return card
    }

    var load: ExtensionCatalogueModel.Load { catalogue.load }
    /// When the index shown was read, while Pilot can't read it again (ExtensionCatalogueModel.readAt).
    var readAt: Date? { catalogue.readAt }
    var themes: [ExtensionCatalogue.Theme] { catalogue.index?.themes ?? [] }

    /// The tab or the command looked: the index (kept or read again on `refresh`), then where each theme stands. The
    /// Extensions folder is left unread: no extension stands on a theme's tile (speed spec T9).
    func open(refresh: Bool = false) async {
        await catalogue.readIndex(refresh: refresh, orLast: true)
        await readInstalled()
    }

    /// Where each catalogue theme stands in your themes now, read off the main thread: a pack is hashed again only once a
    /// file in it changed, and Pilot's own are loaded once, as they never change while it runs (speed spec T10).
    func readInstalled() async {
        guard let owner = try? ThemeCoordinator.production() else { return }
        let installer = Self.installer(owner), store = owner.store, ids = themes.map(\.id), had = (builtIn: builtIn, pictured: pictured)
        // Off the main thread, which runs the key tap: a pack's files are hashed, and a pack's load decodes its pictures.
        (installed, builtIn, pictured) = await Task.detached {
            let builtIn = Set(ids.filter(installer.isBuiltIn))
            let pictured = builtIn == had.builtIn ? had.pictured : builtIn.filter { id in (try? store.load(id)).map(ShippedWallpapers.wants) == true }
            return (installer.installed(ids, known: Self.digests), builtIn, pictured)
        }.value
        applied = try? owner.appliedTheme().id
    }

    /// Each installed pack's digest as last hashed, for the tab and the command alike.
    nonisolated private static let digests = ThemeInstaller.Digests()

    /// A built-in theme you removed (Look.hiddenThemes) stands as one to get: Get brings it back.
    func standing(of theme: ExtensionCatalogue.Theme) -> Standing {
        if builtIn.contains(theme.id) { return Look.shared.hiddenThemes.contains(theme.id) ? .get : .builtIn }
        return switch ExtensionCatalogue.standing(of: theme, installed: installed) {
        case .install: .get
        case .installed: .installed
        case .update: .update
        }
    }

    /// Whether `id` is the theme in use: what Remove and Update refuse (ThemeCoordinator.inUse's rule).
    func inUse(_ id: String) -> Bool { ThemeCoordinator.inUse(id, applied: applied) }

    /// Brings back the built-in theme `id` you removed; false when it is not one.
    func restore(_ id: String) async -> Bool {
        guard builtIn.contains(id), let owner = try? ThemeCoordinator.production(), owner.restore(id) else { return false }
        // Only Look's list changed: standing(of:) reads it, so nothing is hashed again.
        looklog.notice("theme catalogue: \(id, privacy: .public) back")
        failures[id] = nil
        return true
    }

    /// Why Get or Update of `theme` can't start, before anything is asked or fetched; nil when it can.
    func refusal(_ theme: ExtensionCatalogue.Theme) -> String? {
        guard let owner = try? ThemeCoordinator.production() else { return "Pilot could not open its themes." }
        // Its files are the applied theme's (wallpapers on the desktop now): replaced only once another is applied. A
        // ledger that does not read counts as applied, so nothing in use is replaced.
        let now: String?
        do { now = try owner.appliedTheme().id } catch { now = theme.id }
        if installed[theme.id] != nil, now == theme.id {
            return "\(theme.id) is the theme you are using now. Apply another theme or restore first, then update it."
        }
        // An id Pilot's own themes or another pack root hold is refused first, so nothing starts bound to fail.
        do { try Self.installer(owner).refuseTaken(theme.id) } catch {
            return ExtensionCatalogue.Problem.reason(error) + (builtIn.contains(theme.id) ? " Apply it to download its wallpapers." : "")
        }
        return nil
    }

    /// Installs `theme`, or replaces your pack with its id when `expecting` (its digest) still holds, its tile saying how
    /// far it got; throws the reason, which stays on the tile.
    @discardableResult
    func install(_ theme: ExtensionCatalogue.Theme, expecting: String?) async throws -> ThemePackStore.Loaded {
        let id = theme.id, verb = expecting == nil ? "Getting" : "Updating"
        guard busy[id] == nil else { throw ExtensionCatalogue.Problem.failed("\(id) is already \(busy[id] ?? "busy")") }
        let installer = Self.installer(try ThemeCoordinator.production())
        failures[id] = nil
        busy[id] = "\(verb)…"
        defer { busy[id] = nil }
        await take(id)
        // The speed bench's line (speed spec T1): installed and answered, from here.
        let began = ContinuousClock.now
        func ms() -> Int { Int(((ContinuousClock.now - began) / .milliseconds(1)).rounded()) }
        let stage = Self.stage(theme)
        do {
            // The files a rest on Get fetched, and the card picture the tile fetched, stand in for their downloads when
            // each hashes as the index lists it.
            var seeded = Dictionary(uniqueKeysWithValues: theme.files.map { ($0.path, stage.appending(path: $0.path)) })
            if let card = Self.cardKept(theme) { seeded[card.path] = card.url }
            // Off the main thread, which runs the key tap: the files are hashed and written there.
            let loaded = try await Task.detached {
                // The rest's stage goes once the install is done, taken or not.
                defer { try? FileManager.default.removeItem(at: stage) }
                return try await installer.install(theme, expecting: expecting, seeded: seeded) { done, all in
                    Task { @MainActor in if self.busy[id] != nil { self.busy[id] = "\(verb) \(done) of \(all)…" } }
                }
            }.value
            looklog.notice("theme catalogue: \(id, privacy: .public) \(expecting == nil ? "installed" : "updated", privacy: .public)")
            let installedAt = ms()
            await readInstalled()
            looklog.notice("theme get: \(id, privacy: .public) installed \(installedAt) ms, answered \(ms()) ms")
            return loaded
        } catch {
            await readInstalled()
            failed(id, ExtensionCatalogue.Problem.reason(error))
            throw error
        }
    }

    /// A tile's Get or Update: no Allow from Pilot's own window, as Extensions' Get; the HUD line it ended on.
    func get(_ theme: ExtensionCatalogue.Theme) async -> String {
        if PilotFolder.readOnly { return await getInMainApp(theme) }
        if await restore(theme.id) { return "\(theme.title) is back in your themes. Your look has not changed." }
        let had = installed[theme.id]
        if let why = refusal(theme) { return failed(theme.id, why) }
        do {
            let loaded = try await install(theme, expecting: had)
            return "\(loaded.pack.title) \(had == nil ? "is in your themes" : "updated"). Your look has not changed."
        } catch {
            return "\(theme.title) was not \(had == nil ? "installed" : "updated"): \(ExtensionCatalogue.Problem.reason(error))"
        }
    }

    /// The settings process's Get or Update: the main app fetches and installs it (`theme get`, the tile's press its
    /// Allow), or brings back one of Pilot's own; the tiles read the themes again after.
    private func getInMainApp(_ theme: ExtensionCatalogue.Theme) async -> String {
        let id = theme.id, had = installed[id]
        guard busy[id] == nil else { return "\(id) is already \(busy[id] ?? "busy")" }
        failures[id] = nil
        busy[id] = had == nil ? "Getting…" : "Updating…"
        // A rest's stage goes once the main app answered: its install removes it, but an Allow refused runs none.
        defer { busy[id] = nil; Self.drop(Self.stage(theme)) }
        await take(id)
        do {
            let answer = try await MainApp.press("theme", ["get", id]).fields
            await readInstalled()
            if answer["restored"] == .bool(true) { return "\(theme.title) is back in your themes. Your look has not changed." }
            return "\(answer["title"]?.string ?? theme.title) \(had == nil ? "is in your themes" : "updated"). Your look has not changed."
        } catch {
            await readInstalled()
            return failed(id, error.localizedDescription)
        }
    }

    /// A tile's Apply: Look's one press (plan and apply, what changed shown after, Restore undoes it); the HUD line, none when a newer pick passed it over.
    func apply(_ id: String) async -> String? {
        let look = Look.shared
        look.themePresses += 1
        busy[id] = "Applying…"
        failures[id] = nil
        defer { look.themePresses -= 1; busy[id] = nil }
        do {
            let result = try await ThemeCoordinator.production().press(id)
            look.endTrial()
            await readInstalled()
            return themeOutcomeText(result, steps: true)
        } catch where ThemeCoordinator.isPassedOver(error) { return nil
        } catch { return failed(id, String(describing: error)) }
    }

    /// A tile's Remove through `theme delete`'s rules: a downloaded pack leaves your themes, one of Pilot's own is hidden
    /// (never the theme in use, one whose wallpaper is on screen, or the last one); the HUD line.
    func remove(_ theme: ExtensionCatalogue.Theme) async -> String {
        guard installed[theme.id] != nil || builtIn.contains(theme.id) else { return "\(theme.title) is not in your themes." }
        failures[theme.id] = nil
        do {
            // A built-in one is only hidden: nothing on disk changed, so nothing is hashed again.
            if try await !ThemeCoordinator.production().delete(theme.id) { await readInstalled() }
            looklog.notice("theme catalogue: \(theme.id, privacy: .public) removed")
            return "\(theme.title) removed from your themes. Get brings it back."
        } catch { return failed(theme.id, String(describing: error)) }
    }

    /// `why` kept on `id`'s tile until its next press, and logged once; `why` back for the HUD.
    @discardableResult
    private func failed(_ id: String, _ why: String) -> String {
        failures[id] = why
        looklog.notice("theme catalogue: \(id, privacy: .public) failed: \(why, privacy: .public)")
        return why
    }

    // MARK: Card pictures

    typealias CardLoader = @concurrent @Sendable (_ theme: ExtensionCatalogue.Theme, _ file: ExtensionCatalogue.File, _ own: URL?) async -> NSImage?

    /// `theme`'s card picture on its tile, made off the main thread (`load`: `loadCard`, a test's own). Asked while its
    /// tile shows, the work stops when the tile leaves or the tab closes, and a picture that lands after a close is
    /// dropped (speed spec T11).
    func picture(for theme: ExtensionCatalogue.Theme, load: CardLoader = ThemeCatalogueModel.loadCard) async {
        let card = card(theme.id), started = generation
        guard card.image == nil, let file = theme.picture else { return }
        let own = (try? ThemeCoordinator.production()).flatMap { Self.installer($0).folder(theme.id)?.appending(path: file.path) }
        let made = await load(theme, file, own)
        guard started == generation, !Task.isCancelled, let made else { return }
        card.image = made
    }

    /// The tab closed: its pictures go, and any still coming is dropped; the files stay cached. A rest on Get ends.
    func close() {
        generation += 1
        for card in cards.values { card.image = nil }
        leave()
    }

    // MARK: A rest on Get

    /// How long the pointer rests on a Get before its files are fetched: a pass over the button fetches nothing.
    static let restDelay = Duration.milliseconds(300)

    typealias RestFetch = @concurrent @Sendable (_ theme: ExtensionCatalogue.Theme, _ stage: URL) async -> Void

    /// The Get the pointer rests on; one at a time.
    @MainActor private final class Rest {
        let id: String, stage: URL
        var task: Task<Void, Never>?
        /// Past its wait: the files are coming, so a click waits for them rather than fetching them again.
        var fetching = false
        init(_ id: String, _ stage: URL) { self.id = id; self.stage = stage }
    }
    @ObservationIgnored private var rest: Rest?

    /// The pointer rested on `theme`'s Get (`on`), or left it. After `delay` its files but the card come into a stage in
    /// Pilot's cache (`fetch`: `fetchRest`, a test's own), so a click finds them there and its install seeds from them,
    /// each checked again as it lands. A leave before the delay fetches nothing; one after stops the fetch and drops the
    /// stage. Only a Get that would fetch: not one of Pilot's own to bring back, a tile at work, or a Get refused before it
    /// starts, which is asked once the wait is over, so a pass over the button reads nothing (speed spec T13).
    func rest(on theme: ExtensionCatalogue.Theme, _ on: Bool, after delay: Duration = restDelay, fetch: @escaping RestFetch = ThemeCatalogueModel.fetchRest) {
        if on, rest?.id == theme.id { return }
        leave()
        // One of Pilot's own you removed is refused too: Get brings it back, nothing fetched.
        guard on, standing(of: theme) == .get, busy[theme.id] == nil else { return }
        let rest = Rest(theme.id, Self.stage(theme))
        self.rest = rest
        rest.task = Task {
            // A leave as the wait ended, on a busy main thread, still fetches nothing.
            guard (try? await Task.sleep(for: delay)) != nil, !Task.isCancelled, refusal(theme) == nil else { return }
            rest.fetching = true
            await fetch(theme, rest.stage)
        }
    }

    /// The rest let go without a click: its fetch stopped, and its stage removed once the fetch has ended.
    private func leave() {
        guard let rest else { return }
        self.rest = nil
        rest.task?.cancel()
        Task { await rest.task?.value; Self.drop(rest.stage) }
    }

    /// Removes a rest's stage off the main thread.
    nonisolated static func drop(_ stage: URL) { Task.detached { try? FileManager.default.removeItem(at: stage) } }

    /// A Get pressed on `id`: files a rest has coming are waited for, so none is fetched twice and none is read half
    /// written; a rest still in its wait is let go. The stage stays for the install, which removes it.
    func take(_ id: String) async {
        guard let rest, rest.id == id else { return }
        self.rest = nil
        if rest.fetching { await rest.task?.value } else { rest.task?.cancel() }
    }

    /// `theme`'s files fetched into `stage` from the catalogue, but a card the tile already keeps (`cached`). A failure
    /// leaves the files that landed, each checked, and the click fetches the rest.
    @concurrent nonisolated static func fetchRest(_ theme: ExtensionCatalogue.Theme, _ stage: URL) async {
        let card = cardKept(theme)?.path
        try? await CatalogueSource.live.files(theme.files.filter { $0.path != card }, of: theme, into: stage)
    }

    /// `theme`'s card picture as its tile keeps it, when it does.
    nonisolated static func cardKept(_ theme: ExtensionCatalogue.Theme) -> (path: String, url: URL)? {
        guard let card = theme.picture else { return nil }
        let url = cached(theme, card).appending(path: card.path)
        return FileManager.default.fileExists(atPath: url.path) ? (card.path, url) : nil
    }

    /// The folder a rest fetches `theme`'s files into, apart from its card's, by the pack's digest.
    nonisolated static func stage(_ theme: ExtensionCatalogue.Theme) -> URL {
        cache.appending(path: theme.id).appending(path: "rest-\(theme.digest.prefix(12))", directoryHint: .isDirectory)
    }

    /// A card picture made small: your copy's file when it is installed, else the card fetched before, else fetched now
    /// from the catalogue (its sha256 checked) into Pilot's cache. Kept small on disk as the Carousel keeps its own
    /// (CarouselThumbnails, by the file's path, size and date), so a revisit decodes no wallpaper (speed spec T11). Nil
    /// leaves the desk on the palette alone.
    @concurrent nonisolated static func loadCard(_ theme: ExtensionCatalogue.Theme, _ file: ExtensionCatalogue.File, _ own: URL?) async -> NSImage? {
        let fm = FileManager.default, cached = cached(theme, file)
        var url = own.flatMap { fm.fileExists(atPath: $0.path) ? $0 : nil } ?? cardKept(theme)?.url
        if url == nil { url = try? await CatalogueSource.live.picture(of: theme, into: cached) }
        guard let url, !Task.isCancelled, let made = await CarouselThumbnails.image(url.path, pixels: 480) else { return nil }
        if !made.kept { SpeedCounts.add("pictures decoded") }
        return NSImage(cgImage: made.image, size: NSSize(width: made.image.width, height: made.image.height))
    }

    /// Where fetched card pictures are kept: Pilot's cache, a test run's own folder.
    nonisolated private static let cache = PilotFolder.caches.appending(path: "ThemeCatalogue", directoryHint: .isDirectory)

    /// The folder `file`, `theme`'s card picture, is fetched into, by its sha256.
    nonisolated static func cached(_ theme: ExtensionCatalogue.Theme, _ file: ExtensionCatalogue.File) -> URL {
        cache.appending(path: theme.id).appending(path: String(file.sha256.prefix(16)), directoryHint: .isDirectory)
    }

    /// The installer for your themes, reading the catalogue where the Extensions page does.
    static func installer(_ owner: ThemeCoordinator) -> ThemeInstaller { ThemeInstaller(store: owner.store, source: CatalogueSource.live) }
}
