import Foundation
import Observation
import PilotCore

/// The extension catalogue's state (2026-10-10), shared by the Extensions page's one list (Q601) and the menu's Extension
/// catalogue: the index, read from GitHub only when one of them opens or Refresh is pressed and kept ten minutes; which
/// extensions are installed at which version, read from the Extensions folder each time; and each entry's install,
/// update or remove while it runs, with why it failed. One read serves both of Pilot's processes (speed spec T9): the main
/// app keeps each read's bytes in its caches, and the window shows that copy, asking the main app to read again once it
/// is ten minutes old. The window's copy is only shown: a Get or Update is the main app's, checked against its own read.
@MainActor @Observable
final class ExtensionCatalogueModel {
    static let shared: ExtensionCatalogueModel = {
        let model = ExtensionCatalogueModel(installer: ExtensionInstaller(source: CatalogueSource.live), kept: { keptIndex() },
                                            asksMain: PilotFolder.readOnly ? askMain : nil)
        model.onFetched = ThemeCoordinator.refreshShippedCopies
        return model
    }()

    /// Where the index stands: not asked yet, being read, read, or why it could not be.
    enum Load: Equatable { case idle, loading, loaded, failed(String) }

    private(set) var load: Load = .idle
    private(set) var index: ExtensionCatalogue.Index?
    private(set) var installed: [String: ExtensionCatalogue.Installed] = [:]
    /// The entries installing, updating or being removed now, each with what the page says ("Installing 2 of 3…").
    private(set) var busy: [String: String] = [:]
    /// Why an entry's last install, update or remove failed, shown on its card until the next try.
    private(set) var failures: [String: String] = [:]
    /// When the index shown was read, once the main app could not read it again: the window's last copy, shown only where
    /// that time is said (`readIndex`'s `orLast`).
    private(set) var readAt: Date?

    @ObservationIgnored let installer: ExtensionInstaller
    @ObservationIgnored private var kept = ExtensionCatalogue.Kept()
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private let now: () -> Date
    /// Where the main app keeps the index's bytes for the window, nil for none.
    @ObservationIgnored private let keptFile: (@Sendable () -> URL)?
    /// The window's: has the main app read the index (again on `refresh`), throwing its reason when it could not; nil in
    /// the main app, which reads it itself.
    @ObservationIgnored private let asksMain: (@MainActor (_ refresh: Bool) async throws -> Void)?
    /// Told each index the main app has read from the catalogue itself (the shipped themes' copies it changed fetch again).
    @ObservationIgnored var onFetched: (@MainActor (ExtensionCatalogue.Index) -> Void)?

    init(installer: ExtensionInstaller = ExtensionInstaller(), now: @escaping () -> Date = { .now }, kept file: (@Sendable () -> URL)? = nil,
         asksMain: (@MainActor (_ refresh: Bool) async throws -> Void)? = nil) {
        self.installer = installer; self.now = now; keptFile = file; self.asksMain = asksMain
    }

    /// The catalogue looked at: the index read unless one read in the last ten minutes is kept, and the installed
    /// versions read again either way. A read already running is waited for, not started twice.
    func open() async {
        await readInstalled()
        await readIndex()
    }

    /// Whether the catalogue lists `id`, its index read as `open` reads it (kept ten minutes) but the installed versions
    /// left alone; nil when the index cannot be read.
    func lists(_ id: String) async -> Bool? {
        await readIndex()
        guard load == .loaded, let index else { return nil }
        return index.entry(id) != nil
    }

    /// Refresh: the index read again whatever is kept.
    func refresh() async {
        await readInstalled()
        await readIndex(refresh: true)
    }

    /// The index alone, kept ten minutes or read again on `refresh`; the Extensions folder left unread, as a theme's look
    /// needs none of it. `orLast`: in the window, the main app's last copy when it can't read again, `readAt` its time.
    func readIndex(refresh: Bool = false, orLast: Bool = false) async {
        if !refresh, let fresh = kept.fresh(at: now()) {
            index = fresh
            load = .loaded
            return
        }
        await read(refresh: refresh, orLast: orLast)
    }

    private func read(refresh: Bool, orLast: Bool = false) async {
        if let reading { return await reading.value }
        load = .loading
        let task = Task { @MainActor in
            do {
                let index: ExtensionCatalogue.Index, at: Date
                if asksMain == nil { at = now(); index = try await fetched(at: at); onFetched?(index) } else { (index, at) = try await fromMain(refresh: refresh, orLast: orLast) }
                for skipped in index.skipped {
                    dlog.error("catalogue: \(skipped.id, privacy: .public) skipped: \(skipped.reason, privacy: .public)")
                }
                kept.keep(index, at: at)
                self.index = index
                readAt = kept.fresh(at: now()) == nil ? at : nil
                load = .loaded
                dlog.notice("catalogue: read \(index.entries.count) extensions")
            } catch {
                let why = ExtensionCatalogue.Problem.reason(error)
                dlog.error("catalogue: not read: \(why, privacy: .public)")
                load = .failed(why)
            }
        }
        reading = task
        await task.value
        reading = nil
    }

    /// Where the main app keeps the index's bytes for the window: Pilot's caches, one file per source (the catalogue folder
    /// a debug build reads, else GitHub's branch), so a copy read from another source is never shown.
    nonisolated static func keptIndex() -> URL {
        let source = Data("\(ExtensionCatalogue.branch)\n\(CatalogueSource.folder)".utf8)
        return PilotFolder.caches.appending(path: "catalogue-index-\(ExtensionCatalogue.sha256(source).prefix(12)).json")
    }

    /// The window's ask: `ext catalogue [--refresh]` in the main app; its reason, without the command's hint, when it could
    /// not read.
    private static func askMain(refresh: Bool) async throws {
        // The hint is `readCatalogue`'s wording (Verbs+ExtensionCatalogue.swift); were it to change, the reason shows whole.
        do { try await MainApp.press("ext", ["catalogue"] + (refresh ? ["--refresh"] : []), quiet: true) }
        catch { throw ExtensionCatalogue.Problem.failed(error.message.components(separatedBy: " Try again:")[0]) }
    }

    /// The main app's read, `at` now: the index from the catalogue, its bytes kept for the window, dated `at`.
    private func fetched(at: Date) async throws -> ExtensionCatalogue.Index {
        let source = installer.source, file = keptFile?()
        return try await Task.detached {
            let data = try await source.fetch(ExtensionCatalogue.indexPath, ExtensionCatalogue.indexLimit)
            let index = try ExtensionCatalogue.index(data)
            if let file {
                let fm = FileManager.default
                try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                if (try? data.write(to: file, options: .atomic)) != nil { try? fm.setAttributes([.modificationDate: at], ofItemAtPath: file.path) }
            }
            return index
        }.value
    }

    /// The window's read: the main app's kept copy while it is fresh, else the main app reads first; with `orLast`, a copy
    /// it could not read again. Its time is the main app's read.
    private func fromMain(refresh: Bool, orLast: Bool) async throws -> (ExtensionCatalogue.Index, Date) {
        guard let file = keptFile?(), let asksMain else { throw ExtensionCatalogue.Problem.unreachable("no copy of the main app's") }
        if !refresh, let kept = await Self.copy(file, freshAt: now()) { return kept }
        do { try await asksMain(refresh) } catch {
            if orLast, let kept = await Self.copy(file) { return kept }
            throw error
        }
        guard let kept = await Self.copy(file) else { throw ExtensionCatalogue.Problem.unreachable("Pilot kept no copy of it") }
        return kept
    }

    /// The main app's copy in `file` and its time, read off the main thread; nil when there is none, it does not read, or
    /// it is ten minutes old at `freshAt`.
    nonisolated private static func copy(_ file: URL, freshAt now: Date? = nil) async -> (ExtensionCatalogue.Index, Date)? {
        await Task.detached {
            guard let at = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else { return nil }
            if let now, now.timeIntervalSince(at) >= ExtensionCatalogue.keptFor { return nil }
            guard let data = try? Data(contentsOf: file), let index = try? ExtensionCatalogue.index(data) else { return nil }
            return (index, at)
        }.value
    }

    /// Which extensions the folder holds now, off the main thread.
    func readInstalled() async {
        let folder = installer.extensions
        SpeedCounts.add("extension inventories")  // speed spec T1's R7
        installed = await Task.detached { ExtensionCatalogue.installed(Extension.find(in: folder)) }.value
    }

    func standing(of entry: ExtensionCatalogue.Entry) -> ExtensionCatalogue.Standing {
        ExtensionCatalogue.standing(of: entry, installed: installed)
    }

    /// The entries `query` finds, all for a blank one; none before the index is read.
    func entries(_ query: String = "") -> [ExtensionCatalogue.Entry] { ExtensionCatalogue.search(index?.entries ?? [], query) }

    /// Installs or updates `entry`, its card saying how far it got; the HUD line it ended on, or nil when it was busy
    /// already. Its failure stays on its card.
    @discardableResult
    func install(_ entry: ExtensionCatalogue.Entry) async -> String? {
        guard busy[entry.id] == nil else { return nil }
        let updating = installed[entry.id] != nil
        let id = entry.id, verb = updating ? "Updating" : "Installing", installer = installer
        failures[id] = nil
        busy[id] = "\(verb)…"
        defer { busy[id] = nil }
        do {
            // The settings process's Get: the main app installs it (`ext get`, the press its Allow).
            if PilotFolder.readOnly { try await MainApp.press("ext", ["get", id]) } else {
                // Off the main thread, which runs the key tap: the files are hashed and written there.
                _ = try await Task.detached {
                    try await installer.install(entry) { done, all in
                        Task { @MainActor in if self.busy[id] != nil { self.busy[id] = "\(verb) \(done) of \(all)…" } }
                    }
                }.value
            }
            dlog.notice("catalogue: \(entry.id, privacy: .public) \(updating ? "updated" : "installed", privacy: .public) at \(entry.version, privacy: .public)")
            await readInstalled()
            // Its bar item, if it has one: the bar's loop ends while no extension has one (off-until-onboarding T4).
            ExtensionBar.shared.nudge()
            return ExtensionCatalogue.installedLine(entry, updated: updating)
        } catch {
            let why = ExtensionCatalogue.Problem.reason(error)
            dlog.error("catalogue: \(entry.id, privacy: .public) not installed: \(why, privacy: .public)")
            failures[entry.id] = why
            await readInstalled()
            return "\(entry.title) was not \(updating ? "updated" : "installed"): \(why)"
        }
    }

    /// Moves the installed extension `id` to the Trash, its settings kept; the HUD line it ended on, or nil when it was
    /// busy already.
    @discardableResult
    func remove(_ id: String) async -> String? {
        guard busy[id] == nil else { return nil }
        failures[id] = nil
        busy[id] = "Removing…"
        defer { busy[id] = nil }
        let installer = installer
        do {
            // The settings process's, after the page's confirm: the main app moves it to the Trash (`ext remove`).
            let title = PilotFolder.readOnly ? try await MainApp.press("ext", ["remove", id]).fields["title"]?.string ?? id
                : try await Task.detached { try installer.remove(id) }.value
            dlog.notice("catalogue: \(id, privacy: .public) moved to the Trash")
            await readInstalled()
            return ExtensionCatalogue.removedLine(title)
        } catch {
            let why = ExtensionCatalogue.Problem.reason(error)
            dlog.error("catalogue: \(id, privacy: .public) not removed: \(why, privacy: .public)")
            failures[id] = why
            await readInstalled()
            return "Not removed: \(why)"
        }
    }
}
