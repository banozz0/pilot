import AppKit
import PilotCore
import SwiftUI

/// The app window's frame (C3 page map, Sven 2026-10-10; areas 2026-10-11): the pages in their areas, a page's parts as
/// tabs, in the picked style's frame. Cmd+1 to 9 and 0 open the areas, Cmd+E Extensions and Cmd+, Pilot (Hyper+1 to 9 stay the tiler's
/// workspaces, as the tap owns Hyper everywhere); Ctrl+Tab steps through an area's pages, Cmd+Shift+] and [ through a
/// page's tabs; Cmd+F searches.
struct AppWindowView: View {
    @Bindable var model: AppWindowModel
    /// The Look the frame draws by; tests pass their own.
    var look: Look = .shared
    /// More's card in the tab bar (PanelTabBar); a render passes one already open.
    var more = PanelMore()
    @Environment(Engine.self) private var engine

    var body: some View {
        // The window's frame is a surface of its own; each page under it is another (PageView).
        WindowLayout(model: model, more: more).styled(.window, look: look)
            .background { PageKeys(model: model); CommandHoldWatch(model: model, more: more) }
            .sheet(isPresented: $model.showsConflicts) {
                ConflictsPage().frame(width: 620, height: 460)
                    .safeAreaInset(edge: .bottom) {
                        HStack { Spacer(); Button("Done") { model.showsConflicts = false }.keyboardShortcut(.defaultAction) }.padding(14)
                    }
                    .pilotSheet()
                    .styled(.window, look: look)
            }
            // Binds' clash count, read once per change of the binds, not per page shown.
            .task(id: engine.binds.store.binds) { model.refreshConflicts(binds: engine.binds.store.binds, refused: engine.binds.store.refused.count) }
            .pilotWindowStyles()
            .pilotTheme(look: look)
            .frame(minWidth: AppWindowController.minSize.width, minHeight: AppWindowController.minSize.height)
            .ignoresSafeArea()
    }
}

/// The frame around the page: the panel's tab bar and page list (pilot-ui-redesign T3).
private struct WindowLayout: View {
    @Bindable var model: AppWindowModel
    let more: PanelMore

    var body: some View {
        InstrumentFrame(model: model, more: more)
    }
}

/// Cmd+1 to 9 and 0 for the areas, Cmd+E for Extensions and Cmd+, for Pilot, each on its first page (the window's own key
/// equivalents win over the main menu's, Open Pilot's Cmd+, among them, while it is key); Ctrl+Tab for the next page in the area, in Extensions each extension's page;
/// Cmd+Shift+] and [ for the page's next and previous tab (P36); Cmd+F asks the frame's search to take the keyboard.
private struct PageKeys: View {
    @Bindable var model: AppWindowModel

    var body: some View {
        ZStack {
            ForEach(AppArea.allCases, id: \.self) { area in
                Button(area.title) { model.go(AppPlace(area.pages[0])) }.keyboardShortcut(KeyEquivalent(area.key), modifiers: .command)
            }
            Button("Next page") { model.nextPage() }.keyboardShortcut(.tab, modifiers: .control)
            // ⌘⇧] arrives as "}" (Shift applied, as Safari's next tab declares it); "]" with ⌘⇧ never matches it.
            Button("Next part") { model.stepPart(by: 1) }.keyboardShortcut("}", modifiers: .command)
            Button("Previous part") { model.stepPart(by: -1) }.keyboardShortcut("{", modifiers: .command)
            Button("Search") { model.searchRequests += 1 }.keyboardShortcut("f", modifiers: .command)
        }
        .hidden()
        .accessibilityHidden(true)
    }
}

/// The page itself, each on the window's cards (card agent-bo-95422728), a merged page on the part picked. Each part
/// visited stays built while the window is open (KeptPages), so a return visit shows it again instead of building it.
struct PageView: View {
    @Bindable var model: AppWindowModel
    /// More's card and the tabs' count, the window's, which each part's bar reads (PartFrame).
    let more: PanelMore
    @Environment(Engine.self) private var engine
    @Environment(\.searchHits) private var hits
    // What the window's own host sets above the page (renders set the last three), carried into each kept page's host.
    @Environment(\.homeSources) private var homeSources
    @Environment(\.aiPageSources) private var aiPageSources
    @Environment(\.lookPreviewStill) private var lookPreviewStill

    var body: some View {
        let key = Self.key(model)
        // The pages switched to most, warmed as the window opens (PageDeck.buildAhead), each on its part picked last.
        let warm = PageDeck.warmHere
        let ahead = model.visits.likeliest(warm, besides: model.page).map { PageDeck.Ahead($0, in: model) }
        KeptPages(key: key, model: model, more: more, ahead: ahead) { page, section, extensionPage in
            PartFrame(model: model, more: more, page: page, section: section, extensionPage: extensionPage) {
                PagePart(model: model, page: page, section: section, extensionPage: extensionPage)
            }
                .environment(model).environment(\.searchHits, hits)
                .modifier(HeldLook(surface: .window, frame: true))
                .environment(engine).environment(\.homeSources, homeSources).environment(\.aiPageSources, aiPageSources)
                .environment(\.lookPreviewStill, lookPreviewStill)
        }
    }

    /// Which view the page shows now, as PagePart's switch picks it: each tab is a part of its own, kept apart; what a page
    /// draws on its own body (a place on a tab, Plain combos, Wallpaper) is that tab's. A tab sharing its page's part was
    /// that part drawn again inside the switch, behind a picture of the tab left (page-frames-5: Sven's Rings → Launcher
    /// on build 3188, a return visit 178 ms to drawn; Rings → Abilities 406 ms in the probe).
    static func key(_ model: AppWindowModel) -> String {
        key(model.page, section: model.section(of: model.page), extensionPage: model.extensionPage)
    }

    static func key(_ page: AppPage, section: AppSection?, extensionPage: String?) -> String {
        if page == .extensions { return extensionPage.map { "extension." + $0 } ?? "extensions" }
        guard let section, section.isTab else { return page.rawValue }
        return page.rawValue + "." + (section.isMore ? "more" : tabNames[section] ?? section.rawValue)
    }

    /// The tabs whose part keeps a shorter name in the log than its section's.
    private static let tabNames: [AppSection: String] = [.themeCatalogue: "catalogue", .captureHistory: "history", .aiSetup: "setup"]
}

/// A kept part's look (speed spec T23): `styled(surface)`, and on the part's frame `pilotWindowStyles()` and
/// `pilotTheme()` too, read while the part shows and held as they were while it is hidden, so a look change restyles the
/// part shown and each kept one only as it shows again (a try with six parts kept laid every hidden one out again).
/// Mirrors those modifiers (Style.swift, Theme.swift): a change to them changes this too.
private struct HeldLook: ViewModifier {
    let surface: StyleSurface
    /// The part's frame: the window's switches, buttons, text and tint too.
    var frame = false
    @Environment(\.pageInView) private var inView
    @Environment(\.pageSlot) private var slot
    @State private var held = Held()

    final class Held { var values: Values? }

    struct Values {
        let tokens: StyleTokens
        let layers: Layers?
        let face: NSColor?
        let text: Color
        let accent: Color
        /// The look these are of: what the part wears (PageSlot.worn).
        let key: PageDeck.LookKey

        @MainActor init(_ look: Look, _ surface: StyleSurface) {
            let tokens = StyleTokens.of(look.style, theme: look.theme)
            layers = surface.layers(look)
            self.tokens = (layers.map(tokens.seeThrough) ?? tokens).scaled(surface.scale)
            face = look.glassFace(surface) ? look.glassTint(on: surface) : nil
            text = look.colors.text
            accent = look.colors.accent
            key = PageDeck.LookKey(look)
        }
    }

    /// The look read now while the part is in view; while it is hidden, the one it was last in view in, so its body reads
    /// nothing of the look and a change of it never reaches the part.
    private func values() -> Values {
        if inView || held.values == nil {
            let values = Values(.shared, surface)
            held.values = values
            slot?.worn = values.key
        }
        return held.values!
    }

    func body(content: Content) -> some View {
        let look = values()
        let styled = content.style(look.tokens)
            .transformEnvironment(\.font) { if surface.scale != 1 { $0 = .system(size: 13 * surface.scale) } }
            .environment(\.windowLayers, look.layers)
            .environment(\.glassFace, look.face)
            .environment(\.dropdownGlass, surface == .barPopovers || surface == .barDrop)
        if frame {
            styled.pilotWindowStyles()
                .foregroundStyle(look.text)
                .tint(look.accent)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
        } else {
            styled
        }
    }
}

/// The part of the page shown now, in its own host (KeptPages). The page, its part and the extension come in as the host
/// is shown, so a kept host left out of the window never turns into the page shown since.
private struct PagePart: View {
    @Bindable var model: AppWindowModel
    let page: AppPage
    let section: AppSection?
    let extensionPage: String?
    @Environment(\.buildStage) private var stage

    /// The pages built in two steps on a first visit (BuildStage.inTwo): many blocks, so a piece a frame laid the whole page
    /// out again and again, each time after a wait for the screen (complete after the pick, as build 4225 logged it: Clipboard
    /// 171 ms, Menu bar 160, Voice 133, Tiling 125). Home too: the window full at 72 ms, not 105, in build 4268. Not where the
    /// second step would hold the window longer than any frame does now (Pilot 104 ms against 35, Dock 70 against 51, System 37
    /// against 21), nor where nothing is won (Themes, Menu, Wallpapers, Workspaces).
    private static let inTwo: Set<AppPage> = [.home, .captures, .clipboard, .menuBar, .voice, .tiling, .files, .cursor, .upkeep]

    var body: some View {
        if Self.inTwo.contains(page) { stage?.inTwo = true }
        return content.modifier(HeldLook(surface: .page(page))).modifier(PageLanding(model: model, page: page))
    }

    /// A page that reads on a repeat takes `model.live`; one that reads once as it shows takes `model.onScreen`. Each is
    /// false while the part is hidden (WhileShown), and Binds and Launcher keep the search they last showed (HeldSearch):
    /// only those read `pageShown`, so a part hidden or shown again redraws them alone. Menu bar's preview reads both in
    /// a view of its own (PreviewHold), so its page never redraws for them.
    @ViewBuilder private var content: some View {
        switch page {
        case .home:
            HomePage { model.go($0) }
        case .binds:
            Group {
                if section == .mouse {
                    // The blocks carry the page's intro (Sven's round 3 notes on build 2300). In the settings process its
                    // catch runs on Pilot's tap (`mouse-learn`, speed spec T14).
                    KitPage { MouseButtonsBlocks() }
                } else if section == .allActions {
                    // The List button's list as a tab (Sven, 2026-11-27); the window's search narrows it.
                    HeldSearch(model: model) { InstrumentBindsList(seed: $0, picked: .allActions) { model.go($0) } }
                } else {
                    HeldSearch(model: model) {
                        if DrawnBinds.isOn { DrawnBindsPage(search: $0, startOnPlain: section == .plainCombos, model: model) }
                        else { BindsKeyboardPage(search: $0, startOnPlain: section == .plainCombos, editBind: model.editBind, tookEdit: { model.editBind = nil }) { model.go($0) }
                            .equatable() }
                    }
                }
            }
            .modifier(HyperKeyAsk())
        case .menu:
            HeldSearch(model: model) {
                MenuPage(section: section, search: $0, editAlias: model.editAlias, tookAlias: { model.editAlias = nil },
                         editBind: { model.editBind = $0; model.go(AppPlace(.binds)) })
                    .equatable()
            }
        case .workspaces: WorkspacesSettingsView()
        // Tiling's More: the focused window's exact rows (pilot-ui-redesign T16).
        case .tiling: TilingSettingsView()
        // The menu bar lane's page (card agent-bo-95422913).
        case .menuBar: MenuBarPage(items: section == .menuBarItems)
        // Pilot's dock's own page (round 4).
        case .dock: DockPage(model: model)
        case .wallpapers: WallpapersPage()
        case .cursor: CursorPage()
        case .look where section == .themeCatalogue: ThemeCataloguePage()
        case .look: LookPage()
        case .system: WhileShown { SetupPage(onScreen: $0 && model.onScreen, section: model.setupSection, tookSection: { model.setupSection = nil }).equatable() }
        case .upkeep: UpkeepPage()
        case .clipboard: ClipboardSettingsView()
        case .captures:
            if section == .captureHistory { CaptureHistoryPage() } else { CapturesPage(recording: section == .recording) }
        case .snippets: SnippetsSettingsView(editSnippet: model.editSnippet, tookSnippet: { model.editSnippet = nil }).equatable()
        case .notes: WhileShown { NotesPage(onScreen: $0 && model.onScreen) }
        case .files:
            switch section {
            case .folders: FolderDesignsView()
            case .openWith: OpenWithPage()
            // File search is a place on the front (settings tidy), which the window scrolls to.
            default: ConvertPage()
            }
        case .general: GeneralPage()
        case .ai:
            switch section {
            case .aiSetup: AISetupPage()
            default: AIPage()
            }
        case .voice: VoicePage(more: section == .voiceMore)
        case .extras: ExtrasPage { model.go($0) }
        case .extensions:
            if let id = extensionPage {
                WhileShown { shown in ExtensionSurfacePage(id: id, onScreen: shown && model.live) { model.extensionFocus = $0; model.go(AppPlace(.extensions)) } }.id(id)
            } else {
                // One list (Q601): a link to the catalogue picks its first row once it is read.
                WhileShown { shown in ExtensionsPageView(onScreen: shown && model.onScreen, focus: $model.extensionFocus, toCatalogue: section == .extensionCatalogue,
                                   landedCatalogue: { model.sections[.extensions] = nil },
                                   editBind: { model.editBind = $0; model.go(AppPlace(.binds)) }, openPage: { model.goExtensionPage($0) }) }
            }
        }
    }
}

/// What the window asks of the part shown (a landing, a ring), never of a part kept hidden: `shown` is read first, so a
/// hidden part reads none of it and no switch elsewhere redraws it (page-switch-3).
private struct PageLanding: ViewModifier {
    @Environment(\.pageShown) private var shown
    @Bindable var model: AppWindowModel
    let page: AppPage

    func body(content: Content) -> some View {
        content
            // A block a link or the search asked for, on More (simplify-pages T7) or a front (Sven, 2026-11-11, after 2276):
            // KitMore or KitLanding lands there, then clears it.
            // Only the page shown takes them: the host being left may still update once as the switch lands.
            .environment(\.blockLanding, here(model.blockFocus).map { place in BlockLanding(place: place) { model.blockFocus = nil } })
            // The setting row a search result opened, ringed for 2 s (pilot-ui-redesign T6).
            .environment(\.landingRing, here(model.ringed))
    }

    /// `value` while this part shows and is the window's page, read only then.
    private func here<T>(_ value: @autoclosure () -> T?) -> T? { shown && model.page == page ? value() : nil }
}

/// A page's view given whether its part shows (`pageShown`), for the `onScreen` and `live` it takes.
private struct WhileShown<Content: View>: View {
    @Environment(\.pageShown) private var shown
    @ViewBuilder let content: (Bool) -> Content
    var body: some View { content(shown) }
}

/// A page's view given the window's search as its part last showed it: a part kept hidden keeps its words, and typing
/// on another page never redraws it.
private struct HeldSearch<Content: View>: View {
    @Environment(\.pageShown) private var shown
    let model: AppWindowModel
    @ViewBuilder let content: (String) -> Content
    @State private var held = Held()
    private final class Held { var query = "" }

    var body: some View {
        if shown { held.query = model.query }
        return content(held.query)
    }
}

/// The window's pages kept built (perf-round; Sven on combined-5, build 2962: switching pages still lagged, SwiftUI
/// building and laying out the page being 80 to 90 % of a switch, page-perf): each part visited is a host of its own,
/// kept while the window is open, and a return visit only shows it again. A part not shown stays in the window, hidden
/// (page-switch-3; Sven on combined-6, build 2995: "still a bit slow and laggy": putting a removed host back cost a
/// return visit 30 to 40 ms more), so no click, key equivalent or accessibility read reaches it and it loses the
/// keyboard as it goes; its views see `pageShown` false, and every timer, task, observer and extension session a page
/// runs stops on it (`onScreen` and `live` false, `onPageLeave`) until it shows again. Past `PageDeck.cap` the part
/// shown longest ago goes, its views disappearing as before: with a cap of one (Q846), the part left, once it is told.
struct KeptPages<Content: View>: NSViewRepresentable {
    let key: String
    /// Its picks reach the deck before SwiftUI does (PageDeck.picture).
    let model: AppWindowModel
    /// What each part's bar reads beside its page (PageDeck.chrome).
    let more: PanelMore
    /// The parts to build ahead, the likeliest first (PageDeck.buildAhead).
    var ahead: [PageDeck.Ahead] = []
    /// A part's view: its page, its part and the extension whose page it is.
    @ViewBuilder var content: (AppPage, AppSection?, String?) -> Content

    func makeNSView(context: Context) -> PageDeck {
        let deck = PageDeck()
        model.picking = { [weak deck] in deck?.picture($0) }
        model.prefetching = { [weak deck, weak model] page in
            guard let deck, let model, PageDeck.warmHere > 0 else { return }
            deck.prefetch(page.map { PageDeck.Ahead($0, in: model) })
        }
        deck.showing = { [weak model] in model?.live == true }
        // What a part's frame (PartFrame) shows beyond its page: its picture is stale once any of it changed while hidden.
        // Not the tab picked: each part marks its own (InstrumentToolbar).
        deck.chrome = { [more] in
            "\(more.tabs) \(more.open) \(more.keysShown) \(ExtensionPages.shared.entries.map(\.id))"
        }
        return deck
    }

    /// The deck takes what it is offered. Asked its fitting size instead, AppKit fills a layout engine with every kept
    /// page's constraints to answer, on every switch and again as it resumes (page-switch-4: 15 % of a switch).
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PageDeck, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
    func updateNSView(_ deck: PageDeck, context: Context) {
        // A landing, a ring or an edit asked for waits on its block: that part is built whole.
        let whole = model.blockFocus != nil || model.ringed != nil || model.setupSection != nil
            || model.editBind != nil || model.editAlias != nil || model.editSnippet != nil || model.extensionFocus != nil
        deck.show(key, root(model.page, model.section(of: model.page), model.extensionPage), whole: whole)
        deck.buildAhead(ahead) { root($0.page, $0.section, nil) }
    }

    private func root(_ page: AppPage, _ section: AppSection?, _ extensionPage: String?) -> AnyView {
        AnyView(content(page, section, extensionPage).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).ignoresSafeArea())
    }
}

/// KeptPages' view: the shown part's host, and the other parts kept, hidden.
final class PageDeck: NSView {
    /// How many parts stay built: the one shown alone (Sven, 2026-12-27, Q846: "One page"; six since 2026-12-12 held 180 to
    /// 235 MB, one holds 75 to 100, and an open's processor time went from 5.5 s to 0.7). A part left goes once it has
    /// saved what it holds (`tellLeft`), one with an editor open stays (`holdsPage`), so nearly each switch is a first visit,
    /// built in view. More than one: the warm set after an open, then the ones shown last (`keep`),
    /// all but the one shown gone 15 min after the window leaves use (`trimAfter`).
    static let cap = PageBench.kept ?? warm + 1
    /// How many of the likeliest pages are built as the window opens, filling the deck to `cap` and no further: none (Q846),
    /// nor the page the pointer rests on (AppWindowModel.prefetch). Five did until then, the most visited first
    /// (PageVisits.likeliest; speed spec T19).
    static let warm = 0
    /// How many parts this process's window builds ahead, the page under the pointer among them: none in Pilot's own
    /// window while the settings process holds the pages (ADR 0019), which opens there only for AI and Binds › Mouse, so
    /// a page built ahead would be memory no visit there uses. (Its build first held the key tap too, turns up to 360 ms,
    /// window-lag, Sven's log of 2026-12-09, until the taps got a thread of their own, EventTapThread.)
    static func warm(settingsProcess: Bool, inSettingsProcess: Bool) -> Int { settingsProcess && !inSettingsProcess ? 0 : warm }
    static var warmHere: Int { warm(settingsProcess: SettingsProcess.isOn, inSettingsProcess: PilotFolder.readOnly) }
    private var hosts: [String: PageHost] = [:]
    /// The parts by when they showed, the one showing last.
    private(set) var order: [String] = []
    var shown: String? { order.last }

    override var isFlipped: Bool { true }

    /// The shown part follows the window's size at once; a kept one once the window has been quiet (`staleKept`), so its
    /// return visit still flips to it (picture; speed spec T23: refused after every resize).
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        if let shown, let host = hosts[shown], host.frame != bounds { host.frame = bounds }
        if !inLiveResize { followSize() }
    }

    /// A drag of the window's edge: the kept parts follow once it ends, never at a size the next step changes.
    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        followSize()
    }

    private func followSize() {
        guard staleKept != nil else { return }
        quietAgain = true
        armAhead()
    }

    /// A kept part, whole, left at another size than the deck's under the look still worn (a picture of another look is
    /// refused anyway).
    private var staleKept: String? {
        order.dropLast().first { key in
            guard building[key] == nil, let host = hosts[key], host.isHidden, let left = host.left else { return false }
            return host.frame.size != bounds.size && left.look == LookKey(.shared) && left.appearance == host.effectiveAppearance.name
        }
    }

    /// Kept part `key` laid out and drawn at the deck's size, hidden as it was: its look and frame held, only its size and
    /// place new.
    private func redraw(_ key: String, in window: NSWindow) {
        guard let host = hosts[key], let left = host.left else { return }
        host.frame = bounds
        drawHidden(host, in: window) { host.layoutSubtreeIfNeeded() }
        host.left = PageHost.Left(look: left.look, appearance: left.appearance, chrome: left.chrome, at: host.convert(host.bounds, to: nil),
                                  window: window.frame.size)
    }

    /// `work` done on hidden part `host`, drawn and hidden again before its commit, so no frame shows it and no event
    /// reaches it; the keyboard stays where it was.
    private func drawHidden(_ host: PageHost, in window: NSWindow, _ work: () -> Void) {
        let responder = window.firstResponder
        host.isHidden = false
        work()
        host.displayIfNeeded()
        host.isHidden = true
        if window.firstResponder !== responder { window.makeFirstResponder(responder) }
    }

    /// What a part's frame shows beyond its page (KeptPages).
    var chrome: () -> String = { "" }

    /// Shows part `key`. A part not built yet is built in view a few pieces a frame (`buildInView`), unless `whole` (a
    /// landing or a ring waits on a block that would not be there yet).
    func show(_ key: String, _ root: AnyView, whole: Bool = false) {
        let host: PageHost, whole = whole || PageBench.build == "whole"
        // A part still being built (in view, or ahead) is a first visit, and goes on being built in view.
        let built = hosts[key] == nil || building[key] != nil
        if whole, let half = building[key] { finish(key, half) }
        if let kept = hosts[key] {
            // A part built a piece at a time keeps its stage: without it every Staged container would be another view, built
            // again.
            kept.rootView = PageHost.root(kept.stage.map { AnyView(root.environment(\.buildStage, $0)) } ?? root, kept.slot)
            host = kept
        } else if whole {
            host = PageHost(root)
        } else {
            let stage = BuildStage()
            let making = ContinuousClock.now
            host = PageHost(AnyView(root.environment(\.buildStage, stage)))
            PageBench.made(.now - making)
            host.stage = stage
            building[key] = Building(stage: stage)
        }
        if hosts[key] == nil {
            // Sized by this view, never by its content: no constraints, no intrinsic size to work out.
            host.sizingOptions = []
            hosts[key] = host
        }
        guard shown != key || host.superview !== self || host.isHidden else { return }
        // A part being built ahead, hidden, as this pick comes: named in the switch line (speed spec T1's R24).
        let behind = building.keys.first { $0 != key && hosts[$0]?.isHidden == true }
        PageSwitchTiming.showed(from: shown, to: key, first: built, behind: behind)
        if let shown, let old = hosts[shown], old !== host { hide(old) }
        order.removeAll { $0 == key }
        order.append(key)
        if host.frame != bounds { host.frame = bounds }
        host.slot.inView = true
        let adding = ContinuousClock.now
        if host.superview === self { host.isHidden = false } else { addSubview(host) }
        PageBench.added(.now - adding)
        PageBench.showed(key, first: built)
        matchLayers()
        tellSoon()
        // The part just left stays until it is told (`tellLeft`): a field saves as it loses the keyboard, a turn from now.
        keep(max(Self.cap, 2))
        // Its first frame: as many pieces as fit now, the rest in the frames after.
        if let half = building[key] { buildInView(key, half, host) }
    }

    /// The window came into use or left it (AppWindowModel.live: on screen and key). Out of use for `trimAfter`, only the
    /// part shown stays (memory-2: Sven's window, left open behind others for 27 h, held four parts, 29 MB of the 56 MB it
    /// took; memory-launch: a window left open in view but not key held its warm set, 9 to 11 parts, 60 to 120 MB more
    /// than one, as only covered or off screen counted); back in use, building ahead refills the deck once the window is
    /// quiet, and a return visit to a part that went before then is a first visit again. Told by `followShowing`.
    /// A scroll or a click on the window meanwhile is use: the wait starts again. In the settings process the trim is also
    /// where the window swaps itself for a fresh process (SettingsRole.recycle), one part built or more.
    private func live(_ on: Bool) {
        stopTrim()
        guard !on else { return armAhead() }
        guard order.count > 1 || SettingsRole.isOn else { return }
        armTrim()
        trimInput = NSEvent.addLocalMonitorForEvents(matching: Self.input) { [weak self] event in
            MainActor.assumeIsolated {
                if let self, event.window === self.window { self.trimTimer?.fireDate = Date(timeIntervalSinceNow: self.trimAfter) }
            }
            return event
        }
    }

    private func armTrim() {
        let timer = Timer(timeInterval: trimAfter, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.stopTrim()
                self.keep(1)
                // Not swapped (locked, a sheet, another Space, refused): the wait starts again while still out of use.
                if SettingsRole.isOn { SettingsRole.recycle { [weak self] in if let self, !self.showing() { self.live(false) } } }
            }
        }
        timer.tolerance = min(30, trimAfter / 10)
        RunLoop.main.add(timer, forMode: .common)
        trimTimer = timer
    }
    /// 15 min out of use (Sven, 2026-11-26, Q412: "make it 15m"): a quick switch away keeps every page fast.
    var trimAfter: TimeInterval = SettingsRole.idleSeam ?? 900
    private var trimTimer: Timer?
    private var trimInput: Any?

    private func stopTrim() {
        trimTimer?.invalidate()
        trimTimer = nil
        if let trimInput { NSEvent.removeMonitor(trimInput) }
        trimInput = nil
    }

    /// The `count` parts shown last stay; the rest go, the one shown longest ago first (a part built ahead counts as
    /// shown before all, `buildNextAhead`), one of `PageVisits.always` only once no other is left.
    /// The part shown never goes, nor one with an editor open (`holdsPage`), which `count` leaves out: it takes no other's
    /// place.
    private func keep(_ count: Int) {
        let always = Set(ahead.filter { PageVisits.always.contains($0.page) }.map(\.key))
        var free = order.dropLast().filter { hosts[$0]?.slot.holds.isEmpty != false }
        while free.count >= max(count, 1) {
            drop(free.remove(at: free.firstIndex { !always.contains($0) } ?? 0))
        }
    }

    private func drop(_ key: String) {
        order.removeAll { $0 == key }
        building[key] = nil
        // The pointer still on its row: not built again unasked, pushing out another part, until it rests there anew.
        if hovered?.key == key { hovered = nil }
        guard let gone = hosts.removeValue(forKey: key) else { return }
        // Its tree goes with it: emptied first, so nothing the views hold keeps the host alive.
        gone.removeFromSuperview()
        gone.rootView = AnyView(EmptyView())
    }

    // MARK: Building a piece at a time (page-first, page-instant)

    /// A part not whole yet: its stage, and each turn's main-thread time so far.
    final class Building {
        let stage: BuildStage
        var turns: [Duration] = []
        /// When its first piece was built, for the time it took to be whole.
        let began = ContinuousClock.now
        /// Shown with all it shows drawn: the rest, below the fold, waits for the window to be quiet (`buildInView`).
        var below = false
        /// The page's scroll view, once found (`filled`).
        weak var scroll: NSScrollView?
        /// The turn ahead whose piece first put the page's own content in its scroll view (speed spec T1's R29).
        var contentTurn: Int?
        init(stage: BuildStage) { self.stage = stage }
    }
    /// The parts not whole yet: the one shown is built in view, the others hidden while the window is quiet.
    private var building: [String: Building] = [:]

    /// How long a frame of a part built in view may spend adding pieces: the next piece starts only within it (Sven on
    /// build 3142, "pages still lag the same": every switch was a first visit, 100 to 330 ms in one frame).
    static let frameBudget: Duration = .milliseconds(8)

    /// One frame of part `key`, shown: pieces top down, each block whole before the next (BuildStage), until the frame's
    /// budget is spent; the next frame goes on at the screen's next refresh, so each frame draws more of the page and
    /// nothing drawn moves. Once the page fills the window, what is below the fold goes on a piece a run loop turn
    /// (`buildNextAhead`), and a scroll or a key in this window finishes it at once (page-frames: on combined-13 General,
    /// Binds and Menu bar held 45 to 170 ms frames after they drew, building blocks no one saw yet). A page of many blocks
    /// (`PagePart.inTwo`) has its first frame and then the rest in one go.
    /// A switch away leaves the rest to `buildNextAhead`, hidden.
    private func buildInView(_ key: String, _ half: Building, _ host: PageHost) {
        let start = ContinuousClock.now
        let stage = half.stage
        stage.inView = true
        // At least a pass a frame: the first has the part's frame and the page's top, whatever they cost.
        var full = false
        repeat {
            step(stage, host)
            full = filled(half, host)
        } while stage.held && !full && ContinuousClock.now - start < Self.frameBudget && stage.step < Self.turnsMost
        half.turns.append(ContinuousClock.now - start)
        PageBench.pass(ContinuousClock.now - start)
        guard stage.held && stage.step < Self.turnsMost else { return finish(key, half) }
        if stage.inTwo || PageBench.build == "two" {
            // This frame on its way to the screen, then the rest at once.
            AfterCommit.observe(repeats: false) { [weak self] in
                guard let self, shown == key, building[key] === half else { return }
                let start = ContinuousClock.now
                stage.step = .max
                host.layoutSubtreeIfNeeded()
                half.turns.append(ContinuousClock.now - start)
                PageBench.pass(ContinuousClock.now - start)
                finish(key, half)
            }
            return
        }
        if full {
            PageBench.filled()
            // The rest below the fold right after it, a piece a run loop turn (`buildNextAhead`), not once the window has
            // been quiet 300 ms: the wait put a whole first visit at 495 to 538 ms (speed spec T20). A press still puts
            // the next piece off, and one in this window that reaches below the fold finishes the page first (`armAhead`).
            // Armed once this frame is committed: a timer due at once ran its first piece before the frame was drawn
            // (drawn 6 to 17 ms later on the pages with a rest).
            half.below = true
            quietAgain = false
            AfterCommit.observe(repeats: false) { [weak self] in self?.armAhead() }
            return
        }
        // The next frame's pieces at the screen's next refresh: one pass a frame, the frame in between drawn and shown
        // (page-frames: passes queued on the run loop ran back to back, the screen's frames waiting on them).
        passKey = key
        if passLink == nil { passLink = refreshLink(#selector(pass)) }
    }

    /// The part built in view at the next refresh (`buildInView`), and the screen's refreshes that bring it.
    private var passKey: String?
    private var passLink: (any RefreshSource)?

    @objc private func pass() {
        let key = passKey
        passKey = nil
        if let key, shown == key, let half = building[key], !half.below, let host = hosts[key] { buildInView(key, half, host) }
        // None next: the link holds the deck until it goes.
        if passKey == nil { stopPass() }
    }

    private func stopPass() {
        passLink?.invalidate()
        passLink = nil
    }

    /// The part shown is whole (a warm spare's Home, SettingsRole.warm).
    var shownWhole: Bool { shown.map { building[$0] == nil } == true }

    /// Whether the shown part is still built in view: its switch has not settled (SwitchFrames).
    var buildingInView: Bool { shown.flatMap { building[$0] }.map { !$0.below } == true }

    /// One pass: the container holding children back built last adds one, and the part is laid out with it.
    private func step(_ stage: BuildStage, _ host: PageHost) {
        stage.step += 1
        stage.held = false
        stage.tickets = 1
        host.layoutSubtreeIfNeeded()
        // Held back, yet no container took the piece: the one built last went (a branch not taken any more).
        if stage.held, stage.tickets == 1, !stage.holders.isEmpty { stage.holders.removeLast() }
    }

    /// Whether `event` reaches below the fold of part `host`: a scroll, a key, or a press on one of its scrollers, which
    /// drags the page, in this deck's window (another window's key or scroll builds nothing here).
    private func passesFold(_ event: NSEvent, _ host: PageHost) -> Bool {
        guard event.window === window else { return false }
        if event.type == .scrollWheel || event.type == .keyDown { return true }
        guard event.type == .leftMouseDown, let hit = host.hitTest(convert(event.locationInWindow, from: nil)) else { return false }
        return sequence(first: hit, next: \.superview).contains { $0 is NSScroller }
    }

    /// Whether part `host`'s page runs past the window: its scroll view (the widest, not the page list's) holds more than
    /// it shows.
    private func filled(_ half: Building, _ host: PageHost) -> Bool {
        if half.scroll?.isDescendant(of: host) != true { half.scroll = Self.pageScroll(in: host) }
        return half.scroll.map(Self.runsPast) ?? false
    }

    /// A part's page scroll view: the widest, not the page list's.
    static func pageScroll(in host: NSView) -> NSScrollView? {
        func scrolls(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls) }
        return scrolls(host).max { $0.frame.width < $1.frame.width }
    }

    /// Whether `scroll` holds more than it shows.
    static func runsPast(_ scroll: NSScrollView) -> Bool {
        guard let page = scroll.documentView else { return false }
        return page.frame.height > scroll.contentView.bounds.height
    }

    /// Part `key` is whole from now on: every container shows all its children.
    private func finish(_ key: String, _ half: Building) {
        half.stage.step = .max
        building[key] = nil
        if key == shown { PageBench.filled(); PageBench.whole() }
        guard let host = hosts[key] else { return }
        if host.isHidden, let window { host.left = left(host, in: window) }
        if half.stage.inView || half.below { PageSwitchTiming.builtInView(key, turns: half.turns, whole: ContinuousClock.now - half.began) }
        else { PageSwitchTiming.builtAhead(key, turns: half.turns, content: half.contentTurn) }
    }

    struct Ahead { let key: String; let page: AppPage; let section: AppSection? }
    /// The parts to build ahead, the likeliest first, and their views.
    private var ahead: [Ahead] = []
    private var aheadRoot: (Ahead) -> AnyView = { _ in AnyView(EmptyView()) }
    /// Whether the window shows and is key: nothing is built ahead behind a closed, covered or left window.
    var showing: () -> Bool = { false }
    /// The next piece ahead: at the run loop's next turn while the window stays quiet, after `quiet` once a press came.
    private var aheadTimer: Timer?
    private var aheadInput: Any?
    /// How long the window stays quiet (no switch, key, click or scroll) before the next part is built ahead.
    static let quiet: TimeInterval = 0.3
    /// What a press is: any of these waiting or arriving puts the next part off until the window is quiet again.
    private static let input: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]

    /// The window's likeliest next parts, its warm set (Sven, 2026-11-22, Q341 A; 2026-11-25, Q375 B): once the window
    /// has drawn its page and stays quiet, each is built hidden and never past `cap`, so its first visit is a return
    /// visit. A part is built a piece a run loop turn (BuildStage, Q344 B), so a press waits at most one piece; a
    /// key, click, scroll or switch, or a first visit still built in view, puts the next piece off until the window is
    /// quiet again. A part left half built goes on the same way, hidden; one clicked before it is whole goes on in view at
    /// once. They go with the window's tree as it closes, as every kept part does.
    func buildAhead(_ parts: [Ahead], root: @escaping (Ahead) -> AnyView) {
        ahead = parts
        aheadRoot = root
        // Called as the window's views update, a switch among them: the next piece waits for the window to be quiet, but
        // for the rest of the page shown below its fold, which goes on right after it (T20).
        if shown.flatMap({ building[$0] })?.below != true { quietAgain = true }
        armAhead()
    }

    private var nextAhead: Ahead? {
        if let hovered, hosts[hovered.key] == nil { return hovered }
        return order.count < Self.cap ? ahead.first { hosts[$0.key] == nil } : nil
    }

    /// The part the pointer rests on (AppWindowModel.prefetch), built before the warm set.
    private var hovered: Ahead?
    /// `hovered` while there is something of it to build: not shown, and not whole.
    private var wanted: Ahead? {
        hovered.flatMap { $0.key != shown && (hosts[$0.key] == nil || building[$0.key] != nil) ? $0 : nil }
    }

    /// Builds part `part` hidden (nil: the pointer left), a piece a refresh from the next one, as a part built ahead is;
    /// room is made for it past `cap` only as its build begins (`buildNextAhead`).
    func prefetch(_ part: Ahead?) {
        // The pointer left before the part was begun: it is not built (one begun goes on, as a part built ahead does).
        guard let part else { return hovered = nil }
        guard window != nil else { return }
        hovered = part
        guard wanted != nil else { return }
        quietAgain = false
        armAhead()
    }

    /// A part half built: the one the pointer rests on first (none while that one waits to begin, `nextAhead`), as its
    /// click goes on from there; then the one shown, its fold filled (`buildInView`), then those hidden, the one shown
    /// longest ago first. Hidden ones first held the page shown half built behind them (Sven's first System visit on build
    /// 3268: whole 1,939 ms after its first frame, Menu built ahead in between).
    private var quietHalf: String? {
        if let wanted, showing() { return building[wanted.key] == nil ? nil : wanted.key }
        if let shown, building[shown]?.below == true { return shown }
        return order.first { $0 != shown && building[$0] != nil }
    }

    /// The most turns a part is built in a piece at a time.
    static let turnsMost = 400
    /// A press arrived: the next piece waits for the window to be quiet again (not the press that begins the click on the
    /// part being built, `wanted`).
    private var quietAgain = false

    private func armAhead() {
        aheadTimer?.invalidate()
        aheadTimer = nil
        let quiet = quietHalf
        guard window != nil, quiet != nil || nextAhead != nil || staleKept != nil else { return stopAhead() }
        if aheadInput == nil {
            aheadInput = NSEvent.addLocalMonitorForEvents(matching: Self.input) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // The page shown is cut at the fold: whole before the scroll or the key reaches it. In one layout: built a
                    // piece at a time to the next screen, each piece laying out the whole page again, it took longer (Tiling
                    // 131 to 167 ms against 49, speed spec T20).
                    if let shown = self.shown, let half = self.building[shown], half.below, let host = self.hosts[shown],
                       self.passesFold(event, host) {
                        self.finish(shown, half)
                        host.layoutSubtreeIfNeeded()
                    }
                    // A press with the part the pointer rests on not whole yet is its click beginning: its build goes on.
                    if event.type != .leftMouseDown || self.wanted == nil { self.quietAgain = true }
                    self.armAhead()
                }
                return event
            }
        }
        // While the window stays quiet, a piece each time the run loop comes round, its frame committed and a press
        // looked for between pieces (`pressWaits`): back to back, not a piece a refresh of the screen, which at 60 Hz
        // held System's 52 pieces to 52 frames (speed spec T19). The key taps have their own thread (EventTapThread)
        // and the settings process arms none; a tap still on this run loop waits for the piece in hand.
        // After a press, the next piece once the window is quiet again.
        let timer = Timer(timeInterval: quietAgain ? Self.quiet : 0, target: self, selector: #selector(aheadPass(_:)),
                          userInfo: nil, repeats: false)
        quietAgain = false
        RunLoop.main.add(timer, forMode: .common)
        aheadTimer = timer
    }

    @objc private func aheadPass(_ sender: Any?) { buildNextAhead() }

    private func stopAhead() {
        aheadTimer?.invalidate()
        aheadTimer = nil
        if let aheadInput { NSEvent.removeMonitor(aheadInput) }
        aheadInput = nil
    }

    private func buildNextAhead() {
        guard !looking else { return }
        aheadTimer = nil
        let quiet = quietHalf
        let stale = quiet == nil ? staleKept : nil
        guard let window, quiet != nil || stale != nil || nextAhead != nil else { return stopAhead() }
        // The page shown, cut at the fold, goes on behind another window too: it scrolls there.
        guard showing() || quiet != nil && quiet == shown else { return stopAhead() }
        // A press already waiting goes first, and the page shown, still built in view.
        if buildingInView || pressWaits() {
            quietAgain = true
            return armAhead()
        }
        // A part kept through a resize before a new one: its return visit is near, a new part's first visit further off.
        if let stale {
            redraw(stale, in: window)
            return armAhead()
        }
        let start = ContinuousClock.now
        let key: String
        if let quiet {
            key = quiet
        } else {
            guard let next = nextAhead else { return stopAhead() }
            let stage = BuildStage()
            let host = PageHost(AnyView(aheadRoot(next).environment(\.buildStage, stage)), shown: false)
            host.stage = stage
            host.sizingOptions = []
            // Every part, frame and all, fills the deck: built at the size it will show at.
            host.frame = bounds
            host.isHidden = true
            hosts[next.key] = host
            // The part hovered makes its room past `cap` now, the part shown longest ago going (`keep`), never the one shown,
            // and counts as shown just before it: with the deck full from the open, resting on one row and then another
            // would otherwise throw out the first and build it again (T19). A part of the warm set counts as shown longest
            // ago, so its least likely part goes first past `cap`, System last (`keep`).
            let hover = next.key == hovered?.key
            if hover, order.count >= Self.cap { keep(Self.cap - 1) }
            order.insert(next.key, at: hover ? max(order.count - 1, 0) : 0)
            addSubview(host, positioned: .below, relativeTo: nil)
            building[next.key] = Building(stage: stage)
            key = next.key
        }
        guard let half = building[key], let host = hosts[key] else { return armAhead() }
        // A row or a card a pass, as nothing it adds shows yet (page-frames-5: the shown part's blocks below the fold,
        // whole, held 40 to 80 ms turns).
        half.stage.inView = false
        if key == shown {
            // The shown part's next piece below the fold, drawn as the window draws.
            step(half.stage, host)
        } else {
            // This turn's piece, built hidden.
            drawHidden(host, in: window) { step(half.stage, host) }
        }
        half.turns.append(ContinuousClock.now - start)
        // The page's own content is in once its scroll view, the wide one beside the list, holds something.
        if half.contentTurn == nil, key != shown {
            if half.scroll?.isDescendant(of: host) != true { half.scroll = Self.pageScroll(in: host) }
            if let scroll = half.scroll, scroll.frame.width > host.bounds.width / 2, (scroll.documentView?.frame.height ?? 0) > 0 {
                half.contentTurn = half.turns.count
            }
        }
        // Nothing held back: the part is whole, drawn at its size, so its first visit flips to it (picture). A part still
        // held back after `turnsMost` turns is finished whole in the next.
        if !half.stage.held || half.stage.step >= Self.turnsMost {
            finish(key, half)
            // The page shown is whole: the parts built ahead go on once the window has been quiet, as after a switch.
            if key == shown { quietAgain = true }
        }
        armAhead()
    }

    /// Whether a press waits in the queue. The look runs the run loop, so a refresh can land in `buildNextAhead` inside it:
    /// that one goes back (`looking`), as looks nested in looks ended in a trap, "Too many nested CFRunLoopRuns".
    private func pressWaits() -> Bool {
        looking = true
        defer { looking = false }
        return look()
    }
    private var looking = false
    /// The look itself; a test hands its own, as the real one, run among a whole suite's tests, ended the test process.
    var look: () -> Bool = { NSApp.nextEvent(matching: PageDeck.input, until: .distantPast, inMode: .default, dequeue: false) != nil }

    /// Whether the window was in use (`showing`) at the watch's last look.
    private var wasShowing = false
    private var following = false

    /// The window coming into use (AppWindowModel.live: on screen and key) or leaving it, watched while the deck is in a
    /// window: `live` builds ahead again or waits to trim. A run loop block, not the main queue's, so a nested run loop (a
    /// test's) runs it too.
    private func followShowing() {
        guard !following, window != nil else { return }
        following = true
        withObservationTracking { _ = showing() } onChange: { [weak self] in
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.following = false
                    guard self.window != nil else { return }
                    self.followShowing()
                    let now = self.showing()
                    if now != self.wasShowing { self.wasShowing = now; self.live(now) }
                }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }

    /// SwiftUI shows the first part before the deck is in the window: building ahead waits for the window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopAhead()
            stopPass()
            stopLeft()
            stopTrim()
        } else {
            // What a switch's frames line reads (SwitchFrames): this window's screen, and whether the page shown is settled.
            PageSwitchTiming.deck = self
            PageSwitchTiming.windowOpened = .now
            wasShowing = showing()
            followShowing()
            armAhead()
        }
    }

    /// A part left: hidden and out of the keyboard's way at once; its views are told with the shown one's (`tellSoon`).
    private func hide(_ host: PageHost) {
        if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: host) { window?.makeFirstResponder(nil) }
        host.isHidden = true
        host.slot.inView = false
        // A part left half built has no picture: shown again, it is built on in view (`finish` takes one once it is whole).
        host.left = host.stage.map { $0.step != .max } == true ? nil : window.map { left(host, in: $0) }
    }

    /// How `host` is left: under which look and frame, where in the window and at what window size (picture).
    private func left(_ host: PageHost, in window: NSWindow) -> PageHost.Left {
        PageHost.Left(look: host.slot.worn ?? LookKey(.shared), appearance: host.effectiveAppearance.name, chrome: chrome(),
                      at: host.convert(host.bounds, to: nil), window: window.frame.size)
    }

    /// The part `picture` drew as it was left, before SwiftUI puts it back.
    private(set) var pictured: String?

    /// The first frame of a return visit (page-switch-5; Sven, 2026-11-21: "how can we make the switch instant?"): kept
    /// part `key`'s own layers, as it drew when it was left, shown in place of the part showing now and committed at once,
    /// before the model's change reaches SwiftUI. The live switch (`show`) follows in the same run loop turn, so the next
    /// event reaches the live part, never the picture, and the picture is the part itself, glass and all: nothing is
    /// captured and nothing more is held. The part carries the frame that names its page (PartFrame), so this one frame is
    /// the whole switch: the page, its tab's mark, its list and its bar (page-frame). Not while the window's size, the look
    /// or what the part's frame reads changed since it was left (the part keeps them as they were until it shows again),
    /// nor on a first visit (nothing to show yet); a part built ahead was drawn whole, so it has one.
    func picture(_ key: String) {
        guard key != shown, let host = hosts[key], host.superview === self, host.isHidden, let window, let shown,
              let old = hosts[shown], let layer = host.layer, let oldLayer = old.layer
        else { return }
        if let why = Self.noPicture(left: host.left, look: LookKey(.shared), appearance: host.effectiveAppearance.name, chrome: chrome(),
                                    size: host.frame.size,
                                    window: window.frame.size) {
            return PageSwitchTiming.noPicture(key, why)
        }
        PageSwitchTiming.began()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        oldLayer.isHidden = true
        layer.isHidden = false
        CATransaction.commit()
        CATransaction.flush()
        pictured = key
        PageSwitchTiming.pictured()
        // Should SwiftUI not show `key` this turn after all, the layers go back to what their views say.
        AfterCommit.observe(repeats: false) { [weak self] in self?.matchLayers() }
    }

    /// Why a kept part, left as `left`, shows no picture of itself now, nil when it does: logged on a return visit, so a
    /// slow one names its cause (window-lag C).
    static func noPicture(left: PageHost.Left?, look: LookKey, appearance: NSAppearance.Name, chrome: String, size: NSSize,
                          window: NSSize) -> String? {
        guard let left else { return "left half built" }
        if left.window != window { return "window resized" }
        if left.look != look || left.appearance != appearance { return "look changed" }
        if left.chrome != chrome { return "frame changed" }
        if left.at.size != size { return "part resized" }
        return nil
    }

    /// Every kept part's layers as its view says, once a picture has done its job.
    private func matchLayers() {
        guard pictured != nil else { return }
        pictured = nil
        for host in hosts.values where host.layer?.isHidden != host.isHidden { host.layer?.isHidden = host.isHidden }
    }

    /// What a kept part was drawn under, with its appearance (PageHost.Left): its picture is stale once the theme, the
    /// style or the glass change. The theme by its values, not by how often it changed: a part kept through a try and its
    /// leave held the look it was left in (HeldLook), so it flips to it again (speed spec T23).
    struct LookKey: Equatable {
        let theme: PilotTheme
        let style: PilotStyle
        let glass: Bool
        let transparency: Int
        let glassBlur: GlassBlur
        let reduceTransparency, increaseContrast: Bool

        @MainActor init(_ look: Look) {
            theme = look.theme
            style = look.style
            glass = look.glass
            transparency = look.transparency
            glassBlur = look.glassBlur
            reduceTransparency = look.reduceTransparency
            increaseContrast = look.increaseContrast
        }
    }

    private var telling = false

    /// Each kept part's views learn whether they show once the switch has drawn: the part shown comes back as it was
    /// left, then resumes its reads, and the one left stops its own, a run loop turn later, so neither holds the switch.
    /// Waits for the commit (AfterCommit), then tells on the next turn: a block or a main-queue job queued now could run
    /// in this turn, before the commit. Run loop blocks, not the main queue's, so a nested run loop (a test's) runs them too.
    private func tellSoon() {
        guard !telling else { return }
        telling = true
        let main = CFRunLoopGetMain()
        AfterCommit.observe(repeats: false) { [weak self] in
            CFRunLoopPerformBlock(main, CFRunLoopMode.commonModes.rawValue) { MainActor.assumeIsolated { self?.tell() } }
            CFRunLoopWakeUp(main)
        }
        // Shown from inside the run loop's own wait (a display pass), the observer first runs on the next one.
        CFRunLoopWakeUp(main)
    }

    /// The part shown learns it shows; each part left learns it is hidden at a refresh of its own after that, so the
    /// two pages' updates never share a frame (page-frames-5: Menu bar → Look's return visit held one 40 ms turn after
    /// drawn).
    private func tell() {
        telling = false
        if let shown, let host = hosts[shown], !host.slot.shown { host.slot.shown = true }
        if untold.isEmpty { keep(Self.cap) }
        else if leftLink == nil { leftLink = refreshLink(#selector(tellLeft)) }
    }

    /// The parts left that still think they show.
    private var untold: [PageHost] { hosts.filter { $0.key != shown && $0.value.slot.shown }.map(\.value) }

    /// The screen's refreshes that tell the parts left, one a refresh (`tell`), then let go of those past `cap`: a refresh
    /// after the last was told, its views having saved.
    private var leftLink: (any RefreshSource)?

    @objc private func tellLeft() {
        if let left = untold.first { return left.slot.shown = false }
        stopLeft()
        keep(Self.cap)
    }

    private func stopLeft() {
        leftLink?.invalidate()
        leftLink = nil
    }

    /// A display link on the window's screen (the main one while the deck is in no window, or the window is on no screen
    /// or not ordered in, as a warm spare's is: SettingsRole.warm) calling `selector` each refresh. The window's first
    /// part is shown before the deck is in the window (load-lag: without a link then, Home stayed half built, and the
    /// warm-up waiting on it never began). A display that is off brings no refresh, so a timer stands in: a spare made
    /// then is whole.
    private func refreshLink(_ selector: Selector) -> (any RefreshSource)? {
        if ScreenEvents.isAsleep() {
            let timer = Timer(timeInterval: 1.0 / 60, target: self, selector: selector, userInfo: nil, repeats: true)
            timer.tolerance = 0.005
            RunLoop.main.add(timer, forMode: .common)
            return timer
        }
        let link = window?.screen != nil && window?.isVisible == true ? displayLink(target: self, selector: selector)
            : (NSScreen.main ?? NSScreen.screens.first)?.displayLink(target: self, selector: selector)
        link?.add(to: .main, forMode: .common)
        return link
    }
}

/// What calls the deck once a refresh until it is stopped: the screen's display link, or a timer while the display is off.
private protocol RefreshSource { func invalidate() }
extension CADisplayLink: RefreshSource {}
extension Timer: RefreshSource {}

/// A part built a piece at a time: ahead, hidden (PageDeck.buildAhead; Sven, 2026-11-22, Q344 B: "no key waits more than
/// one frame"), or in view on its first visit (PageDeck.buildInView; Sven on build 3142: "pages still lag the same").
/// Each pass the Staged container that began holding children back last shows one more, so a block is whole before the
/// next one comes and nothing drawn moves, until none holds any back. A part built whole has no stage.
@MainActor @Observable final class BuildStage {
    /// The pass the part's build is at; `.max` once it is whole.
    var step = 1
    /// Pieces this pass may still add: one, so a pass builds one child of one container.
    @ObservationIgnored var tickets = 1
    /// Whether a container held children back in the last pass: the part is not whole yet.
    @ObservationIgnored var held = false
    /// The containers holding children back, by when they began to: the last goes on first.
    @ObservationIgnored var holders: [ObjectIdentifier] = []
    /// Built in view: containers side by side show all their children at once (Staged.inView).
    @ObservationIgnored var inView = false
    /// The page has its first frame and then all the rest at once in view: each piece added lays the whole page out again,
    /// which costs a page of many blocks more than the blocks do (`PagePart.inTwo`).
    @ObservationIgnored var inTwo = false
}

extension EnvironmentValues {
    /// The stage of the part being built ahead; nil in a part built in view.
    @Entry var buildStage: BuildStage?
}

/// `content`'s children: all of them, or in a part built a piece at a time one more on a pass this container is the last
/// to have begun holding some back (BuildStage). Staged and whole are one view, so the part never builds again once it
/// is whole.
struct Staged<Content: View>: View {
    @Environment(\.buildStage) private var stage
    /// Children added a pass: more for many small ones (a board's keys).
    var by = 1
    /// Whether it adds them a piece at a time in view too: not children side by side, which each one added would resize.
    var inView = true
    @ViewBuilder var content: Content
    /// How many children it shows, and the turn it last added one in.
    @State private var shownSoFar = Shown()
    /// `seen`: it showed in view once, so it stays whole there (its children side by side) when the part builds on below
    /// the fold a child a pass. `whole`: it showed every child once, so children that come later (rows read late) come
    /// all at once, never a piece a pass under what is drawn (page-frames-5: Launcher's rows pushed the block under them
    /// down a row at a time).
    private final class Shown { var count = 0; var turn: Int?; var seen = false; var whole = false }

    var body: some View {
        if let stage {
            Group(subviews: content) { children in
                ForEach(children.prefix(shown(of: children.count, stage))) { $0 }
            }
        } else {
            content
        }
    }

    private func shown(of count: Int, _ stage: BuildStage) -> Int {
        let so = shownSoFar
        // Whole once, whole from then on, without reading the stage: no later pass runs it again.
        if so.whole { return count }
        guard stage.step != .max else { return count }
        let id = ObjectIdentifier(so)
        if !inView, stage.inView { so.seen = true }
        if !inView && so.seen { so.count = count }
        if so.count < count {
            if !stage.holders.contains(id) { stage.holders.append(id) }
            if so.turn != stage.step, stage.tickets > 0, stage.holders.last == id {
                stage.tickets -= 1
                so.turn = stage.step
                so.count = min(count, so.count + by)
            }
        }
        if so.count < count {
            stage.held = true
        } else {
            so.whole = true
            if let at = stage.holders.lastIndex(of: id) { stage.holders.remove(at: at) }
        }
        return so.count
    }
}

/// A kept part's host: its slot says whether it shows, and no key equivalent reaches it while hidden.
final class PageHost: NSHostingView<AnyView> {
    let slot = PageSlot()
    /// How it was hidden: under which look and frame, where in the window and at what window size (PageDeck.picture).
    var left: Left?
    struct Left: Equatable {
        let look: PageDeck.LookKey
        let appearance: NSAppearance.Name
        let chrome: String
        let at: NSRect
        let window: NSSize
    }
    /// How it was built, when it was built ahead a piece at a time (BuildStage).
    var stage: BuildStage?

    /// `shown` false for a part built ahead (PageDeck.buildAhead): its views start as a hidden part's.
    convenience init(_ root: AnyView, shown: Bool = true) {
        self.init(rootView: AnyView(EmptyView()))
        slot.shown = shown
        slot.inView = shown
        rootView = Self.root(root, slot)
    }

    /// The part's views over its slot, which sets `pageShown` for them.
    static func root(_ content: AnyView, _ slot: PageSlot) -> AnyView { AnyView(PageSlotRoot(slot: slot, content: content)) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool { isHidden ? false : super.performKeyEquivalent(with: event) }
}

/// Whether a kept part shows (PageDeck sets it; page-switch-3).
@MainActor @Observable final class PageSlot {
    var shown = true
    /// Whether the part is in the window's view: set as PageDeck shows or hides it, a turn before `shown`, so a part shown
    /// again wears the window's look in its first frame (HeldLook).
    var inView = true
    /// The look the part last drew in (HeldLook), which its picture is of: not the window's when that changed in the turn
    /// it was hidden (a try ended as Look is left, AppWindowModel.go).
    @ObservationIgnored var worn: PageDeck.LookKey?
    /// The editors open in the part (`holdsPage`): while there is one, the part stays built.
    @ObservationIgnored var holds: Set<UUID> = []
}

/// A kept part's root: only this reads its slot, so a part hidden or shown again updates from here down.
private struct PageSlotRoot: View {
    let slot: PageSlot
    let content: AnyView
    var body: some View {
        content.environment(\.pageShown, slot.shown).environment(\.pageInView, slot.inView).environment(\.pageSlot, slot)
    }
}

extension EnvironmentValues {
    /// Whether the window shows this view's page: false while PageDeck keeps the page hidden (page-switch-3).
    @Entry var pageShown = true
    /// Whether PageDeck has this view's part in view: as `pageShown`, but at once (PageSlot.inView).
    @Entry var pageInView = true
    /// The slot of this view's part, for HeldLook to say what the part wears; nil outside PageDeck.
    @Entry var pageSlot: PageSlot? = nil
}

extension View {
    /// `action` as this view disappears and each time its kept page is hidden behind another: what onDisappear did on a
    /// page switch while a page left the window (page-switch-3). A plain onDisappear in a page runs only as its part
    /// goes for good (past PageDeck.cap, or with the window).
    func onPageLeave(_ action: @escaping () -> Void) -> some View {
        onDisappear(perform: action).modifier(PageShownChange(shown: {}, hidden: action))
    }

    /// For an editor a click opens: its page stays built while it is open, whatever the deck keeps (PageDeck.cap), so what is
    /// half typed in it is there on the way back.
    func holdsPage() -> some View { modifier(PageHold()) }

    /// `action` as this view appears on its page shown and each time its kept page shows again: onAppear's twin of
    /// `onPageLeave`. A part built ahead, hidden (PageDeck.buildAhead), arrives as it first shows, so it never takes the
    /// keyboard from the page shown.
    func onPageArrive(_ action: @escaping () -> Void) -> some View {
        modifier(ShownAppear(action: action)).onPageReturn(action)
    }

    /// `action` each time this view's kept page shows again, after the switch has drawn: a one-shot read a `.task` makes
    /// as the page is built, again on each return visit, as when a removed page was put back.
    func onPageReturn(_ action: @escaping () -> Void) -> some View {
        modifier(PageShownChange(shown: action, hidden: {}))
    }
}

private struct PageHold: ViewModifier {
    @Environment(\.pageSlot) private var slot
    @State private var id = UUID()
    func body(content: Content) -> some View {
        content.onAppear { slot?.holds.insert(id) }.onDisappear { slot?.holds.remove(id) }
    }
}

private struct ShownAppear: ViewModifier {
    @Environment(\.pageShown) private var pageShown
    let action: () -> Void
    func body(content: Content) -> some View {
        content.onAppear { if pageShown { action() } }
    }
}

private struct PageShownChange: ViewModifier {
    @Environment(\.pageShown) private var pageShown
    let shown: () -> Void
    let hidden: () -> Void
    func body(content: Content) -> some View {
        content.onChange(of: pageShown) { pageShown ? shown() : hidden() }
    }
}

/// A page's name over it, in the style's page title; none in Instrument, whose toolbar names the page.
struct PageTitle: View {
    @Environment(\.ink) private var ink
    let text: String
    var body: some View {
        if ink.isInstrument { EmptyView() }
        else { Text(text).styleText(\.pageTitle).foregroundStyle(ink.text).accessibilityAddTraits(.isHeader) }
    }
}

extension PageDeck.Ahead {
    /// `page` on the part its window picked last.
    @MainActor init(_ page: AppPage, in model: AppWindowModel) {
        let section = model.section(of: page)
        self.init(key: PageView.key(page, section: section, extensionPage: nil), page: page, section: section)
    }
}
