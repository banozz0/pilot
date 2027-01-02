import PilotCore
import QuartzCore
import SwiftUI

/// One screen's bar (cards agent-bo-95422850, 851, 910, 911 and 914): the bar items placed in the top bar on three sides,
/// each drawn in its style with its popover, the full strip high; any change to the items redraws it.
struct TopBarView: View {
    /// The tiler's monitor name for this bar's screen.
    let screen: String
    let sources: BarSources
    let store: BarItemsStore
    /// The side an island's window draws; nil draws all three (a one-window bar, the renders).
    var own: TopBarSide? = nil
    /// Final group geometry for the island windows.
    var reportIsland: ((TopBarSide, CGRect) -> Void)? = nil
    /// Where the bar drew each slot, for the overflow item.
    var frames = BarFrames.shared
    var recorder = Recorder.shared
    var wallpapers = BarWallpapers.shared
    var dictation = DictationOverlay.shared
    var drag = BarDrag.shared
    var shares = BarShares.shared
    /// The items this bar holds readers for: the ones it shows, from appearing to going.
    @State private var held: Set<BarKind> = []

    var body: some View {
        let sides = store.settings.preview(.topBar).top ?? [:]
        let kinds = Set(sides.values.joined().flatMap(\.kinds))
        // Each slot is its own view, so a timer tick redraws the timer, not the bar.
        TopBarStrip(sides: sides, configuration: store.topBarConfiguration, look: Look.shared, background: store.background.shown(transparency: Look.shared.transparency), colour: store.colour, itemColours: store.itemColours,
                    wallpaper: wallpapers.strips[screen], foot: BarFoot(screen: screen, configuration: store.topBarConfiguration),
                    own: own.map { .init(side: $0, screen: screen, shares: shares, frames: frames, drag: drag) }, reportIsland: reportIsland, report: { [frames, screen] in frames.report($2, side: $0, index: $1, on: screen) },
                    // Capture shows the recording's time itself, in place of the red-dot control; checked first, so the bar
                    // never follows the recorder then.
                    trailing: !kinds.contains(.capture) && recorder.isActive ? AnyView(RecordingControl(recorder: recorder)) : nil,
                    live: dictation.inBar ? AnyView(DictationBarItem(overlay: dictation)) : nil, liveSide: dictation.setup.barSide,
                    overflow: AnyView(TopBarOverflow(screen: screen, sides: sides, sources: sources, store: store, frames: frames)),
                    moved: { [drag, screen] side, index in (drag.offset(side: side, index: index, on: screen), drag.lifts(side: side, index: index, on: screen)) }) {
            TopBarSlot(slot: $0, screen: screen, sources: sources, store: store)
        }
            // Here, not where the panel is made: the bar lives on, and a body follows the Themes page's theme and style.
            .styled(.topBar)
            .pilotTheme()
            .environment(\.takesKeyboard, false)
            .onAppear { hold(kinds) }
            .onChange(of: kinds) { hold(kinds) }
            .onDisappear { hold([]) }
    }

    /// Holds the readers `kinds` need and releases the rest, so an item drawing nothing yet (a battery not read) still
    /// starts its reader.
    private func hold(_ kinds: Set<BarKind>) { sources.readings.hold(kinds, replacing: &held) }
}

/// One slot of the top bar: a bar drop's item draws its own lit item (TopBarDropItem); every other slot is TopBarSlotView.
struct TopBarSlot: View {
    let slot: BarSlot
    let screen: String
    let sources: BarSources
    let store: BarItemsStore
    var lights = BarDropLights.shared

    var body: some View {
        if case .item(let entry) = slot, entry.kind == .pill {
            TopBarPillItem(lights: lights)
        } else if case .item(let entry) = slot, entry.kind.drop != nil {
            TopBarDropItem(entry: entry, sources: sources, store: store, lights: lights)
        } else {
            TopBarSlotView(slot: slot, screen: screen, sources: sources, store: store)
        }
    }
}

/// The open bar drops as the top bar lights them (spec Bar drops T4): BarDrops tells it after every change, so an item
/// relights however its drop opened or closed (its click, its key, Escape, a click outside).
@MainActor @Observable
final class BarDropLights {
    static let shared = BarDropLights()

    private(set) var open: Set<BarDropKind> = []
    /// What a click on a drop's item does: toggles that drop. Tests fake it.
    @ObservationIgnored var toggle: @MainActor (BarDropKind) -> Void = { BarDropLights.toggleDrop($0) }

    init(open: Set<BarDropKind> = []) { self.open = open }

    /// Every bar's item for each drop, so a drop can open under the one on its own screen.
    @ObservationIgnored private var anchors: [BarDropKind: [ScreenAnchor.Box]] = [:]
    func register(_ box: ScreenAnchor.Box, for drop: BarDropKind) { anchors[drop, default: []].append(box) }
    func unregister(_ box: ScreenAnchor.Box, for drop: BarDropKind) { anchors[drop]?.removeAll { $0 === box } }

    /// The centre of each drop's item showing on `bar`: an item gone for room, a preview strip's, or one an island's
    /// window crops out does not count.
    func itemCentres(on bar: CGRect) -> [BarDropKind: CGFloat] {
        Dictionary(uniqueKeysWithValues: anchors.keys.compactMap { drop in shown(drop, on: bar).map { (drop, $0.frame.midX) } })
    }

    /// The view drawing `drop`'s item where it shows on `bar`, and its frame (BarDropPlacement.shown).
    private func shown(_ drop: BarDropKind, on bar: CGRect) -> (view: NSView, frame: CGRect)? {
        let drawn = (anchors[drop] ?? []).compactMap { box -> (view: NSView, frame: CGRect, window: CGRect)? in
            guard let view = box.view, let window = view.window, let frame = view.screenFrame else { return nil }
            return (view, frame, window.frame)
        }
        return BarDropPlacement.shown(drawn.map { ($0.frame, $0.window) }, on: bar).map { (drawn[$0].view, drawn[$0].frame) }
    }

    /// Where `drop` hangs when its item drawn by `box` is clicked (spec desktop-controls T5): that item's own screen, its
    /// bar, the item's centre; nil when the item is not on a bar now. Every display's bar registers its own item, so the
    /// click names its box: taking the first registered one opened the drop on the wrong display (build 2276).
    func spot(of drop: BarDropKind, from box: ScreenAnchor.Box) -> BarDrops.Spot? {
        guard let view = box.view, let screen = view.window?.screen, let item = view.screenFrame else { return nil }
        let bar = Screens.bars[screen.localizedName].map { TopBarGeometry.frame(screen: screen.frame, strip: $0) }
        return .init(screen: screen.frame, visible: screen.visibleFrame, bar: bar, items: [drop: item.midX], ground: Self.ground(view))
    }

    /// The flat foot of the bar window `drop`'s item stands on inside `bar` (its key opens it there too); nil when none.
    func ground(of drop: BarDropKind, on bar: CGRect) -> CGRect? { shown(drop, on: bar).flatMap { Self.ground($0.view) } }

    /// An item's bar window (an island, the floating strip or the whole bar) less its drawn rounded corners.
    private static func ground(_ view: NSView) -> CGRect? {
        guard let window = view.window else { return nil }
        return PillPlacement.ground(window: window.frame, radius: window.contentView?.layer?.cornerRadius ?? 0)
    }

    /// The open pill drop's frame (screen points), for the bar's foot to leave a gap where it joins (BarFootGap).
    private(set) var pillDrop: CGRect?

    /// Reads BarDrops' open set; called by BarDrops after each change and after a click here.
    func refresh(_ drops: BarDrops = .shared) {
        let now = Set(BarDropKind.allCases.filter(drops.isOpen))
        if now != open { open = now }
        let pill = drops.window(.pill)?.frame
        if pill != pillDrop { pillDrop = pill }
    }

    /// Each item does what its key does: Ask AI's opens the chat as its action does (AIChatPanel.show: the idle reset, the
    /// route) or closes it; the terminal's toggles its drop as Hyper+T does (TerminalDrop.toggle: the shell's view, keyboard
    /// and all).
    static func toggleDrop(_ drop: BarDropKind, terminal: TerminalDrop = .shared) {
        switch drop {
        case .askAI:
            let chat = AIChatPanel.shared
            chat.isShown ? chat.hide() : chat.show()
        case .terminal:
            // Off in Extras: the item says so as its key does; an open drop still closes.
            if !terminal.isShown, SmallToolSettings.shared.hidden.contains(.terminalDrop) { return HUD.offTip(.terminalDrop) }
            RunCaller.with("top bar") { terminal.toggle() }
        case .pill:
            PillDrop.shared.toggle()   // no item clicked: the focused display, as its key does (the pill's item names its own)
        }
        shared.refresh()
    }
}

/// A bar drop's item (spec Bar drops T4, design C's `>_ TERMINAL` and `✦ ASK AI`): its glyph and its name in spaced caps,
/// lit in the accent over an underline tab while its drop hangs under the bar; a click toggles the drop, a right-click
/// opens the item's menu as every item's does.
struct TopBarDropItem: View {
    @Environment(\.style) private var style
    let entry: BarEntry
    let sources: BarSources
    let store: BarItemsStore
    var lights = BarDropLights.shared
    @State private var anchor = ScreenAnchor.Box()

    var body: some View {
        if let drop = entry.kind.drop {
            let lit = lights.open.contains(drop)
            PressButton(look: .kit) { lights.toggle(drop) } label: { label(lit) }
                .accessibilityLabel(entry.kind.title)
                .accessibilityAddTraits(lit ? .isSelected : [])
                .frame(maxHeight: .infinity)
                .onAppear { lights.register(anchor, for: drop) }
                .onDisappear { lights.unregister(anchor, for: drop) }
        }
    }

    private func label(_ lit: Bool) -> some View {
        let ink = lit ? Theme.accent : BarMetrics.glyphInk(style)
        return HStack(spacing: 5) {
            Image(systemName: BarParts.dropSymbol(entry.kind)).font(.system(size: 11, weight: .semibold))
            if entry.style == .iconName {
                // Tracking 1: a whole-point advance in Iosevka (5) and JetBrains Mono (6) at 10 pt, so every letter sits
                // the same on a 1x screen's pixels; 0.8 left them at mixed half-pixel phases (Sven, 2026-11-14).
                Text(entry.kind.title.uppercased()).font(font).tracking(1).lineLimit(1).fixedSize()
            }
        }
        .foregroundStyle(ink)
        .barTarget(BarTooltip.text(entry.kind, BarInputs()), at: anchor)
        .overlay(alignment: .bottom) {
            if lit { Capsule().fill(Theme.accent).frame(height: 2).padding(.horizontal, BarMetrics.inset).padding(.bottom, 2) }
        }
        .background(ScreenAnchor(box: anchor, rightClick: showMenu))
    }

    /// Instrument's small mono caps, as the C frames draw them.
    private var font: Font {
        Theme.mono(10, weight: .semibold)
    }

    private func showMenu() {
        guard let view = anchor.view else { return }
        let kind = entry.kind
        BarMenu.show(sources.menu(kind, in: .topBar, store: store), under: view) { [sources, store] action in
            sources.perform(action, on: kind, store: store) {}
        }
    }
}

/// The top bar's three sides, in either Look, on one opaque strip (card
/// agent-bo-95423007: the menu bar reveals under the bar, and none of it may show through), whatever Look's Glass says:
/// the bar's own Background and Colour decide (BarItemsStore; Sven, 2026-10-10, who could not read it on Look's Glass).
/// Glass leaves the strip clear over the bar window's glass (TopBarWindows.applyLook); islands and pills draw their own. On a picked colour the bar's text
/// turns white or near-black, whichever reads (StyleTokens.inked); on Glass and Clear in Instrument it does so for the
/// wallpaper under it, its light spots toned down behind the items as the macOS menu bar does (BarTone; Sven, Q254). It draws the Strip (card agent-bo-95423013, design
/// JJPiA9o30SA direction A), Omarchy's: no boxes, mono type, a hairline before the status glyphs and a rule along its
/// foot; the app's menus fold before any status item goes. The Strip is the only style (SPEC story 116). The bar and
/// the Menu bar page's preview both draw it, so the preview is the bar. Short of room, TopBarRow keeps every item whole and apart (card agent-bo-95423006),
/// and what goes for room folds into the overflow item.
struct TopBarStrip<Slot: View>: View {
    @Environment(\.style) private var style
    let sides: [TopBarSide: [BarSlot]]
    var configuration: BarPresetConfiguration? = nil
    var look: Look? = nil
    var background = TopBarBackground.solid
    var colour = ColourChoice.theme
    var glassPreview = false
    /// Item colours (EnvironmentValues.barItemColours), the bar's switch.
    var itemColours = false
    /// The wallpaper under the bar (BarWallpapers), which a Glass or Clear bar inks and tones itself for; the Menu bar
    /// page's preview has none.
    var wallpaper: WallpaperStrip.Grid? = nil
    /// Where this bar sits on its screen, so its foot's line can open where the pill's drop joins it; the preview has none.
    var foot: BarFoot? = nil
    /// The one side an island's window draws; nil draws all three.
    var own: BarOwnSide? = nil
    /// Where each slot is drawn, by its side and index in `sides`, in BarFrames' space: the strip's whole frame (card
    /// agent-bo-95423017).
    var reportIsland: ((TopBarSide, CGRect) -> Void)? = nil
    var report: ((TopBarSide, Int, CGRect) -> Void)? = nil
    /// Drawn after the right side's items while it is there: the recording's control (story 192, Q162).
    var trailing: AnyView? = nil
    /// Dictation's take (DictationBarItem), on `liveSide`: on the left just after Pilot's mark (first with no mark), so the
    /// left edge never moves; at the centre after its items, the group re-centred, never going for room; on the right
    /// first, before the status items, where it is the first to go on a crowded bar. Its words fold before any item goes.
    var live: AnyView? = nil
    var liveSide = TopBarSide.left
    /// Holds the slots that go for room, placed by TopBarRow only while any does (TopBarOverflow); the Menu bar page's
    /// preview has none.
    var overflow: AnyView? = nil
    /// The Menu bar page's preview: the centre island may leave the middle (TopBarRow.packed), and only the bar's ground
    /// is cut to its shape, so each piece's − above it shows whole (Sven on build 2372).
    var preview = false
    /// Drag to rearrange (spec drag-reorder): each slot's offset while a piece is dragged, and whether it is drawn over
    /// the rest; nil (the page's preview) moves nothing.
    var moved: ((TopBarSide, Int) -> (offset: CGFloat, lifted: Bool))? = nil
    @ViewBuilder let slot: (BarSlot) -> Slot

    var body: some View {
        // Instrument's (InstrumentBar) draws a hairline between the bar's groups, its caption face and the rule along its
        // foot.
        let islands = configuration?.preset.islands == true
        let instrument = style.kind == .instrument
        // Pills: each slot its own pill (BarPill), the sides' grounds left out.
        let pills = configuration?.preset == .pills, pilled = pills
        let rules = instrument ? sides.mapValues(InstrumentBar.hairlines(before:)) : [:]
        let drawn = own.map { [$0.side] } ?? TopBarSide.allCases
        let placed = drawn.contains(liveSide) ? live?.layoutValue(key: TopBarRow.Side.self, value: liveSide).layoutValue(key: TopBarRow.Folds.self, value: true) : nil
        // On the left it follows the mark: placed first only where there is none, and last while a group on another side
        // holds the mark.
        let marked = Set(sides.filter { $0.value.contains { $0.kinds.contains(.pilot) } }.keys)
        let first = liveSide == .right || liveSide == .left && marked.isEmpty
        let ground = TopBarColour.ground(colour, style: style)
        let (inked, tone): (StyleTokens, TopBarColour.Toned?) = if let look {
            TopBarColour.ink(colour, style: style, background: background, wallpaper: wallpaper, look: look)
        } else { (TopBarColour.tokens(colour, style: style, background: background), nil) }
        let pill = BarPill(configuration: pilled ? configuration : nil, background: background, colour: colour, look: glassPreview ? nil : look,
                           tone: tone, margin: margin)
        TopBarRow(spacing: configuration?.spacing ?? InstrumentBar.spacing, gap: 12, islands: islands ? configuration?.row : nil, packed: preview, own: own) {
            if let own { BarOthers(own: own) }
            if islands, let configuration {
                ForEach(drawn, id: \.self) { side in
                    GeometryReader { proxy in
                        // A zero final width draws no fill or stroke, including when every saved item is hidden. A Pills
                        // side draws nothing: its pills are its ground.
                        if !pills, proxy.size.width > 0, proxy.size.height > 0 {
                            let shape = BarIslandShape.of(configuration)
                            // Its ground runs out past the island by the flares (below).
                            let left = proxy.frame(in: .named(BarFrames.space)).minX - BarIslandShape.flare(configuration)
                            islandGround(ground: ground, tone: tone, at: margin + left, rim: .init(shape: AnyShape(shape), edge: shape.edge))
                                .background {
                                    if glassPreview, background == .glass { BarGlassGround(colour: colour) }
                                    else if let look { TopBarColour.liquidGlass(in: shape, background: background, colour: colour, style: style, look: look) }
                                }
                                .clipShape(shape)
                                // Clear keeps its islands' outline (Sven on build 2577: "doesn't make sense to have no
                                // border"); only the full-width strip goes without one there.
                                .overlay {
                                    shape.strokeBorder(style.color(\.line), lineWidth: configuration.border)
                                        .edgeRingCut(shape.edge, width: configuration.border)
                                        .footGap(foot, at: proxy.frame(in: .named(BarFrames.space)).minX)
                                }
                                // Attached: the ground reaches past the island by its flares, which run into the edge.
                                .padding(.horizontal, -BarIslandShape.flare(configuration))
                        }
                    }
                    .allowsHitTesting(false)
                    .reported(reportIsland.map { report in { report(side, $0) } })
                    .layoutValue(key: TopBarRow.Ground.self, value: side)
                }
            }
            if let placed, first { placed }
            ForEach(drawn, id: \.self) { side in
                ForEach(Array((sides[side] ?? []).enumerated()), id: \.offset) { index, item in
                    let ruled = rules[side]?.contains(index) == true
                    slot(item)
                        .modifier(pill)
                        .instrumentRuleBefore(ruled && !islands, gap: InstrumentBar.spacing)
                        // Before the report, which then keeps the slot's place at rest while a drag moves it.
                        .modifier(BarSlotMoved(side: side, index: index, moved: moved))
                        .reported(report.map { report in { report(side, index, $0) } })
                        .layoutValue(key: TopBarRow.Side.self, value: side)
                        .layoutValue(key: TopBarRow.Folds.self, value: item.kind.folds)
                    if let placed, liveSide == .left, side == .left, item.kinds.contains(.pilot) { placed }
                }
                if let placed, liveSide == .left, side == .left, !marked.isEmpty, !marked.contains(.left) { placed }
            }
            if let placed, liveSide == .centre { placed }
            if let trailing, drawn.contains(.right) { trailing.layoutValue(key: TopBarRow.Side.self, value: .right) }
            if let overflow, drawn.contains(.right) { overflow.layoutValue(key: TopBarRow.Overflow.self, value: true) }
        }
        .overlay(alignment: .topLeading) {
            if let own {
                BarGuest(own: own, inset: configuration.map(BarIslandShape.flare) ?? 0) { side, index in
                    if let items = sides[side], items.indices.contains(index) { slot(items[index]).modifier(pill) }
                }
            }
        }
        .environment(\.inTopBar, true)
        .environment(\.barItemColours, itemColours)
        .environment(\.barGround, tone.map { ($0.tone.ground, inked.dark) })
        .inked(inked)
        .font(style.font(\.caption))
        // Attached islands keep their flares' room at the row's ends, inside the bar's window.
        .padding(.horizontal, islands ? configuration.map(BarIslandShape.flare) ?? 0 : configuration?.padding ?? 6).padding(.vertical, islands ? 0 : 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .coordinateSpace(.named(BarFrames.space))
        .background {
            // The preview cuts only its ground to the bar's shape (BarClip cuts the bar's whole).
            if !islands {
                let radius = configuration?.radius ?? 0
                islandGround(ground: ground, tone: tone, at: margin, rim: .init(shape: AnyShape(.rect(cornerRadius: radius))))
                    .modifier(BarClip(radius: radius, on: preview))
            }
        }
        // One rule along the Strip's foot on a solid bar; none on Glass, whose own edge is the line there (Sven, 2026-10-10:
        // the two drew a double line where the AI chat meets the bar).
        .overlay(alignment: .bottom) {
            if configuration == nil, background == .solid, instrument { InstrumentRule().style(inked).footGap(foot) }
        }
        .modifier(BarClip(radius: configuration?.radius ?? 0, on: !preview))
        .overlay {
            if let configuration, !islands, background != .clear {
                RoundedRectangle(cornerRadius: configuration.radius).strokeBorder(style.color(\.line), lineWidth: configuration.border)
                    .footGap(foot)
            }
        }
    }

    /// A side's or the bar's ground, its left edge `x` points from the screen's; `rim` its glass's outline.
    @ViewBuilder private func islandGround(ground: UInt32, tone: TopBarColour.Toned?, at x: CGFloat, rim: TopBarColour.Rim) -> some View {
        if background == .solid { colour == .theme ? TopBarColour.themeGround(style) : Color(Paint(ground)) }
        else { TopBarColour.toneGround(tone, background: background, at: x, rim: background == .glass ? rim : nil) }
    }

    /// The bar's canvas's left edge from its screen's (BarPresetConfiguration.frame): the screen's tone lines up under it.
    private var margin: CGFloat { CGFloat(configuration?.horizontalMargin ?? 0) }
}

/// A slot moved by a drag to rearrange (spec drag-reorder): only this reads the drag, so a move redraws the slots
/// that shift, not the strip.
private struct BarSlotMoved: ViewModifier {
    let side: TopBarSide
    let index: Int
    let moved: ((TopBarSide, Int) -> (offset: CGFloat, lifted: Bool))?

    func body(content: Content) -> some View {
        let shift = moved?(side, index)
        content.offset(x: shift?.offset ?? 0).zIndex(shift?.lifted == true ? 1 : 0)
    }
}

/// A Pills slot's own pill (Sven, 2026-11-12, Q177, after a Waybar picture): the bar's colour (the theme's, or the picked
/// one) under it, its corners `radius`, a `border` ring in the accent's line colour, `padding` inside. Glass is the pill's own
/// Liquid Glass in its outline (TopBarColour.liquidGlass; the window behind a Pills side shows none), the colour at Look's
/// Transparency share where no Look is given (the renders). On Glass and Clear each pill tones the wallpaper under it
/// as the islands do (`tone`; Sven on build 2577: "pills glass look how they look", washed out over a bright sky), and
/// Clear keeps the ring (Sven on build 2577). Each pill's glass stands on its own behind its item, as an island's does,
/// in no GlassEffectContainer: a container renders only views carrying glassEffect with their glass behind them, and the
/// items, beside the glass rather than on it, went under it, lensed and frosted (Sven on build 2587: muddy pills, their
/// words ghosted above and below). Nil `configuration` leaves the slot as it is.
private struct BarPill: ViewModifier {
    @Environment(\.style) private var style
    let configuration: BarPresetConfiguration?
    let background: TopBarBackground
    let colour: ColourChoice
    let look: Look?
    /// The bar's tone over the wallpaper (TopBarColour.tone) and its canvas's left edge from the screen's.
    let tone: TopBarColour.Toned?
    let margin: CGFloat

    func body(content: Content) -> some View {
        if let configuration {
            let shape = BarIslandShape.of(configuration, style: .circular)
            let ground = Color(Paint(TopBarColour.ground(colour, style: style)))
            content
                .padding(.horizontal, configuration.padding)
                .frame(maxHeight: .infinity)
                .background {
                    Group {
                        switch background {
                        case .solid: shape.fill(colour == .theme ? TopBarColour.themeGround(style) : ground)
                        case .glass where look == nil: shape.fill(ground.opacity(0.55))
                        // No wallpaper read: the pill as before, no tone to lay.
                        case .clear where tone == nil: shape.fill(TopBarColour.clearGround)
                        case .glass where tone == nil:
                            if let look { TopBarColour.liquidGlass(in: shape, background: background, colour: colour, style: style, look: look) }
                        // The island's ground (TopBarStrip.islandGround) in the pill's outline, flares and all: its tone,
                        // laid at the pill's place on the screen, over the pill's own glass.
                        case .glass, .clear:
                            GeometryReader { proxy in
                                TopBarColour.toneGround(tone, background: background, at: margin + proxy.frame(in: .named(BarFrames.space)).minX,
                                                        rim: background == .glass ? .init(shape: AnyShape(shape), edge: shape.edge) : nil)
                            }
                            .background { if let look { TopBarColour.liquidGlass(in: shape, background: background, colour: colour, style: style, look: look) } }
                            .clipShape(shape)
                        }
                    }
                    .padding(.horizontal, -BarIslandShape.flare(configuration))
                    // Drawn, never hit, as the islands' grounds (TopBarStrip). The toned ground lays the whole screen's
                    // mask, from its left edge, behind each pill: clipShape cuts what it draws, not what it takes, so a
                    // later pill's ground lay over every pill before it and ate their clicks (Sven on build 2588).
                    .allowsHitTesting(false)
                }
                // Inset by half the ring, so it stays inside the pill: a continuous capsule's strokeBorder left stubs at
                // its ends offscreen (the bar look round).
                .overlay {
                    shape.inset(by: configuration.border / 2).stroke(style.color(\.accentLine), lineWidth: configuration.border)
                        .edgeRingCut(shape.edge, width: configuration.border)
                        .padding(.horizontal, -BarIslandShape.flare(configuration))
                        .allowsHitTesting(false)
                }
        } else {
            content
        }
    }
}

/// An island's or a pill's outline: four rounded corners Floating; Attached, grown out of the screen's top edge, its
/// sides flaring into it through concave fillets, the dock's Attached turned over (Sven, 2026-11-13, Q224; the flare on
/// build 2479, 2026-11-14, W52 Q220). One shape for both (GrownEdgeShape).
enum BarIslandShape {
    static func of(_ configuration: BarPresetConfiguration, style: RoundedCornerStyle = .circular) -> GrownEdgeShape {
        GrownEdgeShape(edge: configuration.isAttached ? .top : nil, radius: configuration.radius, flare: flare(configuration), style: style)
    }

    /// How far an attached island's or pill's ground reaches past it on each side into the edge; none Floating. A pill's
    /// flares take the gap to its neighbour, so two neighbours' flares meet at the edge and the pills read as grown out of
    /// one band (half the gap left them too small to see, 3 pt).
    static func flare(_ configuration: BarPresetConfiguration) -> CGFloat {
        guard configuration.isAttached else { return 0 }
        return GrownEdgeShape.flare(radius: configuration.radius, room: configuration.preset == .pills ? configuration.spacing : .infinity)
    }

    /// The island windows' own corners (TopBarWindows.show), which clip the glass Floating. Attached windows clip to the
    /// grown outline instead (`mask`).
    static func corners(_ configuration: BarPresetConfiguration?) -> CACornerMask {
        [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    }

    /// An attached island window's clip, its grown outline in the layer's own space (y up, so the top edge is max-Y: the
    /// bottom-edge outline in a flipped drawing). Nil Floating, and for Pills, whose pills draw their own grounds.
    static func mask(_ configuration: BarPresetConfiguration?, bounds: CGRect) -> CGPath? {
        guard let configuration, configuration.isAttached, configuration.preset != .pills else { return nil }
        return GrownEdgeShape(edge: .bottom, radius: configuration.radius, flare: flare(configuration), style: .circular).path(in: bounds).cgPath
    }
}

/// Where a bar sits on its screen (screen points): the screen, and the left edge of the bar's row, which every island
/// window of it shares (TopBarIslandClip keeps the row's coordinates).
struct BarFoot: Equatable {
    var screen: CGRect
    var rowX: CGFloat

    @MainActor init?(screen name: String, configuration: BarPresetConfiguration?) {
        guard let screen = NSScreen.screens.first(where: { $0.localizedName == name }) else { return nil }
        self.screen = screen.frame
        rowX = BarPresetGeometry.frame(configuration, screen: screen.frame, strip: 0, notch: screen.safeAreaInsets.top).minX
    }
}

extension View {
    /// The bar's foot line (an island's border, the strip's, the solid bar's rule) with a gap where the open pill drop
    /// joins it, so bar and drop read as one shape (Sven on build 2276); `x` is this view's left edge in the row.
    @ViewBuilder func footGap(_ foot: BarFoot?, at x: CGFloat = 0) -> some View {
        if let foot { mask { BarFootGap(foot: foot, x: x) } } else { self }
    }
}

/// The mask: all of the line, less the open pill drop's span along its foot. Only this view reads the drop, so opening
/// it redraws no item; with the pill closed it is one plain rectangle.
private struct BarFootGap: View {
    let foot: BarFoot
    let x: CGFloat
    var lights = BarDropLights.shared

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                Rectangle()
                if let drop = lights.pillDrop, foot.screen.contains(CGPoint(x: drop.midX, y: drop.maxY - 1)) {
                    Rectangle().frame(width: drop.width, height: 4)
                        .offset(x: drop.minX - foot.rowX - x, y: proxy.size.height - 4)
                        .blendMode(.destinationOut)
                }
            }
            .compositingGroup()
        }
    }
}

/// The top bar's colour (Sven, 2026-10-10): what the strip draws (TopBarStrip), the glass is tinted with
/// (TopBarWindows.applyLook) and the slots' ink is made for.
@MainActor
enum TopBarColour {
    /// The bar's colour as 0xRRGGBB: the picked one, else the theme's bar colour (themeGround's).
    static func ground(_ colour: ColourChoice, style: StyleTokens) -> UInt32 {
        colour.resolved(style.colors.canvas.rgb)
    }

    /// The tokens the bar's slots draw in on `colour`: the style's own on the theme's colour; on a picked one, inked for it.
    static func tokens(_ colour: ColourChoice, style: StyleTokens) -> StyleTokens {
        colour == .theme ? style : style.inked(on: ground(colour, style: style))
    }

    /// The same for a bar on `background`: a Clear bar shows no colour, so its text is the style's own.
    static func tokens(_ colour: ColourChoice, style: StyleTokens, background: TopBarBackground) -> StyleTokens {
        background == .clear ? style : tokens(colour, style: style)
    }

    /// A bar's tone over the wallpaper (BarTone) and the mask that draws it.
    struct Toned {
        let tone: BarTone
        let mask: CGImage
    }

    /// The tokens a bar on `background` draws in, and how it tones the `wallpaper` under it: the theme's ink side at
    /// full strength over the toned strip while it reads it; as above otherwise. The strip and the bar's window
    /// (applyLook) both take it.
    static func ink(_ colour: ColourChoice, style: StyleTokens, background: TopBarBackground, wallpaper: WallpaperStrip.Grid?,
                    look: Look) -> (tokens: StyleTokens, tone: Toned?) {
        guard let toned = tone(wallpaper, background: background, colour: colour, style: style, look: look) else {
            return (tokens(colour, style: style, background: background), nil)
        }
        return (style.inked(on: toned.tone.ground, ink: toned.tone.ink, full: true), toned)
    }

    /// How a Glass or Clear bar tones the wallpaper `strip` under it, as the macOS menu bar does (Sven, Q254): Glass
    /// sees it through its tint at Look's Transparency, Clear as it is. Where the glass carries no tint (tintsGlass) it
    /// sees it through clear glass, which lifts it (BarTone.glassVeil), toned down to the macOS Dock's lift on a dark
    /// desktop and by the menu bar's curve on a bright one (Liquid Glass round 3, Sven 2026-11-15). The dock's strip
    /// (DockBacking) is toned the same way. Nil on Solid and while the strip is not read, which leaves the bar as before.
    /// Made once per strip, side and tint, never per draw.
    static func tone(_ strip: WallpaperStrip.Grid?, background: TopBarBackground, colour: ColourChoice, style: StyleTokens,
                     look: Look) -> Toned? {
        guard background != .solid, let strip else { return nil }
        let untinted = background == .glass && !tintsGlass(colour) && barBlur(look) != .off
        let tint = background == .glass && !untinted ? Contrast.rgb(ground(colour, style: style)) : nil, share = Double(tintAlpha(look)) / 100
        // A light theme's ink turns white over a dark wallpaper (BarTone.prefersWhite, Q288); a dark theme's stays white.
        let white = BarTone.prefersWhite(strip, dark: style.dark, tint: tint, share: share, glass: untinted)
        let key = ToneKey(strip: strip, white: white, tint: tint, share: tint == nil ? 0 : share, glass: untinted)
        if let made = made.first(where: { $0.key == key }) { return made.toned }
        guard let tone = BarTone.make(strip, prefersWhite: key.white, tint: tint, share: key.share, glass: untinted), let mask = mask(tone) else { return nil }
        made = [(key, Toned(tone: tone, mask: mask))] + made.prefix(7)
        return made[0].toned
    }

    private struct ToneKey: Equatable {
        let strip: WallpaperStrip.Grid, white: Bool, tint: [Double]?, share: Double, glass: Bool
    }
    /// The last few tones made: a bar per screen, each drawn by its strip and its window, and the dock's.
    private static var made: [(key: ToneKey, toned: Toned)] = []

    /// The tone's mask as an image, its colour at each cell's share.
    private static func mask(_ tone: BarTone) -> CGImage? {
        let c = tone.maskColour == 0 ? 0.0 : 1.0
        var bytes = [UInt8](repeating: 0, count: tone.alpha.count * 4)
        for (i, a) in tone.alpha.enumerated() {
            let v = UInt8((Double(a) * c).rounded())   // premultiplied
            (bytes[i * 4], bytes[i * 4 + 1], bytes[i * 4 + 2], bytes[i * 4 + 3]) = (v, v, v, a)
        }
        let data = Data(bytes) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: tone.width, height: tone.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: tone.width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// What a Glass or Clear strip draws under its items: the tone's mask, smoothed, while the wallpaper is read; on
    /// Clear always over clearGround, so the gaps between glyphs still take the click. The mask is the whole screen's
    /// strip, so it is laid at the screen's width with the ground's left edge `x` points from the screen's, and cut to
    /// the ground: each island and the dock tone the wallpaper under them. Stretched over each island instead, the
    /// screen's tone drew as boxes behind the items, a bright stretch of sky dimmed under one workspace and a dark
    /// hill left clear under the clock (Liquid Glass round 3, Sven on build 2550: "what is this on light wallpaper").
    /// `height` the strip's in points, top first; nil stretches it over the ground (the bar's strip is its height). On
    /// glass (`rim`) the tone fades out over the rim's glow, so the glass keeps its lit edge. `x` nil centres the strip
    /// on the ground (the dock's pill, centred on its screen by DockWindow.fit).
    @ViewBuilder static func toneGround(_ toned: Toned?, background: TopBarBackground, at x: CGFloat? = 0, height: CGFloat? = nil,
                                        rim: Rim? = nil) -> some View {
        ZStack {
            if background == .clear { clearGround }
            if let toned {
                GeometryReader { box in
                    let wide = CGFloat(toned.tone.width) * WallpaperStrip.cell
                    Image(decorative: toned.mask, scale: 1).resizable().interpolation(.high)
                        .frame(width: wide, height: height ?? box.size.height)
                        .offset(x: -(x ?? (wide - box.size.width) / 2))
                }
                .clipped()
                .mask { if let rim { RimFade(rim: rim) } else { Color.black } }
            }
        }
    }

    /// A glass ground's outline, whose rim the tone fades out over (toneGround), and the screen's edge it grows from.
    struct Rim {
        let shape: AnyShape
        var edge: GrownEdgeShape.Edge? = nil
    }

    /// How far in from a glass edge its tone starts: the rim's inner glow, about 6 px on the macOS Dock and on Pilot's.
    static let rimFade: CGFloat = 5

    /// A Clear bar's ground: no tint the eye sees, yet not quite nothing, since the window server sends a click on a
    /// wholly see-through pixel of a window to the one under it, and the gaps between the bar's glyphs would click
    /// through to the desktop.
    static let clearGround = Color.black.opacity(0.01)

    static func themeGround(_ style: StyleTokens) -> Color { style.color(\.canvas) }

    /// An island's or a pill's own Liquid Glass on a Glass bar (the liquid-glass branch, Sven 2026-11-14: "like mac os
    /// liquid glass"): drawn in its outline, flares and all, so the glass's own edge and refraction follow the shape, where
    /// the window-wide glass under a mask cut them; clear glass (barBlur), tinted only as glassTint says, the tint alone at Off.
    /// Solid and Clear draw nothing here. Offscreen it draws nothing (renders pass no `look`, or the page's glassPreview).
    @ViewBuilder static func liquidGlass(in shape: GrownEdgeShape, background: TopBarBackground, colour: ColourChoice, style: StyleTokens,
                                         look: Look) -> some View {
        if background == .glass {
            if let glass = barBlur(look).glass {
                Color.clear.glassEffect(glass.tint(glassTint(colour, style: style, look: look)), in: shape)
            } else {
                shape.fill(Color(nsColor: tint(colour, style: style, look: look)))
            }
        }
    }

    /// Whether Liquid Glass on `colour` carries a tint (Liquid Glass, round 2, Sven 2026-11-15 on build 2527: "look at the
    /// dock bro mac os own glass looks so much cooler"). Apple's glass has no colour of its own; any tint makes it stained
    /// glass, the prominent button's look (HIG › Color › Liquid Glass color), and the theme's ground laid in at Look's
    /// Transparency, 15 % even, drew the dock and the islands as a flat dark slab. So the theme's colour leaves the glass
    /// clear, as the macOS Dock's, its colour in the items and the ink; a colour picked for the bar keeps its stained glass.
    /// Blur Off, which has no glass, still draws `tint`.
    static func tintsGlass(_ colour: ColourChoice) -> Bool { colour != .theme }

    /// The blur the bar's surfaces wear (dock, islands, pills, the bar's window): Light's clear glass at Full and Light, as
    /// the macOS Dock's, Off as Look's. Full's regular glass lifts a dark desktop into a frosted grey plate: on build 2540
    /// over Sven's near-black wallpaper (luminance 7) the dock's inside read 39 with its rim at 42 to 48, where the macOS
    /// Dock's read 18 to 20 with its rim at 35 (round 2, Sven 2026-11-15: "still a dark flat slab"). Look's Blur keeps its
    /// meaning for windows, panels and widgets, where Apple puts regular glass under text.
    static func barBlur(_ look: Look) -> GlassBlur { look.glassBlur == .off ? .off : .light }

    /// The tint for Liquid Glass on `colour`, nil for none (tintsGlass): the dock's, the islands', the pills', their stand-ins.
    static func glassTint(_ colour: ColourChoice, style: StyleTokens, look: Look) -> Color? {
        tintsGlass(colour) ? Color(nsColor: tint(colour, style: style, look: look)) : nil
    }

    /// The glass's tint on a Glass bar: its colour at Look's Transparency, whether Look's own Glass is on or not.
    static func tint(_ colour: ColourChoice, style: StyleTokens, look: Look) -> NSColor {
        look.glassTint(Color(Paint(ground(colour, style: style))), alpha: tintAlpha(look))
    }

    /// The glass's tint's share in percent at Look's Transparency, over its whole range (Sven, Q714): whole at 0 %, where
    /// the bar goes solid (TopBarBackground.shown), 55 % at the default 33 % as before, down to `least` at 100 %, in a line
    /// between each. 50 % is 45, 77 % 29. `least` (coordinator's call for Sven, 2026-11-14, a change to Q714 for his
    /// check): 15 %, toward the light tint macOS's own Liquid Glass wears, so high Transparency reads as glass, not
    /// frosted colour. Bar, islands, pills and dock at Blur Off and on a picked colour; the theme's colour leaves the glass
    /// untinted (tintsGlass).
    static let least = 15.0
    static func tintAlpha(_ look: Look) -> Int { tintAlpha(transparency: look.transparency) }
    static func tintAlpha(transparency: Int) -> Int {
        let t = Double(min(100, max(0, transparency))), standard = 33.0
        let atStandard = MaterialValues.glassShare * 100, least = Self.least
        let share = t <= standard ? 100 + (atStandard - 100) * t / standard : atStandard + (least - atStandard) * (t - standard) / (100 - standard)
        return Int(share.rounded())
    }
}

/// The top bar's measures (design JJPiA9o30SA direction A).
@MainActor
enum BarMetrics {
    /// A target's room each side of its ink, which takes the pointer.
    static let inset: CGFloat = 8
    /// A workspace number's: the numbers sit closer than items.
    static let numberInset: CGFloat = 7
    /// Every glyph: one size, one weight.
    static let glyph = Font.system(size: 13, weight: .regular)
    /// The time chip's fill, the accent at this share over the ground, edged.
    static let chip = 0.2
    /// Every glyph's colour in `style`'s ink (the bar's, inked for its colour): its quieter text2.
    static func glyphInk(_ style: StyleTokens) -> Color {
        style.color(\.text2)
    }
}

/// A glass shape's inside, faded to nothing over its last TopBarColour.rimFade points in three steps (a third, two
/// thirds, all of the tone), what the tone draws in, so the glass's own rim and its glow stay lit over a dimmed desktop;
/// the edge an attached shape grows from is the screen's and keeps its tone. Strokes, not a blur: the dock's pill
/// changes width on every hover frame.
private struct RimFade: View {
    let rim: TopBarColour.Rim

    var body: some View {
        let step = TopBarColour.rimFade / 3
        rim.shape.fill(.black)
            .overlay {
                ZStack {
                    rim.shape.stroke(.black.opacity(1 / 3), lineWidth: 6 * step)
                    rim.shape.stroke(.black.opacity(1 / 2), lineWidth: 4 * step)
                    rim.shape.stroke(.black, lineWidth: 2 * step)
                }
                .edgeRingCut(rim.edge, width: TopBarColour.rimFade)
                .compositingGroup()
                .blendMode(.destinationOut)
            }
            .compositingGroup()
    }
}

/// The bar cut to its shape, items and all; off in the Menu bar page's preview, where the pieces' − sit above it.
private struct BarClip: ViewModifier {
    let radius: Double
    let on: Bool

    func body(content: Content) -> some View {
        if on { content.clipShape(.rect(cornerRadius: radius)) } else { content }
    }
}

extension View {
    /// The bar's slots, or the dock's, in `tokens` when its text was inked for its colour; as they are otherwise.
    @ViewBuilder func inked(_ tokens: StyleTokens) -> some View {
        if tokens.inked { style(tokens) } else { self }
    }
}

/// The top bar's row: the left side against the leading edge, the right against the trailing edge, the centre centred
/// while it clears both, every item at its own width. Short of room the centre first moves to the middle of the clear gap;
/// then an item that folds (the app's menus, card agent-bo-95423016; then dictation's words at the centre) gives room down
/// to its least, the width it takes offered none; then whole items go, the right side's innermost first (as a crowded menu bar hides its leftmost status
/// items), then the left side's innermost; the centre (the clock) always stays. A Layout cannot hide a subview, so what
/// goes is placed `offstage`, wholly outside the row, for the window or the caller's clip to hide (TrailingRow's way too).
/// While anything goes, the overflow item (Sven on build 52: no limit on what the bar holds) takes its room just inside
/// the right side and lists what went, so the bar stays one line and nothing on it is ever out of reach.
struct TopBarRow: Layout {
    struct Side: LayoutValueKey { static let defaultValue = TopBarSide.left }
    /// A subview that shrinks before any item goes.
    struct Folds: LayoutValueKey { static let defaultValue = false }
    /// The overflow item: on no side, placed only while an item goes.
    struct Overflow: LayoutValueKey { static let defaultValue = false }
    /// A non-interactive island fill/stroke, placed from the very same final plan as its items.
    struct Ground: LayoutValueKey { static let defaultValue: TopBarSide? = nil }
    /// The sides an island's row does not draw, as their own islands measured them (BarOthers).
    struct Others: LayoutValueKey { static let defaultValue: [TopBarSide: BarShares.Share]? = nil }

    /// Where each item starts in the row (nil for one that goes) and how wide it is placed.
    struct Plan {
        var x: [TopBarSide: [CGFloat?]]
        var width: [TopBarSide: [CGFloat]]
        /// Where the overflow item starts; nil while nothing goes.
        var more: CGFloat? = nil
        var moreWidth: CGFloat = 0
        var groups: [TopBarSide: CGRect] = [:]

        func hit(at point: CGPoint) -> TopBarSide? {
            TopBarSide.allCases.first { BarPresetGeometry.hit(point, in: groups[$0]) }
        }
    }

    /// Between two items of a side.
    var spacing: CGFloat
    /// The least room between two sides.
    var gap: CGFloat
    var islands: BarPresetConfiguration? = nil
    /// The Menu bar page's preview: an island bar's centre may leave the middle for the room between the sides, as the
    /// Strip's does, so the preview's bar is no wider than its items need (MenuBarRoom). The bar keeps it on the middle.
    var packed = false
    /// The one side drawn here, told to the others' rows as it is measured; nil draws all three.
    var own: BarOwnSide? = nil
    /// How far left of the row a subview that goes is placed.
    static let offstage: CGFloat = 10_000

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // The bar and the preview both propose a size; only an unsized proposal measures.
        if let width = proposal.width, let height = proposal.height { return CGSize(width: width, height: height) }
        let height = proposal.height ?? subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        return CGSize(width: proposal.width ?? natural(measure(subviews, height: height).widths), height: height)
    }

    /// The least room where nothing goes and nothing folds, by `arrange`'s own rules (the Menu bar page's preview, Sven on
    /// build 2363: every item, whatever the window): the sides a gap apart, each island padded, and an island bar's centre
    /// on the middle unless packed, so it needs as much room each side of it as the wider side takes.
    func natural(_ widths: [TopBarSide: [CGFloat]]) -> CGFloat {
        let padding = CGFloat(islands?.padding ?? 0)
        func padded(_ s: TopBarSide) -> CGFloat { let w = side(widths[s] ?? []); return w > 0 ? w + 2 * padding : 0 }
        let (l, c, r) = (padded(.left), padded(.centre), padded(.right))
        if islands != nil, !packed, c > 0 { return (c + 2 * max(l > 0 ? l + gap : 0, r > 0 ? r + gap : 0)).rounded(.up) }
        let drawn = [l, c, r].filter { $0 > 0 }
        return (drawn.reduce(0, +) + gap * CGFloat(max(0, drawn.count - 1))).rounded(.up)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let measured = measure(subviews, height: bounds.height)
        if let own {
            own.shares.tell(.init(widths: measured.widths[own.side] ?? [], least: measured.least[own.side] ?? [], more: own.side == .right ? measured.more : 0),
                            of: own.key)
        }
        let plan = arrange(measured.widths, least: measured.least, room: bounds.width, more: measured.more, height: bounds.height)
        var next: [TopBarSide: Int] = [:]
        for subview in subviews {
            if subview[Others.self] != nil { subview.place(at: bounds.origin, proposal: .zero); continue }
            if let side = subview[Ground.self] {
                let rect = plan.groups[side] ?? CGRect(x: -Self.offstage, y: 0, width: 0, height: 0)
                subview.place(at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY), anchor: .topLeading,
                              proposal: ProposedViewSize(rect.size))
                continue
            }
            if subview[Overflow.self] {
                let x = plan.more.map { bounds.minX + $0 } ?? bounds.minX - Self.offstage - measured.more
                subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: plan.moreWidth, height: bounds.height))
                continue
            }
            let side = subview[Side.self], index = next[side, default: 0]
            next[side] = index + 1
            let width = plan.width[side]![index], x = plan.x[side]![index]
            subview.place(at: CGPoint(x: x.map { bounds.minX + $0 } ?? bounds.minX - Self.offstage - width, y: bounds.midY),
                          anchor: .leading, proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }

    /// Each side's items' widths at `height`, in order, the least each takes (a folding item's offered no width) and the
    /// overflow item's width; a side another island draws as that island told them.
    private func measure(_ subviews: Subviews, height: CGFloat) -> (widths: [TopBarSide: [CGFloat]], least: [TopBarSide: [CGFloat]], more: CGFloat) {
        var widths: [TopBarSide: [CGFloat]] = [:], least: [TopBarSide: [CGFloat]] = [:], more: CGFloat = 0
        for subview in subviews where subview[Ground.self] == nil {
            if let others = subview[Others.self] {
                for (side, share) in others {
                    (widths[side], least[side]) = (share.widths, share.least)
                    if side == .right { more = share.more }
                }
                continue
            }
            let side = subview[Side.self], width = subview.sizeThatFits(ProposedViewSize(width: nil, height: height)).width
            if subview[Overflow.self] { more = width; continue }
            widths[side, default: []].append(width)
            least[side, default: []].append(subview[Folds.self] ? min(width, subview.sizeThatFits(ProposedViewSize(width: 0, height: height)).width) : width)
        }
        return (widths, least, more)
    }

    /// Where each item starts in a row `room` wide (nil for one that goes) and its width; `least` gives each item's least
    /// (an item missing from it, or all of them, does not shrink). While an item drawing something goes, the overflow
    /// item, `more` wide, sits first on the right side; none (0) leaves the row as it was.
    func arrange(_ widths: [TopBarSide: [CGFloat]], least: [TopBarSide: [CGFloat]] = [:], room: CGFloat, more: CGFloat = 0, height: CGFloat = 0) -> Plan {
        let island = islands != nil, onMiddle = island && !packed
        let padding: CGFloat = island ? min(CGFloat(islands!.padding), max(0, (room - min(room, more)) / 2)) : 0
        let measuredMore = island ? min(more, max(0, room - 2 * padding)) : more
        func padded(_ width: CGFloat) -> CGFloat { width > 0 ? width + 2 * padding : 0 }
        let left = widths[.left] ?? [], centre = widths[.centre] ?? [], right = widths[.right] ?? []
        var keptLeft = left.count, keptRight = right.count, keptCentre = centre.count
        var sized = widths
        // The centre's width, less what a folding item there gave.
        func c() -> CGFloat { padded(side(sized[.centre, default: []][kept(.centre)])) }
        func kept(_ s: TopBarSide) -> Range<Int> {
            switch s {
            case .left: 0..<keptLeft
            case .centre: 0..<keptCentre
            case .right: (right.count - keptRight)..<right.count
            }
        }
        // Whether an item drawing something goes, so the overflow item shows.
        func overflows() -> Bool {
            measuredMore > 0 && (left[keptLeft...].contains { $0 > 0 } || right[..<(right.count - keptRight)].contains { $0 > 0 } || island && centre[keptCentre...].contains { $0 > 0 })
        }
        // The right side's width, the overflow item first in it while it shows.
        func rightSide() -> CGFloat {
            let r = side(sized[.right, default: []][kept(.right)])
            return padded(overflows() ? measuredMore + (r > 0 ? spacing + r : 0) : r)
        }
        // The centre's least and most x, clear of both sides; with no centre (the Menu's) the sides are one gap apart.
        func span() -> (lo: CGFloat, hi: CGFloat) {
            let l = padded(side(sized[.left, default: []][kept(.left)])), r = rightSide()
            if onMiddle {
                if c() > 0 { return (max(l > 0 ? l + gap : 0, r > 0 ? r + gap : 0), (room - c()) / 2) }
                return (l + (l > 0 && r > 0 ? gap : 0), room - r)
            }
            return (l > 0 ? l + gap : 0, room - c() - (r > 0 ? r + (c() > 0 ? gap : 0) : 0))
        }
        // The kept items that fold give what the row is short, each down to its least.
        func fold() {
            sized = widths
            let (lo, hi) = span()
            var short = lo - hi
            for s in [TopBarSide.left, .right, .centre] {
                for i in kept(s) where short > 0 {
                    let give = min(short, sized[s]![i] - (least[s]?[i] ?? sized[s]![i]))
                    sized[s]![i] -= give
                    short -= give
                }
            }
        }
        fold()
        // Still short: the right side gives an item, then the left; the folding items take back what that frees.
        while keptLeft + keptRight + (island ? keptCentre : 0) > 0, case let (lo, hi) = span(), lo > hi {
            if keptRight > 0 { keptRight -= 1 } else if keptLeft > 0 { keptLeft -= 1 } else { keptCentre -= 1 }
            fold()
        }
        // Centred on the row while that clears both sides, else in the middle of the room between them, so it never reads
        // as one of a side's items. Every x lands on a whole point, rounded down so the right side never passes the row's end, a pixel at 1x and 2x: an island an odd width wide
        // centred at x .5, its window rounded by AppKit while its row kept the half point, and every glyph in it drew half
        // a pixel off on Sven's 1x ultrawide (2026-11-14, "TERMINAL" and "ASK AI" soft).
        let (lo, hi) = span(), centred = (room - c()) / 2
        let centreX = onMiddle ? centred : (lo...max(lo, hi)).contains(centred) ? centred : max(lo, (lo + hi) / 2)
        var x: [TopBarSide: [CGFloat?]] = [:]
        let more = overflows() ? (room - rightSide() + padding).rounded(.down) : nil
        for (s, start) in [(TopBarSide.left, padding), (.centre, centreX + padding), (.right, room - padding - side(sized[.right, default: []][kept(.right)]))] {
            let all = sized[s] ?? [], keep = kept(s)
            var at = start
            x[s] = all.indices.map { i in
                guard keep.contains(i), !island || all[i] > 0 else { return nil }
                defer { at += all[i] > 0 ? all[i] + spacing : 0 }
                return at.rounded(.down)
            }
        }
        var plan = Plan(x: x, width: sized, more: more, moreWidth: measuredMore)
        if island {
            for s in TopBarSide.allCases {
                var spans = (x[s] ?? []).enumerated().compactMap { i, at -> CGRect? in
                    guard let at, sized[s]![i] > 0 else { return nil }
                    return CGRect(x: at, y: 0, width: sized[s]![i], height: height)
                }
                if s == .right, let at = more { spans.append(CGRect(x: at, y: 0, width: measuredMore, height: height)) }
                if let first = spans.first {
                    // Out to whole points, so the island's window and crop (TopBarWindows.placeIsland) start on a pixel.
                    plan.groups[s] = spans.dropFirst().reduce(first) { $0.union($1) }.insetBy(dx: -padding, dy: 0).integral
                }
            }
        }
        return plan
    }

    /// A side's width: its items that draw something, `spacing` apart; nothing when none draws.
    private func side(_ widths: some Collection<CGFloat>) -> CGFloat {
        let drawn = widths.filter { $0 > 0 }
        return drawn.isEmpty ? 0 : drawn.reduce(0, +) + spacing * CGFloat(drawn.count - 1)
    }
}

private extension View {
    /// Hands `report` the view's frame in BarFrames' space as it changes; without one it tracks nothing (the Menu bar
    /// page's preview).
    @ViewBuilder func reported(_ report: ((CGRect) -> Void)?) -> some View {
        if let report { onGeometryChange(for: CGRect.self) { $0.frame(in: .named(BarFrames.space)) } action: { report($0) } } else { self }
    }
}

/// The tiler's workspaces: the one this screen shows marked, the focused one strongest; a click goes there. The with app
/// style adds each workspace's first app, the icons style (top bar only) its apps' icons (WorkspaceAppIcons).
struct TopBarWorkspacesView: View {
    @Environment(\.inTopBar) private var inTopBar
    @Environment(\.style) private var tokens
    let screen: String
    let tiler: TilerService
    /// The numbers, with app or icons.
    var style = BarStyle.numbers
    /// Each workspace's ready layout, and the cycle a click on the shown one runs (layouts round 1).
    var layout: @MainActor (String) -> LayoutPreset? = { _ in nil }
    var cycleLayout: @MainActor (String) -> Void = { _ in }

    var body: some View {
        let items = TopBarWorkspaces.items(occupied: tiler.occupied.map(\.name), focused: tiler.focused,
                                           visibleHere: tiler.perMonitor.first { $0.monitorName == screen }?.workspace)
        // The top bar's current one: the one this screen shows, else (no screen read yet) the focused one.
        let shownHere = items.contains(where: \.isShownHere)
        let occupied = Dictionary(tiler.occupied.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        // Instrument's: this screen's workspaces first, a hairline before those another display shows (InstrumentBar).
        let instrument = inTopBar && tokens.kind == .instrument
        let (ordered, elsewhere) = instrument
            ? InstrumentBar.displays(items, here: tiler.perMonitor.first { $0.monitorName == screen }?.monitorId,
                                     shown: tiler.perMonitor, monitors: tiler.workspaceMonitors)
            : (items, nil)
        HStack(spacing: instrument ? InstrumentBar.chipGap : !inTopBar ? 4 : 0) {
            ForEach(Array(ordered.enumerated()), id: \.element.name) { index, item in
                let workspace = occupied[item.name] ?? OccupiedWorkspace(name: item.name, apps: [])
                let app = style == .withApp ? workspace.apps.first : nil
                let current = shownHere ? item.isShownHere : item.isFocused
                // The shown one draws its ready layout in place of its number (Q234); one with none keeps its number.
                let glyph = (inTopBar ? current : item.isShownHere) ? layout(item.name) : nil
                let name = label(item, app: app, glyph: glyph)
                // A click on the one this screen shows cycles its layout, never the focused one's (Q233); any other goes there.
                PressButton(look: inTopBar ? .kit : .plain) { current ? cycleLayout(item.name) : tiler.go(item.name, from: "topbar") } label: {
                    if !inTopBar {
                        boxed(name, item, app: app)
                    } else if tokens.kind == .instrument {
                        InstrumentWorkspaceChip(label: glyph == nil ? BarParts.workspaceLabel(item.name, app: app) : app, current: current,
                                                focused: item.isFocused, occupied: occupied[item.name] != nil,
                                                workspace: style == .icons ? workspace : nil, glyph: glyph)
                            .barHoverTarget("Workspace \(item.name)")
                            .frame(maxHeight: .infinity).contentShape(.rect)
                    } else if style == .icons {
                        island(name, item, current: current, workspace: workspace)
                    } else {
                        underlined(name, item, current: current)
                    }
                }
                .accessibilityLabel(glyph.map { "Workspace \(item.name), \($0.label)" } ?? "Workspace \(item.name)")
                .instrumentRuleBefore(index == elsewhere, gap: InstrumentBar.chipGap)
            }
        }
        .padding(.horizontal, instrument ? InstrumentBar.chipGap : 0)
    }

    /// A workspace's number, with its app in that style; `glyph`'s picture in place of the number.
    @ViewBuilder private func label(_ item: TopBarWorkspaces.Item, app: String?, glyph: LayoutPreset?) -> some View {
        if let glyph {
            HStack(spacing: 4) {
                LayoutGlyph(preset: glyph)
                if let app { Text(app) }
            }
        } else {
            Text(app.map { "\(item.name) \($0)" } ?? item.name)
        }
    }

    /// The Strip's number (design JJPiA9o30SA direction A): the current one in the text colour over a 2 pt underline,
    /// the accent while it has the focus.
    private func underlined(_ name: some View, _ item: TopBarWorkspaces.Item, current: Bool) -> some View {
        name.foregroundStyle(tokens.color(current ? \.text : \.text2))
            .frame(minWidth: 10)
            .padding(.horizontal, BarMetrics.numberInset).frame(maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                if current { Capsule().fill(item.isFocused ? Theme.accent : tokens.color(\.text3)).frame(width: 12, height: 2).padding(.bottom, 3) }
            }
            .barHoverTarget("Workspace \(item.name)")
    }

    /// The icons style's workspace (direction B's left island): its number, then its apps' icons; the current one on a
    /// raised pill ringed in the accent while it has the focus (muted while another screen has it), its icons at full
    /// strength.
    private func island(_ name: some View, _ item: TopBarWorkspaces.Item, current: Bool, workspace: OccupiedWorkspace) -> some View {
        let pill = RoundedRectangle(cornerRadius: Theme.radius(6), style: .continuous)
        return HStack(spacing: 6) {
            name.monospacedDigit().foregroundStyle(tokens.color(current ? \.text : \.text2))
            if !workspace.apps.isEmpty { WorkspaceAppIcons(workspace: workspace, lit: current) }
        }
        .padding(.horizontal, 7).frame(height: 22)
        .background { if current { pill.fill(tokens.inked ? tokens.color(\.raised) : Theme.selected) } }
        .overlay { if current { pill.strokeBorder(item.isFocused ? Theme.accent.opacity(0.7) : tokens.color(\.line2)) } }
        .barTarget("Workspace \(item.name)", inset: 3)
    }

    /// Design round 4's number, square-cornered in the menu bar's preview: 17 pt, the shown one filled.
    private func boxed(_ name: some View, _ item: TopBarWorkspaces.Item, app: String?) -> some View {
        name.font(Theme.mono(11, weight: .semibold))
            .padding(.horizontal, app == nil ? 0 : 5)
            .frame(minWidth: 17, minHeight: 17)
            .foregroundStyle(item.isShownHere ? Theme.onAccent : Theme.text.opacity(0.75))
            .background(item.isShownHere ? (item.isFocused ? Theme.accent : Theme.muted) : .clear, in: .rect(cornerRadius: Theme.radius(4)))
    }
}

/// Other apps' menu bar items, by app icon, its name on hover: one item is pressed by a click, several are a menu of
/// their names; the one button style puts every app's items in one menu. In the top bar every app not kept waits behind a
/// chevron that opens the Other apps panel (spec dropdown-panel: Drop grid, Launcher list or Second row, the item's
/// style); the apps kept in the bar draw left of it, or of the one button, in macOS's bar order. There and in the settings'
/// preview each app is its template glyph, tinted as the macOS menu bar tints it (MenuAppIcon).
struct TopBarMenuApps: View {
    @Environment(\.inTopBar) private var inTopBar
    @Environment(\.style) private var style
    let apps: MenuApps
    let store: BarItemsStore
    var oneButton = false
    /// The chevron's anchor, and the one button's its own: shared, a switch from One button back to a panel style left it
    /// on the button's view, gone from the bar, so a click on the chevron and Hyper K opened nothing (Sven on build 3938).
    @State private var anchor = ScreenAnchor.Box()
    @State private var buttonAnchor = ScreenAnchor.Box()

    var body: some View {
        // The apps are listed afresh as the pointer comes, so a click lands on what runs now.
        Group {
            if oneButton {
                let entry = store.settings.entry(.otherApps)
                HStack(spacing: 0) {
                    if inTopBar { icons(apps.folded.filter { entry.keeps($0.app.bundleId) }) }
                    menu
                }
            } else if inTopBar {
                chevron
            } else {
                HStack(spacing: 8) {
                    ForEach(apps.list, id: \.app.pid) { entry in
                        MenuAppButton(apps: apps, entry: entry, label: MenuAppIcon(app: entry.app))
                    }
                }
            }
        }
        .onHover { if $0 { apps.hovered(); if inTopBar { OtherAppsNews.refresh(apps, hover: true) } } }
        // News afresh at a launch or quit (the list changes); a bell change reapplies the last badges (spec dropdown-panel T5).
        // Never polled.
        .onChange(of: apps.list.map(\.app.pid)) { if inTopBar { OtherAppsNews.refresh(apps) } }
        .onChange(of: NotificationCardsModel.shared.unread) { if inTopBar { OtherAppsNews.bellChanged(apps) } }
    }

    /// Every app's items in one native menu under the button, each app a section: a SwiftUI Menu in the bar's
    /// non-activating panel may not open, as the popovers' did not (97c8a4a1). A pick opens that item's menu under the
    /// button too (MenuApps.press), never at the item's own place in the macOS menu bar (Sven on build 82: Stash's menu
    /// opened far right, the macOS menu bar showing through the top bar).
    private var menu: some View {
        PressButton {
            guard let view = buttonAnchor.view else { return }
            BarMenu.show(sections: apps.list.map { entry in
                (entry.app.name, entry.items.map { item in (item.label, { _ = apps.press(item, under: (pid: entry.app.pid, view: view)) }) })
            }, under: view)
        } label: {
            let glyph = Image(systemName: "ellipsis.circle").foregroundStyle(BarMetrics.glyphInk(style))
            Group { if inTopBar { glyph.barTarget("Other apps", at: buttonAnchor) } else { glyph } }
                .contentShape(.rect).background(ScreenAnchor(box: buttonAnchor))
        }
        // Fixed across only: fixed down too, the button and the slot's right-click anchor behind it stood 15 pt in the
        // bar's 24, so a click at the screen's top edge missed both (Sven on build 82: no right-click menu).
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Other apps")
    }

    /// The apps kept in the bar, in macOS's bar order.
    private func icons(_ kept: [MenuApps.Entry]) -> some View {
        ForEach(kept, id: \.app.pid) { app in keptApp(app, news: apps.news(for: app.app).has) }
    }

    /// The kept apps, then the chevron, then the mic and camera indicators while either is in use (as macOS keeps its own
    /// in sight; Sven, 2026-12-08). The chevron sits on its raised pill while the panel shows, with an accent dot while any
    /// app behind it has news; Second row adds how many apps wait behind it.
    private var chevron: some View {
        let entry = store.settings.entry(.otherApps)
        // One pass over the apps, no panel listing: the bar needs only which are kept, how many wait and whether any has news.
        let folded = apps.folded
        let kept = folded.filter { entry.keeps($0.app.bundleId) }, hidden = folded.filter { !entry.keeps($0.app.bundleId) }
        let open = apps.isPanelOpen, news = hidden.contains { apps.news(for: $0.app).has }
        let title = open ? "Hide other apps" : news ? "Show other apps: news" : "Show other apps"
        return HStack(spacing: 0) {
            icons(kept)
            PressButton(look: .kit) {
                OtherAppsPanelController.toggle(apps: apps, store: store, under: anchor)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: open ? (entry.style == .row ? "chevron.up" : "chevron.down") : "chevron.left")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(BarMetrics.glyphInk(style))
                        .frame(minWidth: 11)
                        .overlay(alignment: .topTrailing) { if news, !open { OtherAppsBarDot().offset(x: 4, y: -3) } }
                    if entry.style == .row, !hidden.isEmpty {
                        Text("\(hidden.count)").font(style.font(\.small)).monospacedDigit().foregroundStyle(BarInk(style: style).text2)
                    }
                }
                .barTarget(title, at: anchor)
                .barHoverPill(open)
                .background(ScreenAnchor(box: anchor))
            }
            .accessibilityLabel(title)
            .onAppear { OtherAppsPanelController.register(anchor, apps: apps, store: store) }
            .onDisappear { OtherAppsPanelController.unregister(anchor) }
            ForEach(apps.indicators, id: \.symbol) { indicator in
                // macOS's colours: orange for the mic, green for a camera.
                let glyph = Image(systemName: indicator.symbol).font(BarMetrics.glyph)
                    .foregroundStyle(Color(nsColor: indicator.camera ? .systemGreen : .systemOrange))
                if let entry = apps.privacyItem {
                    MenuAppButton(apps: apps, entry: entry, label: glyph, tooltip: indicator.label)
                } else {
                    PressButton { SystemModule.pane(indicator.pane) } label: { glyph.barTarget(indicator.label) }.accessibilityLabel(indicator.label)
                }
            }
        }
    }
}

extension TopBarMenuApps {
    /// A kept app in the bar: each item macOS pictured its own (Show exact menu bar items, ADR 0012), as the macOS menu
    /// bar shows them; the rest behind the app's glyph, so one item macOS does not draw (Screen Mirroring while idle) no
    /// longer folds the app into its glyph. Its news is a dot on the app's last button, pictured or glyph, and said to
    /// VoiceOver on each.
    func keptApp(_ kept: MenuApps.Entry, news: Bool) -> some View {
        let pictured = kept.items.compactMap { item in apps.pictures.picture(item).map { (item, $0) } }
        return HStack(spacing: 0) {
            ForEach(pictured, id: \.0.handle) { item, picture in
                MenuAppButton(apps: apps, entry: MenuApps.Entry(app: kept.app, items: [item]),
                              label: MenuItemPictureView(picture: picture), tooltip: item.label, kept: store, news: news)
            }
            if pictured.count < kept.items.count {
                let rest = MenuApps.Entry(app: kept.app, items: kept.items.filter { apps.pictures.picture($0) == nil })
                MenuAppButton(apps: apps, entry: rest, label: MenuAppIcon(app: kept.app), tooltip: rest.tooltip,
                              kept: store, news: news)
            }
        }
        .overlay(alignment: .topTrailing) { if news { OtherAppsBarDot().offset(x: -2, y: 4).allowsHitTesting(false) } }
    }
}

/// The news dot on the chevron or a kept app's icon: the theme's accent, never red.
struct OtherAppsBarDot: View {
    @Environment(\.style) private var style
    var body: some View { Circle().fill(style.color(\.accent)).frame(width: 5, height: 5) }
}

/// One app's button: its one item pressed by a click, or its several as a native menu of their names under it. A
/// right-click does the same, as on the macOS menu bar (Sven on build 60: it showed Pilot's own item menu), and an
/// Option+right-click passes to the Other apps item's menu (ScreenAnchor.optionPasses); a kept app's right-click, with
/// Option or not, offers the app's menu and Move back to Other apps (OtherAppsActions). A SwiftUI
/// Menu drew its label's icon at the image's own size, a big tile, whatever frame it was given (Sven on build 21).
private struct MenuAppButton<Label: View>: View {
    let apps: MenuApps
    let entry: MenuApps.Entry
    let label: Label
    /// Makes the label a bar target with this tooltip.
    var tooltip: String? = nil
    /// A kept app's (spec dropdown-panel T3), whose right-click can move it back; nil for any other.
    var kept: BarItemsStore? = nil
    /// A kept app with news: VoiceOver hears it, as the dot shows it.
    var news = false
    @Environment(\.inTopBar) private var inTopBar
    @State private var anchor = ScreenAnchor.Box()

    var body: some View {
        PressButton(action: open) {
            Group { if let tooltip { label.barTarget(tooltip, at: anchor) } else { label } }
                .background(ScreenAnchor(box: anchor, rightClick: kept == nil ? open : keptMenu, optionPasses: kept == nil))
        }
        // In the bar the label is a bar target with its own tooltip: a .help too showed the name twice (Sven, 2026-10-10).
        .help(inTopBar ? "" : entry.tooltip)
        .accessibilityLabel(news ? "\(entry.app.name), news" : entry.app.name)
    }

    private func keptMenu() {
        guard let view = anchor.view, let kept else { return }
        OtherAppsActions.show(inBar: entry, store: kept, under: view, press: press)
    }

    /// In the top bar the item's menu opens under this button (MenuApps.press).
    private func press(_ item: MenuApps.Item) {
        apps.press(item, under: inTopBar ? anchor.view.map { (pid: entry.app.pid, view: $0) } : nil)
    }

    private func open() {
        guard entry.items.count > 1 else { return press(entry.items[0]) }
        guard let view = anchor.view else { return }
        BarMenu.show(entry.items.map { item in (item.label, { press(item) }) }, under: view)
    }
}

/// An item as macOS draws it, at its own size, made smaller only to fit the bar: a grey one as a template in the bar's
/// glyph colour, so it reads on any bar colour; a coloured one as it is while Item colours is on, else in that glyph
/// colour too.
struct MenuItemPictureView: View {
    @Environment(\.style) private var style
    @Environment(\.barItemColours) private var itemColours
    let picture: MenuItemPictures.Picture

    var body: some View {
        Image(nsImage: picture.image).renderingMode(picture.image.isTemplate || !itemColours ? .template : .original).resizable().interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(maxWidth: picture.image.size.width, maxHeight: picture.image.size.height)
            .foregroundStyle(BarMetrics.glyphInk(style))
    }
}

extension MenuApps.Entry {
    var tooltip: String { items.count == 1 ? items[0].label : app.name }
}

/// The front app's menus in the top bar (card agent-bo-95423015): its own menu in bold, then the rest, as the macOS menu
/// bar draws them; a click opens that menu under its title (AppMenuTitle). Offered less room than all of them take, it shows the ones that fit and a
/// chevron holding the rest (card agent-bo-95423016), down to the app's own menu and the chevron; TopBarRow folds it so
/// before any status item goes.
struct TopBarAppMenus: View {
    @Environment(\.style) private var style
    let menus: AppMenus
    @State private var fold = Fold()

    /// How many titles the row shows, told by its layout after it changed: what the chevron holds, and what VoiceOver
    /// passes over.
    @MainActor @Observable fileprivate final class Fold { var shown = Int.max }

    var body: some View {
        let list = menus.list
        // One row whatever the room: a row for every count of titles (ViewThatFits) built 28 titles for TextEdit's seven,
        // in each of the bar's windows, at every app switch (W14).
        AppMenusRow(folds: list.count > 1, shows: { [fold] shown in
            // After the layout pass that found it: a view may not change what it draws from inside its own layout.
            later { if fold.shown != shown { fold.shown = shown } }
        }) {
            ForEach(Array(list.enumerated()), id: \.offset) { index, menu in
                AppMenuTitle(menus: menus, target: .menu(menu)) {
                    // The bar's ink, never the window's label colour: on a bar inked for its colour or wallpaper the two differ.
                    Text(menu.label).font(font(index)).lineLimit(1).fixedSize().foregroundStyle(style.color(\.text))
                }
                .accessibilityHidden(index >= fold.shown)
            }
            if list.count > 1 {
                AppMenuTitle(menus: menus, target: .folded(Array(list.dropFirst(fold.shown)))) {
                    Image(systemName: "chevron.right.2").font(.system(size: 11, weight: .semibold)).foregroundStyle(BarInk(style: style).text2)
                }
                .accessibilityLabel("More menus")
                .accessibilityHidden(fold.shown >= list.count)
            }
        }
    }

    /// The bar's face (Instrument's Geist with the app's own menu strong); the macOS menu bar never shows this item.
    private func font(_ index: Int) -> Font {
        style.font(index == 0 ? \.barStrong : \.caption)
    }
}

/// The app menus' titles in a row, each measured once: all of them, or offered less, the most that fit with the chevron
/// (the last subview, while `folds`) after them, never fewer than the app's own. What does not show is placed offstage, as
/// TopBarRow places what goes.
private struct AppMenusRow: Layout {
    let folds: Bool
    /// The titles showing as that changes, `.max` for all of them.
    let shows: @Sendable (Int) -> Void

    struct Cache { var height: CGFloat?, widths: [CGFloat] = [], tall: CGFloat = 0, measured = false, told: Int? }
    func makeCache(subviews: Subviews) -> Cache { Cache() }

    /// How many of `titles` show in `room` beside a chevron `more` wide, and the row's width.
    static func fit(_ titles: [CGFloat], more: CGFloat, room: CGFloat?) -> (shown: Int, width: CGFloat) {
        let all = titles.reduce(0, +)
        guard let room, all > room, titles.count > 1 else { return (titles.count, all) }
        var shown = titles.count - 1, width = all - titles[shown] + more
        while shown > 1, width > room { shown -= 1; width -= titles[shown] }
        return (shown, width)
    }

    private func fit(_ subviews: Subviews, _ proposal: ProposedViewSize, _ cache: inout Cache) -> (shown: Int, width: CGFloat) {
        if !cache.measured || cache.height != proposal.height {
            let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: nil, height: proposal.height)) }
            cache = Cache(height: proposal.height, widths: sizes.map(\.width), tall: sizes.map(\.height).max() ?? 0, measured: true, told: cache.told)
        }
        return Self.fit(folds ? cache.widths.dropLast() : cache.widths, more: folds ? cache.widths.last ?? 0 : 0, room: proposal.width)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        CGSize(width: fit(subviews, proposal, &cache).width, height: cache.tall)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let shown = fit(subviews, proposal, &cache).shown, titles = folds ? subviews.count - 1 : subviews.count
        var x = bounds.minX
        for (i, subview) in subviews.enumerated() {
            let width = cache.widths[i], shows = i < titles ? i < shown : shown < titles
            subview.place(at: CGPoint(x: shows ? x : bounds.minX - TopBarRow.offstage - width, y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(width: width, height: proposal.height))
            if shows { x += width }
        }
        // All of them is one answer whatever their number, so an app with more menus is not drawn twice.
        let told = shown < titles ? shown : .max
        guard cache.told != told else { return }
        cache.told = told
        self.shows(told)
    }
}

/// One of the App menus' titles, or the chevron holding the folded ones: a click reads its menu off the main thread and
/// hangs it under the title as Pilot's own native menu (BarMenu), the title lit while it shows, wherever the title sits
/// in the bar.
private struct AppMenuTitle<Label: View>: View {
    enum Target {
        case menu(MenuApps.Item)
        /// The chevron's: each folded menu a submenu.
        case folded([MenuApps.Item])
    }

    let menus: AppMenus
    let target: Target
    @ViewBuilder let label: () -> Label
    @State private var anchor = ScreenAnchor.Box()
    @State private var open = false

    var body: some View {
        let _ = SpeedCounts.add("app menu titles")
        let more: Bool = if case .folded = target { true } else { false }
        PressButton(look: .kit) { Task { await show() } } label: {
            label().barTarget(more ? "More menus" : nil, at: anchor).barHoverPill(open)
                .background(ScreenAnchor(box: anchor))
        }
    }

    private func show() async {
        guard !open else { return }
        open = true
        defer { open = false }
        switch target {
        case .menu(let menu):
            let app = menus.pid, nodes = await menus.items(of: menu)
            guard let view = anchor.view, !nodes.isEmpty else { return }
            await BarMenu.fromRunLoop { BarMenu.show(appMenu: nodes, under: view) { menus.press($0, in: menu, of: app) } }
        case .folded(let folded):
            let app = menus.pid
            // Every folded menu read at once, kept in the bar's order.
            let read = await withTaskGroup(of: (Int, [MenuItemNode]).self) { group in
                for (i, menu) in folded.enumerated() { group.addTask { (i, await menus.items(of: menu)) } }
                var read: [Int: [MenuItemNode]] = [:]
                for await (i, nodes) in group { read[i] = nodes }
                return read
            }
            guard let view = anchor.view else { return }
            let shown = folded.enumerated().map { i, menu -> (title: String, nodes: [MenuItemNode], pick: ([String]) -> Void) in
                (menu.label, read[i] ?? [], { menus.press($0, in: menu, of: app) })
            }
            await BarMenu.fromRunLoop { BarMenu.show(appMenus: shown, under: view) }
        }
    }
}
