import AppKit
import Observation
import os
import PilotCore
import PilotTiler
import SwiftUI

/// Which page the window shows (the page shown last, Home the first time) and which part of each merged page (section 7
/// of design round 4, card agent-bo-95422892).
@Observable @MainActor
final class AppWindowModel {
    private let defaults: UserDefaults
    var page: AppPage {
        didSet {
            guard page != oldValue else { return }
            // Look › Theme's last answer stays until the next Apply or a page change, never a focus change (Look.themeAnswer).
            if oldValue == .look { Look.shared.showTheme("") }
            defaults.set(page.rawValue, forKey: Self.lastPageKey)
            visits.opened(page)
            PageSwitchTiming.began()
        }
    }
    /// The part picked on each merged page; a page not in here shows its first.
    var sections: [AppPage: AppSection] = [:] { didSet { if sections != oldValue { PageSwitchTiming.began() } } }
    /// Binds' conflicts, shown as a sheet over the page.
    var showsConflicts = false
    var query = ""
    /// Cmd+F asks the frame's search for the keyboard by counting up.
    var searchRequests = 0
    /// The search asked for where no page list shows (Home, a narrow window): the list shows for it until a pick or Escape.
    var searchOpen = false
    /// How many macOS shortcuts clash with a bind, plus Pilot's defaults left without their key: Binds' count, read when the
    /// binds change.
    var conflictCount = 0
    /// The System section a key or a link asked for; System scrolls there and clears it.
    var setupSection: SetupSection?
    /// The extension a link or a stopped run asked for (card agent-bo-95423247); Extensions scrolls there and clears it.
    var extensionFocus: String?
    /// The extension whose page shows in place of the Extensions page (story 161); any other place clears it.
    var extensionPage: String? { didSet { if extensionPage != oldValue { PageSwitchTiming.began() } } }
    /// The block a link or the search asked for on a More tab (simplify-pages T7); More scrolls there, marks it in its
    /// index and clears it. Going anywhere else clears it too.
    var blockFocus: AppSection?
    /// The setting a search result opened (pilot-ui-redesign T6, S2 B): its row, tagged `.landingRing(key)`, scrolls into
    /// view and wears the ring for `ringFor`, then this clears. Going anywhere else clears it too.
    var ringed: String?
    @ObservationIgnored private var ringEnd: Task<Void, Never>?
    /// How long a landed row keeps its ring.
    static let ringFor = Duration.seconds(2)
    /// The Wallpaper row Look lights, from the desktop's Wallpaper settings…; going anywhere else clears it.
    var wallpaperFocus: WallpaperBlock.Focus?
    /// The action whose bind editor Binds opens (the menu's Set Hyper bind, card agent-bo-95422968); Binds clears it.
    var editBind: String?
    /// The row whose alias editor Launcher › Aliases opens (the menu's Set alias…, card agent-bo-95423037); Aliases clears it.
    var editAlias: Alias?
    /// The snippet Snippets picks and names first (the clipboard panel's Save as snippet); Snippets clears it.
    var editSnippet: UUID?
    /// Whether the window shows on screen now: open and not hidden, minimised or covered.
    var onScreen = false
    /// Whether the window is key, the one typed into.
    var isKey = false
    /// On screen and key: the pages' repeating reads (This Mac, Activity, Stats, the bar preview, an extension's page)
    /// run only then, so a window left open behind other apps redraws nothing under its glass (Sven, 2026-10-17).
    var live: Bool { onScreen && isKey }
    /// The hour the window last opened in, as its start: Home reads it, so an open in a later hour than Home was built in
    /// (a warm spare's, speed T24) draws Home's day and hour again; an open in the same hour redraws nothing.
    private(set) var openHour = Date.distantPast
    /// The window opens (`show`).
    func opening(at date: Date = .now) {
        let hour = Calendar.current.dateInterval(of: .hour, for: date)?.start ?? date
        if hour != openHour { openHour = hour }
    }
    private static let lastPageKey = "appWindow.page"
    /// The window's page deck, told the part a pick will show (PageView.key) before the pick changes anything, so a kept
    /// part draws in the next frame (PageDeck.picture, page-switch-5). Before, never after: Core Animation's commit lays
    /// out what SwiftUI has heard of, so a picture committed after the change would wait for the whole switch.
    @ObservationIgnored var picking: ((String) -> Void)?
    /// The deck building a page the pointer rests on, hidden (PageDeck.prefetch).
    @ObservationIgnored var prefetching: ((AppPage?) -> Void)?
    @ObservationIgnored private var hoverWait: Timer?

    /// The pointer rests on `page`'s row or tab, nil once it leaves: after 65 ms the deck builds that page hidden, a piece
    /// a run loop turn, so the click finds it built (pages-memory; instant.page: "When a user has hovered for 65 ms there is one
    /// chance out of two that they will click on that link … leaving on average over 300 ms for the page to preload").
    func prefetch(_ page: AppPage?) {
        hoverWait?.invalidate()
        hoverWait = nil
        guard let page, page != self.page, !PageVisits.clicked.contains(page) else { prefetching?(nil); return }
        let wait = Timer(timeInterval: 0.065, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.prefetching?(page) }
        }
        RunLoop.main.add(wait, forMode: .common)
        hoverWait = wait
    }
    /// How often each page was switched to: the window builds the likeliest ahead (PageDeck.buildAhead).
    @ObservationIgnored let visits: PageVisits

    init(defaults: UserDefaults = .pilot()) {
        self.defaults = defaults
        visits = PageVisits(defaults: defaults)
        // A page saved before the cut opens where it went; one gone since (Configs, Repos) opens Home.
        page = defaults.string(forKey: Self.lastPageKey).flatMap { AppPlace.named($0)?.page } ?? .home
    }

    /// The part of `page` showing now: the one picked, else its first, nil for the page's own content.
    func section(of page: AppPage) -> AppSection? {
        sections[page] ?? page.firstSection
    }

    /// Shows `place`: its page, and its part (conflicts open as a sheet over Binds).
    func go(_ place: AppPlace) {
        leaving(to: place.page)
        picking?(PageView.key(place.page, section: Self.part(place, picked: sections[place.page]), extensionPage: nil))
        land(place)
    }

    /// A theme tried on Look goes as Look is left (LookPage): here, before the pick, so the part picked shows in the look
    /// it kept, its picture first, never restyled to the try and back (speed spec T23).
    private func leaving(to page: AppPage) {
        if self.page == .look, page != .look, Look.shared.trialID != nil { Look.shared.endTrial() }
    }

    /// The part `place` picks on its page, `picked` the one picked there now: nil for the page's first; a visit
    /// to Extras that names no tool keeps the one picked. A place on More is that tab; one on the front is the front, or the
    /// tab it sits on (Sven, 2026-11-11, after 2276; pages round 4).
    static func part(_ place: AppPlace, picked: AppSection?) -> AppSection? {
        guard let section = place.section else { return place.page.firstSection == nil ? nil : picked }
        if section.opensAsSheet { return picked }
        return section.onMore ?? (section.onFront ? section.frontTab : section)
    }

    /// Picks part `part` of `page`, as its tabs do.
    func pick(_ part: AppSection?, of page: AppPage) {
        if page == self.page { picking?(PageView.key(page, section: part, extensionPage: extensionPage)) }
        sections[page] = part
    }

    private func land(_ place: AppPlace) {
        // Each only when it holds something: an Observable property set to what it holds still redraws every view that
        // reads it, the frame's and every kept page's, on every switch (perf-round).
        if extensionPage != nil { extensionPage = nil }
        if wallpaperFocus != nil { wallpaperFocus = nil }
        if blockFocus != nil { blockFocus = nil }
        ringEnd?.cancel()
        if ringed != nil { ringed = nil }
        if searchOpen { searchOpen = false }
        if page != place.page { page = place.page }
        if place.section?.opensAsSheet == true {
            showsConflicts = true
        } else {
            sections[place.page] = Self.part(place, picked: sections[place.page])
            // A place on More or on the front: its block marked there.
            if let section = place.section, section.onMore != nil || section.onFront { blockFocus = section }
        }
    }

    /// Whether the sidebar marks `page` picked: not Extensions while one of its extensions' pages shows (story 161).
    func shows(_ page: AppPage) -> Bool { page == self.page && extensionPage == nil }

    /// The name over the page: an extension page's emoji and title, else the page's.
    var title: String { Self.title(page, extensionPage: extensionPage) }
    static func title(_ page: AppPage, extensionPage: String?) -> String {
        guard let id = extensionPage else { return page.title }
        return ExtensionPages.shared.entries.first { $0.id == id }?.label ?? id
    }

    /// The page's tabs; an extension page has none.
    var tabs: [(value: AppSection?, title: String)] { Self.tabs(page, extensionPage: extensionPage) }
    static func tabs(_ page: AppPage, extensionPage: String?) -> [(value: AppSection?, title: String)] { extensionPage == nil ? page.tabs : [] }

    /// Shows extension `id`'s page (story 161), under the Extensions page in the sidebar.
    func goExtensionPage(_ id: String) {
        leaving(to: .extensions)
        picking?(PageView.key(.extensions, section: nil, extensionPage: id))
        land(AppPlace(.extensions))
        extensionPage = id
    }

    /// Opens the Extensions list on extension `id`'s row: an extension with nothing to show as a page.
    func focusExtension(_ id: String) {
        go(AppPlace(.extensions))
        extensionFocus = id
    }

    /// ⌃Tab: the next page in the area, round to the first; on Extensions, Installed then each extension that opens a page,
    /// as the sidebar lists them, round to Installed.
    func nextPage(entries: [ExtensionPages.Link] = ExtensionPages.shared.pageEntries) {
        let after = AppPlace(AppArea.next(after: page, more: MorePages.on))
        guard page == .extensions, !entries.isEmpty else { return go(after) }
        let at = extensionPage.flatMap { id in entries.firstIndex { $0.id == id } }
        let next = at.map { $0 + 1 } ?? 0
        if next < entries.count { goExtensionPage(entries[next].id) } else { go(after) }
    }

    /// ⌘⇧] and ⌘⇧[ (P36, design q267 A): the open page's next or previous tab, round to the first or the last; nothing on
    /// a page without tabs.
    func stepPart(by step: Int) {
        let parts = tabs.map(\.value)
        guard parts.count > 1 else { return }
        let at = parts.firstIndex(of: section(of: page)) ?? 0
        pick(parts[(at + step + parts.count) % parts.count], of: page)
    }

    /// Binds' clash count: what ShortcutConflicts finds for `binds`, and the default keys another action holds
    /// (`refused`), read when the binds change.
    func refreshConflicts(binds: [Key: String], refused: Int = 0, conflicts: ShortcutConflicts = .shared) {
        conflictCount = conflicts.clashes(binds: binds).count + refused
    }

    /// Opens a System Settings pane the search found (Q131); a seam for the tests.
    var openPane: (SystemPane) -> Void = { SystemModule.pane($0.id) }

    /// Rings the row of setting `key` on the page shown now for `ringFor`.
    func ring(_ key: String) {
        ringEnd?.cancel()
        ringed = key
        ringEnd = Task { [weak self] in
            try? await Task.sleep(for: Self.ringFor)
            guard !Task.isCancelled else { return }
            self?.ringed = nil
        }
    }

    /// The search's Return: the first place it finds, else the first System Settings pane, as the list orders them.
    func goToFirstResult() {
        if let first = AppPlace.search(query).first { go(first) }
        else if let pane = SettingsSearch.panes(query).first { openPane(pane) }
        else { return }
        query = ""
    }
}

/// How often the window switched to each page, in its own defaults: the parts PageDeck builds ahead while the window idles,
/// none since Q846 (PageDeck.warm), are the likeliest next (page-first; Sven, 2026-11-22, Q341 A: "1st time opening a page is still slow and laggy but then
/// when going to a previously opened page its fast"). A count past `most` halves them all, so a new habit overtakes an old.
@MainActor
struct PageVisits {
    static let key = "appWindow.visits"
    static let most = 200
    /// The pages built ahead, those whose build reads only Pilot's own data or what a visit reads while hidden and paused
    /// (page-first's audit; Launcher's four parts audited in slow-pages); System reads its cards once it first shows, with
    /// no prompt and no sound watch (SetupPage), so it flips in whole. General reads its update count, grants and the
    /// command's path only once it first shows (speed spec T17), so it joins them (T19). The others start no program or
    /// prompt either, yet are built only as the pointer rests on them, and those of `clicked` not even then.
    static let ahead: Set<AppPage> = [.binds, .menuBar, .look, .system, .dock, .tiling, .workspaces, .home, .menu,
                                      .general]
    /// The pages built only once clicked, never as the pointer rests on them (AppWindowModel.prefetch): Extensions runs
    /// extension programs, AI runs the claude and codex tools; nothing a page opened unasked should start.
    static let clicked: Set<AppPage> = [.extensions, .ai]
    let defaults: UserDefaults

    var counts: [String: Int] { defaults.dictionary(forKey: Self.key) as? [String: Int] ?? [:] }

    func opened(_ page: AppPage) {
        var counts = counts
        counts[page.rawValue, default: 0] += 1
        if counts[page.rawValue, default: 0] > Self.most { counts = counts.mapValues { $0 / 2 }.filter { $0.value > 0 } }
        defaults.set(counts, forKey: Self.key)
    }

    /// The likeliest pages before any are counted (page-instant; Sven on build 3142: with no counts yet nothing was built
    /// ahead, so every switch was a first visit): those of `ahead` Sven went to most on combined-16 (load-lag, his 43
    /// switches of 2026-11-25), most first, with Launcher added after Look (slow-pages) and System (`always`).
    static let seed: [AppPage] = [.menuBar, .workspaces, .look, .menu, .home, .binds, .system]

    /// The pages warmed whatever the counts say (Sven, 2026-11-26, Q390 A: "warm System too"): his counts rank System
    /// ninth, and built in view its first visit assembles over about a second. Built early (Sven on build 3268, "mac
    /// system page takes so long to load": last, it was still waiting behind seven pages when he went there 4 s after
    /// the window opened): second, after the most visited page (`likeliest`, speed spec T19).
    static let always: [AppPage] = [.system]

    /// The page of `ahead` switched to most, then `always`, then the rest of `ahead` by switches, most first (ties by
    /// name), then `seed`'s not counted yet, `count` in all; never `shown`, which is built already. The most visited goes
    /// before System: his first pick after an open is likeliest it (speed spec T19), and System still comes second.
    func likeliest(_ count: Int, besides shown: AppPage? = nil) -> [AppPage] {
        let counts = counts
        var seen: Set<AppPage> = shown.map { [$0] } ?? []
        let sorted = counts.keys.compactMap(AppPage.init(rawValue:)).filter { Self.ahead.contains($0) && !seen.contains($0) }
            .sorted { a, b in
                let na = counts[a.rawValue, default: 0], nb = counts[b.rawValue, default: 0]
                return na != nb ? na > nb : a.rawValue < b.rawValue
            }
        let first: [AppPage] = sorted.first.map { [$0] } ?? []
        return Array((first + Self.always + sorted + Self.seed).filter { seen.insert($0).inserted }.prefix(count))
    }
}

/// Pilot's app window (story 40, card agent-bo-95422748): one real Mac window, its eleven pages, opened from the
/// dropdown, Cmd+, the Hyper+Space menu, a pilot://open link or a second launch. Pilot has a Dock icon and a Cmd+Tab
/// entry only while it is open (DockIcon); Cmd+W closes it (Esc never does) and Pilot keeps running; Cmd+Q quits Pilot.
/// A normal titled window the tiler tiles, resizable, minimisable and full screen from the green button (Sven 2026-11-20):
/// the first open is 3/4 of a 16-inch MacBook Pro's screen, centred; after that it keeps the frame the user or the tiler
/// gave it (makeAppWindow).
@MainActor
final class AppWindowController: NSObject {
    static let shared = AppWindowController()

    let model = AppWindowModel()
    private(set) var window: NSWindow?
    /// Seams for the tests: the real ones switch the app's activation policy and quit.
    /// Pilot's dock reads its running apps again after: nothing NSWorkspace posts follows Pilot's own policy, so an open
    /// Pilot taken out of it showed nowhere (Sven on build 2687).
    var applyDockIcon: (DockIcon) -> Void = {
        NSApp.setActivationPolicy($0 == .dock ? .regular : .accessory)
        Engine.shared?.dock.refreshRunning()
    }
    var quit: () -> Void = { NSApp.terminate(nil) }
    /// The windows the Dock rule counts (counts). A seam so a test counts only its own: the runner's other suites open and
    /// close theirs meanwhile, which closed and kept the icon under a test's window (full runs, 2026-10-11).
    var countsWindow: (NSWindow) -> Bool = { AppWindowController.counts($0) }

    /// The first open's size, 3/4 of a 16-inch MacBook Pro's default 1728 × 1117 (Sven 2026-11-20), and the smallest the
    /// window goes, which the shell's views and the renders read too.
    static let size = NSSize(width: 1296, height: 838), minSize = NSSize(width: 780, height: 560)

    /// The first open's frame on a screen whose visible frame is `visible`: `size`, shrunk to fit a smaller screen (never
    /// under `minSize`), centred.
    static func firstFrame(in visible: NSRect) -> NSRect {
        let w = max(min(size.width, visible.width), minSize.width), h = max(min(size.height, visible.height), minSize.height)
        return NSRect(x: (visible.midX - w / 2).rounded(), y: (visible.midY - h / 2).rounded(), width: w, height: h)
    }

    /// Whether the screen is locked now; a seam for the tests.
    var screenLocked: () -> Bool = { !offscreen && ScreenEvents.isLocked() }
    private var lockedOpen = LockedOpen()
    private var unlockObserver: NSObjectProtocol?
    var waitsForUnlock: Bool { unlockObserver != nil }

    /// Opens the window, or brings it forward, at `place`; with none, on the page shown last (Home the first time). On a
    /// locked screen it waits for the unlock, since the tiler never tiles a window made while locked (LockedOpen).
    /// `editBind` opens Binds' editor on that action (the menu's Set Hyper bind, card agent-bo-95422968), `editAlias`
    /// Launcher › Aliases' editor on that row (Set alias…, card agent-bo-95423037), `editSnippet` Snippets on that snippet's name.
    func open(_ place: AppPlace? = nil, setup: SetupSection? = nil, extension focus: String? = nil, editBind: String? = nil, editAlias: Alias? = nil,
              editSnippet: UUID? = nil) {
        // System's section (Hyper+Ctrl+A, B and W, card agent-bo-95422805): the keyboard layout and the mouse are
        // places on its front, the rest its cards.
        var place = place, card: SetupSection?
        if place?.page == .system, let setup {
            if setup.place == AppPlace(.system) { card = setup } else { place = setup.place }
        }
        // The settings process takes every open while its switch is on (settings-process T1), but AI's.
        if SettingsProcess.shared.takes(place, setup: card) { return }
        // The sandbox host never draws Pilot's own window on the Mac it runs on: it says where the window would open, or with
        // PILOT_SANDBOX_OFFSCREEN_WINDOW=1 draws it as the settings process's seam does (speed spec T1's R22: Binds › Mouse).
        if isSandboxHost, !Self.offscreen {
            return FileHandle.standardError.write(Data("app window: \(place?.path ?? "home") opens in this process (sandbox host, not drawn)\n".utf8))
        }
        // The card and the bind to edit, kept through a locked screen's wait.
        if let card { model.setupSection = card }
        if place?.page == .extensions, let focus { model.extensionFocus = focus }
        if place?.page == .binds, let editBind { model.editBind = editBind }
        if place?.section == .aliases, let editAlias { model.editAlias = editAlias }
        if place?.page == .snippets, let editSnippet { model.editSnippet = editSnippet }
        guard case .show(let page) = lockedOpen.request(place, screenLocked: screenLocked()) else {
            log.notice("app window waits for the screen to unlock")
            if unlockObserver == nil {
                unlockObserver = DistributedNotificationCenter.default().addObserver(
                    forName: ScreenEvents.unlocked, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.screenUnlocked() }
                }
            }
            return
        }
        stopWaiting()
        show(page)
    }

    /// The unlock notification: the open that waited shows now, without asking the session again, which may still
    /// read locked for a moment.
    func screenUnlocked() {
        stopWaiting()
        guard case .show(let page)? = lockedOpen.unlocked() else { return }
        log.notice("app window: screen unlocked, opening")
        show(page)
    }

    func open(_ page: AppPage, setup: SetupSection? = nil) { open(AppPlace(page), setup: setup) }

    /// Opens the window on extension `id`'s page (story 161): the bar item's Open page, its Extensions detail's.
    func openExtensionPage(_ id: String) {
        open(AppPlace(.extensions))
        model.goExtensionPage(id)
    }
    func open(_ section: AppSection) { open(AppPlace(section)) }

    /// Opens the window on Look › Wallpaper, `focus`'s row lit: the desktop's Hyper + right-click › Wallpaper settings….
    /// A screen's or a workspace's own folders are on Look's More (simplify-pages T20), so while they have their own it
    /// lands there; else on the front's screen row.
    func openWallpaper(_ focus: WallpaperBlock.Focus) {
        open(AppPlace(WallpaperBlock.place(for: focus, settings: .shared)))
        model.wallpaperFocus = focus
    }

    private func stopWaiting() {
        if let unlockObserver { DistributedNotificationCenter.default().removeObserver(unlockObserver) }
        unlockObserver = nil
    }

    private func show(_ place: AppPlace?) {
        guard let engine = Engine.shared else { return log.error("app window: no engine") }
        // A warm spare's window (`prepare`): this open's first frame is timed as a cold one's, from no page.
        let warm = prepared, before = PageView.key(model)
        if warm {
            prepared = false
            PageSwitchTiming.opening()
        }
        if let place { model.go(place) }
        model.opening()
        // The sidebar's extension pages, read as the window opens (story 161).
        Task { await ExtensionPages.shared.reload() }
        present(content(engine), placing: warm)
        // On the part it built: no pick began a switch, so the open's own.
        if warm, PageView.key(model) == before { PageSwitchTiming.showed(from: nil, to: before, first: false) }
        // An offscreen settings process (the agents' seam) never takes the front, nor one taking over an idle window.
        if !Self.offscreen, SettingsRole.takesOver == nil { WindowFocus.bringForward() }
        log.notice("app window open on \(self.model.page.rawValue, privacy: .public)")
    }

    private func content(_ engine: Engine) -> NSView { NSHostingView(rootView: AppWindowView(model: model).environment(engine)) }

    /// Shows the window with `content`, made at the first open after a close and kept while open; the Dock icon arrives
    /// first so the window opens as a regular app's. `placing`: a warm spare's window, made before this open (`prepare`),
    /// placed as it would be made now.
    func present(_ content: @autoclosure () -> NSView, placing: Bool = false) {
        if Self.offscreen { return presentOffscreen(content()) }
        applyDockIcon(.dock)
        if window == nil {
            make(content())
        } else if placing, let window {
            place(window)
        }
        let shown = window?.isVisible == true
        // Taking over an idle window (recycle, Q470): its frame, just above it, not key.
        if !shown, let over = SettingsRole.takesOver {
            window?.setFrame(over.frame, display: false)
            window?.order(.above, relativeTo: over.window)
        } else {
            window?.makeKeyAndOrderFront(nil)
        }
        if !shown { TilerOwnWindows.shown() }
        occlusionChanged()
    }

    /// A warm spare's window (SettingsRole.warm, speed spec T24): made on Home and laid out, never ordered in, no Dock
    /// icon; Home is built a few pieces a frame as on screen, none ahead (PageDeck builds ahead only in a window shown).
    /// Its open orders it in (`present`), placed then.
    func prepare() {
        guard window == nil, let engine = Engine.shared else { return }
        prepared = true
        model.go(AppPlace(.home))
        if Self.offscreen { makeOffscreen(content(engine)) } else { make(content(engine)) }
        window?.contentView?.layoutSubtreeIfNeeded()
    }
    /// A warm spare's window made and not yet ordered in (`prepare`): no switch is timed meanwhile (PageSwitchTiming).
    private(set) var prepared = false

    /// The window for `content`, placed, following the look, its showing and its key watched.
    private func make(_ content: NSView) {
        let w = Self.makeAppWindow(content: content)
        w.onQuit = { [weak self] in self?.quit() }
        place(w)
        if let autosaveName { w.setFrameAutosaveName(autosaveName) }
        window = w
        followLook()
        // On screen as occlusion and moves say (the tiler parks a window on a hidden workspace by moving it off
        // screen, which changes no occlusion); key as the window says.
        windowObservers = [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMoveNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.occlusionChanged() }
            }
        } + [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.model.isKey = name == NSWindow.didBecomeKeyNotification }
            }
        }
    }

    /// The size and place it had at its last close, as Gallery keeps its own; the first open's default without one.
    private func place(_ w: NSWindow) {
        guard let autosaveName else { return w.center() }
        if !w.setFrameUsingName(autosaveName), let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            w.setFrame(Self.firstFrame(in: visible), display: false)
        }
    }

    /// The window drawn off every screen, never brought forward and never waiting for an unlock: an offscreen settings
    /// process (the agents' seam), or a sandbox host's own window with PILOT_SANDBOX_OFFSCREEN_WINDOW=1 (speed spec T1's R22).
    static let offscreen = SettingsRole.offscreen
        || isSandboxHost && ProcessInfo.processInfo.environment["PILOT_SANDBOX_OFFSCREEN_WINDOW"] == "1"

    /// The agents' seam in the settings process (`--offscreen`): the window as the probe made it, borderless at x -20000,
    /// alpha 0, mouse ignored, ordered in without becoming key or showing a Dock icon; it reads as shown and key, so the
    /// pages build ahead as they would on screen. Nothing of it reaches Sven's screen.
    private func presentOffscreen(_ content: @autoclosure () -> NSView) {
        if window == nil { makeOffscreen(content()) }
        window?.orderFront(nil)
        model.onScreen = true
        // A swap's window opens not key, as on screen.
        model.isKey = SettingsRole.takesOver == nil
    }

    private func makeOffscreen(_ content: NSView) {
        let w = Self.makeWindow(content: content, styleMask: [.borderless])
        w.alphaValue = 0
        w.ignoresMouseEvents = true
        w.setFrame(NSRect(origin: NSPoint(x: -20000, y: -20000), size: Self.size), display: false)
        window = w
        followLook()
    }

    /// Restyles the window whenever the theme or the material changes, for as long as Pilot runs; every other window of
    /// Pilot's (Welcome, the panels) takes the theme's light or dark controls. Started once, with the window.
    private func followLook() {
        guard let window else { return }
        Self.applyLook(.shared, to: window)
        for other in NSApp.windows where other !== window { other.appearance = Theme.appearance }
        // One watch at a time: a close leaves its watch waiting, and the next open would add a second, one more per open.
        guard !followingLook else { return }
        followingLook = true
        withObservationTracking { _ = (Look.shared.layers, Look.shared.style, Look.shared.theme, Look.shared.glassBlur) } onChange: { [weak self] in
            Task { @MainActor in
                self?.followingLook = false
                self?.followLook()
            }
        }
    }
    private var followingLook = false

    /// The window as `look` says (design round 4, card agent-bo-95422890): Solid is opaque in the theme's ground; Glass
    /// is macOS 26's Liquid Glass (NSGlassEffectView) tinted with the ground at the ground layer's strength (Transparency,
    /// round 15), in Blur's style (the tint alone at Off); Reduce transparency and Transparency 0 % make it Solid. The style grounds it in its canvas, dark or
    /// light as its theme is.
    static func applyLook(_ look: Look, to window: NSWindow) {
        let tokens = StyleTokens.of(look.style, theme: look.theme)
        window.appearance = NSAppearance(named: tokens.dark ? .darkAqua : .aqua)
        let ground = NSColor(Color(tokens.colors.canvas))
        let material = look.windowMaterial
        window.isOpaque = material == .solid
        window.backgroundColor = material == .solid ? ground : .clear
        (window.contentView as? MaterialBackdrop)?.show(material, tint: look.glassTint(on: .window), blur: look.glassBlur)
    }

    /// The frame every open shares, and the renders: the theme's ground, the title bar hidden over the sidebar, the
    /// content on a MaterialBackdrop that the material goes behind.
    static func makeWindow(content: NSView, size: NSSize = size, minSize: NSSize = minSize,
                           styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]) -> PilotWindow {
        let w = PilotWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: styleMask,
                            backing: .buffered, defer: false)
        w.title = "Pilot"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.appearance = Theme.appearance
        w.backgroundColor = Theme.windowBackground
        w.minSize = minSize
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.contentView = MaterialBackdrop(content: content)
        return w
    }

    /// The app window: makeWindow's resizable, minimisable frame, so the tiler tiles it like any app's window, with the
    /// green button's full screen (its own Space). Esc never closes it, tiled, floating or full screen (Sven 2026-11-21):
    /// it stays the views' (a popover, a sheet, Cmd+K, the search's clear, a page's Back); Cmd+W closes it. A titled
    /// window, never an NSPanel, so the Dock rule and the close's release count it.
    static func makeAppWindow(content: NSView) -> PilotWindow {
        let w = makeWindow(content: content)
        w.collectionBehavior.insert(.fullScreenPrimary)
        return w
    }

    /// Any of Pilot's own windows closing (this one, Welcome) checks the rule again, so the icon goes with the last.
    private func watchCloses() {
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            let closing = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self, let closing else { return }
                // Before release lets it go, counted or not (the offscreen seam's is borderless).
                if closing === self.window { self.windowCloses?() }
                guard self.countsWindow(closing) else { return }
                let others = NSApp.windows.filter { $0 !== closing && $0.isVisible && self.countsWindow($0) }
                self.applyDockIcon(DockIcon.policy(openWindows: others.count))
                log.notice("window closed, \(others.count) other windows open")
                self.release(closing)
            }
        }
    }
    private var closeObserver: NSObjectProtocol?
    /// The app window's close, told from this controller's own watch (SettingsRole.watchClose): a watch of the role's own,
    /// added after a warm spare's window was made, ran after release and found no window, so the process never ended
    /// (Sven, 2026-12-21).
    var windowCloses: (@MainActor () -> Void)?
    private var windowObservers: [NSObjectProtocol] = []

    /// The window closed: it goes with its SwiftUI tree, every page's views, pictures and observers, which a closed
    /// window kept in memory for as long as Pilot ran (2026-10-10, idle RAM 164 MB against 45). The next open makes it
    /// again, at its autosaved frame, on the page shown last (the model stays).
    private func release(_ closing: NSWindow) {
        guard closing === window else { return }
        // The saved frame stays; the name goes with the closing window, which AppKit keeps until it is freed and which
        // would refuse the name to the next open's window.
        closing.setFrameAutosaveName("")
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        window = nil
        model.isKey = false
        occlusionChanged()
        // On the run loop's next pass, once the close is done with it: the window and its tree go with the last reference.
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { closing.contentView = nil } }
    }

    /// The window's place on screen changed, so the model hears when it stops showing.
    func occlusionChanged() {
        model.onScreen = window.map {
            Self.onScreen(visible: $0.isVisible, unoccluded: $0.occlusionState.contains(.visible), frame: $0.frame,
                          screens: NSScreen.screens.map(\.frame))
        } ?? false
    }

    /// Shown, not covered, and not parked off screen by the tiler, which leaves only a sliver of a hidden workspace's
    /// window on a screen.
    static func onScreen(visible: Bool, unoccluded: Bool, frame: NSRect, screens: [NSRect]) -> Bool {
        visible && unoccluded && screens.contains { $0.intersection(frame).width >= 100 && $0.intersection(frame).height >= 100 }
    }

    /// A window the Dock rule counts: a titled one of Pilot's own, not a panel (menu, HUD, clipboard).
    private static func counts(_ window: NSWindow) -> Bool { !(window is NSPanel) && window.styleMask.contains(.titled) }

    override init() {
        super.init()
        watchCloses()
    }

    /// Where the window keeps its size and place across closes; the tests name none, so they leave the real one alone.
    /// None in the settings process: AppKit would write the frame into Pilot's own defaults domain (settings-process T1).
    var autosaveName: String? = SettingsRole.isOn ? nil : "PilotAppWindow"
}

/// Cmd+W closes the window and Cmd+Q quits Pilot, whatever the main menu holds (Sven, 2026-10-04).
final class PilotWindow: NSWindow {
    var onQuit: () -> Void = {}
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if event.type == .keyDown, flags == .command {
            switch event.charactersIgnoringModifiers {
            case "w": performClose(nil); return true
            case "q": onQuit(); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// A window's or a panel's content with its material behind it: nothing for Solid, an NSGlassEffectView for Glass (card
/// agent-bo-95422890) in Look's Blur's style, or at Blur Off a plain view in the glass's tint.
final class MaterialBackdrop: NSView {
    let content: NSView
    /// The material's view behind the content, nil when Solid.
    private(set) var effect: NSView?
    /// The material's corners. A bar window whose corners change with its preset sets it again, so the glass draws its
    /// own rounded edge, not one a layer clip cuts.
    var cornerRadius: CGFloat {
        didSet {
            guard cornerRadius != oldValue else { return }
            if let glass = effect as? NSGlassEffectView { glass.cornerRadius = cornerRadius } else { effect?.layer?.cornerRadius = cornerRadius }
        }
    }

    /// `cornerRadius` rounds the material to a panel's corners; a window's own frame rounds it otherwise. The material
    /// stays live whether or not its window is key (Sven, 2026-10-17: it went solid as the window lost focus).
    init(content: NSView, cornerRadius: CGFloat = 0) {
        self.content = content
        self.cornerRadius = cornerRadius
        super.init(frame: content.frame)
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// `tintsGlass` false leaves the glass untinted, `tint` only for Blur Off (TopBarColour.tintsGlass).
    func show(_ material: WindowMaterial, tint: NSColor, blur: GlassBlur = Look.shared.glassBlur, tintsGlass: Bool = true) {
        let blur = material == .solid ? nil : blur
        // Light and Full are one glass view in two styles; Solid, Off and glass swap the view.
        if blur.map({ $0 != .off }) != effect.map({ $0 is NSGlassEffectView }) {
            effect?.removeFromSuperview()
            effect = blur.map(makeEffect)
        }
        if let glass = effect as? NSGlassEffectView, let style = blur?.effectStyle {
            let tint = tintsGlass ? tint : nil
            if glass.tintColor != tint { glass.tintColor = tint }
            if glass.style != style { glass.style = style }
        } else if let layer = effect?.layer, layer.backgroundColor != tint.cgColor {
            layer.backgroundColor = tint.cgColor
        }
    }

    private func makeEffect(_ blur: GlassBlur) -> NSView {
        let view: NSView
        if blur == .off {
            view = NSView()
            view.wantsLayer = true
            view.layer?.cornerRadius = cornerRadius
            view.layer?.cornerCurve = .continuous
        } else {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            view = glass
        }
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view, positioned: .below, relativeTo: content)
        return view
    }
}

/// General's More pages switch as the sidebar and Ctrl+Tab read it (the feature trim, 2026-11-19): System listed only
/// while it is on; on where there are no settings (a test), so a test's areas stay whole.
@MainActor enum MorePages {
    static var on: Bool { PilotSettings.live?.morePages ?? true }
    static let help = "More pages: System, for sound, Bluetooth, Wi-Fi and displays. Links and the search reach it either way."
}

extension AppArea {
    /// Its pages the window lists now: System only while the More pages switch is on.
    @MainActor var shown: [AppPage] { pages(more: MorePages.on) }
    /// Every area the toolbar tabs list, Pilot last.
    @MainActor static var shownAll: [AppArea] { main + [.pilot] }
}

/// How long each page switch takes to draw (page-switch-3; Sven on combined-6, build 2995: "swapping from pilot pages is
/// still a bit slow and laggy"): from the pick until the run loop is about to wait again, after Core Animation's commit,
/// once SwiftUI has built or put back the new part and laid it out (an observer ordered after the commit's). One line a
/// switch, naming the part (PageView.key), whether it was built (first) or kept (return), and the window opening as its
/// first; a "page switch" interval for Instruments too:
/// `log stream --predicate 'subsystem == "dev.banozz.pilot" AND category == "window"'`.
@MainActor
enum PageSwitchTiming {
    fileprivate static let log = Logger(subsystem: "dev.banozz.pilot", category: "window")
    private static let signposts = OSSignposter(subsystem: "dev.banozz.pilot", category: .pointsOfInterest)
    private static var start: ContinuousClock.Instant?
    private static var interval: OSSignpostIntervalState?
    private static var shown: (from: String?, to: String, first: Bool)?
    /// When PageDeck committed the part's picture, its first frame (page-switch-5).
    private static var picture: ContinuousClock.Instant?
    /// Run loop turns waited for the part to show; a pick that shows no other part (a tab the page draws itself) logs nothing.
    private static var turns = 0
    private static var done: CFRunLoopObserver?
    /// The last pick, kept past its switch line: when its part is complete, and its first key and scroll (speed spec T1).
    private static var picked: (key: String, at: ContinuousClock.Instant)?
    /// When the deck went into the window: a part built ahead is whole that long after the open (speed spec T1's R24).
    static var windowOpened: ContinuousClock.Instant?
    private static var behind: String?

    /// The open that orders a warm window in: its switch reads from no page, as a cold open's, whatever the window built.
    private static var fromOpen = false
    /// A warm window built, not yet ordered in (AppWindowController.prepare): nothing is timed until its open.
    private static var held: Bool { AppWindowController.shared.prepared }

    /// A warm window's open: its first switch from no page; its parts built ahead count from here.
    static func opening() {
        fromOpen = true
        windowOpened = .now
    }

    /// The window's model picked another place, or PageDeck is about to show a kept part's picture: the clock starts,
    /// unless a pick earlier in this turn started it.
    static func began() {
        guard start == nil, !held else { return }
        start = .now
        interval = signposts.beginInterval("page switch")
        SwitchFrames.begin(on: deck?.window?.screen ?? NSScreen.main)
        arm()
    }

    /// The deck in the window: its screen's frames a switch counts, and whether it still builds the shown part in view
    /// (SwitchFrames).
    static weak var deck: PageDeck?

    /// PageDeck put part `to` in the window, built now (`first`) or kept from before; `from` is the part it replaced, nil
    /// as the window opens.
    static func showed(from: String?, to: String, first: Bool, behind: String? = nil) {
        guard !held else { return }
        shown = (fromOpen ? nil : from, to, first)
        fromOpen = false
        self.behind = behind
        began()
        picked = (to, start ?? .now)
    }

    /// The part picked last is whole, built in view: how long after its pick (speed spec T1's R23).
    static func complete(_ key: String) {
        guard let picked, picked.key == key, !drawing.contains(key) else { return }
        log.notice("page complete: \(key, privacy: .public), \(Int((ContinuousClock.now - picked.at) / .milliseconds(1))) ms after the pick")
    }

    /// A drawn page (DrawnPageView) whose blocks come after its first frame: it is complete once they are on their way to
    /// the screen, not as the deck is done with it.
    static var drawing: Set<String> = []
    static func drew(_ key: String) {
        guard drawing.contains(key) else { return }
        AfterCommit.observe(repeats: false) {
            guard drawing.remove(key) != nil else { return }
            if picked?.key == key { PageBench.drew() }
            // A deck still building it says so itself.
            if deck?.buildingInView != true { complete(key) }
        }
    }

    /// PageDeck committed the kept part's picture.
    static func pictured() { picture = .now }

    /// PageDeck showed kept part `key` again with no picture of it first (PageDeck.noPicture): why, so a slow return visit
    /// names its cause (window-lag C).
    static func noPicture(_ key: String, _ why: String) {
        SpeedCounts.add("pictures refused")
        log.notice("page picture refused: \(key, privacy: .public), \(why, privacy: .public)")
    }

    /// PageDeck built part `key` ahead, hidden, a piece a run loop turn: each turn's main-thread time (page-first).
    static func builtAhead(_ key: String, turns: [Duration], content: Int? = nil) {
        let ms = turns.map { $0 / .milliseconds(1) }
        let pieces = ms.map { String(format: "%.1f", $0) }.joined(separator: " ")
        // When it was whole after the window opened, and the turn its own content began in (speed spec T1's R24, R29).
        let whole = windowOpened.map { ", whole \(Int((ContinuousClock.now - $0) / .milliseconds(1))) ms after the open" } ?? ""
        let own = content.map { ", own content from turn \($0)" } ?? ""
        log.notice("page built ahead: \(key, privacy: .public), \(ms.count) turns, longest \(String(format: "%.1f", ms.max() ?? 0), privacy: .public) ms (\(pieces, privacy: .public))\(whole, privacy: .public)\(own, privacy: .public)")
    }

    /// PageDeck built part `key` in view on its first visit, a few pieces a frame (page-instant): each frame's main-thread
    /// time, and how long after its first frame it was whole.
    static func builtInView(_ key: String, turns: [Duration], whole: Duration) {
        let ms = turns.map { $0 / .milliseconds(1) }
        log.notice("page built in view: \(key, privacy: .public), \(ms.count) frames, longest \(String(format: "%.1f", ms.max() ?? 0), privacy: .public) ms, whole \(Int(whole / .milliseconds(1))) ms after its first")
        complete(key)
    }

    private static func arm() {
        turns = 0
        done = AfterCommit.observe(repeats: true) { turnEnded() }
    }

    private static func turnEnded() {
        turns += 1
        guard let start, shown != nil || turns >= 3 else { return }
        if let shown {
            PageBench.drawn()
            let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
            let visit = shown.first ? "first" : "return"
            let first = picture.map { String(format: ", picture %.1f ms", ($0 - start) / .milliseconds(1)) } ?? ""
            let ahead = behind.map { ", while \($0) built ahead" } ?? ""
            log.notice("page switch: \(shown.from ?? "window open", privacy: .public) → \(shown.to, privacy: .public), \(visit, privacy: .public) visit\(first, privacy: .public), \(ms) ms to drawn\(ahead, privacy: .public)")
            SwitchFrames.running?.drawn("\(shown.from ?? "window open") → \(shown.to)")
            SettingsRole.drawn(shown.to)
        } else {
            // A pick that showed no other part: no switch line, so no frames line.
            SwitchFrames.running?.stop()
        }
        if let interval { signposts.endInterval("page switch", interval) }
        if let done { CFRunLoopRemoveObserver(CFRunLoopGetMain(), done, .commonModes) }
        (Self.start, Self.interval, Self.shown, Self.done, Self.picture, Self.behind) = (nil, nil, nil, nil, nil, nil)
    }
}

/// The frames the window's screen showed around a page switch (page-frames; Sven on combined-13, build 3160: "the pages
/// load faster now but are still kind of laggy … It's like a frame drop happens"): a display link from the pick until the
/// page has settled (drawn, built as far as the window shows it, and a tenth of a second without a miss) or half a
/// second, cut short by the next pick. Each tick is a refresh the main thread was free for; a gap over one and a half
/// refreshes is a frame missed, the work SwiftUI and AppKit did in it holding the window's next frame. A frame the
/// window server drops late (glass, compositing) is not seen here. One line a switch, after its "page switch" line:
/// `page frames: home → look, 240 Hz, 96 frames in 412 ms, 14 missed (3 after drawn), longest gap 37.5 ms at 0 ms; gaps 37.5@0 8.3@51`
/// (each gap's length and when it began, in ms after the pick). Nothing runs between switches.
@MainActor
final class SwitchFrames: NSObject {
    private(set) static var running: SwitchFrames?
    /// The longest a switch is watched, and how long it is calm before it counts as settled. A test run (the speed probe)
    /// watches long enough for a page built in view to settle (speed spec T1); the app keeps half a second.
    static let most: CFTimeInterval = isTestRun ? 3 : 0.5
    static let calm: CFTimeInterval = 0.1

    private var link: CADisplayLink?
    private let hz: Int
    private let refresh: CFTimeInterval
    private let start = CACurrentMediaTime()
    private var last: CFTimeInterval
    private var frames = 0
    private var missed = 0
    private var missedAfter = 0
    /// Each gap over one and a half refreshes: its length and when it began, after the pick.
    private var gaps: [(length: CFTimeInterval, at: CFTimeInterval)] = []
    /// The switch's "page switch" label and when it drew.
    private var drawn: (label: String, at: CFTimeInterval)?
    private var calmSince: CFTimeInterval?

    private init(screen: NSScreen) {
        hz = max(screen.maximumFramesPerSecond, 1)
        refresh = 1 / CFTimeInterval(hz)
        last = start
        super.init()
    }

    /// A pick: the switch before it, if still watched, logs what it saw, and this one is watched.
    static func begin(on screen: NSScreen?) {
        running?.finish()
        guard let screen else { return }
        let frames = SwitchFrames(screen: screen)
        let link = screen.displayLink(target: frames, selector: #selector(tick(_:)))
        let rate = Float(frames.hz)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        link.add(to: .main, forMode: .common)
        frames.link = link
        running = frames
    }

    /// The switch drew: from now a miss counts as after drawn.
    func drawn(_ label: String) {
        drawn = (label, CACurrentMediaTime())
    }

    /// Not a switch after all: nothing logged.
    func stop() {
        link?.invalidate()
        link = nil
        if Self.running === self { Self.running = nil }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let gap = now - last
        last = now
        frames += 1
        if gap > refresh * 1.5 {
            let lost = max(Int((gap / refresh).rounded()) - 1, 1)
            missed += lost
            if drawn.map({ now - gap >= $0.at }) == true { missedAfter += lost }
            gaps.append((gap, max(now - gap - start, 0)))
            calmSince = nil
        } else if drawn != nil, PageSwitchTiming.deck?.buildingInView != true {
            calmSince = calmSince ?? now
        } else {
            calmSince = nil
        }
        if now - start >= Self.most || calmSince.map({ now - $0 >= Self.calm }) == true { finish() }
    }

    private func finish() {
        defer { stop() }
        // Cut short before it drew: the next pick took over, no switch line to stand beside.
        guard let label = drawn?.label else { return }
        let ms = { (s: CFTimeInterval) in String(format: "%.1f", s * 1000) }
        let longest = gaps.max { $0.length < $1.length }
        let list = gaps.prefix(8).map { "\(ms($0.length))@\(Int($0.at * 1000))" }.joined(separator: " ")
        let settled = calmSince.map { "settled at \(Int(($0 - start) * 1000)) ms, " } ?? "not settled, "
        let line = "\(label), \(hz) Hz, \(frames) frames in \(Int((last - start) * 1000)) ms, \(settled)\(missed) missed (\(missedAfter) after drawn), "
            + "longest gap \(ms(longest?.length ?? 0)) ms at \(Int((longest?.at ?? 0) * 1000)) ms" + (gaps.isEmpty ? "" : "; gaps \(list)")
        PageSwitchTiming.log.notice("page frames: \(line, privacy: .public)")
    }
}

/// The main run loop about to wait, after Core Animation's commit (an observer ordered after the commit's): what a page
/// switch drew is committed by then (page-switch-3; PageSwitchTiming, PageDeck). One below Pilot's checks' wait stamp, so
/// the work here counts as busy, never as waiting (setup-overhaul T40).
@MainActor
enum AfterCommit {
    /// Runs `action` each time the main run loop is about to wait, after the commit, until the observer is removed; once
    /// when `repeats` is false.
    @discardableResult
    static func observe(repeats: Bool, _ action: @escaping @MainActor () -> Void) -> CFRunLoopObserver? {
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, repeats, Diagnostics.waitOrder - 1) { _, _ in
            MainActor.assumeIsolated { action() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        return observer
    }
}
