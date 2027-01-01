import AppKit
import Observation
import PilotCore
import SwiftUI

/// What the panels show, handed to their views. Words are never logged or sent.
@Observable @MainActor
final class NotificationCardsModel {
    /// The app's: the panels draw it, and the top bar's bell item reads its count.
    static let shared = NotificationCardsModel()
    /// The cards showing, newest first, as the feed has them; the stack orders them for where it sits.
    var cards: [NotificationEntry] = []
    var drawer: [NotificationEntry] = []
    var unread = 0
    /// The bell's side, which a right-drag on it pulls (Q42).
    var bellSide = NotificationPlacement.bell.width
}

/// The visible frame the cards, bell and drawer sit in: the main display's, so they stay together.
@MainActor private func notificationScreen() -> CGRect {
    (NSScreen.screens.first ?? NSScreen.main)?.visibleFrame ?? .zero
}

/// Pilot's own notification surfaces. The panels are made as things arrive and dropped as they go, never activate Pilot,
/// and never take key status: the app in front keeps its typing, and Notification Center's own panel stays open. Where
/// they sit follows NotificationSettings' placement: floating, the bell above or below apps; the top bar, its bell item
/// with the cards dropping under it and the list as its popover; or the dock, its bell with the cards rising over it and
/// the list as its popover.
@MainActor
final class NotificationPanels: NotificationPresenting {
    let model = NotificationCardsModel.shared
    private let settings = NotificationSettings.shared
    private var cardsPanel: KeyPanel?
    /// The cards panel's pointer, which pauses the pop-ups' countdowns; dropped with the panel.
    private var cardsHover: PopupHover?
    private var bellPanel: KeyPanel?
    private var drawerPanel: KeyPanel?
    private var outsideClicks: Any?
    private var screenWatch: (any NSObjectProtocol)?
    /// Where the panels are laid out for; nil while off.
    private var laid: (place: NotificationSettings.ShowIn, layer: NotificationSettings.Layer)?
    /// Which follow is current: one left over from before an end must not lay the panels out again.
    private var following = 0

    private let bellPlaces = NotificationBellPlaces(defaults: UserDefaults.pilot())

    /// The top bar's bell items as each bar draws one (TopBarSlot), so a card drops under the one on the main display.
    private static var barItems: [ScreenAnchor.Box] = []
    static func register(_ box: ScreenAnchor.Box) { barItems.append(box) }
    static func unregister(_ box: ScreenAnchor.Box) { barItems.removeAll { $0 === box } }
    /// The dock's bell as it draws (DockNotificationBell), so a card rises over it.
    private static var dockBells: [ScreenAnchor.Box] = []
    static func register(dock box: ScreenAnchor.Box) { dockBells.append(box) }
    static func unregister(dock box: ScreenAnchor.Box) { dockBells.removeAll { $0 === box } }
    /// The panels while on, for the dock to tell.
    private static weak var live: NotificationPanels?
    /// The dock's window came into sight, went, moved or grew (DockWindow): the cards follow its bell. Cards made before
    /// the dock showed hung over the floating bell's spot until they went (Sven, 2026-12-10, after a relaunch). Next main
    /// turn: the dock tells this from its pill's size report, before the bell's view has moved with the window.
    static func dockMoved() {
        // Only over a bell in sight: the dock going out of sight leaves the cards where they are.
        DispatchQueue.main.async { MainActor.assumeIsolated { if let live, live.inDock, live.dockBell() != nil { live.placeCards() } } }
    }

    /// Under every window, over the desktop's icons: a widget's level (WidgetDesk).
    static let belowApps = NSWindow.Level(rawValue: DesktopIcons.level + 1)

    func begin() {
        guard screenWatch == nil else { return }
        Self.live = self
        // A display change moves the corner: all three follow.
        screenWatch = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.replace() }
        }
        following += 1
        follow(following)
    }

    /// Lays the panels out for where they show now, and again each time that changes: Show in, Layer, or Pilot's top bar
    /// going on or off.
    private func follow(_ generation: Int) {
        guard generation == following else { return }
        // The layer is read only while floating, so changing it under the top bar lays nothing out again.
        let now = withObservationTracking {
            let place = settings.placement
            return (place, place == .floating ? settings.layer : .above)
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow(generation) }
        }
        lay(now.0, now.1)
    }

    private func lay(_ place: NotificationSettings.ShowIn, _ layer: NotificationSettings.Layer) {
        guard laid?.place != place || laid?.layer != layer else { return }
        laid = (place, layer)
        closeDrawer()
        closeBarList()
        if place != .floating {
            close(&bellPanel)
        } else if let bellPanel {
            rest(bellPanel)
        } else {
            makeBell()
        }
        placeCards()
    }

    private func makeBell() {
        let start = bellFrame()
        model.bellSide = start.width
        let bell = NotificationBell(model: model) { [weak self] in self?.bellDropped($0) }
        // A pull sets the frame itself before the side, so a new size only ever keeps the bell's corner where it is.
        bellPanel = BarPanelWindow.keyPanel(bell, surface: .barPopovers, level: HUD.level, takesKey: false) { [weak self] size in
            self?.bellPanel.map { CGRect(origin: $0.frame.origin, size: size) } ?? start
        }
        bellPanel.map(rest)
    }

    /// The bell and the drawer rest at the layer picked: above apps, or below them on every Space as a widget does.
    private func rest(_ panel: KeyPanel) {
        let below = laid?.layer == .below
        panel.level = below ? Self.belowApps : HUD.level
        panel.collectionBehavior = below ? [.canJoinAllSpaces, .stationary, .ignoresCycle] : [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    }

    /// Laid out for the top bar or the dock: `laid` is what the panels were last laid out for, so a change that moves
    /// nothing skips it.
    private var inBar: Bool { laid?.place == .topBar }
    private var inDock: Bool { laid?.place == .dock }

    func update(cards: [NotificationEntry], drawer: [NotificationEntry], unread: Int) {
        model.cards = cards
        model.drawer = drawer
        model.unread = unread
        if model.cards.isEmpty {
            closeCards()
        } else if cardsPanel == nil {
            MemoryLog.used(.notificationCard)
            // Above apps whatever the layer: a card pops up over the window in front while it shows.
            cardsPanel = BarPanelWindow.keyPanel(NotificationCardStack(model: model), surface: .barPopovers, level: HUD.level, takesKey: false) { [weak self] in
                self?.cardsFrame($0) ?? NotificationPlacement.cards(nextTo: NotificationPlacement.bell(in: notificationScreen()), in: notificationScreen(), size: $0)
            }
            // Active always: Pilot is never the active app, and SwiftUI's hover reports nothing then.
            let hover = PopupHover { PilotNotifications.shared.hoverPopups($0) }
            cardsPanel?.contentView?.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: hover))
            cardsHover = hover
        }
    }

    func end() {
        following += 1
        laid = nil
        if Self.live === self { Self.live = nil }
        closeCards()
        closeDrawer()
        closeBarList()
        close(&bellPanel)
        screenWatch.map(NotificationCenter.default.removeObserver)
        screenWatch = nil
        model.cards = []
        model.drawer = []
        model.unread = 0
    }

    func say(_ text: String) { HUD.tip(text, seconds: 3) }

    /// The display the bell was left on (by identity, or a UUID from before identities), while it is connected, else the
    /// main one; and the bell's frame there.
    private func bellScreen() -> NSScreen? {
        let last = bellPlaces.lastDisplay
        return NSScreen.screens.first { last != nil && ($0.displayIdentity == last || $0.displayUUID == last) } ?? NSScreen.screens.first ?? NSScreen.main
    }

    /// A bell left on a UUID no display has now (macOS hands some a new one at a restart) keeps that place on the main
    /// display it falls back to, as widgets do (Widget.Placement.screenIndex).
    private func bellFrame() -> CGRect {
        let screen = bellScreen(), last = bellPlaces.lastDisplay
        let lost = last.map { last in !NSScreen.screens.contains { $0.displayIdentity == last || $0.displayUUID == last } } ?? false
        let keys = [screen?.displayIdentity, screen?.displayUUID, lost ? last : nil].compactMap { $0 }
        return bellPlaces.frame(on: keys, visible: screen?.visibleFrame ?? notificationScreen())
    }

    /// A drag or pull let go: the bell stays on the display holding its middle, inside it, remembered there.
    private func bellDropped(_ frame: CGRect) {
        let middle = CGPoint(x: frame.midX, y: frame.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(middle) }) ?? bellScreen(), let id = screen.displayIdentity ?? screen.displayUUID else { return }
        let kept = bellPlaces.save(frame, on: id, visible: screen.visibleFrame)
        bellPanel?.setFrame(kept, display: true)
        model.bellSide = kept.width
        placeCards()
    }

    /// Floating: beside the bell on its display, as the drawer opens. Top bar: under the bell item, else under the main
    /// display's bar at its right. Dock: over its bell, clear of the pill's top at rest (a magnified icon grows past it
    /// only while the pointer is on the dock).
    private func cardsFrame(_ size: CGSize) -> CGRect {
        if inDock, let bell = dockBell(), let screen = NSScreen.screens.first(where: { $0.frame.intersects(bell) }) {
            return NotificationPlacement.cards(over: bell.midX, top: bell.maxY + CGFloat(DockSize.top), in: screen.frame, size: size)
        }
        guard inBar, let spot = barItem() ?? barRight() else {
            return NotificationPlacement.cards(nextTo: bellPanel?.frame ?? bellFrame(), in: bellScreen()?.visibleFrame ?? notificationScreen(), size: size)
        }
        return NotificationPlacement.cards(under: spot.item.midX, foot: spot.foot, in: spot.screen, size: size)
    }

    /// Where the top bar's cards hang from: an item's frame (the bar's right end stands in for it), its bar window's
    /// foot and its screen.
    private struct BarSpot { let item: CGRect, foot: CGFloat, screen: CGRect }

    private func placeCards() {
        guard let cardsPanel else { return }
        let frame = cardsFrame(cardsPanel.frame.size)
        if frame != cardsPanel.frame { cardsPanel.setFrame(frame, display: true) }
    }

    /// The bell item a bar shows, the main display's first; nil when none does (taken off the bar, gone for room, or
    /// cropped out of an island's window: BarDropPlacement.shown, the drops' rule).
    private func barItem() -> BarSpot? {
        let shown = Self.barItems.compactMap { box -> (spot: BarSpot, screen: NSScreen)? in
            guard let view = box.view, let window = view.window, window.isVisible, let screen = window.screen, let item = view.screenFrame,
                  let bar = Self.bar(on: screen), BarDropPlacement.shown([(item, window.frame)], on: bar) != nil else { return nil }
            return (BarSpot(item: item, foot: window.frame.minY, screen: screen.frame), screen)
        }
        return (shown.first { $0.screen == NSScreen.screens.first } ?? shown.first)?.spot
    }

    /// The dock's bell on screen; nil while the dock is out of sight.
    private func dockBell() -> CGRect? {
        Self.dockBells.lazy.compactMap { box -> CGRect? in
            guard let view = box.view, view.window?.isVisible == true else { return nil }
            return view.screenFrame
        }.first
    }

    /// The main display's bar, its right end: where the cards drop while no bell item is drawn.
    private func barRight() -> BarSpot? {
        guard let screen = NSScreen.screens.first, let bar = Self.bar(on: screen) else { return nil }
        return BarSpot(item: CGRect(x: bar.maxX - NotificationPlacement.margin, y: bar.minY, width: 0, height: bar.height), foot: bar.minY, screen: screen.frame)
    }

    /// `screen`'s top bar strip, while it has one.
    private static func bar(on screen: NSScreen) -> CGRect? {
        Screens.bars[screen.localizedName].map { TopBarGeometry.frame(screen: screen.frame, strip: $0) }
    }

    func toggleDrawer() {
        if inBar {
            // The list hangs under the bell item as its popover, as a click on it does.
            guard let item = barItem()?.item else { return say("To open this list, put Notifications in the top bar first: Pilot › Menu bar") }
            return BarPanel.shared.toggle([.notifications], under: item, AnyView(NotificationBarDrawer(model: model)))
        }
        if inDock {
            // It rises over the dock's bell as a dock app's window list does (BarPanelPlacement.rises).
            guard let bell = dockBell() else { return say("Pilot's dock is hidden, so its bell can't open the list") }
            return BarPanel.shared.toggle([.notifications], under: bell, AnyView(NotificationBarDrawer(model: model)))
        }
        if drawerPanel != nil { return closeDrawer() }
        let panel = makeDrawer()
        panel.escape = { [weak self] in self?.closeDrawer() }
        drawerPanel = panel
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeDrawer() }
        }
    }

    /// The drawer moves and resizes as a widget does (Q42, Sven 2026-11-10): dragged by its header, pulled at its edges.
    /// It opens beside the bell wherever that is, at the size it last had (Q55), and rests at the bell's layer.
    private func makeDrawer() -> KeyPanel {
        let panel = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = MaterialBackdrop(content: NSHostingView(rootView: NotificationDrawer(model: model).styled(.barPopovers).pilotTheme()))
        panel.appearance = Look.shared.appearance(for: .barPopovers)
        panel.ignoresMouseEvents = false   // its clear pixels take the mouse too, as the bar's (TopBarWindows.make)
        rest(panel)
        panel.resizesFromFace(withoutMargins: true)
        panel.minSize = NotificationBellPlaces.drawerMin
        panel.setFrame(drawerFrame(), display: false)
        panel.orderFrontRegardless()
        panel.makeKey()
        return panel
    }

    /// Beside the bell, on its display: at `size` while open, else at the size it last closed at. No autosave name: one
    /// restores its saved frame over this place, which kept 2182's drawer bottom right (Q55).
    private func drawerFrame(size: CGSize? = nil) -> CGRect {
        let bell = bellPanel?.frame ?? bellFrame()
        let visible = (NSScreen.screens.first { $0.frame.contains(CGPoint(x: bell.midX, y: bell.midY)) } ?? bellScreen())?.visibleFrame ?? notificationScreen()
        return size.map { NotificationPlacement.drawer(nextTo: bell, in: visible, size: $0) } ?? bellPlaces.drawer(nextTo: bell, in: visible)
    }

    func openApp(named name: String) {
        guard let bundle = AppsModule.bundles(named: [name])[name] else { return }
        RunCaller.with("notification") { _ = AppsModule.open(bundle: bundle) }
    }

    private func replace() {
        if let bellPanel {
            bellPanel.setFrame(bellFrame(), display: true)
            model.bellSide = bellPanel.frame.width
        }
        placeCards()
        if let drawerPanel { drawerPanel.setFrame(drawerFrame(size: drawerPanel.frame.size), display: true) }
    }

    private func closeDrawer() {
        if let drawerPanel { bellPlaces.keepDrawerSize(drawerPanel.frame.size) }
        outsideClicks.map(NSEvent.removeMonitor)
        outsideClicks = nil
        close(&drawerPanel)
    }

    /// The top bar's list, while it is the bar popover showing.
    private func closeBarList() {
        if BarPanel.shared.shown == [.notifications] { BarPanel.shared.close() }
    }

    /// A panel closing under the pointer sends no exit, so the countdowns go on without one.
    private func closeCards() {
        close(&cardsPanel)
        guard cardsHover != nil else { return }
        cardsHover = nil
        PilotNotifications.shared.hoverPopups(false)
    }

    private func close(_ panel: inout KeyPanel?) {
        panel?.contentView = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

/// A tracking area's owner: the pointer coming over the cards and leaving them.
private final class PopupHover: NSResponder {
    let changed: @MainActor (Bool) -> Void
    init(_ changed: @escaping @MainActor (Bool) -> Void) { self.changed = changed; super.init() }
    required init?(coder: NSCoder) { nil }
    override func mouseEntered(with event: NSEvent) { changed(true) }
    override func mouseExited(with event: NSEvent) { changed(false) }
}

/// The bell, with a count of what arrived since the drawer last opened. A click opens the drawer, a drag takes it anywhere,
/// a right-drag pulls it bigger or smaller from the corner nearest the press, as Hyper+right-drag pulls a widget (Q42, Q55).
struct NotificationBell: View {
    @Environment(\.style) private var style
    let model: NotificationCardsModel
    let dropped: (CGRect) -> Void

    var body: some View {
        let side = model.bellSide
        KitPopover(width: side, inset: side / 4, arrow: false) {
            Image(systemName: "bell.fill").font(.system(size: side * 0.35)).foregroundStyle(style.color(\.text2)).frame(width: side / 2, height: side / 2)
        }
        .extensionGlass()
        .overlay(alignment: .topTrailing) { NotificationBadge(unread: model.unread, side: side) }
        .overlay { BellHandle(model: model, dropped: dropped) }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(model.unread > 0 ? "Notifications, \(model.unread) new" : "Notifications")
        .accessibilityAction { PilotNotifications.shared.toggleDrawer() }
        .allowsWindowActivationEvents(true)
    }
}

/// The count of what arrived since the list last opened, inside its bell's square: the panel is exactly the bell, so the
/// badge drawn 3 pt past its top right corner was cut by the window's edge (Sven on build 2687, "11" clipped).
struct NotificationBadge: View {
    @Environment(\.style) private var style
    let unread: Int
    let side: CGFloat

    var body: some View {
        if unread > 0 {
            Text(unread > 99 ? "99+" : "\(unread)").font(.system(size: max(9, side * 0.22), weight: .bold)).foregroundStyle(style.color(\.onAccent))
                .padding(.horizontal, 4).padding(.vertical, 1).background(style.color(\.accent), in: Capsule())
                .fixedSize().padding(max(2, side * 0.06))
        }
    }
}

/// The bell's mouse: a press that comes up within a click's slop is a click; past it, a left press moves the panel and a
/// right press pulls its side, the opposite corner staying put. The panel never takes key, so the app in front keeps typing.
private struct BellHandle: NSViewRepresentable {
    let model: NotificationCardsModel
    let dropped: (CGRect) -> Void

    final class Handle: NSView {
        var model: NotificationCardsModel?
        var dropped: ((CGRect) -> Void)?
        private var press: (start: CGPoint, frame: CGRect, right: Bool, moved: Bool)?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { begin(right: false) }
        override func rightMouseDown(with event: NSEvent) { begin(right: true) }
        override func mouseDragged(with event: NSEvent) { follow() }
        override func rightMouseDragged(with event: NSEvent) { follow() }
        override func mouseUp(with event: NSEvent) { end() }
        override func rightMouseUp(with event: NSEvent) { end() }

        private func begin(right: Bool) {
            guard let window else { return }
            press = (NSEvent.mouseLocation, window.frame, right, false)
        }

        private func follow() {
            guard var held = press, let window else { return }
            let now = NSEvent.mouseLocation, dx = now.x - held.start.x, dy = now.y - held.start.y
            guard held.moved || hypot(dx, dy) > MouseDragTap.clickSlop else { return }
            held.moved = true
            press = held
            let from = held.frame
            guard held.right else { return window.setFrameOrigin(CGPoint(x: from.minX + dx, y: from.minY + dy)) }
            // The corner nearest the press follows the pointer; the side grows by the larger pull.
            let left = held.start.x < from.midX, bottom = held.start.y < from.midY
            let grow = max(left ? -dx : dx, bottom ? -dy : dy)
            let side = min(max(from.width + grow, NotificationPlacement.bellSides.lowerBound), NotificationPlacement.bellSides.upperBound)
            let frame = CGRect(x: left ? from.maxX - side : from.minX, y: bottom ? from.maxY - side : from.minY, width: side, height: side)
            window.setFrame(frame, display: true)
            model?.bellSide = side
        }

        private func end() {
            guard let held = press, let window else { return }
            press = nil
            if held.moved { dropped?(window.frame) } else if !held.right { PilotNotifications.shared.toggleDrawer() }
        }
    }

    func makeNSView(context: Context) -> Handle {
        let view = Handle()
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: Handle, context: Context) {
        view.model = model
        view.dropped = dropped
    }
}

/// The drawer: what arrived since the setting went on, newest first, kept across a relaunch on the Mac only.
struct NotificationDrawer: View {
    @Environment(\.style) private var style
    let model: NotificationCardsModel
    /// Hung under the top bar's bell item as its popover: its arrow, and no header to drag it by.
    var inBar = false

    var body: some View {
        // The panel's size, which Sven sets by pulling its edges; the list takes the height the header leaves.
        GeometryReader { space in face(width: space.size.width).frame(height: space.size.height, alignment: .top) }
    }

    private func face(width: CGFloat) -> some View {
        KitPopover(width: width, inset: 0, arrow: inBar) {
            HStack {
                Text("Notifications").styleText(\.strong).foregroundStyle(style.color(\.text))
                // The header drags the panel: a hosting view never lets a press move its window by its background.
                if inBar { Spacer() } else { WindowDragArea().frame(maxWidth: .infinity).frame(height: 24) }
                if !model.drawer.isEmpty {
                    Button("Clear all") { PilotNotifications.shared.clearDrawer() }.buttonStyle(.pilotSoft)
                }
            }
            .padding(12)
            .background { if !inBar { WindowDragArea() } }
            EdgeRule()
            if model.drawer.isEmpty {
                EmptyState(title: "No notifications yet", line: "New notifications from macOS show up here. They stay on this Mac.").padding(12)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(model.drawer) { row(for: $0) }
                    }
                }
                .fadesAtEdges(.top)
                .frame(maxHeight: .infinity)
            }
        }
        .extensionGlass()
        .allowsWindowActivationEvents(true)
    }

    private func row(for entry: NotificationEntry) -> some View {
        NotificationFace(entry: entry, icon: 26, time: true)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .onTapGesture { PilotNotifications.shared.press(.open, id: entry.id) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { PilotNotifications.shared.press(.open, id: entry.id) }
            .overlay(alignment: .topTrailing) {
                IconButton(symbol: "xmark", label: "Remove", size: 18, glyph: 9) { PilotNotifications.shared.removeFromDrawer(entry.id) }
                    .padding(4)
            }
    }
}

/// The top bar's list: the drawer as the bell item's popover, at the drawer's first size; opening it reads what arrived.
struct NotificationBarDrawer: View {
    let model: NotificationCardsModel

    var body: some View {
        NotificationDrawer(model: model, inBar: true)
            .frame(width: NotificationPlacement.drawerWidth, height: NotificationBellPlaces.drawerFirst.height)
            .onAppear { PilotNotifications.shared.markRead() }
    }
}

/// The cards, newest nearest the corner when floating and nearest the bar under the top bar (the model holds the feed's
/// order, newest first), each on glass while the bar's dropdowns are (Look.extensionGlass), else KitPopover's panel.
struct NotificationCardStack: View {
    let model: NotificationCardsModel
    var settings = NotificationSettings.shared

    var body: some View {
        VStack(alignment: .trailing, spacing: NotificationPlacement.gap) {
            ForEach(settings.placement == .topBar ? model.cards : model.cards.reversed()) { NotificationCard(entry: $0) }
        }
        .allowsWindowActivationEvents(true)
    }
}

/// One notification's card: the app's icon and name, then its lines. A click opens it; its close and buttons always show,
/// since hover reports nothing in a window of an app that isn't active, as Pilot never is.
struct NotificationCard: View {
    let entry: NotificationEntry

    var body: some View {
        KitPopover(width: NotificationPlacement.cardWidth, inset: 12, arrow: false) {
            NotificationFace(entry: entry, icon: 34)
                .contentShape(.rect)
                .onTapGesture { PilotNotifications.shared.press(.open, id: entry.id) }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { PilotNotifications.shared.press(.open, id: entry.id) }
            if !entry.actions.isEmpty {
                HStack(spacing: 6) {
                    ForEach(entry.actions, id: \.self) { name in
                        Button(name) { PilotNotifications.shared.press(.button(name), id: entry.id) }
                            .buttonStyle(.pilot)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 8)
            }
        }
        .overlay(alignment: .topTrailing) {
            IconButton(symbol: "xmark", label: "Close", size: 20, glyph: 10) { PilotNotifications.shared.press(.close, id: entry.id) }
                .padding(4)
        }
        .extensionGlass()
        .accessibilityElement(children: .contain)
    }
}

/// A notification's lines beside its app's icon, on a card and in a drawer row; `time` adds when it arrived.
struct NotificationFace: View {
    @Environment(\.style) private var style
    let entry: NotificationEntry
    let icon: CGFloat
    var time = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AppIcon(name: entry.app ?? "", size: icon, glyph: "bell.fill")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if let app = entry.app { Text(app).styleText(\.caption).foregroundStyle(style.color(\.text3)).lineLimit(1) }
                    if time { Text(entry.arrived, style: .relative).styleText(\.caption).foregroundStyle(style.color(\.text3)).lineLimit(1) }
                }
                Text(entry.title).styleText(\.strong).foregroundStyle(style.color(\.text)).lineLimit(2)
                if !entry.subtitle.isEmpty {
                    Text(entry.subtitle).styleText(\.caption).foregroundStyle(style.color(\.text2)).lineLimit(1)
                }
                if !entry.body.isEmpty {
                    Text(entry.body).foregroundStyle(style.color(\.text2)).lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 14)
        }
    }
}
