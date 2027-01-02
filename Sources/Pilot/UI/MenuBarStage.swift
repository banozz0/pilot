import AppKit
import PilotCore
import SwiftUI

/// Where the strips drew their items, in the stage's row: each slot of the top bar by side and index, each of the menu bar,
/// and each item in a group.
@MainActor @Observable
final class MenuBarFrames {
    /// The room the row has; a bar that needs more runs on past it.
    var room: CGFloat = 0
    /// How wide the row stands.
    @ObservationIgnored fileprivate(set) var width: CGFloat = 0
    @ObservationIgnored private(set) var top: [TopBarSide: [Int: CGRect]] = [:]
    @ObservationIgnored private(set) var menu: [Int: CGRect] = [:]
    @ObservationIgnored private(set) var menuRow = CGRect.zero
    @ObservationIgnored private(set) var inside: [MenuBarPageState.Pick: CGRect] = [:]
    @ObservationIgnored private(set) var strip = CGRect.zero
    @ObservationIgnored var measured: () -> Void = {}

    fileprivate func set<Value: Equatable>(_ key: ReferenceWritableKeyPath<MenuBarFrames, Value>, _ value: Value) {
        guard self[keyPath: key] != value else { return }
        self[keyPath: key] = value
        measured()
    }
    fileprivate func set(_ side: TopBarSide, _ index: Int, _ rect: CGRect) {
        guard top[side]?[index] != rect else { return }
        top[side, default: [:]][index] = rect
        measured()
    }
    fileprivate func set(menu index: Int, _ rect: CGRect) { set(\.menu[index], rect) }
    fileprivate func set(_ pick: MenuBarPageState.Pick, _ rect: CGRect) { set(\.inside[pick], rect) }
    fileprivate func set(row rect: CGRect) { set(\.menuRow, rect) }
    fileprivate func set(strip rect: CGRect) { set(\.strip, rect) }

    /// A slot of the top bar in the row's space.
    func slot(_ side: TopBarSide, _ index: Int) -> CGRect? { top[side]?[index]?.offsetBy(dx: strip.minX, dy: strip.minY) }
    /// The top bar's slots as BarDrop takes them, in the strip's own space.
    func drop(_ sides: [TopBarSide: [BarSlot]]) -> BarDrop { BarDrop(sides, size: strip.size) { self.top[$0]?[$1] } }
    /// The menu bar's; one gone for room (left of the row) has no width.
    func slots(_ menu: [BarSlot]) -> [BarDrop.Slot] {
        menu.enumerated().map { i, slot in
            let rect = self.menu[i].flatMap { $0.width > 0 && $0.minX >= menuRow.minX - 1 ? $0 : nil } ?? .zero
            return BarDrop.Slot(item: slot.item, minX: rect.minX, maxX: rect.maxX)
        }
    }
}

/// The Menu bar page's bars: the real ones' own drawing over the wallpaper, in a row that scrolls sideways where the bar needs
/// more than the page has, and a drawn panel over them that takes the presses, drags and VoiceOver. Under them the picked
/// item's settings.
final class MenuBarStage: NSView {
    /// What stands over the bar, on the card's head: a picked item's − reaches into it.
    static let over: CGFloat = 10
    private static let least: CGFloat = 258, edge: CGFloat = 12
    /// How far down the wallpaper the stage starts.
    private static let down: CGFloat = 0.08

    /// The presses over the bars; the page writes it.
    let panel = DrawnPanel("Your bar")
    let desk = DrawnDesk(radius: 0)
    let frames = MenuBarFrames()
    private let state: MenuBarPageState
    private let clip = Flipped(), row = MenuBarRow(), sheet = Flipped()
    private var host: PassiveHost?
    private var card: (pick: MenuBarPageState.Pick, view: NSHostingView<AnyView>)?
    private var tones: (key: String, task: Task<Void, Never>)?
    /// The picked item's card changed its height.
    var grew: () -> Void = {}

    private final class Flipped: NSView { override var isFlipped: Bool { true } }

    init(state: MenuBarPageState) {
        self.state = state
        super.init(frame: .zero)
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        clip.layer?.cornerCurve = .continuous
        // A flipped view's last rows are its layer's foot.
        clip.layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        clip.addSubview(desk)
        addSubview(clip)
        row.documentView = sheet
        sheet.addSubview(panel)
        addSubview(row)
        row.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(slid), name: NSView.boundsDidChangeNotification, object: row.contentView)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not from a nib") }
    override var isFlipped: Bool { true }
    var radius: CGFloat = 0 { didSet { clip.layer?.cornerRadius = radius } }

    /// How tall it stands, the − room over it left out: the bars and the picked item's card, at least the wallpaper's own.
    var height: CGFloat { max(Self.least, card.map { cardTop + $0.view.frame.height + Self.edge } ?? 0) }
    private var bars: CGFloat { MenuBarStrips.height(state) }
    private var cardTop: CGFloat { bars + 10 }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        clip.frame = CGRect(x: 0, y: Self.over, width: bounds.width, height: bounds.height - Self.over)
        let shape = desk.still?.size ?? NSScreen.main?.frame.size ?? CGSize(width: 16, height: 9)
        let tall = max((bounds.width * shape.height / max(shape.width, 1)).rounded(), clip.frame.height / (1 - Self.down))
        desk.frame = CGRect(x: 0, y: -(tall * Self.down).rounded(), width: bounds.width, height: tall)
        if frames.room != bounds.width { frames.room = bounds.width }
        if host == nil {
            let host = PassiveHost(rootView: AnyView(MenuBarStrips(state: state, frames: frames)
                .environment(\.takesKeyboard, false).styled(.topBar).pilotTheme().environment(state.engine)))
            host.sizingOptions = []
            sheet.addSubview(host, positioned: .below, relativeTo: panel)
            self.host = host
        }
        let size = CGSize(width: max(bounds.width, frames.width), height: Self.over + bars)
        row.frame = CGRect(x: 0, y: 0, width: bounds.width, height: size.height)
        sheet.frame.size = size
        host?.frame = sheet.bounds
        panel.frame = sheet.bounds
        standCard()
        tone(CGSize(width: bounds.width, height: tall))
    }

    @objc private func slid() { standCard() }

    // MARK: The picked item's settings

    /// Made as an item is picked, gone with it.
    func settle(_ style: StyleTokens) {
        if card?.pick != state.picked {
            card?.view.removeFromSuperview()
            card = nil
            if let pick = state.picked, state.store.loadError == nil {
                let view = NSHostingView(rootView: AnyView(MenuBarItemCard(state: state, pick: pick) { [weak self] in
                    RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { self?.grew() } }
                }
                .styled(.window).pilotWindowStyles().pilotTheme().environment(state.engine)))
                addSubview(view)
                card = (pick, view)
            }
        }
        guard let view = card?.view else { return }
        let size = view.fittingSize
        view.frame.size = CGSize(width: min(size.width, max(0, bounds.width - Self.edge * 2)), height: size.height)
        standCard()
    }

    /// Under its item, inside the wallpaper.
    private func standCard() {
        guard let (pick, view) = card else { return }
        let item = (frame(of: pick)?.midX).map { $0 - row.contentView.bounds.minX } ?? bounds.width / 2
        let x = max(Self.edge, min(bounds.width - view.frame.width - Self.edge, (item - view.frame.width / 2).rounded()))
        view.setFrameOrigin(CGPoint(x: x, y: Self.over + cardTop))
    }

    /// Where a picked item stands, in the row's space.
    func frame(of pick: MenuBarPageState.Pick) -> CGRect? {
        if let inside = frames.inside[pick], state.group(of: pick) != nil || { if case .extension = pick.item { pick.bar == .menu } else { false } }() { return inside }
        let strips = state.strips
        switch pick.bar {
        case .top:
            for (side, slots) in strips.top ?? [:] { if let i = slots.firstIndex(where: { $0.item == pick.item }) { return frames.slot(side, i) } }
            return nil
        case .menu: return strips.menu?.firstIndex { $0.item == pick.item }.flatMap { frames.menu[$0] }
        }
    }

    // MARK: A bar wider than the page

    func reveal(_ frame: CGRect) { sheet.scrollToVisible(frame.insetBy(dx: -Self.edge, dy: 0)) }
    /// A drag at either end brings on what is past it.
    func nudge(_ x: CGFloat) {
        let clip = row.contentView, step: CGFloat = x < 30 ? -12 : x > bounds.width - 30 ? 12 : 0
        let to = min(max(clip.bounds.minX + step, 0), max(0, sheet.frame.width - clip.bounds.width))
        guard step != 0, to != clip.bounds.minX else { return }
        clip.scroll(to: CGPoint(x: to, y: 0))
        row.reflectScrolledClipView(clip)
    }

    // MARK: Drops

    /// Where a drop of `item` at `at` (the window's space) lands; nil off both bars.
    func drop(_ item: BarTrayItem, at: CGPoint) -> MenuBarPageState.Drop? {
        let at = sheet.convert(at, from: nil), strips = state.strips
        // The picked group's own card takes one too.
        if let (pick, view) = card, pick.item.drawnKind == .group, BarSettings.groupable(item), view.frame.contains(convert(at, from: sheet)) {
            if case .group(let number) = pick.item { return .init(target: .group(number)) }
            return .init(target: .group(1))
        }
        guard sheet.bounds.insetBy(dx: 0, dy: -4).contains(at) else { return nil }
        if let top = strips.top, strips.menu == nil || at.y < MenuBarStrips.menuTop(state) - 2 {
            return MenuBarPageState.topDrop(frames.drop(top), item, at: CGPoint(x: at.x - frames.strip.minX, y: max(0, at.y - frames.strip.minY)))
        }
        return strips.menu.flatMap { MenuBarPageState.menuDrop(frames.slots($0), item, x: at.x) }
    }

    /// The wallpaper along the bars, for their tone on Glass and Clear.
    private func tone(_ size: CGSize) {
        guard desk.still == nil, let screen = NSScreen.main, let url = WallpaperSwitch.current(on: screen) else { return }
        let strip = Double(bars), top = Double(size.height * Self.down), key = "\(url.path)|\(size.width)|\(strip)"
        guard tones?.key != key else { return }
        tones?.task.cancel()
        tones = (key, Task { [weak self] in
            let grid = await Task.detached { WallpaperStrip.grid(url, screen: size, strip: strip, y: top) }.value
            if !Task.isCancelled { self?.state.ground = grid }
        })
    }
}

/// What is drawn and never pressed: a drawn panel over it says each piece by name.
final class PassiveHost: NSHostingView<AnyView> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }
}

/// The row the bars stand in. Where they need more than it has, a wheel or an up-down swipe begun over it moves them
/// sideways; the page keeps every other.
private final class MenuBarRow: NSScrollView {
    private var owned = false
    private var last: TimeInterval = 0

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .none
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func scrollWheel(with event: NSEvent) {
        // A plain wheel has no phases: its notches close together are one gesture.
        if event.phase == .began || event.phase == .mayBegin || event.phase.isEmpty && event.momentumPhase.isEmpty && event.timestamp - last > 0.3 {
            owned = (documentView?.frame.width ?? 0) > contentView.bounds.width + 0.5
        }
        last = event.timestamp
        guard owned else { nextResponder?.scrollWheel(with: event); return }
        super.scrollWheel(with: abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) ? Self.sideways(event) : event)
    }

    /// The event with its up-down deltas moved to the sideways axis; down scrolls on to the right.
    private static func sideways(_ event: NSEvent) -> NSEvent {
        guard let copy = event.cgEvent?.copy() else { return event }
        let pairs: [(CGEventField, CGEventField)] = [(.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2),
                                                     (.scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2)]
        for (down, side) in pairs {
            copy.setIntegerValueField(side, value: copy.getIntegerValueField(down))
            copy.setIntegerValueField(down, value: 0)
        }
        copy.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: copy.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1))
        copy.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0)
        return NSEvent(cgEvent: copy) ?? event
    }
}

/// The bars as they are set: Pilot's top bar as it draws, the macOS menu bar with Pilot's items on its right. Nothing in them
/// acts; while a drag is over them they show where it lands.
struct MenuBarStrips: View {
    @Environment(\.style) private var style
    let state: MenuBarPageState
    let frames: MenuBarFrames
    nonisolated static let space = "pilot.page.bars"
    private static let menuHeight: CGFloat = 28, between: CGFloat = 8

    private static func margins(_ state: MenuBarPageState) -> (side: CGFloat, top: CGFloat) {
        guard let preset = state.settings.preset, !preset.isAttached else { return (0, 0) }
        return (preset.horizontalMargin, preset.topMargin)
    }
    private static func barHeight(_ state: MenuBarPageState) -> CGFloat {
        state.settings.preset.map { CGFloat($0.height) } ?? max(30, state.engine.topBar.connected.first.map { CGFloat(TopBarGeometry.inset($0.strip)) } ?? 0)
    }
    /// How tall the bars stand together.
    static func height(_ state: MenuBarPageState) -> CGFloat {
        state.placement == .menuBar ? menuHeight : margins(state).top + barHeight(state) + (state.placement == .both ? between + menuHeight : 0)
    }
    /// Where the menu bar starts in the row.
    static func menuTop(_ state: MenuBarPageState) -> CGFloat { MenuBarStage.over + height(state) - menuHeight }

    var body: some View {
        let strips = state.strips
        VStack(alignment: .leading, spacing: Self.between) {
            if let top = strips.top {
                MenuBarRoom { Color.clear.frame(width: frames.room, height: 0); topStrip(top) }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { frames.set(\.width, $0) }
            }
            if let menu = strips.menu { menuStrip(menu).frame(width: frames.room) }
        }
        .padding(.top, MenuBarStage.over)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .coordinateSpace(.named(Self.space))
        .environment(\.barPreview, true)
    }

    private func topStrip(_ top: [TopBarSide: [BarSlot]]) -> some View {
        let store = state.store, margins = Self.margins(state)
        return TopBarStrip(sides: top, configuration: store.settings.preset, look: state.ground == nil ? nil : .shared,
                           background: store.background.shown(transparency: Look.shared.transparency), colour: store.colour, glassPreview: true,
                           itemColours: store.itemColours, wallpaper: state.ground, report: { frames.set($0, $1, $2) }, preview: true) { slot($0, .top) }
            .frame(height: Self.barHeight(state))
            .background { if store.background == .glass, store.settings.preset?.preset.islands != true { BarGlassGround(colour: store.colour) } }
            .overlay {
                if state.carried != nil {
                    BarDropMarks(drop: frames.drop(top), target: target)
                }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames.set(strip: $0) }
            .padding(.horizontal, margins.side).padding(.top, margins.top)
    }

    /// The caret's place: the drop says the side and the index, the frames say where that is.
    private var target: BarDrop.Target? {
        guard case .top(let side, let index)? = state.target else { return nil }
        return BarDrop.Target(side: side, index: index, caret: state.caret)
    }

    /// The macOS menu bar: Pilot's items on the right, beside the system's own. Short of room its words go first, then the
    /// leftmost items whole, as on a crowded menu bar.
    private func menuStrip(_ menu: [BarSlot]) -> some View {
        let (ink, tone) = TopBarColour.ink(.theme, style: style, background: .clear, wallpaper: state.ground, look: .shared)
        let words = HStack(spacing: 18) {
            Text("Finder").fontWeight(.bold)
            ForEach(["File", "Edit", "View", "Go", "Window", "Help"], id: \.self) { Text($0) }
        }
        return HStack(spacing: 13) {
            HStack(spacing: 18) {
                Image(systemName: "apple.logo")
                ViewThatFits(in: .horizontal) { words.fixedSize(); Text("Finder").fontWeight(.bold).fixedSize(); Color.clear.frame(width: 0, height: 1) }
            }
            .layoutPriority(-1)
            Spacer(minLength: 12).layoutPriority(-2)
            TrailingRow(spacing: 13) {
                ForEach(state.menuExtensions) { item in
                    ExtensionStripFace(item: item).fixedSize().modifier(framed(.init(item: .extension(item.id), bar: .menu)))
                }
                ForEach(Array(menu.enumerated()), id: \.offset) { i, each in
                    slot(each, .menu)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames.set(menu: i, $0) }
                }
            }
            .clipped()
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames.set(row: $0) }
            Image(systemName: "wifi").opacity(0.85)
            // macOS's clock, unless Pilot's clock is in the bar: one clock.
            if MenuBarPage.showsMacClock(menu) { Text(Date.now.formatted(.dateTime.weekday().day().month().hour().minute())).fixedSize() }
        }
        .font(.system(size: 13))
        .foregroundStyle(ink.color(\.text))
        .inked(ink)
        .padding(.horizontal, 14).frame(height: Self.menuHeight)
        .background { TopBarColour.toneGround(tone, background: .clear) }
        .overlay { if case .menu? = state.target { BarCaret(x: state.caret, height: Self.menuHeight) } }
    }

    // MARK: Its items

    private func framed(_ pick: MenuBarPageState.Pick) -> MenuBarFramed { MenuBarFramed(pick: pick, frames: frames) }

    @ViewBuilder private func slot(_ slot: BarSlot, _ bar: MenuBarPageState.Bar) -> some View {
        if slot.isGroup { group(slot, bar) } else { MenuBarFace(entry: slot.entries[0], state: state) }
    }

    /// A group: its items side by side. Empty, or while something that can join it is dragged, its outline shows.
    private func group(_ slot: BarSlot, _ bar: MenuBarPageState.Bar) -> some View {
        let shape = RoundedRectangle(cornerRadius: style.radii.control, style: .continuous), number = slot.groupNumber ?? 1
        let joining = state.target == .group(number), open = slot.entries.isEmpty || state.carried.map(BarSettings.groupable) == true
        return HStack(spacing: bar == .top ? 0 : 6) {
            ForEach(slot.entries, id: \.item) { entry in
                MenuBarFace(entry: entry, state: state).modifier(framed(.init(item: entry.item, bar: bar)))
            }
            if slot.entries.isEmpty { Text("Drop here").styleText(\.caption).foregroundStyle(style.color(\.text2)).fixedSize().padding(.horizontal, 10) }
        }
        .frame(minHeight: bar == .top ? 26 : 20)
        .background {
            if open {
                shape.fill(joining ? style.color(\.accentSoft) : .clear)
                    .overlay { shape.strokeBorder(style.color(joining ? \.accent : \.line3), style: StrokeStyle(lineWidth: joining ? 1.5 : 1, dash: [3, 2])) }
            }
        }
    }
}

/// Says where a piece of a group stands.
private struct MenuBarFramed: ViewModifier {
    let pick: MenuBarPageState.Pick
    let frames: MenuBarFrames
    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MenuBarStrips.space)) } action: { frames.set(pick, $0) }
    }
}

/// An item as the bar draws it; an extension's with nothing to show is its emoji, so it is there to take.
struct MenuBarFace: View {
    let entry: BarEntry
    let state: MenuBarPageState

    var body: some View {
        if let id = entry.extensionID {
            if let item = state.extensionBar.items.first(where: { $0.id == id }) { ExtensionStripFace(item: item).fixedSize().padding(.horizontal, 4) }
        } else {
            TopBarSlotView(slot: .item(entry), screen: state.screen, sources: state.engine.barSources, store: state.store)
        }
    }
}

/// The top bar as wide as the page, or wider when its items need more with nothing going for room: the page's width from the
/// first view, the bar's own from the second.
private struct MenuBarRoom: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let bar = subviews[1].sizeThatFits(ProposedViewSize(width: nil, height: proposal.height))
        return CGSize(width: max(subviews[0].sizeThatFits(.unspecified).width, bar.width), height: bar.height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        subviews[1].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

/// A Glass top bar's ground on the page, as the bar's window paints it (TopBarWindows.applyLook): glass in its ink's
/// light or dark, tinted with the bar's colour at Look's Transparency where its glass is (TopBarColour.tintsGlass). The
/// strip itself draws no ground on Glass.
struct BarGlassGround: View {
    @Environment(\.style) private var style
    let colour: ColourChoice

    var body: some View {
        Rectangle().fill(.bar)
            .overlay(TopBarColour.glassTint(colour, style: style, look: .shared) ?? .clear)
            .environment(\.colorScheme, TopBarColour.tokens(colour, style: style).dark ? .dark : .light)
    }
}

/// An extension's own item on the page's strip, as the bar draws it (Sven on build 55: Ghostex and To-do showed twice):
/// its face alone, since an extension's answer leads with its own emoji ("👻 5"); its emoji alone while it has nothing
/// to show, so it can still be dragged.
struct ExtensionStripFace: View {
    enum Shows: Equatable { case face(ExtensionBarFace), icon(String) }

    let item: ExtensionBar.Item

    static func shows(_ item: ExtensionBar.Item) -> Shows { item.face.map(Shows.face) ?? .icon(item.icon ?? "🧩") }

    var body: some View {
        switch Self.shows(item) {
        case .face(let face): BarPartsView(items: [[.extensionItem(face)]])
        case .icon(let icon): Text(icon)
        }
    }
}
