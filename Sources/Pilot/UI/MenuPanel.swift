import AppKit
import Observation
import OSLog
import PilotCore
import SwiftUI

let mlog = Logger(subsystem: "dev.banozz.pilot", category: "menu")

/// What the launcher's entries are built from, less what changes by the minute (PilotMenu.live): a call that reads the
/// same takes the entries already built (speed T26). Everything MenuEntries.build, commands and the fallbacks read.
struct LauncherInputs: Equatable {
    let apps: [(name: String, bundle: String)]
    let actions: [BindsPage.ActionInfo]
    let store: BindStore
    let roleApps: [String: String]
    let extras: [MenuBranch: [BindsPage.ActionInfo]]
    let branches: [MenuBranch: [MenuEntry]]
    let fills: [String: String]
    let links: [Quicklink]
    let fallbacks: [String]?
    /// The small tools switched off, whose branches go.
    var hidden: Set<SmallTool> = []

    static func == (a: Self, b: Self) -> Bool {
        a.apps.elementsEqual(b.apps) { $0 == $1 } && a.actions.elementsEqual(b.actions, by: same) && a.store == b.store
            && a.roleApps == b.roleApps && a.extras.count == b.extras.count
            && a.extras.allSatisfy { branch, rows in b.extras[branch]?.elementsEqual(rows, by: same) == true }
            && a.branches == b.branches && a.fills == b.fills && a.links == b.links && a.fallbacks == b.fallbacks && a.hidden == b.hidden
    }

    /// Every field an action has (LauncherEntriesTests counts them), as BindsPage.ActionInfo is not Equatable.
    static func same(_ a: BindsPage.ActionInfo, _ b: BindsPage.ActionInfo) -> Bool {
        a.id == b.id && a.label == b.label && a.module == b.module && a.icon == b.icon && a.keywords == b.keywords
    }
}

/// The Hyper+Space menu (stories 20, 74, 76 and 77, wireframe wo-nZ-ZEKkY sections 1, 2, 5 to 7): a non-activating
/// panel (makePanel says why) with one search field over MenuNavigator's tree. Apps come from the application folders as the app picker lists
/// them, actions from the registry; windows from the tiler as the menu opens and files from Pilot's file index as Sven types
/// arrive after it shows. Styled as the app window is (PanelStyle, card agent-bo-95422727).
@MainActor
final class PilotMenu {
    static let shared = PilotMenu()
    private var panel: NSPanel?
    /// How many times the menu has opened since launch: onboarding's Try it ticks when it grows.
    private(set) var opens = 0
    private var model: MenuModel?
    /// The panel and view tree kept built while hidden (speed T27): an open hands the tree its model, a close a blank one.
    private var kept: (panel: NSPanel, menu: KeptMenu)?
    private var keyMonitor: Any?
    /// The default browser and its engine for Search the web (WebSearchReader), and what it was read for: read again only
    /// when the default browser or its settings file changed.
    private var webSearch: WebSearchReader.Choice?
    private var webSearchStamp: String?
    /// Keeps the window at the face's size, and Line's union while it morphs (MenuSizer).
    private var sizer: MenuSizer?
    /// Line: Escape out of Cmd+K's actions gave the search field the keyboard back with its text selected; the next key
    /// that goes on to the field collapses the selection to a caret after the text first (beforeTyping).
    private var caretPending = false
    private var resignObserver: NSObjectProtocol?
    /// Waits for the panel's first frame after a timed press (timeFirstFrame).
    private var firstFrame: NSObjectProtocol?
    /// The app Sven was in: an action runs on its windows, so it gets focus back first.
    private var previousApp: NSRunningApplication?
    /// Set while the panel is a picker (`pick`): Return hands the row here instead of running it.
    private var onPick: ((MenuEntry) -> Void)?
    /// A picker closed without a pick (Escape, a click away); and whether its rows may be logged by title: not for
    /// Bitwarden's logins (card agent-bo-95422814).
    private var onCancel: (() -> Void)?
    private var logPicks = true
    /// What fills a live picker while it is open (pick(live:)).
    private var source: (any MenuSource)?
    /// Install's search for the current text, started once typing pauses (InstallSearcher, N9).
    private var installSearch: Task<Void, Never>?
    /// Search rows are listed, so leaving the search clears them; otherwise a keystroke leaves the model untouched.
    private var installShown = false
    /// The menu items read this menu by app: the front app's as it opens, and each running app a root search names
    /// (provideAppMenu); the routes already listed as bound actions, never listed twice; the read waiting on a pause.
    private var appMenus: [String: [MenuEntry]] = [:]
    private var boundMenuRoutes: Set<String> = []
    private var appMenuRead: Task<Void, Never>?
    /// The history read in flight (T9), `hist`'s or a plain search's; a newer keystroke cancels it.
    private var historyRead: Task<Void, Never>?
    /// History rows (or the off row) were provided for this menu, so a search that reads none drops them.
    private var historyShown = false
    /// The grid this menu opened straight into, until the root's rows are read: an emoji open built every app's and
    /// action's row, 67 of its 93 ms, then read a front app's whole menu bar, every window and the file index's 1.5
    /// million names, and drew the grid again as each came (Sven, 2026-12-24).
    private var unreadFrom: MenuBranch?
    /// Settings may be next from any view but an emoji or sticker grid; its window is built once the menu's own first
    /// frame is out. A test's stand-in.
    var mayOpenSettings: () -> Void = {
        Task { @MainActor in try? await Task.sleep(for: .milliseconds(100)); SettingsProcess.shared.mayOpen("the launcher opened") }
    }
    /// The GIFs folder's pictures, read each time Stickers and GIFs opens.
    private var stickerFiles: [StickerFile] = []
    /// GIPHY in Stickers and GIFs (story 164): its key, read off the main thread as the branch opens; what the last
    /// search found for which text, with where its next page starts; the search under way, and the next page's.
    private var giphyKey = GiphyKeyState.reading
    private var giphyFound: (query: String, kind: Giphy.Kind, gifs: [WebGIF], next: Int?)?
    private var giphySearch: Task<Void, Never>?
    private var giphyPage: Task<Void, Never>?
    /// Activity's reads while it shows (watchActivity).
    private var activityWatch: Task<Void, Never>?
    /// The translation for the current text in the Translate branch, started once typing pauses (Translate).
    private var translation: Task<Void, Never>?
    /// Apple's on-device translator, one translation at a time, the newest text winning; kept so its model stays warm.
    private let translator = TranslateRunner(translator: AppleTranslator())
    /// Define's look-up for the current word, started once typing pauses (Define).
    private var definition: Task<Void, Never>?
    /// The exchange rates the calculator answers money with (RatesStore, card agent-bo-95423047).
    private var rates: RateState?
    /// Remove's rows, kept between menus until Homebrew's folders change (InstallModule.removeStamp).
    private var removeRows: (stamp: [Date?], rows: [RemoveRow])?
    private var removeLoad: Task<Void, Never>?
    /// Remove's rows being read: Remove's load, Cmd+K's start on an app and its Uninstall all join this one read.
    private var removeRead: Task<[RemoveRow]?, Never>?
    /// Whether the kept rows' sizes were all measured; a closed menu cuts a measure short.
    private var measured = false
    /// The Scripts folder's scripts, read as the menu opens; the root's answers fill their arguments from them.
    private var scripts: [ScriptCommand] = []
    /// The Extensions folder's extensions, read as the menu opens; the root's answers find a command's keyword in them.
    private var extensions: [Extension] = []
    /// Update's rows, kept between menus (InstallModule.updates).
    private var updateRows: [UpdateRow]? { InstallModule.updates.current }
    /// How many updates Update's last read listed, and when: the Rail's Waiting shows it for an hour, since Update's rows
    /// are read only when Update opens.
    private var updatesSeen: (count: Int, at: Date)?
    /// The wait for Update's check; a closed menu drops what it brings, and the check carries on (UpdateChecker).
    private var updateLoad: Task<Void, Never>?
    /// Whether the App Store's command line was there as Update opened; without it Update offers Install mas.
    private var masInstalled = true
    /// The switches read again after Space flipped one (toggle); a newer flip replaces it, so a burst reads once.
    private var switchRead: Task<Void, Never>?
    /// The wait for Clean's preview; a closed menu drops what it brings, and Mole's run carries on (CleanPreviewer).
    private var cleanLoad: Task<Void, Never>?
    /// Update lists casks that update themselves only when this is on (PilotSettings).
    private var includeSelfUpdating: Bool {
        get { Engine.shared?.settings.updateSelfUpdatingCasks ?? false }
        set { Engine.shared?.settings.updateSelfUpdatingCasks = newValue }
    }
    /// Where the picks live; a test gives its own.
    var frecencyStore = FrecencyStore.standard
    /// The picks so far (story 75), read from disk once; nil when the file does not read, so a pick never overwrites it.
    private(set) lazy var frecency: Frecency? = {
        do { return try frecencyStore.load() } catch {
            // The path says whose file it is: swift test logs its broken fixtures under this subsystem too (T71).
            mlog.error("menu: frecency not read at \(self.frecencyStore.url.path, privacy: .public), ranking without it: \(error, privacy: .public)")
            return nil
        }
    }()

    /// Runs after the tap callback returns: listing the apps reads every bundle, too slow for the tap. `branch` opens
    /// the menu inside it (Omarchy's apps menu).
    /// `pressedAt`: Hyper+Space's key-down (HyperTap.pressedAt); an open it brings logs its time to the first frame.
    func toggle(branch: MenuBranch? = nil, pressedAt: TimeInterval? = nil) {
        if Self.opensInPilot(branch) { return }
        let via = RunCaller.name   // the hop below would lose it
        DispatchQueue.main.async {
            RunCaller.with(via) { self.toggleNow(branch: branch) }
            if let pressedAt, let panel = self.panel { self.timeFirstFrame(of: panel, from: pressedAt) }
        }
    }

    /// Opens the menu inside `branch`, or keeps it there when it already shows it (a widget's Update and Clean, which a
    /// second press must not close).
    func open(branch: MenuBranch) {
        if Self.opensInPilot(branch) { return }
        let via = RunCaller.name   // the hop below would lose it
        DispatchQueue.main.async {
            if self.panel != nil {
                guard self.branch != branch else { return }
                self.close(restoreFocus: false)
            }
            RunCaller.with(via) { self.toggleNow(branch: branch) }
        }
    }

    /// The settings process opens no launcher of its own, whose runs are Pilot's: every open there, on any branch or with
    /// words typed, opens Pilot's (`page-press menu`). True when the launcher is not this process's.
    private static func opensInPilot(_ branch: MenuBranch?, typing: String? = nil) -> Bool {
        guard PilotFolder.readOnly else { return false }
        StoreSync.request("page-press", ["menu", branch?.rawValue ?? "root"] + (typing.map { [$0] } ?? []))
        return true
    }

    /// The branch on screen, nil when the menu is closed or at its root: Clean's rows say a preview ended, so no tip
    /// is needed then (card agent-bo-95423002).
    var branch: MenuBranch? { model?.nav.branch }

    /// Where the menu stood while one of its rows runs (card agent-bo-95423020): a picker or the clipboard panel that row
    /// opens, at once or from a task it starts, reads it, so Escape there reopens the menu one level up, not nothing.
    @TaskLocal static var origin: MenuNavigator.Spot?
    /// Where a picker opens in place of the menu's own spot, in AppKit's coordinates: the pointer, for Hyper + right-click
    /// on a file (story 199), and so for a picker one of its rows opens (Convert to…, Open With…).
    @TaskLocal static var anchor: CGPoint?

    /// A picker over `rows` in the same panel, e.g. Kill a process's: Return closes it and hands the row to `then`.
    func pick(_ rows: [MenuEntry], title: String? = nil, logTitles: Bool = true, cancelled: (() -> Void)? = nil,
              then: @escaping (MenuEntry) -> Void) {
        let back = Self.origin, at = Self.anchor
        DispatchQueue.main.async {
            if self.panel != nil { self.close(restoreFocus: false) }
            self.show(MenuNavigator(list: rows, title: title, back: back), pick: then, at: at)
            self.onCancel = cancelled
            self.logPicks = logTitles
            mlog.notice("menu: picker \(title ?? "", privacy: .private) shown, \(rows.count) rows")
        }
    }

    /// A picker whose rows `source` fills as Sven types (an extension's list, card agent-bo-95423243): it opens empty
    /// under `title`, the source hears the search, the empty one first, its rows reach the picker while it is open, and
    /// it is closed with the picker, however that closes.
    func pick(live title: String, source: any MenuSource) {
        let back = Self.origin, at = Self.anchor
        DispatchQueue.main.async {
            if self.panel != nil { self.close(restoreFocus: false) }
            self.show(MenuNavigator(list: [], title: title, back: back, live: true), at: at)
            self.logPicks = false
            self.attach(source, search: true)
            mlog.notice("menu: live picker \(title, privacy: .public) shown")
        }
    }

    /// `source` fills the open live picker: its rows replace the picker's, it hears the search (asked now when `search`).
    private func attach(_ source: any MenuSource, search: Bool) {
        guard let model else { return source.close() }
        self.source = source
        source.show = { [weak model] in model?.nav.replaceList($0) }
        model.onQuery = { source.search($0) }
        if search { source.search(model.nav.query) }
    }

    /// What the live picker's source made of a pick (card agent-bo-95423244): close the panel and run, push a view in
    /// it, or nothing (the error row).
    private func follow(_ pick: MenuPick) {
        switch pick {
        case .close(let then):
            // The app Sven was in comes back first, so a paste or a Pilot action lands there (Moody ZLUB3C6kGZU).
            let previous = previousApp
            close(restoreFocus: true)
            runWhenFrontmost(previous, "extension action", then)
        case .push(let title, let next):
            guard let model, let current = source else { return next.close() }
            current.show = { _ in }
            var nav = MenuNavigator(list: [], title: title, live: true)
            nav.query = next.opening
            model.push(nav, over: current)
            attach(next, search: true)
            mlog.notice("menu: pushed \(title, privacy: .public)")
        case .stay: break
        case .keep(let clear, let back, let run):
            if back { _ = pop() }
            guard let model, let shown = source else { return }
            let ran = run()
            Task { [weak self, weak model] in
                await ran?.value
                // Sven may have gone on to another view or closed the menu meanwhile.
                guard let self, let model, self.source === shown, self.model === model else { return }
                // Emptied, the list is asked at once below, Pilot's filter too; the newer ask cancels the search's.
                if clear { model.nav.query = "" }
                let at = model.nav.selection
                let kept = await shown.refresh(keeping: model.nav.selected)
                guard self.source === shown else { return }
                // A row that moved within its section stays selected (⌥↑); otherwise the place does, so Return walks
                // down the list (To-do: done, then the next).
                model.nav.point(at: kept.flatMap { t in model.nav.rows.firstIndex { $0.id == t } } ?? min(at, max(model.nav.rows.count - 1, 0)))
            }
        }
    }

    /// Escape in a pushed view: its source stops and the view under it comes back as it was, its search kept; false when
    /// nothing was pushed.
    private func pop() -> Bool {
        guard let model, let below = model.pop() else { return false }
        source?.close()
        attach(below, search: false)
        mlog.notice("menu: back to \(model.nav.title ?? "the list", privacy: .public)")
        return true
    }

    /// The menu again where `spot` stood: Escape in a picker or the clipboard panel a menu row opened.
    func reopen(_ spot: MenuNavigator.Spot) {
        if panel != nil { close(restoreFocus: false) }
        // Back from a cancelled confirm nothing ran, so Update's kept rows hold and the row Sven was on is listed at once.
        toggleNow(branch: spot.branch)
        model?.nav.go(to: spot)
        mlog.notice("menu: back to \(spot.branch?.rawValue ?? "the root", privacy: .public)")
    }

    private func toggleNow(branch: MenuBranch?) {
        if panel != nil { close(restoreFocus: true); return }
        guard let engine = Engine.shared else { return }
        MemoryLog.used(.launcher)
        let started = ContinuousClock.now
        func since() -> Int { Int((ContinuousClock.now - started) / .milliseconds(1)) }
        let alone = Self.showsOnlyItsOwn(branch), entries = alone ? [] : readEntries(engine)
        let read = since()
        show(navigator(entries, branch: branch))
        let shown = since()
        unreadFrom = alone ? branch : nil
        historyShown = false
        model?.onFileQuery = { [weak self] in self?.searchFiles($0) }
        model?.onQuery = { [weak self] in
            self?.searchEmoji($0)
            self?.provideEmojiGrid($0)
            self?.model?.nav.provideSettings($0, themes: ThemeMenu.shelf)
            self?.searchStickers($0)
            self?.openGifs($0)
            self?.openAliasedBranch($0)
            self?.searchGiphy($0)
            self?.answer($0)
            self?.searchInstall($0)
            self?.provideAppMenu()
            self?.translate($0)
            self?.define($0)
            self?.provideSnippets($0)
            self?.provideHistory($0)
        }
        model?.onBranch = { [weak self] in self?.branchOpened($0) }
        model?.onRowShown = { [weak self] in self?.moreGiphy(near: $0) }
        let updates = updatesSeen.flatMap { $0.at.timeIntervalSinceNow > -3600 ? $0.count : nil }
        model?.waiting = MenuModel.waiting(updates: updates, clean: CleanModule.previewer.ready?.total)
        if !alone { readRoot(engine, listed: entries) }
        branchOpened(branch, opening: true)
        Task.detached(priority: .utility) { _ = Self.emoji }
        let at = model.map { m in "\(m.nav.branch == nil ? "root" : m.nav.path.map(\.rawValue).joined(separator: "/")) (\(m.nav.rows.count) rows), " } ?? ""
        let apps = entries.count(where: { $0.kind == .app }), running = entries.count(where: \.running)
        let listed = alone ? "" : "\(apps) apps (\(running) running), \(entries.count - apps) actions, "
        mlog.notice("menu shown \(at, privacy: .public)\(listed, privacy: .public)over \(self.previousApp?.bundleIdentifier ?? "?", privacy: .public)")
        // Feel audit F6: what the open costs on main before the first frame, beside entries' own line.
        mlog.notice("menu: panel \(since(), privacy: .public) ms (rows \(read, privacy: .public), shown \(shown, privacy: .public))")
    }

    /// The root's rows, with the Scripts and Extensions folders read again.
    private func readEntries(_ engine: Engine) -> [MenuEntry] {
        scripts = ScriptCommand.find()
        let found = Extension.find()
        for broken in found.broken { mlog.error("menu: extension folder \(broken.folder, privacy: .public) skipped: \(broken.problem.reason, privacy: .public)") }
        extensions = found.extensions
        return Self.entries(engine, scripts: scripts, extensions: extensions)
    }

    /// The favourites changed while the menu may be open (FavouriteBook).
    func take(_ favourites: Favourites) { model?.nav.take(favourites) }

    private func navigator(_ entries: [MenuEntry], branch: MenuBranch?) -> MenuNavigator {
        var nav = MenuNavigator(entries: entries, branch: branch, frecency: frecency ?? Frecency(), favourites: FavouriteBook.shared.favourites,
                                aliases: AliasBook.shared.aliases, root: MenuRootSettings.shared.offered, hub: Look.shared.launcherLook == .hub)
        nav.fileFilters.hidden = FileSearchSettings.shared.showHidden
        return nav
    }

    /// What the root lists beside `entries` and its search asks, each read off the main thread, or started, once a menu.
    private func readRoot(_ engine: Engine, listed entries: [MenuEntry]) {
        provideCall()
        provideBookmarks(listed: entries)
        provideThemes()
        readWebSearch()
        provideWindows(engine)
        provideMenuItems(listed: entries)
        provideSelection()
        refreshRates()
        // The file index reads its saved index now, so it answers by the time Sven reaches the Files view.
        FileIndex.shared.start()
        // Reads new images' words into the text index, at most once in 5 minutes.
        ImageTextReader.shared.menuOpened()
    }

    /// Hyper+Space to the menu on screen, Pilot's moment you feel (spec pilot-1.1 T74; lean-check.py `menu` reads it): one
    /// line per press, the key-down's own time to the new panel's first occlusion change to visible, the window server's
    /// word that it is on screen (a CATransaction completion fires at the app's commit, before any frame shows). Nothing
    /// polls: the observer lives from the show to that change, or to the close.
    private func timeFirstFrame(of panel: NSPanel, from pressedAt: TimeInterval) {
        firstFrame = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, let panel, panel.occlusionState.contains(.visible) else { return }
                self.endFirstFrame()
                let ms = Int(((ProcessInfo.processInfo.systemUptime - pressedAt) * 1000).rounded())
                mlog.notice("menu open: \(ms, privacy: .public) ms from key down to first frame, build \(Self.build, privacy: .public)")
            }
        }
    }

    private func endFirstFrame() {
        if let firstFrame { NotificationCenter.default.removeObserver(firstFrame) }
        firstFrame = nil
    }

    private static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"

    /// `at`: the panel's top left (place(at:)) in place of the menu's own spot.
    private func show(_ nav: MenuNavigator, pick: ((MenuEntry) -> Void)? = nil, at: CGPoint? = nil) {
        opens += 1
        previousApp = NSWorkspace.shared.frontmostApplication
        onPick = pick
        let model = MenuModel(nav: nav)
        model.look = Look.shared.launcherLook
        model.layerKeys = Engine.shared?.settings.layerKeys ?? [.capsLock]
        model.ownKey = Engine.shared?.binds.store.trigger(for: AppsModule.menuID)?.label
        model.frontApp = previousApp?.localizedName
        model.translatePair = Engine.shared?.settings.translatePair ?? .standard
        model.defineAct = { [weak self, weak model] act in
            guard let self, let model else { return }
            defineAct(act, model)
        }
        model.openEmojiCategories = { [weak self, weak model] in
            guard let self, let model else { return }
            model.chip = .emojiCategories(EmojiGrid.categories(in: Self.emoji), mostUsed: EmojiGrid.mostUsed(in: Self.emoji, picks: frecency ?? Frecency()).count,
                                          picked: model.emojiCategory)
        }
        model.onClick = { [weak self] in _ = self?.apply($0, from: $1) }
        self.model = model
        let p = keptPanel(model)
        panel = p
        caretPending = false
        model.room = Self.room(for: p)
        sizer = MenuSizer(panel: p, model: model)
        if let at { place(at: at) }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: p, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close(restoreFocus: false) }
        }
        // While the Cmd+K actions show, their filter keeps the keyboard.
        keyMonitor = HUD.showSearchPanel(p, handle: { [weak self] code, flags, characters in self?.handle(code, flags, characters) == true },
                                         keepsSearch: { [weak self] in self?.model?.nav.actions == nil },
                                         beforeTyping: { [weak self] in self?.beforeTyping() }, log: { mlog.notice("menu: \($0, privacy: .public)") })
        mlog.notice("menu: panel key \(p.isKeyWindow)")
    }

    /// The panel `model` shows in, at its face's size and centred on the focused window's screen as a new one is: the
    /// kept one, else one built and kept (speed T27). Shows nothing. The tree follows a theme change by itself
    /// (KeptMenuView); the window's own appearance and corners, read once as it is built, are set again here, so the first
    /// open after a theme builds nothing.
    func keptPanel(_ model: MenuModel) -> NSPanel {
        if let kept {
            let look = Look.shared, looks = look.appearance(for: .menu)
            if kept.panel.appearance != looks { kept.panel.appearance = looks }
            (kept.panel.contentView as? MaterialBackdrop)?.cornerRadius = look.theme.panelRadius
            kept.menu.open(model)
            HUD.centre(kept.panel, size: model.instrumentSize)
            return kept.panel
        }
        SpeedCounts.add("launcher panels built")
        let menu = KeptMenu(model)
        let panel = Self.makePanel(KeptMenuView(menu: menu))
        kept = (panel, menu)
        return panel
    }

    /// The kept panel at rest after a close: a blank model, so the last open's rows and pictures go with it, and every
    /// list scrolled back to its top, which SwiftUI keeps on a kept tree (a new panel's starts there).
    func putAway(_ look: LauncherLook = Look.shared.launcherLook) {
        guard let kept else { return }
        kept.menu.open(KeptMenu.blank(look))
        func toTop(_ view: NSView) {
            if let scroll = view as? NSScrollView, let document = scroll.documentView {
                let top = document.isFlipped ? document.bounds.minY : document.bounds.maxY - scroll.contentView.bounds.height
                scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: max(top, document.bounds.minY)))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            view.subviews.forEach(toTop)
        }
        kept.panel.contentView.map(toTop)
    }

    /// The panel's top left at `point`, as a context menu opens, kept on that point's screen: moved left as far as its
    /// width needs and up as far as the tallest list does, since it grows down from its top edge (MenuSizer).
    private func place(at point: CGPoint) {
        guard let panel, let f = (NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main)?.visibleFrame else { return }
        let tallest = MenuPanelSize.instrument(.wide, rows: 0, headings: 0, full: true).height
        let x = min(max(point.x, f.minX), f.maxX - panel.frame.width)
        panel.setFrameTopLeftPoint(CGPoint(x: x, y: min(max(point.y, f.minY + tallest), f.maxY)))
    }

    /// The file of the row under `point` (AppKit's coordinates) while the menu is open, never the keyboard's selection;
    /// nil over any other row, a heading or a gap. Hyper + right-click asks it from the mouse tap, so it reads only the
    /// model.
    func file(at point: CGPoint) -> URL? {
        guard let panel, let model, panel.frame.contains(point), case .file(let path)? = model.underPointer,
              model.nav.rows.contains(where: { $0.target == .file(path) }) else { return nil }
        return URL(filePath: path)
    }

    /// The face height `panel`'s screen holds: its visible height less the shadow's margins and a 24 pt gap at each end
    /// (T36). The screen holding the focused window, as HUD.centre places the panel.
    static func room(for panel: NSPanel) -> CGFloat? {
        guard let f = Screens.focusedScreen?.visibleFrame else { return nil }
        let margins = (panel as? KeyPanel)?.margins ?? NSEdgeInsetsZero
        return room(visible: f.height, margins: margins)
    }

    static func room(visible: CGFloat, margins: NSEdgeInsets) -> CGFloat { (visible - margins.top - margins.bottom - 48).rounded(.down) }

    /// The panel resized round a face of `face`, its top edge and centre put; moved up as far as its foot needs to stay
    /// on its screen, as the root grows to that screen's height (T36).
    static func fit(_ panel: NSPanel, face: CGSize) {
        let size = PopSurface.window(face, (panel as? KeyPanel)?.margins ?? NSEdgeInsetsZero)
        let f = panel.frame
        guard f.size != size else { return }
        var y = f.maxY - size.height
        if let visible = panel.screen?.visibleFrame, y < visible.minY { y = min(visible.minY, visible.maxY - size.height) }
        panel.setFrame(CGRect(x: f.midX - size.width / 2, y: y, width: size.width, height: size.height), display: true)
    }

    /// MenuView over `model` in a panel of its own, not the kept one (tests).
    static func makePanel(_ model: MenuModel) -> NSPanel { makePanel(MenuView(model: model)) }

    /// The menu's panel takes the keyboard without activating Pilot, as the clipboard panel does: it is key at once and
    /// its search field gets the letters. An activating panel waited on Pilot's activation, which is asynchronous (and
    /// cooperative since macOS 14), so the panel was not key when it showed and typed letters fell through, while the
    /// local monitor still saw Return and the arrows (card agent-bo-95422762).
    static func makePanel(_ root: some View) -> NSPanel {
        // Line draws its own face, which morphs inside the window (LineMorph); the others take the panel's.
        let panel = HUD.makePanel(root, surface: .menu, ownFace: true)
        panel.onlyClosesOnEscape = true
        return panel
    }

    /// What Cmd+K's actions read of the Mac as they open (Sven, 2026-12-09): the apps Pilot's dock shown pins, by
    /// bundle id, nil while the dock is off, and whether the tiler keeps workspaces for Move to workspace.
    static func readActionState(into nav: inout MenuNavigator, _ engine: Engine) {
        nav.tiling = !engine.observers.tiler.workspacesWhileTiling.isEmpty
        let dock = engine.dock
        guard dock.isOn else { return (nav.dockPins, nav.otherDocks) = (nil, []) }
        let pins = dock.currentPins, settings = dock.settings
        func bundles(of set: DockSet?) -> Set<String> { Set(settings.pinned(pins, of: set).compactMap(\.bundleID)) }
        nav.dockPins = bundles(of: settings.shown)
        nav.otherDocks = settings.others.map(bundles)
    }

    /// The apps as the app picker lists them and the actions as the Binds screen does (MenuEntries); an app runs when
    /// it is in runningApplications as the menu opens, with a window or without. Built again only when what they are
    /// built from changed since the last (LauncherInputs, speed T26); which apps run (KeptAnswers), the switches and the
    /// call to join are set at every call.
    static func entries(_ engine: Engine, scripts: [ScriptCommand], extensions: [Extension]) -> [MenuEntry] {
        // Feel audit F6: a cold first open (the app scan, the catalogue) shows here, for the panel and `pilot menu search`.
        let started = ContinuousClock.now
        let installed = Extension.menu(extensions, catalogue: ExtensionCatalogueMenu.actionID), apps = AppsModule.installedApps()
        let tools = SmallToolSettings.shared
        // A small tool switched off is not offered here, its key or not.
        let inputs = LauncherInputs(apps: apps, actions: Extension.actions(ScriptCommand.actions(engine.bindActions.filter { tools.hiding($0.id) == nil }, with: scripts),
                                                                           with: extensions),
                                    store: engine.binds.store, roleApps: AppsModule.roleApps(),
                                    extras: [MenuLayout.system("Sound"): SystemModule.outputRows(hiding: .shared)].merging(installed.extras) { mine, _ in mine },
                                    branches: installed.branches, fills: ScriptCommand.fills(scripts), links: QuicklinkBook.shared.links,
                                    fallbacks: MenuRootSettings.shared.fallbacks, hidden: tools.hidden)
        let kept = built.flatMap { $0.inputs == inputs ? $0.rows : nil }
        defer { mlog.notice("menu: entries \(Int((ContinuousClock.now - started) / .milliseconds(1)), privacy: .public) ms\(kept == nil ? "" : ", kept", privacy: .public)") }
        let rows = kept ?? build(inputs)
        if kept == nil { built = (inputs, rows) }
        let running = KeptAnswers.runningApps.now()
        // The call to join, as last read, leads the root (T5).
        return live(rows, running: running, switches: SystemModule.switchStates()) + joinRow(DockCalendar.shared.calls)
    }

    /// The last entries built and what from: one per process, whoever asks (the panel, `pilot menu search`, rings, widgets).
    private static var built: (inputs: LauncherInputs, rows: [MenuEntry])?

    #if DEBUG
    /// The next call builds them afresh: a test's start.
    static func forgetEntries() { built = nil }
    #endif

    /// The entries `inputs` make, with no app running and no switch read (`live` sets both).
    private static func build(_ inputs: LauncherInputs) -> [MenuEntry] {
        SpeedCounts.add("launcher entries built")
        let made = MenuEntries.build(apps: inputs.apps, actions: inputs.actions, store: inputs.store, roleApps: inputs.roleApps, menu: AppsModule.menuID,
                                     openID: AppsModule.openID(bundle:), running: [], extras: inputs.extras, branches: inputs.branches, fills: inputs.fills)
        // Each app's own commands (P38), from the drive catalogue.
        let off = Set(inputs.hidden.compactMap(\.branch).map(MenuEntry.Target.branch))
        let rows = MenuEntries.commands(off.isEmpty ? made : made.filter { !off.contains($0.target) }, catalogue: DriveModule.catalogue, installed: Set(inputs.apps.map(\.bundle))) + MenuEntries.quicklinks(inputs.links)
        // Your fallbacks ride with the entries, which the navigator sets aside (T4).
        return rows + MenuFallbacks.templates(inputs.fallbacks ?? [], links: inputs.links, among: rows)
    }

    /// `rows` as they stand now: an app's row runs when it is in `running`, and a switch's row has its state, as
    /// MenuEntries.build sets them.
    static func live(_ rows: [MenuEntry], running: Set<String>, switches: [String: Bool]) -> [MenuEntry] {
        rows.map { row in
            var row = row
            switch row.target {
            case .app(let bundle): row.running = running.contains(bundle)
            case .action(let id): if let on = switches[id] { row.isOn = on }
            default: break
            }
            return row
        }
    }

    /// The menu's Join row for the call near now among `calls` (MeetingLink, T5); none when no call is near.
    static func joinRow(_ calls: [ClockEvent], now: Date = .now) -> [MenuEntry] {
        MeetingLink.joinable(calls, at: now).flatMap { MeetingLink.row($0, at: now) }.map { [$0] } ?? []
    }

    /// The call to join (T5): Calendar read off the main thread as the menu opens, never asked; its row leads the root
    /// once read, as Return's first pick.
    private func provideCall() {
        guard let model else { return }
        Task { [weak self] in
            let now = Date()
            let calls = await DockCalendar.shared.readCalls(now: now)
            guard self?.model === model else { return }
            model.nav.lead(Self.joinRow(calls, now: now))
        }
    }

    /// The themes by name and Undo theme (ThemeMenu, spec launcher-themes-send-to T1), read off the main thread as the menu
    /// opens; a search typed before they land is searched again once they have.
    private func provideThemes() {
        guard let model else { return }
        Task { [weak self] in
            let shelf = await ThemeMenu.read()
            guard self?.model === model else { return }
            ThemeMenu.shelf = shelf
            model.nav.provideSettings(model.nav.query, themes: shelf)
        }
    }

    /// The browsers' bookmarks (T9), read off the main thread as the menu opens while Launcher › More rows has them on;
    /// a file read again only when it changed (BrowserReader). Asked with the switch off too, as the reader looks up the
    /// installed browsers then for `hist`; off, nothing is provided or logged. Counts only in the log, never a title or an
    /// address.
    private func provideBookmarks(listed: [MenuEntry]) {
        guard let model else { return }
        let targets = Set(listed.map(\.target))
        Task { [weak self] in
            let (rows, browsers) = await BrowserReader.shared.bookmarks(listed: targets)
            guard self?.model === model else { return }
            model.bookmarksFrom = browsers
            guard BrowserSettings.shared.bookmarks else { return }
            model.nav.provide(.bookmark, home: .bookmarks, rows)
            mlog.notice("menu: \(rows.count(where: { $0.target != .allowFullDiskAccess })) bookmarks listed")
        }
    }

    /// `hist <words>` at the root (T9): once typing pauses for 0.2 s, the history pages they find, read from copies of the
    /// browsers' databases; while history is off (Q328) only the row saying so, nothing read. While it is on, a plain root
    /// search of 3 characters or more reads them too, and the navigator lists up to 3 after the rest. The History branch
    /// reads as it opens, the newest pages, and again for what is typed there. Any other search or branch drops them.
    private func provideHistory(_ query: String) {
        historyRead?.cancel()
        guard let model else { return }
        let inBranch = model.nav.branch == .history
        let typed = inBranch ? query.split(separator: " ").map(String.init) : BrowserBookmarks.historyWords(query)
        let words = typed ?? (BrowserSettings.shared.history ? model.nav.searchHistoryWords : nil)
        guard inBranch || model.nav.branch == nil, model.nav.only == nil, let words else {
            // Dropped once on leaving a search that read them, not on every keystroke (a scan of every entry).
            if historyShown { historyShown = false; model.nav.provide(.history, []) }
            return
        }
        historyShown = true
        let on = BrowserSettings.shared.history
        guard on else { return model.nav.provide(.history, [BrowserBookmarks.historyOff]) }
        historyRead = Task { [weak self] in
            if BrowserBookmarks.pauses(inHistory: inBranch, words: words) { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled else { return }
            let read = await BrowserReader.shared.history(words, on: true)
            let rows = typed == nil ? BrowserBookmarks.searchPages(read, words: words) : read
            guard !Task.isCancelled, let self, self.model === model else { return }
            model.nav.provide(.history, rows)
            mlog.notice("menu: \(rows.count) history pages listed")
        }
    }

    /// Every window on every workspace, read once as the menu opens (the tiler's `list-windows --all`).
    private func provideWindows(_ engine: Engine) {
        guard let model else { return }
        let runner = engine.observers.tiler.runner
        Task { [weak self] in
            do {
                let windows = try await runner.windows(.all)
                guard self?.model === model else { return }
                model.windows = windows
                model.nav.provide(.window, MenuEntries.windows(MenuEntries.byWorkspace(windows), excluding: Bundle.main.bundleIdentifier))
                mlog.notice("menu: \(windows.count) windows listed")
            } catch {
                mlog.error("menu: windows not listed, \(error, privacy: .public)")
            }
        }
    }

    /// The menu items of the app Sven was in (MenuItemSearch, card agent-bo-95423046), read off the main thread as the
    /// menu opens, so typing finds them; never Pilot's own. A drive route already listed as a bound action keeps its one row.
    private func provideMenuItems(listed: [MenuEntry]) {
        appMenus = [:]
        boundMenuRoutes = Set(listed.compactMap { if case .action(let id) = $0.target, id.hasPrefix("drive.menu:") { id } else { nil } })
        guard let app = previousApp else { return }
        readAppMenu(app)
    }

    /// The menu items of the running app a root search's best match is, or an app alias names ("gx new terminal", T40),
    /// once typing pauses for 0.3 s, so typing any running app's name lists its actions, not only the front app's (Sven,
    /// 1.0.1: "ghostex" listed one); each app's menu bar read once a menu. A closed app's come from its saved menu bar
    /// (MenuCache, T41), Return launching it first.
    private func provideAppMenu() {
        appMenuRead?.cancel()
        guard let model, model.nav.branch == nil, let bundle = Self.menuApp(of: model.nav), appMenus[bundle] == nil else { return }
        appMenuRead = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, self.model === model else { return }
            if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundle }) { self.readAppMenu(app) }
            else { self.readSavedMenu(bundle) }
        }
    }

    /// The app whose menu bar the root wants read: an app alias's, else the best match's while it runs or has a saved one.
    private static func menuApp(of nav: MenuNavigator) -> String? {
        if let app = nav.scopedApp { return app }
        guard let best = nav.rows.first, case .app(let bundle) = best.target, best.running || MenuCache.shared.saved.contains(bundle) else { return nil }
        return bundle
    }

    /// A closed app's saved menu bar (T41), its rows listed beside those read before; nothing when it has none.
    private func readSavedMenu(_ bundle: String) {
        guard let model, appMenus[bundle] == nil else { return }
        appMenus[bundle] = []
        let bound = boundMenuRoutes, name = AppsModule.displayName(bundle)
        Task { [weak self] in
            guard let menu = await MenuCache.shared.menu(of: bundle) else { return }
            let rows = await Task.detached(priority: .userInitiated) {
                MenuItemSearch.entries(menu.items, bundle: bundle, app: name, except: bound)
            }.value
            guard let self, self.model === model else { return }
            self.list(rows, of: bundle, in: model)
            mlog.notice("menu: \(rows.count) saved menu items for \(bundle, privacy: .public)")
        }
    }

    /// One app's menu items listed beside those of the apps read before.
    private func list(_ rows: [MenuEntry], of bundle: String, in model: MenuModel) {
        appMenus[bundle] = rows
        model.nav.provide(.menuItem, appMenus.keys.sorted().flatMap { appMenus[$0] ?? [] })
    }

    /// One app's menu bar read off the main thread (AXMenuItems.read's bound), its rows listed beside those read before.
    private func readAppMenu(_ app: NSRunningApplication) {
        guard let model, let bundle = app.bundleIdentifier, bundle != Bundle.main.bundleIdentifier, appMenus[bundle] == nil else { return }
        appMenus[bundle] = []
        let pid = app.processIdentifier, name = app.localizedName, bound = boundMenuRoutes, started = Date()
        Task { [weak self] in
            let rows = await Task.detached(priority: .userInitiated) {
                MenuItemSearch.entries(AXMenuItems.read(pid: pid), bundle: bundle, app: name, except: bound)
            }.value
            guard let self, self.model === model else { return }
            self.list(rows, of: bundle, in: model)
            mlog.notice("menu: \(rows.count) menu items for \(bundle, privacy: .public) in \(Int(-started.timeIntervalSinceNow * 1000)) ms")
        }
    }

    /// What is selected in the app Sven was in, read off the main thread after the menu is up (SelectionActions, spec
    /// launcher-best T11): over selected text Translate, Ask AI and Do something with the selection… lead the root; over Finder's
    /// files a search finds their actions, and Dress selected folders and Reset folder icons with folders among them
    /// (P43); Do something with the buffered files… leads while the buffer holds any. Nothing read is logged.
    private func provideSelection() {
        guard let model else { return }
        let front = previousApp, commands = AICommandBook.shared.commands.map { (id: $0.id, title: $0.title) }
        Task { [weak self] in
            let read = await SelectionActions.read(front: front)
            let folders = read.folders
            let designs = folders.isEmpty ? [] : await Task.detached(priority: .userInitiated) { FolderDesigns.rows(folders) }.value
            guard self?.model === model else { return }
            SelectionActions.held = read.held
            model.nav.provide(.selection, designs + SelectionActions.rows(read.held, buffer: SelectionActions.buffer, commands: commands))
        }
    }

    /// Files whose name holds the search, from Pilot's file index, best first; only in the Files view (Search files
    /// picked, or Tab to Files; card agent-bo-95422968), from the second typed character (MenuNavigator.fileQuery), with
    /// its filters (N5). Each keystroke or filter step there replaces the search before it. Under the name hits, images
    /// whose words hold the search, from the text index (Homy-style Files), which answers while the helper is stopped.
    private func searchFiles(_ ask: FileSearch.Ask?) {
        guard let model else { return }
        guard let ask else {
            FileIndex.shared.cancel()
            return model.nav.provide(.file, [])
        }
        MemoryLog.used(.files)
        FileIndex.shared.search(ask) { [weak self] files in
            guard let self, self.model === model else { return }
            guard let files else { return model.nav.provide(.file, [MenuEntries.allowFullDiskAccess(search: ask.text)]) }
            // More than are listed, so the filters still leave ten.
            let text = ImageTextReader.shared.search(ask.text, limit: FileSearch.textHits * 4).map { ($0.path, $0.modified, $0.words) }
            let rows = MenuEntries.files(files, text: text, ask: ask, home: NSHomeDirectory())
            model.nav.provide(.file, rows)
            mlog.notice("menu: \(files.count) files and \(rows.count - files.count) by their words for \"\(ask.text, privacy: .public)\"\(ask.filters == FileFilters() ? "" : " filtered", privacy: .public)")
        }
    }

    /// The emoji the typed words mean, name or start, typos too, at the root only (EmojiSearch, card agent-bo-95422931);
    /// after the picker's alias ("em funny", T37) the words after it.
    private func searchEmoji(_ query: String) {
        guard let model else { return }
        model.nav.provide(.emoji, model.nav.branch == nil ? EmojiSearch.entries(for: model.nav.emojiWords ?? query, in: Self.emoji, picks: model.nav.frecency,
                                                                                favourites: model.nav.favourites.rows) : [])
    }
    /// Trigger › Emoji's grid (P39): the most used (P52), then gemoji's categories, or what the words find; only the category
    /// ⌘P picked.
    private func provideEmojiGrid(_ query: String) {
        guard let model, model.nav.branch == .emoji else { return }
        // Most used repeats emoji the categories hold: only Line's grid draws cells by place; another layout's list
        // keys its rows by target, so it gets none.
        let picks = model.hasLineChips ? frecency ?? Frecency() : Frecency()
        model.nav.provide(.emoji, home: .emoji, EmojiGrid.entries(for: query, in: Self.emoji, picks: picks, category: model.emojiCategory))
    }

    /// A sum, a conversion, money, a time zone or a date (Calculator, cards agent-bo-95422933 and agent-bo-95423047) or a
    /// reminder (Reminders, card agent-bo-95422935) typed at the root answers as the first row (RootAnswers); Ask AI and
    /// Search the web follow every root search's best match (MenuNavigator.fallbacks).
    private func answer(_ query: String) {
        guard let model else { return }
        model.nav.provide(.answer, model.nav.branch == nil
                          ? RootAnswers.entries(for: query, now: .now, links: QuicklinkBook.shared.links, scripts: scripts,
                                                extensions: extensions, rates: rates) : [])
    }

    /// The default browser's engine for the Search the web row, read off the main thread; the row names it once read.
    private func readWebSearch() {
        let browser = WebSearchReader.defaultBrowser(), known = webSearchStamp, kept = webSearch
        Task { [weak self] in
            let (stamp, choice) = await Task.detached(priority: .userInitiated) { () -> (String, WebSearchReader.Choice) in
                let access = FileIndex.hasFullDiskAccess()
                let stamp = WebSearchReader.stamp(browser: browser, fullDiskAccess: access)
                if stamp == known, let kept { return (stamp, kept) }
                return (stamp, WebSearchReader.read(browser: browser, fullDiskAccess: access))
            }.value
            guard let self, let model = self.model else { return }
            self.webSearch = choice
            self.webSearchStamp = stamp
            model.nav.webVia = choice.via
        }
    }

    /// The cached rates at once, then fetched again when they are 12 hours old; a sum typed meanwhile is answered again.
    private func refreshRates() {
        Task { [weak self] in
            self?.rates = await RatesStore.standard.state
            let fresh = await RatesStore.standard.refresh()
            guard let self, fresh != rates else { return }
            rates = fresh
            mlog.notice("menu: rates from \(fresh?.rates.date ?? "nowhere", privacy: .public)\(fresh?.offline == true ? ", offline" : "")")
            if let query = model?.nav.query { answer(query) }
        }
    }
    /// Inside Trigger → Stickers and GIFs (card agent-bo-95423130): the GIFs folder's pictures read as the branch opens,
    /// narrowed by what is typed.
    private func searchStickers(_ query: String) {
        guard let model, model.nav.branch == .stickers else { return }
        var rows = Stickers.entries(for: query, files: stickerFiles)
        // GIPHY's rows, once the key is read: its answer for this very text, or the row that asks for a key.
        switch giphyKey {
        case .reading: break
        case .missing, .refused: rows.append(Giphy.keyRow(refused: giphyKey == .refused, query: query))
        case .ready:
            if let found = giphyFound, found.query == Self.typed(query), found.kind == model.giphyKind {
                rows += Giphy.entries(found.gifs, query: query)
            }
        }
        model.nav.provide(.sticker, home: .stickers, rows)
    }
    enum GiphyKeyState: Equatable { case reading, missing, refused, ready(String) }
    private static func typed(_ query: String) -> String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// GIPHY's GIFs or stickers (the bar's tab) for the text in Stickers and GIFs (story 164), trending before anything is
    /// typed, once typing pauses for 0.3 s: the search, then every new preview, before the rows show, so none lands bare. A
    /// newer keystroke, leaving the branch or closing the menu cancels it and its requests; no key, nothing asked.
    private func searchGiphy(_ query: String) {
        giphySearch?.cancel()
        guard let model, model.nav.branch == .stickers, case .ready = giphyKey else { return }
        let typed = Self.typed(query), kind = model.giphyKind
        guard giphyFound?.query != typed || giphyFound?.kind != kind else { return }
        giphyPage?.cancel()
        giphySearch = fetchGiphy(typed, kind: kind, offset: 0)
    }

    /// `gif ` and words at the root (T39, Sven 2026-11-04: "gif funny"), or Stickers and GIFs' own alias: the branch opens
    /// on GIPHY's GIFs searching the words, Escape going back to the root; the search waits for the pause as typed there.
    private func openGifs(_ query: String) {
        guard let words = model?.nav.gifWords else { return }
        go(soon: MenuNavigator.Spot(branch: .stickers, query: words, rooted: .stickers), from: query) { $0.giphyKind = .gifs }
    }

    /// The menu at `spot` once onQuery is done, not from inside it, where the other providers still read this query at
    /// the root; nothing when Sven typed on or left the root meanwhile. `first` readies the model before it moves.
    private func go(soon spot: MenuNavigator.Spot, from query: String, first: @escaping (MenuModel) -> Void = { _ in }) {
        DispatchQueue.main.async { [weak model] in
            guard let model, model.nav.branch == nil, model.nav.query == query else { return }
            first(model)
            model.nav.go(to: spot)
        }
    }

    /// A branch's alias and words at the root ("sys wifi", T40; "kill chrome" opens Activity, T42) open that branch
    /// searching the words, Escape going back to the root, as `def` and `gif` do; Finder's alias opens the
    /// Files view searching them (T42).
    private func openAliasedBranch(_ query: String) {
        guard let nav = model?.nav else { return }
        if let spot = nav.scopedBranch { go(soon: spot, from: query) }
        if let words = nav.scopedFiles {
            DispatchQueue.main.async { [weak model] in
                guard let model, model.nav.branch == nil, model.nav.query == query else { return }
                model.nav.show(.file)
                model.nav.query = words
            }
        }
    }

    /// GIPHY's next page once the list is scrolled to within `Giphy.pageAhead` rows of its end (row `index` shown), up
    /// to `Giphy.most` results: appended after the shown ones, a GIF already listed left out, the selection kept.
    private func moreGiphy(near index: Int) {
        guard let model, model.nav.branch == .stickers, index >= model.nav.rows.count - Giphy.pageAhead,
              let found = giphyFound, let next = found.next, found.query == Self.typed(model.nav.query), found.kind == model.giphyKind,
              giphyPage == nil else { return }
        giphyPage = fetchGiphy(found.query, kind: found.kind, offset: next)
    }

    /// One page of GIPHY's answer, then every new preview, before the rows show, so none lands bare; the first page
    /// (`offset` 0) after typing pauses for 0.3 s replaces what was found, a later one is added to it; a later one that
    /// fails ends the paging, so scrolling never asks again.
    private func fetchGiphy(_ typed: String, kind: Giphy.Kind, offset: Int) -> Task<Void, Never>? {
        guard let model, case .ready(let key) = giphyKey else { return nil }
        let rating = PilotFolders.shared.giphyRating
        return Task { [weak self] in
            defer { if offset > 0, let self, self.model === model { giphyPage = nil } }
            if offset == 0 { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            do {
                let page = try await Giphy.search(typed, key: key, kind: kind, rating: rating, offset: offset)
                let shown = Set(offset > 0 ? self?.giphyFound?.gifs.map(\.id) ?? [] : [])
                let gifs = page.gifs.filter { !shown.contains($0.id) }
                let previews = await Giphy.previews(gifs.filter { AppsModule.webThumbnail($0.id) == nil })
                guard !Task.isCancelled, let self, self.model === model else { return }
                AppsModule.keepWebThumbnails(previews)
                // A new search drops the pages the last one was scrolled to, as closing the menu does.
                if offset == 0 { AppsModule.dropWebThumbnails(giphyFound?.gifs.dropFirst(Giphy.limit).map(\.id).filter { id in !gifs.contains { $0.id == id } } ?? []) }
                giphyFound = (typed, kind, (offset > 0 ? giphyFound?.gifs ?? [] : []) + gifs, page.next)
                mlog.notice("menu: GIPHY lists \(gifs.count) \(kind.rawValue, privacy: .public) from \(offset) for \"\(typed, privacy: .public)\", \(previews.count) new previews")
            } catch Giphy.Failure.refused {
                guard let self, self.model === model else { return }
                giphyKey = .refused
                mlog.error("menu: GIPHY refused the key")
            } catch {
                guard !Task.isCancelled else { return }
                if offset > 0, let self, self.model === model { giphyFound?.next = nil }
                mlog.error("menu: GIPHY search failed: \(Giphy.describe(error), privacy: .public)")
                return
            }
            self?.searchStickers(model.nav.query)
        }
    }
    /// gemoji's list in Resources, read off the main thread when the menu first opens, so the first keystroke never waits.
    nonisolated private static let emoji = BundledJSON.load("emoji", log: mlog, empty: [Emoji]()) { try EmojiSearch.parse($0) }

    /// Inside Install or Search packages, once typing pauses for 0.3 s (N9): every source at once (InstallSearcher, a
    /// second or two; a repeat is cached), its rows grouped under their sources after the catalogue's own matches; a
    /// newer keystroke cancels the older search, its requests and its brew processes.
    private func searchInstall(_ query: String) {
        installSearch?.cancel()
        guard let model else { return }
        guard MenuLayout.searchesInstall(model.nav.branch), InstallSearch.Query(query) != nil else {
            if installShown { model.nav.provide(.package, home: .homebrew, []) }
            installShown = false
            return
        }
        // Searching shows at once, before the pause, so the list never says Nothing matches while sources are asked.
        let q = InstallSearch.Query(query)!
        model.nav.provide(.package, home: .homebrew, MenuEntries.searching(q, waiting: InstallSearcher.sources))
        installShown = true
        installSearch = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            // Read once the typing pauses, not per keystroke.
            let hint = Helper.searchHint(installed: Helper.installed())
            // Each source's rows land as it answers, the rest still named on the Searching row.
            // A newer keystroke or a closed menu cancels this task, so a late answer lands nowhere.
            let found = await InstallSearcher.search(query) { [weak model] progress in
                await MainActor.run {
                    guard !Task.isCancelled, let model else { return }
                    model.nav.provide(.package, home: .homebrew, MenuEntries.found(progress.groups, query: q, waiting: progress.waiting, hint: hint))
                }
            }
            guard !Task.isCancelled, let found, let self, self.model === model else { return }
            let rows = MenuEntries.found(found.groups, query: found.query, hint: hint)
            model.nav.provide(.package, home: .homebrew, rows)
            mlog.notice("menu: Install's search lists \(rows.count) for \"\(query, privacy: .public)\": \(rows.prefix(3).map(\.title).joined(separator: ", "), privacy: .public)")
        }
    }

    /// Inside Trigger → Translate, or at the root after "tr " or "translate " (card agent-bo-95422932), once typing pauses
    /// for 0.25 s: Apple's on-device translation by Setup's language pair; a newer keystroke cancels the older translation.
    private func translate(_ query: String) {
        translation?.cancel()
        guard let model else { return }
        // The answer belongs to the text it translated: any change drops it, so leaving and reopening Translate, or
        // typing on, never shows (or copies) an old translation.
        model.nav.provide(.answer, home: .translate, [])
        let atRoot = model.nav.branch == nil
        if atRoot, Translate.text(after: query)?.isEmpty == true { Task { await translator.warm() } }
        // The root keeps detecting (Q291); Translate's line may have picked From, and its chips show the source.
        let from = atRoot ? nil : model.translateFrom
        guard let text = Translate.query(for: query, in: model.nav.branch) else { return model.translateSource = from }
        let pair = model.translatePair
        if !atRoot { model.translateSource = from }
        translation = Task { [weak self, translator] in
            try? await Task.sleep(for: .milliseconds(250))
            // The chips' source, read once typing pauses, as the translation reads it.
            if !atRoot, from == nil, text.count >= MenuNavigator.minimumQuery { model.translateSource = Translate.direction(for: text, pair: pair).source }
            guard !Task.isCancelled, let rows = await translator.rows(for: text, pair: pair, from: from) else { return }
            guard !Task.isCancelled, let self, self.model === model else { return }
            model.nav.provide(.answer, home: .translate, rows)
            mlog.notice("menu: translate \(text.count) characters\(atRoot ? " at the root" : ""), \(rows.first?.detail ?? "nothing", privacy: .public)")
        }
    }

    /// Define (Q596): `def ` or `define ` at the root opens it with the rest typed, Escape going back to the root; inside,
    /// once typing pauses for 0.25 s, the Mac's dictionary answers at once, a word it lacks is tried in English when it is
    /// in another language, and the online dictionary's synonyms follow (FreeDictionary). A newer keystroke cancels the
    /// older look-up, so the newest word wins and no request goes out per keystroke.
    private func define(_ query: String) {
        definition?.cancel()
        guard let model else { return }
        if model.nav.branch == nil, let rest = Define.text(after: query) {
            // Not from inside onQuery: the other providers still read this query at the root.
            DispatchQueue.main.async { [weak model] in
                guard let model, model.nav.branch == nil, model.nav.query == query else { return }
                model.nav.go(to: MenuNavigator.Spot(branch: .define, query: rest, rooted: .define))
            }
            return
        }
        guard let word = Define.word(for: query, in: model.nav.branch) else {
            model.define = nil
            return model.nav.provide(.answer, home: .define, [])
        }
        if model.define?.typed != word { model.define = nil }
        let pair = model.translatePair, version = GeneralPage.shortVersion
        definition = Task { [weak self, weak model, translator] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let model else { return }
            // A word in another language with no English entry is defined in English: "efímero" as ephemeral.
            var shown = DefineShown(typed: word, word: word, entry: await MacDictionary.entry(word))
            let source = Translate.direction(for: word, pair: pair).source
            if shown.entry == nil, source != "en",
               let english = await Self.translated(word, from: source, to: "en", with: translator), let entry = await MacDictionary.entry(english) {
                shown = DefineShown(typed: word, word: english, entry: entry, from: Translate.name(source))
            }
            guard !Task.isCancelled, self != nil, model.nav.branch == .define else { return }
            // The Mac's meanings show at once; the translation and the online synonyms land as each answers. A word it
            // lacks says so at once, then lists what it may have meant, each with its entry for the pane.
            var translation: (language: String, text: String)?, synonyms: [String]?, suggestions: [String] = []
            @MainActor func provide() {
                model.define = shown
                model.nav.provide(.answer, home: .define, Define.rows(word: shown.word, entry: shown.entry, synonyms: synonyms,
                                                                       translation: translation, suggestions: suggestions))
            }
            provide()
            if shown.entry == nil {
                let guessed = await MacDictionary.suggestions(word, count: Define.shownSuggestions)
                guard !Task.isCancelled, model.nav.branch == .define else { return }
                for suggestion in guessed { model.defineGlossary[suggestion.word.lowercased()] = suggestion.entry }
                suggestions = guessed.map(\.word)
                if !suggestions.isEmpty { provide() }
            }
            mlog.notice("menu: define \(word.count) characters, \(shown.entry?.senses.count ?? 0) senses\(shown.from.map { ", from \($0)" } ?? "", privacy: .public)")
            let asking = shown.entry != nil, looked = shown.word
            async let asked: [String] = asking ? FreeDictionary.synonyms(for: looked, version: version) : []
            let other = pair.home == "en" ? pair.other : pair.home, language = shown.from == nil ? other : source
            translation = await Self.translated(shown.word, from: "en", to: language, with: translator).map { (Translate.name(language), $0) }
            guard !Task.isCancelled, model.nav.branch == .define else { return }
            if translation != nil { provide() }
            let found = await asked
            guard !Task.isCancelled, model.nav.branch == .define else { return }
            shown.asking = false
            synonyms = asking ? found : nil
            provide()
            // The synonyms' own first meanings, for the picked row in full; each from the Mac, at once.
            for synonym in found.prefix(Define.shownSynonyms) where model.defineGlossary[synonym.lowercased()] == nil {
                guard !Task.isCancelled, let entry = await MacDictionary.entry(synonym) else { continue }
                model.defineGlossary[synonym.lowercased()] = entry
            }
        }
    }

    /// `text` in `target` by Apple's on-device translation, through the menu's one translator; nil when that language
    /// is not on this Mac or it fails.
    private static func translated(_ text: String, from source: String, to target: String, with translator: TranslateRunner) async -> String? {
        guard source != target, let pair = TranslatePair(home: target, other: source),
              case .copy(let out)? = await translator.rows(for: text, pair: pair, from: source)?.first?.target else { return nil }
        return out
    }

    /// Define's keys and buttons (DefineKeys): the picked row pasted into the app the menu opened over, a word defined in
    /// its place, or the word said in Pilot's voice.
    private func defineAct(_ act: DefineKeys.Act, _ model: MenuModel) {
        switch act {
        case .paste:
            guard case .copy(let text)? = model.nav.selected?.target else { return }
            paste(text, "definition")
        case .define(let word):
            model.nav.query = word
        case .say:
            guard let word = model.define?.entry?.word ?? model.define?.word else { return }
            ReadAloud.shared.read(service: word)
        }
    }

    /// The two grids show and search only their own rows, so a menu opened straight into one leaves the root's unread until
    /// Sven goes there.
    static func showsOnlyItsOwn(_ branch: MenuBranch?) -> Bool { branch == .emoji || branch == .stickers }

    /// The providers that fill a branch as it opens: Remove's and Update's (from any of their categories too, where Escape
    /// back from a confirm lands), Clean's rows; Translate warms its model.
    /// `opening`: the menu opened straight into `branch` (an action, a button, a widget, a link), not a step inside it.
    func branchOpened(_ branch: MenuBranch?, opening: Bool = false) {
        if !Self.showsOnlyItsOwn(branch) { mayOpenSettings() }
        if let grid = unreadFrom, !Self.showsOnlyItsOwn(branch), let engine = Engine.shared, let model {
            unreadFrom = nil
            let entries = readEntries(engine)
            model.nav = navigator(entries, branch: nil).standing(as: model.nav, leaving: grid)
            readRoot(engine, listed: entries)
        }
        // The tools a scan's kinds follow, looked for once per menu.
        if let model, model.tools == nil, branch?.browsed == .remove || branch?.browsed == .update || MenuLayout.searchesInstall(branch) {
            model.tools = MenuScan.tools()
        }
        if branch?.browsed == .remove { loadRemove() }
        if branch?.browsed == .update { loadUpdate() }
        if branch == .clean { loadClean(caller: opening ? "the menu opened at Clean via \(RunCaller.name)" : "a pick in the menu") }
        if branch == .translate {
            model?.nav.provide(.answer, home: .translate, [])
            Task { await translator.warm() }
        }
        // Define's translation row uses the same model.
        if branch == .define { Task { await translator.warm() } }
        if branch == .emoji { provideEmojiGrid(model?.nav.query ?? "") }
        if branch == .emoji { MemoryLog.used(.emoji) } else if branch == .stickers { MemoryLog.used(.stickers) }
        if branch == .reminders { model?.nav.provide(.action, home: .reminders, Reminders.rows(ReminderScheduler.shared.list, now: .now)) }
        if branch != .stickers { giphySearch?.cancel(); giphyPage?.cancel(); giphyPage = nil }
        if branch == .activity {
            watchActivity()
        } else {
            activityWatch?.cancel()
            activityWatch = nil
            // A force quit armed in Activity is never carried back into it.
            model?.forceArmed = nil
            model?.activityNote = nil
        }
        if branch == .stickers, let model {
            model.nav.provide(.file, home: .stickers, [Stickers.folderRow])
            searchStickers(model.nav.query)
            // The GIPHY key off the main thread, as the Keychain may be slow to answer; then trending or the search.
            giphyKey = .reading
            Task { [weak self] in
                let key = await Task.detached { Giphy.key() }.value
                guard let self, self.model === model, model.nav.branch == .stickers else { return }
                giphyKey = key.map(GiphyKeyState.ready) ?? .missing
                searchStickers(model.nav.query)
                searchGiphy(model.nav.query)
            }
            // Read off the main thread with each new picture's thumbnail, as the folder can be big; made first, so Open
            // the GIFs folder has one to show.
            let known = AppsModule.thumbnailPaths
            Task { [weak self] in
                let (files, thumbnails) = await Task.detached {
                    try? PilotFolder.makeFolder(Stickers.folder)
                    let files = Stickers.files(in: Stickers.folder)
                    let thumbnails = files.filter { !known.contains($0.path) }.compactMap { f in Stickers.thumbnail(of: f.path).map { (f.path, $0) } }
                    return (files, thumbnails)
                }.value
                guard let self, self.model === model else { return }
                AppsModule.keepThumbnails(thumbnails)
                stickerFiles = files
                searchStickers(model.nav.query)
            }
        }
        if branch == .notes { model?.nav.provide(.action, home: .notes, Notes.rows(NotesPanel.shared.notes())) }
        if branch == .canvases { model?.nav.provide(.action, home: .canvases, CanvasLauncher.rows()) }
        // History reads its newest pages; any other branch, or the root, drops the pages a search or History listed (T9).
        provideHistory(model?.nav.query ?? "")
        if branch == .snippets { provideSnippets(model?.nav.query ?? "") }
        if branch == .capture { provideCaptures() }
    }

    /// The Capture branch's newest captures (CP10), read off the main thread; Return opens one in the editor.
    private func provideCaptures() {
        let folder = CaptureSettingsStore.shared.folder(.capture)
        Task { [weak self] in
            let listed = await Task.detached { CaptureFiles.recent(captures: folder, recordings: folder, limit: 10) }.value
            guard let self, self.model?.nav.branch == .capture else { return }
            self.model?.nav.provide(.file, home: .capture, CaptureFiles.menuRows(listed))
        }
    }

    /// Snippets' rows (card agent-bo-95423044), again as Sven types: one that takes an argument reads it from the search.
    private func provideSnippets(_ query: String) {
        model?.nav.provideSnippets(SnippetLibrary.shared.snippets, query: query)
    }

    /// A typed keyword whose snippet takes an argument: the menu opens on Snippets with its name typed, so Sven types
    /// the argument and Return pastes it into the app he was in.
    func askArgument(for snippet: Snippet) { open(typing: "\(snippet.name) ", in: .snippets) }

    /// The menu, opened afresh in `branch` (the root by default) with `query` typed: a bound script asking for its
    /// arguments (card agent-bo-95423048) and a snippet's keyword asking for its argument.
    func open(typing query: String, in branch: MenuBranch? = nil) {
        if Self.opensInPilot(branch, typing: query) { return }
        DispatchQueue.main.async {
            if self.panel != nil { self.close(restoreFocus: false) }
            self.toggleNow(branch: branch)
            self.model?.nav.query = query
        }
    }

    /// Remove's rows, read again only when Homebrew's folders changed since the last read, then shown in the model's order;
    /// their sizes follow (card agent-bo-95423022), measured again when a closed menu cut the last measure short.
    private func loadRemove() {
        let stamp = InstallModule.removeStamp()
        guard removeLoad == nil, let model else { return showRemove() }
        if let cached = removeRows, cached.stamp == stamp {
            showRemove()
            if !measured {
                removeLoad = Task { [weak self] in await self?.measureRemove(cached.rows, stamp: stamp, for: model) }
            }
            return
        }
        removeLoad = Task { [weak self] in
            let read = await self?.readRemoveRows()
            guard !Task.isCancelled, let self, self.model === model else { return }
            guard let rows = read else {
                removeLoad = nil
                return model.failed(in: .remove, "Pilot could not read Homebrew's list. Open Remove again to try once more.")
            }
            removeRows = (stamp, rows)
            measured = false
            showRemove()
            let pilot = rows.count(where: \.pilot), needed = rows.count(where: \.needed)
            mlog.notice("menu: Remove lists \(rows.count) (\(pilot) by Pilot, \(needed) needed by others), first: \(rows.first.map(\.name) ?? "-", privacy: .public)")
            await measureRemove(rows, stamp: stamp, for: model)
        }
    }

    /// The sizes, measured while the rows show; a row Sven is on stays selected. Closing the menu cancels the walks.
    private func measureRemove(_ rows: [RemoveRow], stamp: [Date?], for model: MenuModel) async {
        let sized = await InstallModule.measure(rows)
        guard !Task.isCancelled, self.model === model, removeRows?.stamp == stamp else { return }
        removeLoad = nil
        removeRows = (stamp, sized)
        measured = true
        showRemove()
        mlog.notice("menu: Remove measured \(sized.count(where: { $0.size != nil })) of \(sized.count)")
    }

    /// Update's rows from the shared check (InstallModule.updates), kept between menus: brew outdated plain and with
    /// --greedy-auto-updates and uv's outdated tools first, then macOS, the App Store, npm, bun and cargo (story 118),
    /// all read-only. A check left running by a closed menu is joined, not run again.
    private func loadUpdate() {
        let checker = InstallModule.updates
        // Without Homebrew there is no list to read (Q556): Install Homebrew, not a check that can only fail.
        guard Helper.homebrew.path() != nil else { return model?.nav.provide(.package, home: .update, UpdateList.noHomebrew()) ?? () }
        guard updateLoad == nil, let model else { return showUpdate() }
        masInstalled = Helper.mas.path() != nil
        if checker.current != nil { seeUpdates(); showUpdate() }
        guard checker.checking || checker.current == nil else { return }
        let shown = checker.current != nil
        updateLoad = Task { [weak self] in
            if !shown {
                let read = await checker.check()
                guard !Task.isCancelled, let self, self.model === model else { return }
                guard let rows = read else {
                    updateLoad = nil
                    return model.failed(in: .update, "Pilot could not read Homebrew's list of updates. Open Update again to try once more.")
                }
                seeUpdates()
                showUpdate()
                logUpdate("Update lists", rows)
            }
            let all = await checker.checked()
            guard !Task.isCancelled, let self, self.model === model else { return }
            updateLoad = nil
            seeUpdates()
            showUpdate()
            logUpdate("Update lists all", all ?? [])
        }
    }

    private func seeUpdates() {
        updatesSeen = (UpdateList.visible(updateRows ?? [], includeSelfUpdating: includeSelfUpdating).count, .now)
    }

    private func logUpdate(_ what: String, _ rows: [UpdateRow]) {
        let shown = UpdateList.visible(rows, includeSelfUpdating: includeSelfUpdating)
        mlog.notice("menu: \(what, privacy: .public) \(shown.count): \(shown.map { "\($0.item.key) \($0.from)→\($0.to)" }.joined(separator: ", "), privacy: .public)")
    }

    private func showUpdate() {
        guard let model, let rows = updateRows else { return }
        model.nav.provide(.package, home: .update, UpdateList.entries(rows, includeSelfUpdating: includeSelfUpdating, masInstalled: masInstalled))
    }

    /// Return in Update: a row asks to update it with its exact command (a pinned one asks to unpin instead), Update all
    /// asks with the command for everything outdated but macOS, and the switch flips self-updating casks in or out.
    private func update(_ pick: UpdateList.Pick) {
        // Install Homebrew and Reports have no rows behind them: Update without Homebrew lists only these.
        switch pick {
        case .installHomebrew:
            close(restoreFocus: false)
            return InstallModule.install(.homebrew)
        case .reports:
            close(restoreFocus: false)
            return AppWindowController.shared.open(AppPlace(.reports))
        default: break
        }
        guard let rows = updateRows else { return }
        switch pick {
        case .selfUpdating:
            includeSelfUpdating.toggle()
            mlog.notice("menu: Update \(self.includeSelfUpdating ? "includes" : "leaves out", privacy: .public) apps that update themselves")
        case .all:
            guard let command = UpdateList.all(rows, includeSelfUpdating: includeSelfUpdating) else {
                mlog.notice("menu: Update all with nothing outdated, nothing run")
                let shown = UpdateList.visible(rows, includeSelfUpdating: includeSelfUpdating)
                return HUD.tip(shown.isEmpty ? "Everything is up to date" : "Only macOS updates and pinned formulae are left. Pick each one yourself")
            }
            close(restoreFocus: false)
            let going = UpdateList.allRows(rows, includeSelfUpdating: includeSelfUpdating)
            return InstallModule.confirm("Update all", command) { InstallModule.runUpdate("Update all", command, rows: going) }
        case .installMas:
            close(restoreFocus: false)
            return InstallModule.install(.mas)
        case .row(let key):
            guard let row = rows.first(where: { $0.item.key == key }),
                  let command = UpdateList.command([row], includeSelfUpdating: true) else { return }
            close(restoreFocus: false)
            let title = "Update \(row.item.name)"
            return InstallModule.confirm(title, command) { InstallModule.runUpdate(title, command, rows: [row]) }
        case .unpin(let key):
            guard let row = rows.first(where: { $0.item.key == key }) else { return }
            close(restoreFocus: false)
            return InstallModule.unpin(row)
        case .installHomebrew, .reports: return
        }
        showUpdate()
    }

    /// Clean's rows: Mole's preview, kept between menus (CleanPreviewer), or Install Mole when it is missing (with
    /// Homebrew when that is missing too).
    private func loadClean(caller: String) {
        let mole = CleanModule.mole != nil
        if !mole || CleanModule.previewer.ready != nil {
            return showClean(CleanModule.previewer.ready, mole: mole, homebrew: mole || Helper.homebrew.path() != nil)
        }
        guard cleanLoad == nil else { return }
        cleanLoad = Task { [weak self] in
            let preview = await CleanModule.previewer.preview(caller: caller)
            guard !Task.isCancelled, let self else { return }
            cleanLoad = nil
            guard let preview else { return model?.failed(in: .clean, "Mole's preview did not finish. Open Clean again to try once more.") ?? () }
            showClean(preview, mole: true)
            mlog.notice("menu: Clean lists \(preview.items.count) items, \(preview.total ?? "no total", privacy: .public)")
        }
    }

    private func showClean(_ preview: CleanPreview?, mole: Bool, homebrew: Bool = true) {
        model?.nav.provide(.action, home: .clean, CleanMenu.entries(preview, mole: mole, homebrew: homebrew,
                                                                    unticked: CleanModule.previewer.unticked, home: CleanModule.home))
    }

    private func showRemove() {
        guard let model, let rows = removeRows?.rows else { return }
        model.nav.provide(.package, home: .remove, RemoveList.entries(RemoveList.sorted(rows, model.removeOrder)))
    }

    private func close(restoreFocus: Bool) {
        unreadFrom = nil
        FileIndex.shared.cancel()
        FileThumbnails.shared.clear()
        translation?.cancel()
        installSearch?.cancel()
        installShown = false
        appMenuRead?.cancel()
        appMenus = [:]
        giphySearch?.cancel()
        giphyPage?.cancel()
        giphyPage = nil
        activityWatch?.cancel()
        activityWatch = nil
        // The pages scrolled to are dropped with the menu; the first stays, so trending opens without fetching it again.
        AppsModule.dropWebThumbnails(giphyFound?.gifs.dropFirst(Giphy.limit).map(\.id) ?? [])
        giphyFound = nil
        removeLoad?.cancel()
        removeLoad = nil
        updateLoad?.cancel()
        updateLoad = nil
        cleanLoad?.cancel()
        cleanLoad = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        keyMonitor = nil
        resignObserver = nil
        endFirstFrame()
        sizer = nil
        if let model { MenuAsk.leave(model, stop: false, search: false) }
        panel?.orderOut(nil)
        panel = nil
        // A live picker's source and every view waiting under it stop with the panel.
        source?.close()
        source = nil
        model?.popAll().forEach { $0.close() }
        model = nil
        // A picker that closes without a pick says so; run(_:) clears this first when a row was picked.
        let cancelled = onCancel
        onCancel = nil
        logPicks = true
        onPick = nil
        if restoreFocus, let previousApp {
            WindowFocus.handingBack(to: previousApp)
            previousApp.activate()
        }
        putAway()
        mlog.notice("menu closed")
        cancelled?()
    }

    /// The menu's key for a key code, nil when the search field gets it: ← and → with Option, Command or Shift are always
    /// the field's, to move or select in the text (card agent-bo-95423021), so only plain ← goes up a branch and → opens one;
    /// plain ones with text typed come back from the navigator to the field too (Sven 2026-10-12).
    static func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags, numbers: Bool = false, controlMoves: Bool = false) -> MenuNavigator.Key? {
        let plainArrow = flags.isDisjoint(with: [.command, .option, .shift])
        // Hub's Ctrl+N and Ctrl+P move down and up, as the launchers its layout follows do (launcher-familiar).
        if controlMoves, flags.contains(.control), flags.isDisjoint(with: [.command, .option, .shift]) {
            if code == 45 { return .down }
            if code == 35 { return .up }
        }
        // ⌘1 to ⌘9 run the rows that wear them (MenuModel.numbersRun); `numbers` is false in the Files view, which keeps them.
        if numbers, flags.contains(.command), flags.isDisjoint(with: [.shift, .option, .control]), let n = Self.digits.firstIndex(of: code) {
            return .number(n + 1)
        }
        return switch code {
        case 126: .up
        case 125: .down
        case 36, 76: flags.contains(.command) ? .commandReturn : .return
        case 53: .escape
        // ⌫ goes up a browsed folder on an empty search (FolderBrowse); the navigator hands any other back to the field.
        case 51 where flags.isDisjoint(with: [.command, .option, .control, .shift]): .deleteBackward
        case 123 where plainArrow: .left
        case 124 where plainArrow: .right
        case 48: flags.contains(.shift) ? .backTab : .tab
        case 49 where flags.isDisjoint(with: [.command, .option, .control]): .space
        case 40 where flags.contains(.command): .commandK
        // ⌘1, ⌘2, ⌘3: the Files view's Kind, Where and When (N5); ⇧ steps back. ⌘⇧.: Show hidden, as Finder's.
        case 18 where flags.contains(.command): .filter(.kind, back: flags.contains(.shift))
        case 19 where flags.contains(.command): .filter(.place, back: flags.contains(.shift))
        case 20 where flags.contains(.command): .filter(.when, back: flags.contains(.shift))
        case 47 where flags.contains([.command, .shift]): .toggleHidden
        default: nil
        }
    }

    /// The key codes of 1 to 9 on the number row.
    static let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    /// A key the panel's monitor offers first (HUD.searchKey): true when the menu takes it, false when it is the search
    /// field's.
    func handle(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ characters: String? = nil) -> Bool {
        if let model, model.ask != nil { return MenuAsk.key(code, flags, in: model, panel: panel) { [weak self] in self?.close(restoreFocus: true) } }
        // An extension row's action key (To-do B) wins over the menu's own: ⌥↑ moves the row, never the selection.
        if let model, !flags.isDisjoint(with: [.command, .option, .control]), model.nav.actions == nil, let row = model.nav.selected,
           let index = row.ownKeys?.firstIndex(where: {
               $0?.matches(code: code, command: flags.contains(.command), option: flags.contains(.option), control: flags.contains(.control),
                           shift: flags.contains(.shift)) == true
           }) {
            return apply(.own(index, row), from: model.nav.branch)
        }
        // A chip's list (Emoji's categories, Translate's languages) takes every key while it is open (MenuChips).
        if let model, model.chip != nil { return model.chipKey(code, flags, characters) }
        if let model, model.hasLineChips, model.nav.actions == nil, chipKey(model, code, flags) { return true }
        // Define's own keys (DefineKeys): Return pastes, → defines a synonym, ⌘Return says the word.
        if let model, model.showsDefine, model.nav.actions == nil, let act = DefineKeys.act(code, flags, on: model.nav.selected) {
            defineAct(act, model)
            return true
        }
        guard let model, let key = Self.key(code, flags, numbers: model.numbersRun, controlMoves: model.look == .hub) else { return false }
        if model.nav.actions == nil, gridKey(model, key) { return true }
        // Shift+Tab flips these two-way and cycled lists as Tab does.
        let tab = key == .tab || key == .backTab
        if tab, model.nav.branch == .stickers, !model.nav.isList, model.nav.actions == nil {
            model.pickGiphy(model.giphyKind.next)
            return true
        }
        if tab, model.nav.branch?.browsed == .remove {
            model.removeOrder = model.removeOrder.next
            showRemove()
            mlog.notice("menu: Remove sorted by \(model.removeOrder.title, privacy: .public)")
            return true
        }
        if model.nav.actions == nil, activityKey(model, key) { return true }
        if model.nav.actions == nil, detailKey(model, key) { return true }
        let before = model.nav.branch, stepped = model.nav.actions != nil
        if key == .commandK, !stepped, let engine = Engine.shared { Self.readActionState(into: &model.nav, engine) }
        let taken = apply(model.nav.handle(key), from: before)
        // Cmd+K on an app reads Remove's rows now, so its Uninstall asks at once (Sven, 2026-12-09).
        if key == .commandK, self.model?.nav.actions?.row.kind == .app { Task { _ = await freshRemoveRows() } }
        // Line: out of Cmd+K's actions the search field takes the keyboard back with its text selected (SwiftUI's focus,
        // MenuView); the next key on its way to the field puts the caret after the text first (beforeTyping).
        if stepped, self.model?.nav.actions == nil { caretPending = true }
        return taken
    }

    /// The line's chips' keys (P39, P40): ⌘P opens Emoji's categories; in Translate Tab and Shift+Tab step From, the
    /// swap and To, Return on one opens its list or swaps, Escape leaves it, ⌘S swaps, and ⌘Return pastes the translation
    /// into the app in front. Any other key leaves the chip for the text.
    private func chipKey(_ model: MenuModel, _ code: UInt16, _ flags: NSEvent.ModifierFlags) -> Bool {
        let command = flags.contains(.command)
        switch model.nav.branch {
        case .emoji where code == 35 && command:
            model.openEmojiCategories?()
            return true
        case .translate:
            switch code {
            case 48: model.stepChip(flags.contains(.shift) ? -1 : 1)
            case 36 where command, 76 where command: pasteTranslation(model)
            case 36 where model.chipFocus != nil, 76 where model.chipFocus != nil: model.pressChip()
            case 53 where model.chipFocus != nil: model.chipFocus = nil
            case 1 where command: model.swapLanguages()
            default:
                model.chipFocus = nil
                return false
            }
            return true
        default: return false
        }
    }

    /// Activity's keys (Q399): ⌘Return force quits the current row once pressed twice on it, and any other key but Return
    /// forgets that and the foot's note; in About Escape closes the menu.
    private func activityKey(_ model: MenuModel, _ key: MenuNavigator.Key) -> Bool {
        // About is a page to read, as Omarchy's is: Escape closes the menu, not back to the root (Q443).
        if model.showsAbout, key == .escape { return apply(.close, from: model.nav.branch) }
        guard model.nav.branch == .activity, !model.nav.isList else { return false }
        if key == .commandReturn {
            if case .process(let id)? = model.nav.selected?.target { quitProcess(id, force: true) }
            return true
        }
        if key != .return { model.forceArmed = nil; model.activityNote = nil }
        return false
    }

    /// ⌘Return on an extension's detail (pilot-1-1 T9, Q639): its page in the window, the menu closed; nothing when it has
    /// no page.
    private func detailKey(_ model: MenuModel, _ key: MenuNavigator.Key) -> Bool {
        guard key == .commandReturn, model.nav.shownDetail != nil else { return false }
        guard let id = model.nav.selected?.extensionPage else { return true }
        close(restoreFocus: false)
        AppWindowController.shared.openExtensionPage(id)
        return true
    }

    /// Activity's rows while it shows (Q399): what the last read holds at once, then a read every 3 s, as the Activity page
    /// reads, until another branch opens or the menu closes.
    private func watchActivity() {
        guard activityWatch == nil, let model else { return }
        let monitor = ActivityMonitor.shared
        if monitor.hasRead { provideActivity(model) }
        activityWatch = Task { [weak self, weak model] in
            while !Task.isCancelled {
                await monitor.refresh()
                guard let self, let model, self.model === model, model.nav.branch == .activity, !Task.isCancelled else { return }
                self.provideActivity(model)
                try? await Task.sleep(for: ActivityMonitor.interval, tolerance: .milliseconds(300))
            }
        }
    }

    private func provideActivity(_ model: MenuModel) {
        let monitor = ActivityMonitor.shared
        model.activityRead = monitor.hasRead
        model.nav.provide(.action, home: .activity, Activity.screenEntries(monitor.snapshot, quitting: monitor.quitting))
    }

    /// Return on an Activity row asks it to quit, as the Activity page's Quit; ⌘Return forces it, the second press on the
    /// same row, since a forced app loses what it had not saved. The menu stays open on the list, which says Quitting… on
    /// the row until a read no longer lists it; a row Pilot may not quit says why in the foot instead.
    private func quitProcess(_ id: String, force: Bool) {
        guard let model else { return }
        let monitor = ActivityMonitor.shared
        guard let row = monitor.snapshot.row(id) else { model.activityNote = "That one has already quit"; return }
        if let refusal = Activity.refusal(row, force: force) { model.activityNote = refusal; return }
        if force, model.forceArmed != id {
            model.forceArmed = id
            model.activityNote = "Press ⌘↵ again to force \(row.name) to quit. You lose what it has not saved"
            return
        }
        model.forceArmed = nil
        guard monitor.quit(row, force: force) else {
            model.activityNote = "\(row.name) has already quit, or macOS doesn't let Pilot quit it"
            return
        }
        model.activityNote = nil
        provideActivity(model)
    }

    /// The emoji grid's keys (P39): the arrows move in two dimensions, ← and → too while text is typed; ⌘Return copies
    /// the emoji instead of typing it.
    private func gridKey(_ model: MenuModel, _ key: MenuNavigator.Key) -> Bool {
        guard model.hasLineChips, model.nav.branch == .emoji, !model.nav.rows.isEmpty else { return false }
        switch key {
        case .up, .down, .left, .right:
            if let to = EmojiGrid.move(from: model.nav.selection, key, sections: model.nav.rows.map(\.section)) { model.nav.point(at: to) }
            return true
        case .commandReturn:
            guard let row = model.nav.selected, case .emoji(let glyph) = row.target else { return true }
            record(row, from: model.nav)
            copy(glyph)
            mlog.notice("menu: copied an emoji")
            return true
        default: return false
        }
    }

    /// ⌘Return in Translate: the translation goes in where Sven was through that app's own Paste (as Quick AI's fix
    /// does, SelectionEdit.menuPaste), his clipboard back after; copied instead when the app has no Paste.
    private func pasteTranslation(_ model: MenuModel) {
        guard case .copy(let text)? = model.nav.rows.first?.target else { return }
        paste(text, "translation")
    }

    /// `text` pasted into the app the menu opened over, once it is in front again; copied when it has no Paste.
    private func paste(_ text: String, _ what: String) {
        let previous = previousApp
        close(restoreFocus: true)
        runWhenFrontmost(previous, what) {
            guard let app = previous else { return SystemModule.copy(text) }
            Task {
                guard await SelectionEdit.menuPaste(app.processIdentifier, text) else {
                    SystemModule.copy(text)
                    return HUD.tip("Copied, because \(app.localizedName ?? "that app") has no Paste")
                }
                mlog.notice("menu: pasted \(text.count) characters of \(what, privacy: .public) into \(app.bundleIdentifier ?? "?", privacy: .public)")
            }
        }
    }

    /// Runs as a key goes on to the search field (HUD.searchKey), once after Escape out of Cmd+K: the query SwiftUI's
    /// refocus selected whole becomes a caret after it, so the letter adds instead of replacing it; a caret or part Sven
    /// put himself stays (HUD.caretToEnd).
    func beforeTyping() {
        guard caretPending else { return }
        caretPending = false
        HUD.caretToEnd(in: panel)
    }

    #if DEBUG
    /// A test's menu: `model` in `panel`, as show() would hold them, without the engine, the key monitor or the resign
    /// observer (LineKeysTests drives HUD.searchKey with handle and beforeTyping itself).
    func adopt(_ model: MenuModel, in panel: NSPanel) {
        self.model = model
        self.panel = panel
        caretPending = false
    }
    #endif

    /// What a key or a click (card agent-bo-95422994) came to; false when the key is the search field's.
    private func apply(_ outcome: MenuNavigator.Outcome, from before: MenuBranch?) -> Bool {
        guard let model else { return false }
        if model.nav.branch != before { mlog.notice("menu: \(model.nav.branch.map { "into \($0.rawValue)" } ?? "up to the root", privacy: .public)") }
        switch outcome {
        case .handled: return true
        case .ignored: return false
        case .close: if !pop() { close(restoreFocus: true) }
        case .run(let entry):
            if let source { follow(source.pick(entry, action: 0)) } else { run(entry) }
        case .own(let index, let entry): if let source { follow(source.pick(entry, action: index)) }
        case .reveal(let entry): reveal(entry)
        case .act(let action, let entry): perform(action, on: entry)
        case .preview(let entry):
            guard case .file(let path) = entry.target else { break }
            close(restoreFocus: false)
            FileActions.preview(path)
        case .back(let spot): if !pop() { reopen(spot) }
        case .toggle(let entry): toggle(entry)
        }
        return true
    }

    /// Space on a switch (S1): its action runs with the menu left open, the app Sven was in still frontmost under the
    /// non-activating panel; the row already shows its new state, and the states are read again a second later, so a
    /// refused or linked one shows the truth. A stopgap: an action cannot say when it has landed (dark mode goes through
    /// System Events), so the read waits a while instead.
    private func toggle(_ entry: MenuEntry) {
        guard case .action(let id) = entry.target, let model else { return }
        record(entry, from: model.nav)
        mlog.notice("menu: toggle \(LinkToken.redact(id), privacy: .public) with the menu open")
        RunCaller.with("menu") { Engine.shared?.action(id)?.run() }
        switchRead?.cancel()
        switchRead = Task { [weak self, weak model] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let model, self?.model === model else { return }
            model.nav.switches(SystemModule.switchStates())
        }
    }

    /// A Cmd+K action the navigator leaves to the panel (card agent-bo-95422968). Opening never gets here: the navigator
    /// picks the row.
    private func perform(_ action: RowAction, on entry: MenuEntry) {
        // A menu item's key names its title path (T41 review), a browser page's its address (T9): private.
        if Self.isPrivate(entry) {
            mlog.notice("menu: \(action.rawValue, privacy: .public) on \(LinkToken.redact(entry.frecencyKey ?? "a row"), privacy: .private)")
        } else {
            mlog.notice("menu: \(action.rawValue, privacy: .public) on \(LinkToken.redact(entry.frecencyKey ?? "a row"), privacy: .public)")
        }
        switch (action, entry.target) {
        case (.showInFinder, _): reveal(entry)
        case (.copyPath, .app(let bundle)): copy(AppsModule.url(forBundle: bundle)?.path)
        case (.copyPath, .file(let path)): copy(path)
        case (.openWith, .file(let path)): FileActions.openWith([URL(filePath: path)])
        case (.convert, .file(let path)): ConvertFiles.offer([URL(filePath: path)])
        // A note goes to the notes' Trash at once, with Undo's tip (Sven, 2026-12-13).
        case (.trash, .note(.open(let id))): NotesPanel.shared.trash(id)
        // A canvas (spec canvas T8): to the Trash at once, its window closed first; the list read again.
        case (.trash, .canvas(let id)): Task { await CanvasLauncher.trash(id); branchOpened(.canvases) }
        case (.newCanvas, _): close(restoreFocus: false); CanvasLauncher.newCanvas()
        case (.rename, .canvas(let id)): close(restoreFocus: false); CanvasLauncher.rename(id)
        case (.duplicate, .canvas(let id)): Task { await CanvasLauncher.duplicate(id); branchOpened(.canvases) }
        case (.pin, .canvas(let id)), (.unpin, .canvas(let id)): CanvasLauncher.pin(id); branchOpened(.canvases)
        // A note found as a file goes as a note does: to the notes' Trash with its pin, and never Scratch.
        case (.trash, .file(let path)):
            if let id = NotesPanel.shared.noteID(path) { NotesPanel.shared.trash(id) } else { FileActions.trash(path) }
        // An app (Sven, 2026-12-09): Remove's ask for that app at once, never a search of Remove to find it in.
        case (.uninstall, .app(let bundle)):
            close(restoreFocus: false)
            uninstall(entry.title, bundle)
        // An installed extension (story 158): asked as the catalogue asks.
        case (.uninstall, _):
            guard let id = entry.extensionID else { return }
            close(restoreFocus: false)
            ExtensionCatalogueMenu.askUninstall(id, title: entry.title)
        case (.copyBundleID, .app(let bundle)): copy(bundle)
        case (.openApp, _):
            guard let bundle = entry.app else { return }
            close(restoreFocus: false)
            RunCaller.with("menu") { _ = AppsModule.open(bundle: bundle) }
        case (.copyID, .action(let id)): copy(id)
        case (.copyTitle, _): copy(entry.title)
        case (.copyEmoji, .emoji(let glyph)):
            if let model { record(entry, from: model.nav) }
            copy(glyph)
        // Pilot's dock shown, as its right-click menu's Keep in Dock and Remove from Dock (DockSettings.keep and unpin).
        case (.addToDock, .app(let bundle)), (.removeFromDock, .app(let bundle)):
            guard let dock = Engine.shared?.dock, let url = AppsModule.url(forBundle: bundle) else { return }
            close(restoreFocus: true)
            let pin = DockPin(bundleID: bundle, url: url, name: entry.title)
            if action == .addToDock { dock.keep(pin, in: dock.settings.shown?.id) } else { dock.settings.unpin(pin.key, dock: dock.currentPins) }
        case (.addToOtherDock, .app(let bundle)): addToOtherDock(entry.title, bundle)
        case (.hide, .app(let bundle)):
            close(restoreFocus: previousApp?.bundleIdentifier != bundle)
            NSRunningApplication.runningApplications(withBundleIdentifier: bundle).forEach { $0.hide() }
        case (.moveToWorkspace, .app(let bundle)):
            moveToWorkspace(entry.title, bundle)
        case (.quit, .app(let bundle)), (.forceQuit, .app(let bundle)):
            close(restoreFocus: previousApp?.bundleIdentifier != bundle)
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundle) {
                _ = action == .quit ? app.terminate() : app.forceTerminate()
            }
        // The navigator changed its own copy; the book takes the one row, so a change from the pilot command stays.
        case (.favourite, _), (.unfavourite, _):
            guard let key = entry.frecencyKey else { return }
            FavouriteBook.shared.set(key, action == .favourite)
        case (.resetRanking, _):
            guard let key = entry.frecencyKey else { return }
            do { _ = try resetRanking(key) } catch { mlog.error("menu: frecency not saved: \(error, privacy: .public)") }
        case (.setBind, .app(let bundle)): editBind(AppsModule.openID(bundle: bundle))
        case (.setBind, .action(let id)): editBind(id)
        case (.setAlias, _): editAlias(entry)
        case (.newSnippet, _):
            close(restoreFocus: false)
            SnippetsEditor.openNew()
        default: break
        }
    }

    /// Uninstall on an app (Sven, 2026-12-09): its own row in Remove's rows, kept or read now (joined when Cmd+K
    /// already started the read), asked as Return on that row in Remove asks: a cask through brew, an App Store app with
    /// the administrator's prompt, its leftovers after. An app Remove does not list, or a list that could not be read,
    /// goes the old way: Remove searched for it, which says why.
    private func uninstall(_ name: String, _ bundle: String) {
        guard let path = AppsModule.url(forBundle: bundle)?.path(percentEncoded: false) else { return HUD.tip("\(name) is not installed") }
        let started = ContinuousClock.now
        Task {
            guard let row = await freshRemoveRows().flatMap({ RemoveList.row(forApp: path, in: $0) }) else {
                mlog.notice("menu: uninstall \(bundle, privacy: .public): not in Remove's rows, Remove searched")
                return open(typing: name, in: .remove)
            }
            mlog.notice("menu: uninstall \(bundle, privacy: .public) as \(row.key, privacy: .public), asked after \(started.duration(to: .now), privacy: .public)")
            InstallModule.remove(row)
        }
    }

    /// Remove's rows while Homebrew's folders are as they were (InstallModule.removeStamp), else read once and kept, as
    /// Remove keeps them; a read under way is joined. Nil when Homebrew's list could not be read.
    private func freshRemoveRows() async -> [RemoveRow]? {
        let stamp = InstallModule.removeStamp()
        if let kept = removeRows, kept.stamp == stamp { return kept.rows }
        let rows = await readRemoveRows()
        if let rows, removeRows?.stamp != stamp {
            removeRows = (stamp, rows)
            measured = false
        }
        return rows
    }

    /// Remove's rows read from Homebrew and the disk, one read at a time: a caller while one is under way joins it.
    private func readRemoveRows() async -> [RemoveRow]? {
        let read = removeRead ?? Task { await InstallModule.removeRows() }
        removeRead = read
        defer { if removeRead == read { removeRead = nil } }
        return await read.value
    }

    /// Add to another dock on an app: a picker of the docks not shown that lack it, the pick keeping it there.
    private func addToOtherDock(_ name: String, _ bundle: String) {
        guard let dock = Engine.shared?.dock, let url = AppsModule.url(forBundle: bundle) else { return }
        let pins = dock.currentPins, pin = DockPin(bundleID: bundle, url: url, name: name)
        let docks = dock.settings.others.filter { set in !dock.settings.pinned(pins, of: set).contains { $0.key == pin.key } }
        let rows = docks.map { MenuEntry(title: $0?.name ?? DockSet.all, target: .action(DockActions.showPrefix + DockSet.key($0?.id))) }
        pick(rows, title: "Add \(name) to") { row in
            guard let index = rows.firstIndex(of: row) else { return }
            dock.keep(pin, in: docks[index]?.id)
        }
    }

    /// Move to workspace on a running app: a picker of the tiler's workspaces, the pick sending its windows there as the
    /// dock's Move to workspace sends them.
    private func moveToWorkspace(_ name: String, _ bundle: String) {
        guard let lists = DesktopLists.live else { return }
        let workspaces = lists.tiler.workspacesWhileTiling
        let rows = workspaces.map { MenuEntry(title: DockMenuItem.workspaceTitle($0), target: .action("workspace.go:\($0)")) }
        pick(rows, title: "Move \(name) to") { row in
            guard let index = rows.firstIndex(of: row) else { return }
            Task {
                do { _ = try await lists.drops.send(bundle, to: workspaces[index]) } catch {
                    mlog.error("menu: move \(bundle, privacy: .public) to \(workspaces[index], privacy: .public): \(String(describing: error), privacy: .public)")
                }
            }
        }
    }

    private func copy(_ text: String?) {
        guard let text else { return }
        close(restoreFocus: true)
        SystemModule.copy(text)
    }

    /// Set alias (card agent-bo-95423037): the app window on Defaults with the Aliases editor open on the row.
    private func editAlias(_ row: MenuEntry) {
        guard let key = row.frecencyKey else { return }
        close(restoreFocus: false)
        AppWindowController.shared.open(AppPlace(.aliases), editAlias: Alias(key: key, alias: "", title: row.title))
    }

    /// Set Hyper bind: the app window on Binds with the bind editor open on the action.
    private func editBind(_ action: String) {
        close(restoreFocus: false)
        AppWindowController.shared.open(AppPlace(.binds), editBind: action)
    }

    private func run(_ entry: MenuEntry) {
        if let picked = onPick {
            // A picker's row and what was typed, as `record` logs a menu pick (card agent-bo-95422756).
            if logPicks { mlog.notice("menu: picked \(entry.title, privacy: .public) for \"\(self.model?.nav.query ?? "", privacy: .public)\"") }
            else { mlog.notice("menu: picked a row") }
            onCancel = nil
            close(restoreFocus: false)
            return picked(entry)
        }
        let previous = previousApp, spot = model?.nav.spot
        if let nav = model?.nav { record(entry, from: nav) }
        Self.$origin.withValue(spot) { run(entry, previous: previous) }
    }

    /// A menu row runs with `origin` set to where the menu stood, so a picker it opens can go back there.
    private func run(_ entry: MenuEntry, previous: NSRunningApplication?) {
        switch entry.target {
        case .app(let bundle):
            close(restoreFocus: false)
            mlog.notice("menu: open \(bundle, privacy: .public) \(RunCaller.with("menu") { AppsModule.open(bundle: bundle) } ? "opened" : "not installed", privacy: .public)")
        // A browser's bookmark or history page (T9): opened in that browser with nothing logged but the browser.
        case .action(let id) where entry.kind == .bookmark || entry.kind == .history:
            close(restoreFocus: false)
            mlog.notice("menu: a browser page opened in \(BrowserReader.open(id) ?? "no browser", privacy: .public)")
        // Another app's menu item (provideAppMenu): that app comes forward, then its item is pressed.
        case .action(let id) where entry.kind == .menuItem && entry.app != previous?.bundleIdentifier:
            guard let bundle = entry.app, let route = DriveRoute(id: id) else { return }
            close(restoreFocus: false)
            mlog.notice("menu: \(bundle, privacy: .public)'s menu item, the app brought forward")
            DriveModule.open(bundle, then: route)
        // Clipboard history's alias and words ("cb invoice", T42): the history opens searching them.
        case .action(let id) where id == ClipboardHistory.actionID && model?.nav.clipboardWords != nil:
            let words = model?.nav.clipboardWords
            close(restoreFocus: true)
            runWhenFrontmost(previous, id) { ClipboardHistory.shared.toggle(searching: words) }
        // Do something with the selection the menu opened over (T11): with that app in front again, as an action runs.
        case .action(let id) where SelectionActions.owns(id):
            close(restoreFocus: true)
            let web: (String) -> Void = { [weak self] text in
                let choice = self?.webSearch ?? WebSearchReader.read(browser: WebSearchReader.defaultBrowser(), fullDiskAccess: FileIndex.hasFullDiskAccess())
                WebSearchReader.open(text, with: choice)
            }
            let frontmost: (@escaping () -> Void) -> Void = { [weak self] body in self?.runWhenFrontmost(previous, id, body) }
            frontmost { SelectionActions.run(id, web: web, frontmost: frontmost) }
        case .action(let id):
            close(restoreFocus: true)
            runWhenFrontmost(previous, id) { RunCaller.with("menu") { Engine.shared?.action(id)?.run() } }
        case .window(let id):
            close(restoreFocus: false)
            focusWindow(id)
        case .remove(.row(let key)):
            guard let row = removeRows?.rows.first(where: { $0.key == key }) else { return }
            close(restoreFocus: false)
            InstallModule.remove(row)
        case .update(let pick):
            update(pick)
        case .clean(.path(let id)):
            // A tick flips in place; the part, Clean ticked and its size follow.
            CleanModule.previewer.toggle(id)
            showClean(CleanModule.previewer.ready, mole: true)
        case .clean(let pick):
            if !pick.staysOpen { close(restoreFocus: false) }
            CleanModule.pick(pick)
        case .package(let key):
            close(restoreFocus: false)
            InstallModule.pick(key)
        case .file(let path) where CapturesModule.isCapture(path):
            close(restoreFocus: false)
            CapturesModule.edit(path)
        case .file(let path):
            close(restoreFocus: false)
            mlog.notice("menu: open file \(path, privacy: .public) \(NSWorkspace.shared.openShowing(URL(fileURLWithPath: path)) ? "opened" : "not opened", privacy: .public)")
        case .copy(let text):
            close(restoreFocus: true)
            SystemModule.copy(text)
            mlog.notice("menu: copied \(text.count) characters")
        case .emoji(let emoji):
            // Typed, not pasted, so the clipboard keeps what Sven copied.
            close(restoreFocus: true)
            runWhenFrontmost(previous, "emoji") { Post.text(emoji) }
        case .sticker(.giphy(let gif)):
            // The download starts at the pick, the paste once the app Sven was in is in front again.
            close(restoreFocus: true)
            let file = Task.detached { try await Giphy.download(gif) }
            runWhenFrontmost(previous, "gif") { StickerPaster.paste(gif, file: file) }
        case .sticker(let sticker):
            close(restoreFocus: true)
            runWhenFrontmost(previous, "sticker") { StickerPaster.paste(sticker) }
        case .reminder(.set(let seconds, let text)):
            close(restoreFocus: true)
            ReminderScheduler.shared.add(text, in: seconds)
            HUD.tip("Reminder set: \(text)")
        case .reminder(.cancel(let id)):
            ReminderScheduler.shared.cancel(id)
            branchOpened(.reminders)
        case .snippet(let pick):
            guard let snippet = SnippetLibrary.shared.snippet(pick.id) else { return }
            // Its argument is asked for first: the search takes it after the name.
            if snippet.needsArgument, pick.argument == nil { model?.nav.query = "\(snippet.name) "; return }
            close(restoreFocus: true)
            runWhenFrontmost(previous, "snippet") { SnippetLibrary.shared.paste(pick) }
        case .note(.open(let id)):
            close(restoreFocus: false)
            NotesPanel.shared.show(note: id)
        case .canvas(let id):
            close(restoreFocus: false)
            CanvasLauncher.open(id)
        case .note(.append(let text)):
            close(restoreFocus: true)
            NotesPanel.shared.append(text)
        case .ask(let question):
            if let model, MenuAsk.start(question, in: model, panel: panel) { return }
            close(restoreFocus: true)
            AIChatPanel.shared.show(sending: question)
        case .calendarEvent(let event):
            // Added in place: Calendar is never opened, its access asked the first time as Show events asks it.
            close(restoreFocus: true)
            guard let calendar = Engine.shared?.barSources.readings.calendar else { return }
            Task { HUD.tip(await calendar.add(event), seconds: 3) }
        case .searchWeb(let query):
            let choice = webSearch ?? WebSearchReader.read(browser: WebSearchReader.defaultBrowser(), fullDiskAccess: FileIndex.hasFullDiskAccess())
            close(restoreFocus: false)
            WebSearchReader.open(query, with: choice)
            mlog.notice("menu: search the web with \(choice.via, privacy: .public)")
        case .openURL(let url):
            close(restoreFocus: false)
            NSWorkspace.shared.openShowing(url)
            mlog.notice("menu: open a typed web address")
        case .openPage(let place):
            close(restoreFocus: false)
            AppWindowController.shared.open(place)
        case .newSnippet(let text):
            close(restoreFocus: false)
            SnippetsEditor.openNew(text: text)
            mlog.notice("menu: new snippet\(text.isEmpty ? "" : " of the typed text", privacy: .public)")
        case .process(let id):
            quitProcess(id, force: false)
        case .allowFullDiskAccess:
            close(restoreFocus: false)
            SystemModule.openFullDiskAccess()
        case .branch, .searchFiles, .searchInstall: break
        }
    }

    /// The action acts on whatever is focused, so it runs once the app Sven was in is frontmost again (AGENTS.md: check
    /// focus first), checked every 50 ms for a second; never on another app's window.
    /// `id` names what runs in the log: an action's id, or "emoji".
    /// The wait is a task, so `origin` carries through it.
    private func runWhenFrontmost(_ app: NSRunningApplication?, _ id: String, tries: Int = 20, _ body: @escaping () -> Void) {
        let front = NSWorkspace.shared.frontmostApplication
        // A menu item's route names its title path (T41 review): private.
        let menuItem = id.hasPrefix("drive.menu:")
        guard let app, front?.processIdentifier != app.processIdentifier else {
            if menuItem { mlog.notice("menu: run \(LinkToken.redact(id), privacy: .private) in \(front?.bundleIdentifier ?? "?", privacy: .public)") }
            else { mlog.notice("menu: run \(LinkToken.redact(id), privacy: .public) in \(front?.bundleIdentifier ?? "?", privacy: .public)") }
            body()
            return
        }
        guard tries > 0 else {
            if menuItem {
                return mlog.error("menu: \(LinkToken.redact(id), privacy: .private) not run, \(app.bundleIdentifier ?? "?", privacy: .public) did not come back to the front")
            }
            return mlog.error("menu: \(LinkToken.redact(id), privacy: .public) not run, \(app.bundleIdentifier ?? "?", privacy: .public) did not come back to the front")
        }
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            runWhenFrontmost(app, id, tries: tries - 1, body)
        }
    }

    /// Switches to the window's workspace and focuses it, after a short pause that lets the panel give up the keyboard
    /// first (spike test 7). The panel is non-activating, so 50 ms is enough; the tiler's 0.3 s settle felt like lag
    /// (feel audit F18, Sven's yes 2026-11-28).
    private func focusWindow(_ id: Int) {
        guard let tiler = Engine.shared?.observers.tiler else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            await tiler.perform("menu.focusWindow:\(id)") { try await $0.run(.focusWindow(id: id)) }
        }
    }

    /// A row whose title or key names what another app holds (a menu item, a browser's page), logged only privately.
    static func isPrivate(_ entry: MenuEntry) -> Bool { [.menuItem, .bookmark, .history].contains(entry.kind) }

    /// Stores the pick and logs the order it was picked from, so a ranking change shows in the log.
    private func record(_ entry: MenuEntry, from nav: MenuNavigator) {
        guard let key = entry.frecencyKey else { return }
        frecency?.record(key, at: .now, query: Self.learnedQuery(nav))
        guard let picks = frecency else { return }
        saveFrecency(picks)
        let top = nav.rows.prefix(3).map(\.title).joined(separator: ", ")
        // An app's menu item names what the app holds now and then (T41 review), a bookmark the page it keeps (T9): their
        // titles and keys stay out of the public log.
        guard !Self.isPrivate(entry), !nav.rows.prefix(3).contains(where: Self.isPrivate) else {
            return mlog.notice("menu: picked \(LinkToken.redact(key), privacy: .private) from \(top, privacy: .private), frecency \(picks.score(key, now: .now))")
        }
        mlog.notice("menu: picked \(LinkToken.redact(key), privacy: .public) for \"\(nav.query, privacy: .public)\" from \(top, privacy: .public), frecency \(picks.score(key, now: .now))")
    }

    /// The query a pick teaches (learned abbreviations, spec launcher-best T7): the root search's alone, where
    /// MenuNavigator lists the learned row first; nil in a branch or a picker.
    static func learnedQuery(_ nav: MenuNavigator) -> String? { nav.branch == nil && !nav.isList ? nav.query : nil }

    /// A pick from the pilot command (`pilot menu pick`, T7) on the menu's own copy, as Return makes it, the row never
    /// run; the picks as saved; nil when the file does not read, so nothing is saved over it.
    func recordPick(_ key: String, query: String) throws -> Frecency? {
        guard var picks = frecency else { return nil }
        picks.record(key, at: .now, query: query)
        try frecencyStore.save(picks)
        frecency = picks
        return picks
    }

    /// Reset ranking from the pilot command (CLI W4), on the menu's own copy, so its next pick saves no stale one; the
    /// picks as saved; nil when the file does not read, so nothing is saved over it.
    func resetRanking(_ key: String) throws -> Frecency? {
        guard var picks = frecency else { return nil }
        picks.forget(key)
        try frecencyStore.save(picks)
        frecency = picks
        return picks
    }

    private func saveFrecency(_ picks: Frecency) {
        do { try frecencyStore.save(picks) } catch { mlog.error("menu: frecency not saved: \(error, privacy: .public)") }
    }

    private func reveal(_ entry: MenuEntry) {
        let url: URL? = switch entry.target {
        case .app(let bundle): AppsModule.url(forBundle: bundle)
        case .file(let path): URL(fileURLWithPath: path)
        case .note(.open(let id)): NotesPanel.shared.folder.appending(path: id)
        case .canvas(let id): CanvasLauncher.url(id)
        default: nil
        }
        guard let url else { return }
        close(restoreFocus: false)
        NSWorkspace.shared.revealShowing([url])
        mlog.notice("menu: show \(url.path, privacy: .public) in Finder")
    }
}

/// Keeps the menu's window at its face's size as where Sven is changes it (MenuPanelSize, card agent-bo-95422981): narrow
/// at the root, wide once he types, the top edge and the centre put so the search line never jumps (PilotMenu.fit). In
/// Line the window holds the union of the face's two sizes while the face morphs between them, then the face's own once
/// it has settled (LineMorph); Line draws its own face with no margins round it, so its window is its face.
@MainActor
final class MenuSizer {
    private weak var panel: NSPanel?
    private weak var model: MenuModel?
    /// Whether the face was at the root when the window last took its size: a change is a morph.
    private var atRoot: Bool?
    /// The morph waiting to settle, by number, so a later one supersedes it.
    private var settle = 0
    private(set) var settling = false

    init(panel: NSPanel, model: MenuModel) {
        self.panel = panel
        self.model = model
        follow()
    }

    /// The window at the face's size now, and again whenever the size changes: on the run loop's next pass, as the
    /// observation's change lands after its willSet. Run-loop work (perform, a timer), not the main queue's, so it also
    /// runs while a test pumps the run loop from inside a main-queue job.
    func follow() {
        guard let panel, let model else { return }
        let (face, root) = withObservationTracking {
            (model.instrumentSize, model.atRoot)
        } onChange: { [weak self] in
            RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { self?.follow() } }
        }
        let morph = atRoot.map { $0 != root } ?? false
        atRoot = root
        let frames = LineMorph.window(holding: panel.frame.size, to: face, morph: morph, settling: settling,
                                      reduce: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        PilotMenu.fit(panel, face: frames.now)
        guard let size = frames.settle else { settling = false; return }
        settle += 1
        settling = true
        let number = settle
        let timer = Timer(timeInterval: LineMorph.settle(back: root), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, self.settle == number else { return }
                self.settling = false
                PilotMenu.fit(panel, face: size)
            }
        }
        // On its tick: the window keeps its clear margin only for the morph (one shot, so no repeating timer's tolerance).
        timer.tolerance = 0
        RunLoop.main.add(timer, forMode: .common)
    }
}

/// What fills a live picker (PilotMenu.pick(live:)): it hears each search and hands its rows to `show`, which the panel
/// sets as the picker opens; Return (action 0) or a Cmd+K action on a row is its to answer; the panel closes it as the
/// picker closes.
@MainActor
protocol MenuSource: AnyObject {
    var show: ([MenuEntry]) -> Void { get set }
    func search(_ query: String)
    func pick(_ row: MenuEntry, action: Int) -> MenuPick
    func close()
    /// Asked again with the search as it stands, even when it filters nothing itself (after a run that stays, To-do B);
    /// the row that now stands for `row`, when it is still listed in its section (a row moved), else nil.
    func refresh(keeping row: MenuEntry?) async -> MenuEntry.Target?
    /// What the search holds as the view opens: an ask's text to edit.
    var opening: String { get }
}

extension MenuSource {
    func refresh(keeping row: MenuEntry?) async -> MenuEntry.Target? { nil }
    var opening: String { "" }
}

/// A live picker source's answer to a pick: close the panel then run, push a view with its own source, or nothing.
/// keep: run with the panel open (an action's `stay`), then ask the list again, its search emptied first when `clear`;
/// `back` leaves the view it was picked in first (an ask, answered).
enum MenuPick {
    case close(() -> Void), push(String, any MenuSource), stay
    case keep(clear: Bool, back: Bool, run: () -> Task<Void, Never>?)
}

@Observable @MainActor
final class MenuModel {
    /// The row the pointer is on, by its target; nil over a heading, a gap or outside the list (PointerList.under).
    @ObservationIgnored var underPointer: MenuEntry.Target?
    /// The live views under the one shown, nearest last, each with the source that fills it (card agent-bo-95423244).
    @ObservationIgnored private var below: [(nav: MenuNavigator, source: any MenuSource)] = []

    /// `nav` shown over the current view, which waits under it with `source`.
    func push(_ nav: MenuNavigator, over source: any MenuSource) {
        below.append((self.nav, source))
        // The new view's empty search must not reach the source waiting under it (Moody ZLUB3C6kGZU).
        onQuery = nil
        self.nav = nav
    }

    /// The view under the shown one back as it was; its source, or nil when nothing was pushed.
    func pop() -> (any MenuSource)? {
        guard let last = below.popLast() else { return nil }
        // The pushed view's search must not reach anyone as the old view comes back; the panel attaches its source again.
        onQuery = nil
        nav = last.nav
        return last.source
    }

    /// Every waiting view's source, the stack emptied: the panel closing.
    func popAll() -> [any MenuSource] {
        defer { below = [] }
        return below.map(\.source)
    }

    var nav: MenuNavigator {
        didSet {
            // Ask AI's answer covers the rows: nothing searches for them until it goes (MenuAsk).
            if ask != nil { return MenuAsk.typed(self) }
            // Search to install opens Search packages with the text kept, which its providers search too.
            if nav.query != oldValue.query || nav.branch != oldValue.branch && !nav.query.isEmpty { onQuery?(nav.query) }
            if nav.query != oldValue.query || nav.only != oldValue.only || nav.branch != oldValue.branch
                || nav.fileFilters != oldValue.fileFilters, nav.fileAsk != oldValue.fileAsk { onFileQuery?(nav.fileAsk) }
            if nav.branch != oldValue.branch {
                loadFailed = nil
                onBranch?(nav.branch)
            }
        }
    }
    /// Each change to the search, for the providers that search as Sven types (emoji, answers, Homebrew).
    var onQuery: ((String) -> Void)?
    /// Each change to what the file index is asked (words and filters), nil when it is asked nothing: only the Files
    /// view asks.
    var onFileQuery: ((FileSearch.Ask?) -> Void)?
    /// Each branch opened, for the providers that fill one as it opens (Remove).
    var onBranch: ((MenuBranch?) -> Void)?
    /// A list row came into view (scrolled to, or the list drawn), by its index: Stickers and GIFs asks GIPHY for more
    /// near the end.
    var onRowShown: ((Int) -> Void)?
    /// Why the open branch's provider has no rows (a failed read); cleared when the branch changes.
    private(set) var loadFailed: String?

    /// A provider's failed read, shown only while Sven is still in its branch (Moody's 718 note).
    func failed(in branch: MenuBranch, _ why: String) { if nav.branch == branch { loadFailed = why } }
    /// A click on a row or a Cmd+K action (card agent-bo-95422994): the panel carries out what it came to, as for Return.
    var onClick: ((_ outcome: MenuNavigator.Outcome, _ before: MenuBranch?) -> Void)?
    func click(at index: Int) { let before = nav.branch; onClick?(nav.click(at: index), before) }
    /// A click on an extension detail's block (pilot-1-1 T9): the detail's own action that does the same (its kind, the
    /// title and keys aside) runs as Cmd+K's would; any other runs nothing, so a detail never reaches past what its row
    /// offers.
    func runDetail(_ action: Extension.Item.Action) {
        guard let row = nav.selected, let index = nav.shownDetail?.actions.firstIndex(where: { $0.kind == action.kind }) else {
            return mlog.notice("menu: a detail block's action is not one of the detail's, so it does not run")
        }
        let before = nav.branch
        onClick?(.own(index, row), before)
    }
    func clickAction(at index: Int) { let before = nav.branch; onClick?(nav.clickAction(at: index), before) }

    /// Remove's order, which Tab changes.
    var removeOrder = RemoveList.Order.pilotFirst
    /// The list a chip in the line opened (MenuChips), drawn over the menu; it takes the keys while open.
    var chip: ChipMenu?
    /// Activity's words in the foot: why a row cannot be quit, or the force quit waiting for its second ⌘Return.
    var activityNote: String?
    /// The Activity row the first ⌘Return armed to force quit; nil when none is.
    var forceArmed: String?
    /// Activity's first read has landed, so an empty list means nothing matches, not Reading….
    var activityRead = false
    /// The browsers whose bookmarks the menu's open read (T9), for Bookmarks' empty line; nil until that read lands.
    var bookmarksFrom: [String]?
    /// Emoji's category ⌘P picked (P39); nil shows them all. Kept while the menu is open.
    var emojiCategory: String?
    /// Opens Emoji's category list; the panel sets it, as it knows the list and the picks.
    var openEmojiCategories: (() -> Void)?
    /// Translate's line (P40): the chip Tab is on (0 From, 1 the swap, 2 To; nil the text), the From picked (nil is
    /// Auto, again each menu), the text's source as picked or detected, and the pair as saved.
    var chipFocus: Int?
    var translateFrom: String?
    var translateSource: String?
    var translatePair = TranslatePair.standard
    /// Define's word as shown (DefinePane); nil before a look-up answers. The synonyms' own entries by word, lowercased,
    /// for the picked row in full; and the act a key or button asks of the panel (DefineKeys).
    var define: DefineShown?
    /// Ask AI's answer in the list's place (MenuAsk).
    var ask: MenuAsk?
    var defineGlossary: [String: DictionaryEntry] = [:]
    var defineAct: ((DefineKeys.Act) -> Void)?
    /// The app the menu opened over, by name: the foot's Paste to Messages.
    var frontApp: String?
    /// What Stickers and GIFs asks GIPHY for, which Tab or the bar's chips flip; kept for the next menu.
    var giphyKind = Giphy.Kind(rawValue: MenuModel.kindStore.string(forKey: MenuModel.kindKey) ?? "") ?? .gifs {
        didSet { Self.kindStore.set(giphyKind.rawValue, forKey: Self.kindKey) }
    }
    private static let kindStore = UserDefaults.pilot(), kindKey = "menu.giphyKind"
    /// The bar's tab picked: GIPHY asked again for what is typed.
    func pickGiphy(_ kind: Giphy.Kind) {
        guard kind != giphyKind else { return }
        giphyKind = kind
        mlog.notice("menu: GIPHY shows \(kind.rawValue, privacy: .public)")
        onQuery?(nav.query)
    }
    /// Every window as the menu opened, which Instrument's window rows draw on their workspace's glyph.
    var windows: [AeroWindow] = []
    /// The layer keys; the first one's sign leads a bind's keys in Instrument.
    var layerKeys: [LayerKey] = [.capsLock]

    /// What waits in a root row (Classic's and Line's root): Update with its count, Clean with its size, each only
    /// when it has something.
    var waiting: [MenuEntry] = []

    /// About's cards and mark draw in the list's place (MenuAboutScreen, Q443), unless Cmd+K's actions are over it.
    var showsAbout: Bool { nav.branch == .about && !nav.isList && nav.actions == nil && scan == nil }
    /// Define's rows and entry draw in the list's place (DefinePane), Cmd+K's actions over their corner.
    var showsDefine: Bool { nav.branch == .define && !nav.isList && scan == nil }
    var aboutHeight: CGFloat { MenuAboutScreen.height(displays: NSScreen.screens.count) }

    /// The face's height the menu's screen holds, which the root may grow to so every Go to row shows (T36); nil keeps
    /// the 650 cap (MenuPanelSize.goToTallest). PilotMenu sets it as the panel opens.
    var room: CGFloat?

    /// The launcher's look (`launcher.look`), taken as the menu opens: Column unless the panel sets Hub.
    var look: LauncherLook = .column

    /// Instrument's: as tall as what it lists or a scan's wait says, the most while Cmd+K's actions show or an extension's
    /// detail is read; Hub's one size but where a pane needs more.
    var instrumentSize: CGSize { look == .hub ? hubSize : lineSize }

    /// Hub's (HubMenu): 750 by MenuPanelSize.hubHeight from its first frame, root and search alike, so nothing jumps as
    /// Sven types; a pane takes its own height where it is more.
    private var hubSize: CGSize {
        let fixed = CGSize(width: MenuPanelSize.width, height: MenuPanelSize.hubHeight)
        return paneSize.map { CGSize(width: fixed.width, height: max(fixed.height, $0.height)) } ?? fixed
    }

    /// Line's (LineMenu): Classic's root at 431 wide, else a 750 list as tall as its rows, headings and an answer's card.
    private var lineSize: CGSize {
        if let paneSize { return paneSize }
        if atRoot { return MenuPanelSize.lineRoot(rows: nav.rows.count, headings: nav.homeHeadings.count, room: room) }
        let headings = headings
        let card = cardRoom(headed: headings[0] != nil, row: MenuPanelSize.lineRow)
        return MenuPanelSize.line(shape, rows: nav.rows.count, headings: headings.count, card: card, extra: noMatch ? Self.noMatchRoom : 0,
                                  bar: showsGiphyBar ? GiphyKindBar.instrumentHeight : 0, full: nav.actions != nil || nav.shownDetail != nil || previewWidth > 0)
    }

    /// What stands where the rows were, both looks': an answer, a scan's wait, About, Define, the emoji grid's cells and
    /// the translation's panes (the whole height while a chip's list is open); nil for a list.
    private var paneSize: CGSize? {
        if ask != nil { return MenuPanelSize.line(.wide, rows: 0, headings: 0, full: true) }
        if scan != nil { return MenuPanelSize.line(shape, rows: 0, headings: 0, extra: waitHeight) }
        if showsAbout { return MenuPanelSize.line(shape, rows: 0, headings: 0, extra: aboutHeight) }
        if showsDefine { return MenuPanelSize.line(shape, rows: 0, headings: 0, extra: DefinePane.height) }
        if hasLineChips, nav.actions == nil {
            let room = nav.branch == .translate ? TranslatePanes.height : nav.rows.isEmpty ? 180 : EmojiGridView.height(nav.rows)
            return MenuPanelSize.line(shape, rows: 0, headings: 0, extra: room, full: chip != nil)
        }
        return nil
    }

    /// The search line's words while nothing is typed: `root`'s at the root, "Filter windows…" over a kind Tab lists
    /// whole, else the menu's own (Line's and Hub's).
    func searchPrompt(root: String) -> String {
        if atRoot { return root }
        if searchingRoot, let only = nav.only { return "Filter \(Self.title(of: only).lowercased())…" }
        return branchPrompt ?? prompt
    }

    /// Where Sven is past "Pilot", for the foot of both looks: Pick, Ask AI, Translate's From or To, or the branches.
    var placeCrumbs: [String] {
        if nav.isList { return ["Pick"] }
        if ask != nil { return ["Ask AI"] }
        if let purpose = chip?.purpose, purpose != .emojiCategory { return ["Translate", purpose == .translateFrom ? "From" : "To"] }
        return nav.path.map(\.title)
    }

    /// Line's Files view shows the selected file's preview beside its list (FilePreviewPane), so it takes the full height
    /// whatever the rows: room for the pane, and no jump as results come and go. LineMenu draws the pane by this.
    /// The Canvases branch shows the chosen canvas beside its list the same way (CanvasPreviewPane; spec canvas,
    /// decision 13). Neither over a detail, a scan, Ask AI's answer or an empty list.
    var preview: MenuPreview? {
        guard nav.shownDetail == nil, scan == nil, ask == nil, !nav.rows.isEmpty else { return nil }
        if nav.only == .file { return .file }
        return nav.branch == .canvases ? .canvas : nil
    }

    var previewsFile: Bool { preview == .file }

    /// The width a preview takes beside the list, its hairline included; 0 with none.
    var previewWidth: CGFloat { preview.map { $0.width + 1 } ?? 0 }

    /// What Classic's answer card takes past the row it draws (AnswerCard): its eyebrow unless a heading is already
    /// counted, the card (a colour's swatch and ramp in their inset; 158 for the rest), its insets and a note under it.
    /// Classic's and Line's: `drawn` is the layout's row the card stands in for.
    private func cardRoom(headed: Bool, row drawn: CGFloat) -> CGFloat {
        guard let row = nav.rows.first, let card = answerCard(row, at: 0) else { return 0 }
        let face: CGFloat = if case .colour = card.kind { 118 + 8 + 16 + 24 } else { 158 }
        return (headed ? 0 : MenuPanelSize.instrumentHeading) + face + 10 + (card.note == nil ? 0 : 20) - drawn
    }

    /// What waits in a root branch, as its row says it (Line's and Hub's root): Update's count, Clean's size.
    func waitingNote(_ row: MenuEntry) -> String? {
        guard let detail = waiting.first(where: { $0.target == row.target })?.detail else { return nil }
        return row.target == .branch(.update) ? "\(detail) waiting" : detail
    }

    /// The root's Waiting words: Update with how many updates its last read listed, Clean with what its kept preview
    /// would free; neither when it has nothing, or was not read.
    static func waiting(updates: Int?, clean: String?) -> [MenuEntry] {
        var rows: [MenuEntry] = []
        if let updates, updates > 0 { rows.append(MenuEntry(title: MenuBranch.update.title, target: .branch(.update), detail: String(updates))) }
        if let clean, !clean.isEmpty { rows.append(MenuEntry(title: MenuBranch.clean.title, target: .branch(.clean), detail: clean)) }
        return rows
    }

    /// A rail row clicked: a kind shows as Tab reaching it does; a branch opens as Return on it does, from wherever Sven
    /// is; the search glyph goes back to the root.
    func show(_ kind: MenuEntry.Kind?) { withAnimation(nil) { nav.show(kind) } }
    /// Stickers and GIFs' GIFs | Stickers bar, over its list and not under a detail or a picker.
    var showsGiphyBar: Bool { nav.branch == .stickers && !nav.isList && nav.shownDetail == nil }
    /// How tall Instrument's scan draws at the panel's width, as it measures itself.
    var waitHeight: CGFloat = 330
    /// The menu's own bind ("Hyper+Space" as shipped), which Line's root shows; nil while it has none.
    var ownKey: String?
    /// A root search that found nothing but its search offers (Search to install, Search files): Instrument says so under
    /// them, in this much room.
    var noMatch: Bool { searchingRoot && nav.only == nil && !nav.rows.isEmpty && nav.rows.allSatisfy(\.isOffer) }
    static let noMatchRoom: CGFloat = 76
    /// System or one of its sub-branches, whose rows wear their switches (Space flips them), whatever the panel's shape.
    var inSystem: Bool { !nav.isList && nav.branch?.browsed == .system }
    /// The panel's shape for what it lists (notes › Sizes).
    var shape: MenuPanelSize.Shape { MenuPanelSize.shape(branch: nav.branch, query: nav.query, isList: nav.isList, only: nav.only) }
    init(nav: MenuNavigator) { self.nav = nav }

    /// The command-line tools this Mac has, which a scan's kinds follow (MenuScan.tools); nil until a scan asks.
    var tools: Set<String>?

    /// While a list is still read the panel shows what happens next rather than one line over an empty list (MenuScan):
    /// Clean while Mole previews, Update and Remove (from any of their categories too) before their rows land, Install's
    /// search before any source answered, when its Searching row (and at most an "Add npm to search more" hint after it)
    /// is all it lists and stays the selected one.
    var scan: MenuScan? {
        guard loadFailed == nil, nav.actions == nil, nav.shownDetail == nil, !nav.isList else { return nil }
        if nav.rows.isEmpty, nav.query.isEmpty {
            if nav.branch?.browsed == .clean { return .clean(CleanMenu.waiting(CleanModule.previewer.progress)) }
            if nav.branch?.browsed == .update { return .update }
            if nav.branch?.browsed == .remove { return .remove }
        }
        if MenuLayout.searchesInstall(nav.branch), let row = nav.rows.first, MenuEntries.isSearching(row),
           nav.rows.dropFirst().allSatisfy(MenuEntries.isHelperHint), let query = InstallSearch.Query(nav.query) {
            return .install(query.text, searching: row)
        }
        return nil
    }

    /// An empty list whose rows are still being read (a translation), not one that has none.
    var reading: Bool {
        loadFailed == nil && nav.branch == .translate
            && nav.query.trimmingCharacters(in: .whitespacesAndNewlines).count >= MenuNavigator.minimumQuery
    }

    /// A kind as Tab's tabs name it: "Apps", or "All" for every kind.
    static func title(of kind: MenuEntry.Kind?) -> String { kind.map { $0.rawValue.capitalized + "s" } ?? "All" }

    /// Search packages before two characters are typed (N9).
    static let searchPrompt = "Type a name to search Homebrew, the App Store, GitHub, package tools and the web."

    /// What the menu says when it has no rows.
    var emptyText: String {
        if nav.branch == .homebrew, InstallSearch.Query(nav.query) == nil { return MenuModel.searchPrompt }
        if let loadFailed { return loadFailed }
        if nav.branch == .activity { return activityRead ? "Nothing that is running matches." : "Reading what runs on this Mac…" }
        if nav.branch == .bookmarks, let line = BrowserBookmarks.emptyLine(from: bookmarksFrom, on: BrowserSettings.shared.bookmarks,
                                                                           any: nav.count(home: .bookmarks) > 0) { return line }
        if nav.branch == .reminders, nav.query.isEmpty { return "You have no reminders. To set one, go back and type “20m stretch” or “remind me in 3 days to call mum”." }
        if nav.branch?.browsed == .clean, nav.query.isEmpty { return CleanMenu.waiting(CleanModule.previewer.progress) }
        if nav.branch == .emoji {
            let typed = nav.query.trimmingCharacters(in: .whitespaces)
            if typed.count < MenuNavigator.minimumQuery { return emojiCategory == EmojiGrid.mostUsed ? "You haven't used an emoji yet. The ones you paste or copy show here." : "Nothing matches." }
            return "No emoji for “\(typed)”. Try a word such as heart, party or cat."
        }
        // Card agent-bo-95422979: an empty Translate asks for text instead of reporting a miss.
        if nav.branch == .translate {
            return nav.query.trimmingCharacters(in: .whitespacesAndNewlines).count >= MenuNavigator.minimumQuery
                ? "Translating…" : "Type some text to translate it. Pilot works out the language by itself."
        }
        // The Files view emptied by Search inside (N5) or Tabbed to, and Packages Tabbed to: what typing does.
        if let line = nav.emptyLine { return line }
        if nav.inFiles, nav.shownFileFilters != FileFilters(hidden: nav.fileFilters.hidden) {
            return "Nothing matches. You have filters on. Press ⌘1, ⌘2 or ⌘3 to change them, or click the × on one to remove it."
        }
        return "Nothing matches."
    }
}

extension MenuModel {
    /// A root search: no branch, something typed or a kind Tab shows (Sven 2026-10-12), so the kind tabs show.
    var searchingRoot: Bool { ask == nil && nav.branch == nil && (!nav.query.isEmpty || nav.only != nil) }
    var atRoot: Bool { nav.atRoot }
    /// Whether ⌘1 to ⌘9 run the rows that wear them: the favourites as either look opens (launcher-best T13), and any list
    /// of Column's but the Files view, whose filters they step; never over Cmd+K.
    var numbersRun: Bool { numbered && nav.actions == nil }
    /// Whether rows wear a ⌘ number (MenuNavigator.number(at:)); none does on a first screen without favourites.
    var numbered: Bool { atRoot ? !nav.favouriteRows.isEmpty : look == .column && !nav.inFiles }
    /// A narrow list (the root's, Trigger's, Capture's) shows only the current row's count, key and chevron
    /// (mockup A); the wide ones keep each row's key.
    var quiet: Bool { look == .column && shape == .narrow }
    /// The headings by the index of the row each sits over (MenuGroups); a kind listed whole before anything is typed has
    /// no best match to head, and every window listed whole heads its workspace (frame B2).
    var headings: [Int: MenuGroups.Group] {
        if nav.branch == nil, !nav.isList, nav.query.isEmpty, nav.only == .window { return workspaceHeadings }
        return MenuGroups.headings(of: nav)
    }

    /// "Workspace 2" over the first window of each workspace, as the provider lists them by workspace.
    private var workspaceHeadings: [Int: MenuGroups.Group] {
        var out: [Int: MenuGroups.Group] = [:], last: String?
        for (i, row) in nav.rows.enumerated() {
            guard case .window(let id) = row.target, let workspace = windows.first(where: { $0.id == id })?.workspace else { continue }
            if workspace != last { out[i] = .section("Workspace \(workspace)") }
            last = workspace
        }
        return out
    }

    /// The search line's count: what a typed root search found, its offers never counted ("8 results"), or what a kind Tab
    /// lists whole holds ("10 windows"); nil with nothing to count (Files and Packages before a search).
    var resultCount: String? {
        guard searchingRoot else { return nil }
        let found = nav.rows.count { !$0.isOffer }
        if !nav.query.isEmpty { return "\(found) result\(found == 1 ? "" : "s")" }
        guard found > 0, let only = nav.only else { return nil }
        return "\(found) \(only.rawValue)\(found == 1 ? "" : "s")"
    }
    var prompt: String { nav.isList || nav.branch != nil ? "Filter…" : "Search or pick…" }

    /// The list and Cmd+K's actions as the pointer drives them (card agent-bo-95422994): MenuNavigator's seams.
    func pointedRows(_ pointer: PointerTrack) -> PointerList {
        PointerList(track: pointer, name: "rows", selection: { self.nav.selection }, hover: { self.nav.point(at: $0) },
                    click: { self.click(at: $0) }, shown: { self.onRowShown?($0) }, under: { index, inside in
                        if inside { self.underPointer = self.nav.rows.indices.contains(index) ? self.nav.rows[index].target : nil }
                        else if self.nav.rows.indices.contains(index), self.underPointer == self.nav.rows[index].target { self.underPointer = nil }
                    })
    }
    func pointedActions(_ pointer: PointerTrack) -> PointerList {
        PointerList(track: pointer, name: "actions", selection: { self.nav.actions?.selection },
                    hover: { self.nav.pointAction(at: $0) }, click: { self.clickAction(at: $0) })
    }

    var footer: [KeyHint] {
        if let ask { return ask.footer }
        if nav.actions != nil { return [("↵", "run"), ("↑↓", "move"), ("Esc", "back")] }
        if let chip {
            let download = chip.selected?.section == TranslateLanguages.download
            return [("↵", chip.purpose == .emojiCategory ? "show" : download ? "download" : "pick"), ("Esc", "close")]
        }
        if atRoot, !nav.selectedActions.isEmpty { return baseFooter + [("⌘K", "actions")] }
        return baseFooter
    }

    /// Words in the foot that are no key: Activity's note.
    var footerNote: String? { nav.branch == .activity && !nav.isList ? activityNote : nil }

    /// GIPHY's attribution, its logo beside "Powered by GIPHY" at the GIFs | Stickers bar's right (story 164, T39):
    /// shown wherever its GIFs are listed.
    var showsGiphyAttribution: Bool {
        showsGiphyBar && nav.rows.contains { if case .sticker(.giphy) = $0.target { true } else { false } }
    }

    /// The root's way out, against the foot's right edge (mockup A).
    var footerTrailing: [KeyHint] { atRoot && nav.actions == nil ? [("esc", "close")] : [] }

    /// Mockup C's right side, at a root search, inside a branch and under an extension's detail: what Return does to the
    /// current row, unless the left already says (Apps, Update, Clean, Remove), and Actions ⌘K when the row has any. A
    /// detail's Return is its first action, named as the extension names it, then ⌘Return its page when it has one (Q639).
    var footerCommands: [KeyHint] {
        guard ask == nil, nav.actions == nil, chip == nil, let row = nav.selected, nav.shownDetail != nil || nav.isLive || (!nav.isList && !atRoot) else { return [] }
        // A detail's Cmd+K lists its own actions, so it has them exactly when Return has a first one.
        if nav.shownDetail != nil {
            let page: [KeyHint] = row.extensionPage == nil ? [] : [("⌘↵", "Open page")]
            return row.ownActions?.first.map { [("↵", $0)] + page + [("⌘K", "Actions")] } ?? page
        }
        // An extension's row: Return's action, the second when it has a key (To-do B), then Cmd+K.
        if nav.isLive {
            guard let own = row.ownActions, let first = own.first else { return [] }
            guard own.count > 1 else { return [("↵", first)] }
            let second: [KeyHint] = (row.ownKeys?[1]).flatMap { $0 }.map { [($0.symbol, own[1])] } ?? []
            return [("↵", first)] + second + [("⌘K", "Actions")]
        }
        let actions: [KeyHint] = nav.selectedActions.isEmpty ? [] : [("⌘K", "Actions")]
        let returnShown = baseFooter.contains { $0.key == "↵" }
        let space: [KeyHint] = nav.spaceToggles ? [("Space", "Toggle")] : []
        return space + (returnShown ? [] : [("↵", row.returnLabel)]) + actions
    }

    var baseFooter: [KeyHint] {
        // Escape goes back from a pushed view as from a picker a menu row opened; otherwise it closes the panel.
        let closes = nav.back == nil && below.isEmpty
        if nav.shownDetail != nil || nav.isLive { return [("Esc", closes ? "close" : "back")] }
        if nav.isList { return [("↵", "pick"), ("Esc", closes ? "cancel" : "back")] }
        if searchingRoot, nav.inFiles { return [("Tab", "next tab"), ("⌘1 ⌘2 ⌘3", "filters")] }
        if searchingRoot { return [("Tab", "next kind"), ("⇧Tab", "previous")] }
        // → still opens the current branch; mockup A's foot leaves it out.
        if nav.branch == nil { return [("↵", "open")] }
        if nav.branch == .apps { return [("↵", "open, or focus if already open"), ("⌘↵", "show in Finder"), ("Esc", "back")] }
        if nav.branch?.browsed == .update { return [("↵", "update, asks first"), ("Esc", "back")] }
        if nav.branch == .clean { return [("↵", "on Clean asks first"), ("→", "open a part"), ("Esc", "back")] }
        if nav.branch?.browsed == .clean {
            guard case .clean(.path)? = nav.selected?.target else { return [("Esc", "back")] }
            return [("↵", "tick or untick"), ("Esc", "back")]
        }
        if nav.branch?.browsed == .remove {
            return [("↵", nav.branch == .remove ? "open" : "remove, asks first"), ("Tab", "sort: \(removeOrder.title)"), ("Esc", "back")]
        }
        if nav.branch == .stickers { return [("Tab", "GIPHY \(giphyKind.next.title)"), ("Esc", "back")] }
        if nav.branch == .activity, !nav.rows.isEmpty { return [("↵", "quit"), ("⌘↵", "force quit"), ("Esc", "back")] }
        if nav.branch == .about { return [("Esc", "close")] }
        let paste = "paste to \(frontApp ?? "the app")"
        if nav.branch == .emoji, !nav.rows.isEmpty { return [("↵", paste), ("⌘↵", "copy"), ("Esc", "back")] }
        if nav.branch == .define { return DefineKeys.foot(nav.selected, frontApp: frontApp) }
        if nav.branch == .translate {
            guard case .copy? = nav.rows.first?.target else { return [("⇥", "languages"), ("Esc", "back")] }
            return [("↵", "copy"), ("⌘↵", paste), ("⌘S", "swap"), ("⇥", "languages")]
        }
        return [("Esc", "back")]
    }
}

/// The launcher's view tree kept between opens (speed T27): the model and the pointer track of the open under way.
@Observable @MainActor
final class KeptMenu {
    var model: MenuModel
    /// Made as each open starts, from where the pointer is then (PointerTrack), as a new panel's is.
    private(set) var pointer = PointerTrack()

    init(_ model: MenuModel) { self.model = model }

    /// `model` drawn as a new panel draws it, in its final state: no morph or transition from the last one.
    func open(_ model: MenuModel) {
        withTransaction(\.disablesAnimations, true) {
            pointer = PointerTrack()
            self.model = model
        }
    }

    /// What a closed launcher holds: no rows, in the look the next open takes, so that look's tree is the one kept.
    static func blank(_ look: LauncherLook = Look.shared.launcherLook) -> MenuModel {
        let model = MenuModel(nav: MenuNavigator(entries: []))
        model.look = look
        return model
    }
}

/// The kept launcher's root: MenuView over the open's model, the same view tree from one open to the next. The theme's
/// text, accent and dark or light are read in its body: pilotTheme() around it read them once, as the panel was built, and
/// kept them over a theme change (the rest of the look is live, `styled`).
struct KeptMenuView: View {
    let menu: KeptMenu
    var body: some View {
        MenuView(model: menu.model, pointer: menu.pointer).foregroundStyle(Theme.text).tint(Theme.accent)
            .environment(\.colorScheme, Look.shared.theme.dark ? .dark : .light)
    }
}

struct MenuView: View {
    @Bindable var model: MenuModel
    /// The pointer the list and the Cmd+K actions follow (PointerTrack); a test passes one on its own pointer. Not view
    /// state: the kept launcher hands in a new one at each open (KeptMenu), and MenuView is always a window's root.
    var pointer = PointerTrack()
    @Environment(\.style) private var style
    @FocusState var searchFocused: Bool
    @FocusState var actionsFocused: Bool

    var nav: MenuNavigator { model.nav }

    /// Line (LineMenu; card agent-bo-95423181) or Hub (HubMenu), as `launcher.look` says, draws the menu from the
    /// state, keys and pointer.
    var body: some View {
        Group {
            if model.look == .hub {
                HubMenu(model: model, pointer: pointer, searchFocused: $searchFocused, actionsFocused: $actionsFocused)
            } else {
                LineMenu(model: model, pointer: pointer, searchFocused: $searchFocused, actionsFocused: $actionsFocused)
            }
        }
        .tracksPointer(pointer)
        .onChange(of: nav.actions == nil) { if nav.actions == nil { searchFocused = true } else { actionsFocused = true } }
        .onAppear { searchFocused = true }
    }
}

/// An empty view's words: the first sentence as the line, the rest muted under it, centred (mockup A's empty view; an
/// extension's empty detail too).
struct PanelEmptyText: View {
    @Environment(\.ink) private var ink
    let text: String

    var body: some View {
        let cut = text.range(of: ". ")
        VStack(spacing: 3) {
            Text(cut.map { String(text[..<$0.lowerBound]) + "." } ?? text).font(ink.system(13.5, weight: .semibold)).foregroundStyle(Theme.text)
            if let cut { Text(text[cut.upperBound...]).font(ink.system(12)).foregroundStyle(Theme.muted) }
        }
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }
}

/// What shows beside the launcher's list: a file's preview (Files) or a canvas's (Canvases).
enum MenuPreview {
    case file, canvas

    var width: CGFloat {
        switch self {
        case .file: FilePreviewPane.width
        case .canvas: CanvasPreviewPane.width
        }
    }
}
