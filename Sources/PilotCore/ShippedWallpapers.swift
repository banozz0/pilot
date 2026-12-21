import Foundation
import Synchronization

/// The wallpapers of Pilot's shipped themes (Sven Q119, 2026-11-12): the app bundles each shipped pack palette-only,
/// and catalogue/themes/<id>/ carries the whole pack, same id, with its pictures. On Apply the catalogue copy is fetched
/// into `root/<id>`, every file held to the index's size and sha256, and kept only when it is the shipped pack with
/// wallpapers: its manifest the shipped one's but for `wallpapers`, its pictures whole images, its provenance there (it
/// loads as a factory pack). A copy fetched once is used offline after; none at all leaves the wallpaper as it is.
public struct ShippedWallpapers: Sendable {
    /// Where the fetched copies live, each in a folder named its id (ThemeSystem/wallpapers).
    public let root: String
    public let source: ExtensionCatalogue.Source
    let trash: @Sendable (URL) throws -> Void

    public init(root: String, source: ExtensionCatalogue.Source = .live, trash: @escaping @Sendable (URL) throws -> Void = FileOps.trashNow) {
        self.root = root; self.source = source; self.trash = trash
    }

    /// Whether `loaded` is a shipped pack whose pictures come from the catalogue: built in, naming no wallpaper.
    public static func wants(_ loaded: ThemePackStore.Loaded) -> Bool { wants(factory: loaded.factory, loaded.pack) }
    static func wants(factory: Bool, _ pack: ThemePack) -> Bool { factory && pack.wallpapers.isEmpty }

    /// `loaded` with the pictures of the copy fetched for it, when it wants them and that copy is its pack; else as it is.
    public func picturing(_ loaded: ThemePackStore.Loaded) -> ThemePackStore.Loaded {
        guard Self.wants(loaded), let copy = try? Self.load(loaded.pack.id, in: root), Self.matches(copy.pack, loaded.pack), !copy.images.isEmpty else { return loaded }
        return loaded.picturing(copy)
    }

    /// `picturing` for the Carousel's browse: the fetched copy's picture paths, read without decoding one.
    public func browsing(_ browsed: ThemePackStore.Browsed, shape: (URL) -> WallpaperCycle.Shape?) -> ThemePackStore.Browsed {
        guard Self.wants(factory: browsed.factory, browsed.pack),
              let copy = try? Self.store(in: root).browse(browsed.pack.id, shape: shape),
              Self.matches(copy.pack, browsed.pack), !copy.images.isEmpty else { return browsed }
        var pictured = browsed
        (pictured.images, pictured.portraits) = (copy.images, copy.portraits)
        return pictured
    }

    /// The rest of a copy's files, landing in it behind its first pictures (speed spec T34): it ends once each is in, or
    /// throws with the first that did not arrive or match, the ones that did put in.
    public typealias Behind = Task<Void, any Error>

    /// Fetches `theme`, the catalogue's copy of the shipped pack `shipped`, into `root/<id>` unless the copy there already
    /// holds its files, and returns once it holds its manifest, provenance and `first`, the pictures its plan picks
    /// (`ExtensionCatalogue.Theme.firstPictures`, one when none is asked and the copy has none); the rest land in it behind,
    /// returned to await (speed spec T34). A copy of another version is replaced whole, the older going to the Trash.
    /// Throws a Problem when a file does not arrive or match, or what arrived is not `shipped` with pictures: a new copy is
    /// not put in, and one there keeps what it held and the files that landed. One fetch per copy runs (speed spec T9): one
    /// asked while it does, its rest landing too, waits for its first files and returns no rest of its own.
    @discardableResult
    public func fetch(_ theme: ExtensionCatalogue.Theme, for shipped: ThemePackStore.Loaded, first: Set<String>) async throws -> Behind? {
        // The settings window's plan only shows them: Pilot downloads them as Apply plans the theme again there.
        if PilotFolder.mainAppOnly("a theme's wallpaper download") { throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "Pilot downloads its wallpapers when you press Apply"]) }
        let key = "\(root)/\(shipped.pack.id) \(theme.digest)"
        let (running, joined) = Self.fetching.withLock { fetching in
            if let running = fetching[key] { return (running, true) }
            let running = Task {
                do {
                    let behind = try await fetchNow(theme, for: shipped, first: first, key: key)
                    if behind == nil { Self.fetching.withLock { $0[key] = nil } }
                    return behind
                } catch {
                    Self.fetching.withLock { $0[key] = nil }
                    throw error
                }
            }
            fetching[key] = running
            return (running, false)
        }
        let behind = try await running.value
        return joined ? nil : behind
    }

    /// Whether a fetch of the copy `id` runs, its rest landing included.
    public func landing(_ id: String) -> Bool {
        let prefix = "\(root)/\(id) "
        return Self.fetching.withLock { $0.keys.contains { $0.hasPrefix(prefix) } }
    }

    /// The fetches running, by copy and digest, each until its rest is in.
    private static let fetching = Mutex<[String: Task<Behind?, any Error>]>([:])

    private func fetchNow(_ theme: ExtensionCatalogue.Theme, for shipped: ThemePackStore.Loaded, first: Set<String>, key: String) async throws -> Behind? {
        let id = shipped.pack.id
        guard theme.id == id, Self.wants(shipped) else { throw ExtensionCatalogue.Problem.notATheme("it is not a shipped pack that takes pictures") }
        let target = URL(filePath: root, directoryHint: .isDirectory).appending(path: id, directoryHint: .isDirectory)
        guard let held = Self.held(target, of: theme) else { try await fetchWhole(theme.files, of: theme, for: shipped, into: target); return nil }
        let missing = theme.files.filter { !held.contains($0.path) }
        guard !missing.isEmpty else { return nil }
        func isPicture(_ path: String) -> Bool { WallpaperCycle.isImage(URL(filePath: path)) }
        var now = first.union(Self.loading)
        if !held.contains(where: isPicture), !missing.contains(where: { now.contains($0.path) && isPicture($0.path) }),
           let picture = missing.first(where: { isPicture($0.path) }) { now.insert(picture.path) }
        let ahead = missing.filter { now.contains($0.path) }, later = missing.filter { !now.contains($0.path) }
        if held.isEmpty {
            // A new copy comes in whole once it loads as the shipped pack with pictures.
            try await fetchWhole(ahead, of: theme, for: shipped, into: target)
        } else {
            // A part copy, left by a failed or cut-short fetch, takes the files it lacks.
            if !ahead.isEmpty { try await land(ahead, of: theme, in: target) }
            try Self.check(in: root, as: shipped)
        }
        guard !later.isEmpty else { return nil }
        return Task {
            defer { Self.fetching.withLock { $0[key] = nil } }
            try await land(later, of: theme, in: target)
        }
    }

    /// The copies here that `index` has changed since they were fetched (Sven Q777, 2026-12-21: a copy was fetched again only
    /// at its Apply, so the Carousel's Themes view showed Dracula's dropped pictures): a file the index does not list at that
    /// size. Read by name and size, no picture hashed. A part copy, every file one the index lists, takes its rest at Apply.
    /// `keep`: copies left as they are, as their pictures may be on a screen.
    public func stale(in index: ExtensionCatalogue.Index, keep: Set<String>) -> [ExtensionCatalogue.Theme] {
        index.themes.filter { theme in
            guard !keep.contains(theme.id), ThemePack.validID(theme.id) else { return false }
            let sizes = Dictionary(theme.files.map { ($0.path, $0.size) }, uniquingKeysWith: { one, _ in one })
            let copy = URL(filePath: root, directoryHint: .isDirectory).appending(path: theme.id, directoryHint: .isDirectory)
            return ExtensionCheck.listing(copy).contains { sizes[$0.path] != $0.size }
        }
    }

    /// Each of `themes` fetched again whole, one at a time, for its shipped pack (`shipped`, nil for one that is not); the ids
    /// that are the catalogue's now. A fetch that fails leaves its copy as it was.
    public func refresh(_ themes: [ExtensionCatalogue.Theme], shipped: (String) -> ThemePackStore.Loaded?) async -> [String] {
        var done: [String] = []
        for theme in themes {
            guard let loaded = shipped(theme.id), Self.wants(loaded) else { continue }
            do {
                try await fetch(theme, for: loaded, first: [])?.value
                done.append(theme.id)
            } catch { continue }
        }
        return done
    }

    /// The files a copy needs to load, put in after its pictures.
    private static let loading: Set<String> = ["manifest.json", "PROVENANCE.md"]

    /// `files` fetched into a stage beside the copies, each checked as it lands, then moved into `target` once all are in,
    /// the manifest and provenance last; a failed fetch moves in what landed before it, each at its listed size.
    private func land(_ files: [ExtensionCatalogue.File], of theme: ExtensionCatalogue.Theme, in target: URL) async throws {
        let fm = FileManager.default
        let (stage, temp) = try self.stage(theme.id)
        defer { try? fm.removeItem(at: stage) }
        func putIn() throws {
            for file in files.filter({ !Self.loading.contains($0.path) }) + files.filter({ Self.loading.contains($0.path) }) {
                let from = temp.appending(path: file.path), to = target.appending(path: file.path)
                guard (try? from.resourceValues(forKeys: [.fileSizeKey]))?.fileSize == file.size else { continue }
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: from, to: to)
            }
        }
        do { try await download(files, of: theme, into: temp) } catch {
            try? putIn()
            throw error
        }
        try putIn()
    }

    /// The paths of `target` that are `theme`'s files at their listed size and sha256, each read once: none when there is
    /// no copy, nil when it holds anything else (another version's copy, replaced whole).
    static func held(_ target: URL, of theme: ExtensionCatalogue.Theme) -> Set<String>? {
        guard FileManager.default.fileExists(atPath: target.path) else { return [] }
        let listed = Dictionary(theme.files.map { ($0.path, $0) }, uniquingKeysWith: { one, _ in one })
        var held = Set<String>()
        for found in ExtensionCheck.listing(target) {
            guard let file = listed[found.path], found.size == file.size, let data = ExtensionCatalogue.Source.seed(found.url, most: file.size),
                  ExtensionCatalogue.sha256(data) == file.sha256 else { return nil }
            held.insert(found.path)
        }
        return held
    }

    /// `images`, a collection a theme apply listed, with each copy here it lists a part of listing every picture that copy
    /// holds now, by name: its rest landed behind its first pictures since (speed spec T34). A copy whose fetch still runs,
    /// and anything not in a copy here, stay as listed.
    public func completing(_ images: [String]) -> [String] {
        let base = root + "/"   // as a load lists the copy's pictures: under the root as given
        var whole: [String: [String]] = [:]
        for id in Set(images.compactMap { $0.hasPrefix(base) ? $0.dropFirst(base.count).split(separator: "/").first.map(String.init) : nil }) {
            let listed = images.filter { $0.hasPrefix(base + id + "/") }
            guard !landing(id) else { continue }
            // The listing hands back a root under /var as /private/var: each path again under the root as given, both sides
            // resolved alike (ThemePackStore.load's rule).
            let folder = base + id + "/", real = URL(filePath: folder).resolvingSymlinksInPath().path + "/"
            let now = WallpaperCycle.pictures(of: URL(filePath: folder, directoryHint: .isDirectory)).map { path in
                let resolved = URL(filePath: path).resolvingSymlinksInPath().path
                return resolved.hasPrefix(real) ? folder + resolved.dropFirst(real.count) : path
            }
            if listed.count < now.count, Set(listed).isSubset(of: now) { whole[id] = now }
        }
        guard !whole.isEmpty else { return images }
        var completed: [String] = [], done = Set<String>()
        for path in images {
            let id = whole.keys.first { path.hasPrefix(base + $0 + "/") }
            if let id { if done.insert(id).inserted { completed += whole[id] ?? [] } } else { completed.append(path) }
        }
        return completed
    }

    /// Why the copy in `folder` is not `shipped` with pictures, thrown; nothing when it is.
    static func check(in folder: String, as shipped: ThemePackStore.Loaded) throws {
        let arrived = try ThemeInstaller.check(load(shipped.pack.id, in: folder))
        guard matches(arrived.pack, shipped.pack) else { throw ExtensionCatalogue.Problem.notATheme("its manifest is not Pilot's own \(shipped.pack.id) but for its wallpapers") }
        guard !arrived.images.isEmpty else { throw ExtensionCatalogue.Problem.notATheme("it has no wallpapers") }
    }

    /// A new stage beside the copies, and the folder in it the files land in.
    private func stage(_ id: String) throws -> (stage: URL, temp: URL) {
        let stage = URL(filePath: root, directoryHint: .isDirectory).appending(path: ".pilot-fetch-\(UUID().uuidString)", directoryHint: .isDirectory)
        let temp = stage.appending(path: id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        return (stage, temp)
    }

    private func download(_ files: [ExtensionCatalogue.File], of theme: ExtensionCatalogue.Theme, into temp: URL) async throws {
        try await source.download(files, from: "themes/\(theme.id)", limit: ExtensionCatalogue.themeFileLimit, into: temp, mode: { _ in 0o644 }, progress: { _, _ in })
    }

    /// `files` into a stage, checked as `shipped` with pictures, then swapped in for the copy there, an older one to the Trash.
    private func fetchWhole(_ files: [ExtensionCatalogue.File], of theme: ExtensionCatalogue.Theme, for shipped: ThemePackStore.Loaded, into target: URL) async throws {
        let fm = FileManager.default, id = shipped.pack.id
        let (stage, temp) = try self.stage(id)
        defer { try? fm.removeItem(at: stage) }
        try await download(files, of: theme, into: temp)
        try Self.check(in: stage.path, as: shipped)
        try Task.checkCancellation()
        let aside = stage.appending(path: "old", directoryHint: .isDirectory)
        if fm.fileExists(atPath: target.path) { try fm.moveItem(at: target, to: aside) }
        do { try fm.moveItem(at: temp, to: target) } catch {
            if fm.fileExists(atPath: aside.path) { try? fm.moveItem(at: aside, to: target) }
            throw error
        }
        // An older copy may hold the picture on a screen now: to the Trash, recoverable, never deleted; when the Trash
        // refuses, it stays beside the copies as a hidden folder rather than going with the stage.
        if fm.fileExists(atPath: aside.path) {
            do { try trash(aside) } catch {
                try? fm.moveItem(at: aside, to: URL(filePath: root, directoryHint: .isDirectory).appending(path: ".pilot-replaced-\(id)-\(UUID().uuidString)", directoryHint: .isDirectory))
            }
        }
    }

    /// The pack `id` in `folder` loaded as a shipped one, its provenance required; no user root, so a shipped id loads.
    static func load(_ id: String, in folder: String) throws -> ThemePackStore.Loaded { try store(in: folder).load(id) }

    /// The fetched copies in `folder` as factory packs, with no user roots.
    static func store(in folder: String) -> ThemePackStore {
        let none = folder + "/.none"
        return ThemePackStore(root: none, writableRoot: none, factoryRoot: folder)
    }

    /// Whether `copy` is `shipped` but for its wallpapers (check.py's rule for a catalogue pack with a shipped id).
    public static func matches(_ copy: ThemePack, _ shipped: ThemePack) -> Bool {
        var same = copy
        same.wallpapers = shipped.wallpapers
        return same == shipped
    }
}
