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
/// catalogue (read now; unread, it asks), and what it replaces is own too: a widget made here, an extension installed, or
/// none with settings, data or passwords left under its id by one removed. A folder made by hand anywhere else asks, since Pilot cannot tell it from a download.
@MainActor
enum OwnItems {
    /// Where Pilot's makers write, every link resolved, once a launch.
    static let makerFolders = [WidgetMaker.parent, ExtensionMaker.parent].map { $0.resolvingSymlinksInPath().standardizedFileURL }

    /// Whether `source` is inside a maker folder, every link resolved: the whole rule for a check's or test's run, which
    /// runs from a copy with HOME in a temporary folder and no saved settings or passwords, so its id changes nothing.
    static func madeByMaker(_ source: URL) -> Bool {
        let real = source.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return makerFolders.contains { real.count > $0.pathComponents.count && real.starts(with: $0.pathComponents) }
    }

    /// Whether installing `widget` from `source` installs the user's own: made by a maker, no ready widget's id, and
    /// replacing `installed` made here or, with none installed, nothing left under its id (`inherits`, WidgetStore.inherits).
    static func widget(_ widget: Widget, from source: URL, replacing installed: Widget?, in store: WidgetStore, inherits: String?) -> Bool {
        guard madeByMaker(source), !ReadyWidgets.isReady(widget.id) else { return false }
        return installed.map { store.trust(of: $0) == .madeHere } ?? (inherits == nil)
    }

    /// Whether installing `ext` from `source` installs the user's own: made by a maker, not in the catalogue (its index
    /// read now, kept ten minutes; one that cannot be read asks), and, with none installed under its id, no data folder
    /// or password of a removed one waiting there (`ext remove` keeps them), read off the main thread for the Keychain.
    static func `extension`(_ ext: Extension, from source: URL, in tools: ExtensionTools) async -> Bool {
        guard madeByMaker(source) else { return false }
        if tools.installed(ext.id) == nil {
            let (data, keychain) = (tools.data.appending(path: ext.id), tools.keychain)
            let left = await Task.detached {
                FileManager.default.fileExists(atPath: data.path)
                    || ext.preferences.contains { $0.kind == .password && keychain.hasPassword(extension: ext.id, preference: $0.name) }
            }.value
            guard !left else { return false }
        }
        return await tools.catalogue.lists(ext.id) == false
    }

    /// `ask`, or nil when it is about the user's own item: then the gate runs it at once (ControlGate.allow) and this logs
    /// the line an Allow card would have, so the log still records the install. The rule is decided apart from the question
    /// so an install's question can stay one the gate reads again after an Allow (ext install's), while the rule is async.
    static func asking(_ ask: ControlGate.Ask, own: Bool, id: String) -> ControlGate.Ask? {
        guard own else { return ask }
        AllowPrompt.trace("ALLOW not asked, the user's own item: \(ask.title) \(id)")
        return nil
    }
}
