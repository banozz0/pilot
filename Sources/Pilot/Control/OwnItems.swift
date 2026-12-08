import Foundation
import PilotCore

/// Sven's rule for Allow on the user's own items (Q519, 2026-12-08: "Never for my own items"), the one place that decides
/// it. Installing a widget or an extension the user or Pilot's AI made on this Mac, new or changed, asks nothing, nor does
/// the check or test run before it; everything else asks as before: Pilot's settings and the acting verbs, /publish and
/// whatever leaves the Mac, deleting an item, and changing one from the catalogue or one of Pilot's own. Themes the user
/// makes or changes never asked (ThemeCoordinator); applying one still does.
///
/// Own means made where only Pilot's makers write: the folder is in WidgetMaker.parent or ExtensionMaker.parent (the
/// /widget and /extension turns and an AI chat edit, AIEdits), its id is no ready widget's and not in the extension
/// catalogue (read now; unread, it asks), and what it replaces is own too: a widget made here, or none with settings or
/// passwords left under its id. A folder made by hand anywhere else asks, since Pilot cannot tell it from a download.
@MainActor
enum OwnItems {
    /// Where Pilot's makers write, every link resolved.
    static var makerFolders: [URL] {
        [WidgetMaker.parent, ExtensionMaker.parent].map { $0.resolvingSymlinksInPath().standardizedFileURL }
    }

    /// Whether `source` is inside a maker folder, every link resolved.
    static func madeByMaker(_ source: URL) -> Bool {
        let real = source.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return makerFolders.contains { real.count > $0.pathComponents.count && real.starts(with: $0.pathComponents) }
    }

    /// Whether installing `widget` from `source` installs the user's own: made by a maker, no ready widget's id, and
    /// replacing a widget made here or, with none installed, nothing left under its id (`inherits`, WidgetStore.inherits).
    static func widget(_ widget: Widget, from source: URL, in store: WidgetStore, inherits: String?) -> Bool {
        guard madeByMaker(source), !ReadyWidgets.isReady(widget.id) else { return false }
        guard let installed = store.widget(widget.id) else { return inherits == nil }
        return store.trust(of: installed) == .madeHere
    }

    /// Whether installing extension `id` from `source` installs the user's own: made by a maker and not in the catalogue,
    /// its index read now (kept ten minutes); one that cannot be read asks.
    static func `extension`(_ id: String, from source: URL, catalogue: ExtensionCatalogueModel) async -> Bool {
        guard madeByMaker(source) else { return false }
        await catalogue.open()
        guard catalogue.load == .loaded, let index = catalogue.index else { return false }
        return index.entry(id) == nil
    }

    /// `ask`, or nil when it is about the user's own item: then the gate runs it at once (ControlGate.allow) and this logs
    /// the line an Allow card would have, so the log still records the install.
    static func asking(_ ask: ControlGate.Ask, own: Bool) -> ControlGate.Ask? {
        guard own else { return ask }
        log.notice("ALLOW not asked, the user's own item: \(ask.title, privacy: .public): \(ask.detail, privacy: .private)")
        if isTestRun, ProcessInfo.processInfo.environment["PILOT_SANDBOX"] != nil {
            print("ALLOW not asked, the user's own item: \(ask.title)")
            fflush(stdout)
        }
        return nil
    }
}
