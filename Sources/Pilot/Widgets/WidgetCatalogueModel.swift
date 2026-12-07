import Foundation
import Observation
import PilotCore

/// The catalogue's widgets (Q512, 2026-12-07), on the Widgets page's Add a widget and `pilot widget catalogue|get`: the
/// index the Extensions page keeps (ExtensionCatalogueModel, read ten minutes), where each widget stands in Widgets by
/// version, and each Get while it runs. A widget from the catalogue arrives locked, as an import does (ADR 0016): its
/// files are fetched and held to the index's sha256, staged and checked as a widget, then moved in; nothing runs until
/// the person trusts it.
@MainActor @Observable
final class WidgetCatalogueModel {
    static let shared = WidgetCatalogueModel()

    /// Each installed widget's version by id (nil: its widget.json gives none).
    private(set) var installed: [String: String?] = [:]
    /// The widgets fetching now, each with what its row says ("Getting 2 of 3…"), and why a row's last Get failed.
    private(set) var busy: [String: String] = [:]
    private(set) var failures: [String: String] = [:]

    @ObservationIgnored let catalogue: ExtensionCatalogueModel
    @ObservationIgnored var store = WidgetStore.live

    init(catalogue: ExtensionCatalogueModel = .shared) { self.catalogue = catalogue }

    var load: ExtensionCatalogueModel.Load { catalogue.load }
    var widgets: [ExtensionCatalogue.WidgetEntry] { catalogue.index?.widgets ?? [] }

    /// The page looked: the index (kept, or read again on `refresh`), then what Widgets holds.
    func open(refresh: Bool = false) async {
        if refresh { await catalogue.refresh() } else { await catalogue.open() }
        await readInstalled()
    }

    /// Each installed widget's version, the Widgets folder read off the main thread (it runs the key tap).
    func readInstalled() async {
        let store = store
        let read = await Task.detached { store.installed().widgets.map { ($0.id, $0.version) } }.value
        installed = Dictionary(read) { first, _ in first }
    }

    /// By version, as an extension's: not in Widgets, there at this version or newer, or older.
    func standing(of entry: ExtensionCatalogue.WidgetEntry) -> ExtensionCatalogue.Standing {
        guard let have = installed[entry.id] else { return .install }
        return ExtensionCatalogue.standing(offered: entry.version, have: have)
    }

    /// The widgets `query` finds by title, id or description; all for a blank one.
    func entries(_ query: String = "") -> [ExtensionCatalogue.WidgetEntry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return widgets }
        return FuzzyRanker.Filter(q).filter(widgets) { [$0.title, $0.id, $0.description] }
    }

    /// `entry`'s files fetched and staged in a temporary folder of Pilot's own, read as a widget there: what a question
    /// describes and what `commit` moves in, so nothing changed after it installs. `remove()` the stage when done.
    func stage(_ entry: ExtensionCatalogue.WidgetEntry, progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> Widget.Staged {
        guard !ReadyWidgets.isReady(entry.id) else { throw Widget.Problems(reasons: ["\(entry.id) is one of Pilot's own widgets' ids"]) }
        let source = catalogue.installer.source
        let scratch = FileManager.default.temporaryDirectory.appending(path: "pilot-widget-get-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: scratch) }
        // Off the main thread, which runs the key tap: every file is fetched and hashed there.
        let fetched = try await Task.detached { try await source.files(of: entry, into: scratch, progress: progress) }.value
        let staged = try await Widget.stage(fetched, into: store.widgets.appending(path: ".staging", directoryHint: .isDirectory))
        guard staged.widget.id == entry.id else {
            staged.remove()
            throw ExtensionCatalogue.Problem.failed("what arrived is widget \"\(staged.widget.id)\", not \"\(entry.id)\", so nothing was installed")
        }
        return staged
    }

    /// Moves a staged catalogue widget into Widgets, locked (WidgetStore.importStaged), the one there going to the Trash.
    func commit(_ staged: Widget.Staged) throws -> Widget {
        let widget = try store.importStaged(staged, expecting: staged.widget.id, trash: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) })
        WidgetDesk.shared.widgetChanged(widget.id)
        installed[widget.id] = .some(widget.version)
        return widget
    }

    /// The page's Get: fetched, staged and moved in at once (a locked widget runs nothing, so one click is its whole ask);
    /// in the settings process the main app installs it (`widget get`, the press its Allow). The widget, or nil with why
    /// on its row.
    func get(_ entry: ExtensionCatalogue.WidgetEntry) async -> Widget? {
        guard busy[entry.id] == nil else { return nil }
        let id = entry.id
        failures[id] = nil
        busy[id] = "Getting…"
        defer { busy[id] = nil }
        do {
            if PilotFolder.readOnly {
                _ = try await MainApp.press("widget", ["get", id])
                await readInstalled()
                guard let widget = store.widget(id) else { throw ExtensionCatalogue.Problem.failed("\(entry.title) did not read back from Widgets") }
                return widget
            }
            let staged = try await stage(entry) { done, all in
                Task { @MainActor in if self.busy[id] != nil { self.busy[id] = "Getting \(done) of \(all)…" } }
            }
            defer { staged.remove() }
            let widget = try commit(staged)
            dlog.notice("catalogue: widget \(id, privacy: .public) \(entry.version, privacy: .public) installed, locked")
            return widget
        } catch {
            let why = (error as? Widget.Problems)?.description ?? ExtensionCatalogue.Problem.reason(error)
            dlog.error("catalogue: widget \(id, privacy: .public) not installed: \(why, privacy: .public)")
            failures[id] = why
            return nil
        }
    }
}
