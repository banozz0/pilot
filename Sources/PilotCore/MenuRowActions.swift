import Foundation

/// What Cmd+K offers on a menu row (card agent-bo-95422968), after Vicinae's action panel: each kind of row its own list.
public enum RowAction: String, Equatable, Sendable {
    case open, focus, run, install, showInFinder, copyPath, copyBundleID, copyTitle, copyID, copyEmoji, quit, forceQuit, uninstall
    case openWith, convert, trash, searchInside
    /// An app command's app, brought forward (P38).
    case openApp
    case favourite, unfavourite, resetRanking, setBind, setAlias
    /// A root "tr …" translation's (P40, Q291): Translate opens with the text, its languages in its line.
    case changeLanguages
    /// An app's pin in Pilot's dock, in the dock shown (DockSettings.keep and unpin, as the dock's own right-click menu).
    case addToDock, removeFromDock
    /// The same on a dock that is not shown: a picker of the ones without the app (DockSettings.on).
    case addToOtherDock
    /// A running app hidden, as Cmd+H hides it; its windows sent to a workspace, as the dock's Move to workspace sends them.
    case hide, moveToWorkspace
    /// A file in Quick Look, as Space shows it in the Files view.
    case quickLook
    /// On a snippet: a new one, opened on the Snippets page (Sven, 2026-12-09).
    case newSnippet
    /// A canvas's row (spec canvas T8): a new canvas, its window to rename it, a copy, its pin.
    case newCanvas, rename, duplicate, pin, unpin

    public var title: String {
        switch self {
        case .open: "Open"
        case .focus: "Focus"
        case .run: "Run"
        case .install: "Install"
        case .showInFinder: "Show in Finder"
        case .copyPath: "Copy path"
        case .copyBundleID: "Copy bundle id"
        case .copyTitle: "Copy title"
        case .copyID: "Copy action id"
        case .copyEmoji: "Copy"
        case .quit: "Quit"
        case .forceQuit: "Force quit"
        case .uninstall: "Uninstall…"
        case .openWith: "Open With…"
        case .convert: "Convert to…"
        case .trash: "Move to Bin…"
        case .searchInside: "Search inside"
        case .openApp: "Open app"
        case .favourite: "Add to favourites"
        case .unfavourite: "Remove from favourites"
        case .resetRanking: "Reset ranking"
        case .setBind: "Set Hyper bind…"
        case .setAlias: "Set alias…"
        case .changeLanguages: "Change languages…"
        case .addToDock: "Add to Dock"
        case .removeFromDock: "Remove from Dock"
        case .addToOtherDock: "Add to another dock…"
        case .hide: "Hide"
        case .moveToWorkspace: "Move to workspace…"
        case .quickLook: "Quick Look"
        case .newSnippet: "New snippet"
        case .newCanvas: "New canvas"
        case .rename: "Rename"
        case .duplicate: "Duplicate"
        case .pin: "Pin"
        case .unpin: "Unpin"
        }
    }

    /// The row's actions, what Return does first; quitting only for an app that runs, favourites, ranking and an alias
    /// only for a row frecency keeps, and an alias only where the root search finds it. A row Return does not pick
    /// (Remove's, Update's, Search files) has none. `docked` is whether Pilot's dock shown pins the app, nil while the
    /// dock is off; `otherDock` whether another dock could take it; `tiling` whether Pilot's tiler keeps workspaces to move a running app's windows to.
    public static func list(for row: MenuEntry, favourite: Bool, docked: Bool? = nil, otherDock: Bool = false, tiling: Bool = false) -> [RowAction] {
        let kept: [RowAction] = row.frecencyKey == nil ? [] : [favourite ? .unfavourite : .favourite, .resetRanking]
        let aliased = kept.isEmpty || !aliasable(row) ? kept : kept + [.setAlias]
        switch row.target {
        case .app(let bundle):
            // Finder stays in the dock, as in the Dock.
            let dock: [RowAction] = bundle == DockPins.finder.bundleID ? [] : docked.map { [$0 ? .removeFromDock : .addToDock] + (otherDock ? [.addToOtherDock] : []) } ?? []
            let running: [RowAction] = row.running ? [.hide] + (tiling ? [.moveToWorkspace] : []) : []
            return [.open, .showInFinder] + dock + running + [.copyPath, .copyBundleID] + (row.running ? [.quit, .forceQuit] : []) + [.uninstall]
                + aliased + [.setBind]
        case .window: return [.focus, .copyTitle]
        case .file(let path):
            // A folder's files are searched with Search inside (N5): Where becomes that folder.
            let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            let folder = values?.isDirectory == true && values?.isPackage != true
            return [.open, .openWith, .quickLook, .convert, .showInFinder, .copyPath] + (folder ? [.searchInside] : []) + [.trash] + aliased
        // The call to join (MeetingLink, T5) is a one-off link: no bind, as it has no favourite or alias.
        case .action where row.leadsRoot: return [.run, .copyID]
        // A row on the selection the menu opened over (T11): no bind, as its id is no registered action.
        case .action where row.onSelection: return [.run, .copyID]
        // A browser history page (T9): no bind and no id to copy, so a visited address is never written to binds.json.
        case .action where row.ownKind == .history: return [.run]
        case .action: return [.run] + (row.kind == .command ? [.openApp] : []) + [.setBind, .copyID] + aliased
        case .package: return [.install] + aliased
        case .branch: return [.open] + (row.extensionID == nil ? [] : [.uninstall]) + aliased
        // A quick note (notes round 2): Move to Bin on every note but Scratch, wherever its row is listed.
        case .note(.open(let id)): return [.open, .showInFinder] + (id == NoteStore.scratch ? [] : [.trash])
        // A canvas (spec canvas T8, SuperCmd's list's actions, ideas only): Move to Bin at once, as Finder's does.
        case .canvas: return [.open, .newCanvas, .rename, .duplicate, row.detail?.hasPrefix("Pinned") == true ? .unpin : .pin, .showInFinder, .trash]
        case .copy where row.isAnswer && row.home == .translate: return [.changeLanguages]
        // Return types the emoji; Copy leaves it on the clipboard (T37).
        case .emoji: return [.copyEmoji]
        case .snippet: return [.newSnippet]
        case .remove, .update, .clean, .copy, .sticker, .newSnippet, .reminder, .note, .ask, .calendarEvent, .searchFiles, .searchInstall, .searchWeb, .openURL, .allowFullDiskAccess, .openPage, .process: return []
        }
    }

    /// Whether the root search, where an alias is typed, lists the row as the menu opens (card agent-bo-95423037): not a
    /// file (only in the Files view), a Homebrew result (only in its search), a Remove or Update category (listed once
    /// its branch has looked; Moody aO8s82TATKI) or a menu item (only the app in front's, read after the menu opens).
    private static func aliasable(_ row: MenuEntry) -> Bool {
        guard row.inSearch, row.kind != .menuItem else { return false }
        switch row.target {
        case .file: return false
        case .branch(.category(_, let browsed)): return browsed == .install
        default: return true
        }
    }
}

/// The Cmd+K list over one row: a filter, ranked as the menu's search is, and the selected action.
public struct RowActionsMenu: Equatable, Sendable {
    /// One line of the list: one of Pilot's row actions, or one the row's source names itself, by its index there and
    /// its title (an extension row's, card agent-bo-95423244).
    public enum Choice: Hashable, Sendable {
        case row(RowAction), own(Int, String)

        public var title: String {
            switch self {
            case .row(let action): action.title
            case .own(_, let title): title
            }
        }
    }

    @Held public private(set) var row: MenuEntry
    private let all: [Choice]
    public var query = "" {
        didSet {
            visible = FuzzyRanker.rank(all, query: query) { BinWord.searched($0.title) }
            selection = 0
        }
    }
    public private(set) var visible: [Choice]
    public private(set) var selection = 0

    public init(row: MenuEntry, _ actions: [Choice]) {
        self.row = row
        all = actions
        visible = actions
    }

    public var selected: Choice? { visible.indices.contains(selection) ? visible[selection] : nil }
    /// How many actions the row has, whatever the filter shows.
    public var total: Int { all.count }

    mutating func move(_ by: Int) { selection = min(max(selection + by, 0), max(visible.count - 1, 0)) }
    mutating func select(_ index: Int) { if visible.indices.contains(index) { selection = index } }
}
