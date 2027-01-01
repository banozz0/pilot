import AppKit
import PilotCore
import SwiftUI

/// The pill's measures: look A, the macOS Dock at its best (design round 2, Sven 2026-11-13, Q207, over B Tray and C
/// Islands; `~/pages/pilot-dock-round2.html`). The height's parts are DockSize's.
enum DockPill {
    static let radius: CGFloat = 22
    /// The room at the pill's two ends.
    static let ends: CGFloat = 10
    /// The gap between icons, as a share of an icon, so a shrinking row keeps its rhythm.
    static let gapRatio = 0.125
    /// The screen's width less this each side is the widest the pill may be.
    static let sideMargin: CGFloat = 16
    /// The hover's coordinate space, DockView's box, which never moves on screen as the icons grow.
    static let space = "dock"

    /// Attached's fillets into the screen's edge (attached round 2): as round as the corners allow, 16.
    static let flare = GrownEdgeShape.flare(radius: radius)

    /// The pill's outline: attached, grown out of the screen's bottom edge, its sides flaring into it through concave
    /// fillets (Sven on build 2479, W52 Q220; the top bar islands' shape too); floating, every corner round.
    static func shape(_ placement: DockPlacement) -> GrownEdgeShape {
        GrownEdgeShape(edge: placement == .attached ? .bottom : nil, radius: radius, flare: flare)
    }

    /// The room each flare takes beside the pill's ends.
    static func flareRun(_ placement: DockPlacement) -> CGFloat { placement == .attached ? flare : 0 }
}

/// The dock on screen: the pill at rest, and while the pointer is over its icons a taller, wider box, so magnified icons
/// have room above the pill. Only the rest pill counts toward the tiler's room (DockSize.room); the box grows back to the
/// pill as the pointer leaves, so between hovers nothing over the windows below takes their clicks.
struct DockView: View {
    /// The dock its screen shows, and the screen: BarWallpapers.main, or another's display UUID (DockWindow.mirror). The main
    /// one's holds the readers and the visualizer, and the notification cards rise from its bell.
    let place: DockPlace
    let screen: String
    let tiler: TilerService
    let observers: EngineObservers
    let sources: BarSources
    let store: BarItemsStore
    var extensionBar: ExtensionBar = .shared
    var calendar: DockCalendar = .shared
    /// The drag of this window's pill.
    let drag: DockDrag
    /// Told the box's size as it changes, so its window fits it.
    var fit: (CGSize) -> Void = { _ in }
    /// The readers the widgets hold while they show.
    @State private var held: Set<BarKind> = []
    @State private var hovering = false
    @State private var rest: CGSize = .zero
    /// The box's size as last told to the window, told again when the placement moves it.
    @State private var box: CGSize = .zero

    private var dock: DockController { place.dock }
    private var main: Bool { screen == BarWallpapers.main }

    var body: some View {
        let settings = place.settings
        let size = settings.size, widgets = settings.widgets, options = settings.options, magnify = settings.magnify
        // The readers of every dock a screen can show, held together, so a switch starts none.
        let ready = main ? dock.stored.widgetsByWorkspace(picked: Array(dock.picks.values)) : []
        let reader = DockWidgetSources(sources: sources, extensionBar: extensionBar, calendar: calendar, options: options)
        let reach = size.reach(magnify)
        let byApp = Dictionary(grouping: tiler.windows, by: \.bundleId)
        let apps = DockController.apps(settings, pins: settings.pinned(dock.dockPins), running: dock.running, byApp: byApp, front: observers.focusedApp?.bundleIdentifier)
        // And the readers the apps' own widgets read (spec dock-widgets): Calendar followed, the weather extension
        // asked, only while an app with one shows on some screen's dock.
        let inApps = main ? dock.widgetKindsShown : []
        let kinds = DockWidgetSources.kinds(ready, stats: options.stats)
        let asked = DockWidgetSources.extensions(ready).union(inApps.contains(.weather) ? ["weather"] : [])
        // Each widget is a view of its own, so a reading's tick redraws its widget, not the pill.
        let left = settings.widgets(on: .left), right = settings.widgets(on: .right)
        // The notifications' bell at the right end while they show in the dock: it reads its own count, so a new one
        // redraws the bell, not the pill.
        let bell = NotificationSettings.shared.inDock
        DockStrip(size: size, apps: apps, hasWidgets: !right.isEmpty || bell, maxWidth: DockWindow.widest(on: NSScreen.dock(screen)),
                  windows: { app in app.bundleID.flatMap { byApp[$0] } ?? [] }, tiler: tiler, dock: place, style: settings.style, magnify: magnify,
                  origin: hovering ? CGFloat(reach.width) / 2 : 0, onHover: { hovering = $0 },
                  placement: settings.placement, tint: settings.tint, drag: drag,
                  leftWidgets: left.isEmpty ? nil : AnyView(ForEach(left, id: \.self) { slot in widget(slot, reader) }),
                  wallpaper: BarWallpapers.shared.docks[screen], appWidgets: settings.appWidgets) {
            ForEach(right, id: \.self) { slot in widget(slot, reader) }
            if bell { DockNotificationBell(model: .shared, icon: CGFloat(size.icon), tells: main) }
        }
            .environment(\.inTopBar, true)
            .environment(\.takesKeyboard, false)
            // The bar's Item colours, so a widget's warning and alert read as they do in the bar (amber, red), not
            // in the accent (the red Sven saw on a theme whose accent is red; 2026-11-13).
            .environment(\.barItemColours, store.itemColours)
            .onGeometryChange(for: CGSize.self) { $0.size } action: {
                if !hovering {
                    rest = $0
                    if main { dock.visualizer.pillWidth = $0.width }
                }
            }
            .frame(width: hovering ? rest.width + CGFloat(reach.width) : nil,
                   height: hovering ? rest.height + CGFloat(reach.height) : nil, alignment: .bottom)
            .coordinateSpace(.named(DockPill.space))
            .onGeometryChange(for: CGSize.self) { $0.size } action: {
                box = $0
                fit($0)
            }
            .onChange(of: settings.placement) { fit(box) }
            .task(id: ahead) { await ahead?.draw() }
            .styled(.topBar)
            .pilotTheme()
            .onAppear { hold(kinds, asked, ready, inApps) }
            .onChange(of: Set(ready)) { hold(kinds, asked, ready, inApps) }
            .onChange(of: inApps) { hold(kinds, asked, ready, inApps) }
            .onChange(of: widgets) { drag.frames = drag.frames.filter { widgets.contains($0.key) } }
            .onChange(of: options) { hold(kinds, asked, ready, inApps) }
            // The wallpaper along the screen's foot, as high as the pill's room, for a Glass or Clear pill to tone.
            .onChange(of: toneRoom, initial: true) { BarWallpapers.shared.followDock(toneRoom, on: screen) }
            .onDisappear {
                BarWallpapers.shared.followDock(nil, on: screen)
                guard main else { return }
                sources.readings.hold([], replacing: &held)
                extensionBar.hold([], for: Self.holder)
                calendar.stop()
                DockExtras.shared.follow([], options: options)
            }
    }

    static let holder = "dock"

    /// The icons a workspace switch can bring, drawn before it (DockIconsAhead).
    private var ahead: DockIconsAhead? {
        guard main else { return nil }
        let settings = dock.stored
        let ends = DockTinter.ends(Look.shared.theme)
        return DockIconsAhead(pins: settings.pinsByWorkspace(dock.dockPins), tint: settings.tint,
                              points: DockTinter.points(settings.size, settings.magnify), tile: ends.tile, glyph: ends.glyph)
    }

    /// The height of wallpaper a Glass or Clear pill tones (DockStrip.wallpaper), nil for a solid one.
    private var toneRoom: Double? {
        dock.stored.style == .solid ? nil : Double(dock.stored.room)
    }

    private func widget(_ slot: DockSlot, _ reader: DockWidgetSources) -> some View {
        DockWidgetView(slot: slot, reader: reader, store: store, dock: place).modifier(DockDragged(slot: slot, drag: drag))
    }

    /// The widgets' readers held, their extensions asked for the dock even where no bar places them, and Calendar read
    /// (never asked) while a Calendar widget shows.
    private func hold(_ kinds: Set<BarKind>, _ asked: Set<String>, _ widgets: [DockSlot], _ inApps: Set<DockAppWidgetKind>) {
        guard main else { return }
        sources.readings.hold(kinds, replacing: &held)
        extensionBar.hold(asked, for: Self.holder)
        follow(widgets, inApps)
        DockExtras.shared.follow(widgets, options: dock.stored.options)
    }

    private func follow(_ widgets: [DockSlot], _ inApps: Set<DockAppWidgetKind>) {
        if widgets.contains(.widget(.nextEvent)) || widgets.contains(.widget(.timeline)) || inApps.contains(.calendar) {
            calendar.follow(now: sources.readings.now)
        } else {
            calendar.stop()
        }
    }
}

/// The icons of the docks a workspace switch can bring (DockSettings.pinsByWorkspace), read and tinted into the dock's own
/// caches one at a time, so the switch itself draws none (DockTinter). Again when they, the theme or the size
/// change; nothing while no workspace has a dock.
struct DockIconsAhead: Equatable {
    let pins: [DockPin]
    let tint: DockIconTint
    let points: CGFloat
    /// The theme's pair (DockTinter.ends), which the tint follows.
    let tile: UInt32, glyph: UInt32
    /// Under DockIcons' 64, so drawing ahead never pushes out what shows.
    static let most = 48

    @MainActor func draw() async {
        for app in DockApps.list(pins: Array(pins.prefix(Self.most)), running: [], windows: [:], front: nil) {
            guard !Task.isCancelled else { return }
            _ = DockAppIcon.image(app, tint: tint, points: points)
            try? await Task.sleep(for: .milliseconds(30))
        }
    }
}

/// One icon, where it is told to the drag and moved by it while one is dragged (spec drag-reorder): only this reads
/// the drag's distance, so a move redraws the dragged icon, not the pill. The offset comes before the report, which
/// then keeps the icon's place.
struct DockIconDragged: ViewModifier {
    @Environment(\.dockHollow) private var hollow
    let drag: DockDrag?
    let index: Int
    let slot: CGFloat
    let id: String

    func body(content: Content) -> some View {
        content
            .opacity(hollow == id ? 0.3 : 1)
            .offset(x: drag?.offset(app: index, slot: slot) ?? 0)
            .zIndex(drag?.lifts(app: index) == true ? 1 : 0)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(DockPill.space)) } action: { drag?.icons[id] = $0 }
    }
}

/// One widget, as DockIconDragged for an icon.
struct DockDragged: ViewModifier {
    @Environment(\.dockHollow) private var hollow
    let slot: DockSlot
    let drag: DockDrag

    func body(content: Content) -> some View {
        content
            .opacity(hollow == slot.name ? 0.3 : 1)
            .offset(x: drag.offset(widget: slot))
            .zIndex(drag.piece == .widget(slot) ? 1 : 0)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(DockPill.space)) } action: { drag.frames[slot] = $0 }
    }
}

/// The pill: the pins and running apps fitted to `maxWidth` (smaller down to 32 pt, then a scrolling row; never cut),
/// the Dock's hairline, then the widgets, on the top bar's Solid, Glass or Clear (round 4). Magnifies on hover at
/// `magnify`, unless the row scrolls or it is off.
struct DockStrip<Widgets: View>: View {
    @Environment(\.ink) private var ink
    @Environment(\.style) private var tokens
    let size: DockSize
    let apps: [DockApp]
    let hasWidgets: Bool
    /// The widest the pill may be: its screen's width less its margins.
    let maxWidth: CGFloat
    var windows: (DockApp) -> [AeroWindow] = { _ in [] }
    var tiler: TilerService?
    var dock: DockPlace?
    var style: TopBarBackground = .glass
    var magnify: DockMagnification = .medium
    /// What stands behind the pill; nil is the live ground (DockBacking). A render passes a stand-in on Glass, as glass
    /// draws nothing offscreen.
    var backing: ((AnyView) -> AnyView)?
    /// Where the rest pill starts in DockView's box: the hover is measured from there, so the bell stays put as icons grow.
    var origin: CGFloat = 0
    var onHover: (Bool) -> Void = { _ in }
    /// Rice round (Sven 2026-11-13, Q220 A, Q222): on the screen's bottom edge, its bottom corners square on it, or
    /// floating with every corner round; the icons in their own colours or the theme's.
    var placement: DockPlacement = .floating
    var tint: DockIconTint = .off
    /// The widgets set on the left of the apps (Sven, 2026-11-13), behind their own hairline; nil with none there.
    var leftWidgets: AnyView? = nil
    /// Drag to rearrange (spec drag-reorder): the gap it opens, and magnification paused while it lasts; nil draws none.
    var drag: DockDrag? = nil
    /// The widgets in the place of icons, by bundle id (DockSettings.appWidgets, spec dock-widgets).
    var appWidgets: [String: DockAppWidget] = [:]
    @ViewBuilder let widgets: () -> Widgets
    /// The wallpaper along the foot of the screen, which a Glass or Clear pill tones and inks itself for, as the top bar
    /// does (TopBarColour.ink; Liquid Glass round 3); nil leaves it as before. A render passes its own.
    var wallpaper: WallpaperStrip.Grid?
    @State private var hover: DockHover
    @State private var widgetsWidth: CGFloat = 0
    @State private var leftWidth: CGFloat = 0
    @State private var leaving: Task<Void, Never>?
    /// The pointer left while a drag held it: the box shrinks once the drag ends.
    @State private var leftWhileDragging = false

    init(size: DockSize, apps: [DockApp], hasWidgets: Bool, maxWidth: CGFloat, windows: @escaping (DockApp) -> [AeroWindow] = { _ in [] },
         tiler: TilerService? = nil, dock: DockPlace? = nil, style: TopBarBackground = .glass, magnify: DockMagnification = .medium,
         backing: ((AnyView) -> AnyView)? = nil, origin: CGFloat = 0, onHover: @escaping (Bool) -> Void = { _ in },
         hoverApp: Int? = nil, placement: DockPlacement = .floating, tint: DockIconTint = .off, drag: DockDrag? = nil, leftWidgets: AnyView? = nil,
         wallpaper: WallpaperStrip.Grid? = BarWallpapers.shared.docks[BarWallpapers.main], appWidgets: [String: DockAppWidget] = [:],
         @ViewBuilder widgets: @escaping () -> Widgets) {
        self.size = size; self.apps = apps; self.hasWidgets = hasWidgets; self.maxWidth = maxWidth; self.windows = windows
        self.tiler = tiler; self.dock = dock; self.style = style; self.magnify = magnify; self.backing = backing; self.origin = origin
        self.onHover = onHover; self.placement = placement; self.tint = tint; self.drag = drag; self.leftWidgets = leftWidgets; self.widgets = widgets
        self.wallpaper = wallpaper
        self.appWidgets = appWidgets
        let icon = CGFloat(size.icon), gap = (icon * DockPill.gapRatio).rounded()
        _hover = State(initialValue: DockHover(x: hoverApp.map { CGFloat($0) * (icon + gap) + icon / 2 }))
    }

    /// The hairline and the room either side of it.
    private static var hairline: CGFloat { 25 }

    /// The widget in each app's place, in the apps' order; nil for its icon (a divider has none).
    private var inPlace: [DockAppWidget?] { apps.map { app in app.divider ? nil : app.bundleID.flatMap { appWidgets[$0] }.flatMap { $0.size == .none ? nil : $0 } } }

    /// The icon places each app takes (DockRow).
    private var places: [Int] { DockRow.places(inPlace) }

    /// The widest the widgets may be: what the icons leave at their smallest, and never under 40 % of the pill, so many
    /// widgets shrink the icons first, then scroll (Sven, 2026-11-13: never cut, the apps' rule).
    private var widgetsRoom: CGFloat {
        let n = CGFloat(places.reduce(0, +)), small = CGFloat(DockFit.smallest), gap = (small * DockPill.gapRatio).rounded()
        let icons = n > 0 ? n * small + (n - 1) * gap : 0
        let sides = CGFloat((hasWidgets ? 1 : 0) + (leftWidgets == nil ? 0 : 1))
        return max(maxWidth * 0.4, maxWidth - 2 * DockPill.ends - 2 * DockPill.flareRun(placement) - sides * (DockPill.ends + 2 + Self.hairline) - icons)
    }

    /// Each side's room: its own width while both fit the widgets' room, else that room shared by their widths, so the
    /// rule holds on each side: shrink, then scroll, never cut.
    private func room(_ width: CGFloat) -> CGFloat {
        let total = (hasWidgets ? widgetsWidth : 0) + (leftWidgets == nil ? 0 : leftWidth)
        return total <= widgetsRoom || total == 0 ? width : widgetsRoom * width / total
    }

    /// The left side's run before the icons: its end, its widgets as shown, and its hairline.
    private var leftRun: CGFloat { leftWidgets == nil ? 0 : DockPill.ends + 2 + min(leftWidth, room(leftWidth)) + Self.hairline }

    /// What the pill spends besides its icons: its ends, its flares, the hairlines and the widgets as they show.
    private var fixed: Double {
        Double(2 * DockPill.ends + 2 * DockPill.flareRun(placement) + leftRun
               + (hasWidgets ? Self.hairline + min(widgetsWidth, room(widgetsWidth)) + DockPill.ends + 2 : 0))
    }

    var body: some View {
        let fit = DockFit.fit(apps: places.reduce(0, +), icon: size.icon, gapRatio: DockPill.gapRatio, fixed: fixed, available: Double(maxWidth))
        // Bottom-aligned: magnified icons grow upward, and the hairline and widgets stay on the rest icons' line.
        let iconLine = CGFloat(DockSize.bottom + DockSize.lane + DockSize.laneGap)
        // A widget dragged across the apps carries them and their hairlines along (DockDrag.offset(widget:)); its own
        // row is drawn over the rest.
        let shift = drag?.offset(widget: nil) ?? 0, raised = drag?.widgetSide
        let rule = Rectangle().fill(ink.text.opacity(0.22)).frame(width: 1, height: size.icon * 0.62).frame(height: size.icon).padding(.bottom, iconLine)
            .offset(x: shift)
        let row = HStack(alignment: .bottom, spacing: 0) {
            if let leftWidgets {
                widgetRow(leftWidgets, width: $leftWidth)
                    .frame(height: size.icon)
                    .padding(.leading, DockPill.ends + 2)
                    .padding(.trailing, 12)
                    .padding(.bottom, iconLine)
                    .zIndex(raised == .left ? 1 : 0)
                rule.padding(.trailing, 12)
            }
            icons(fit).padding(.horizontal, DockPill.ends).offset(x: shift).zIndex(drag?.dragging == true && raised == nil ? 1 : 0)
            if hasWidgets {
                rule.padding(.trailing, 12)
                widgetRow(AnyView(widgets()), width: $widgetsWidth)
                    .frame(height: size.icon)
                    .padding(.leading, 12)
                    .padding(.bottom, iconLine)
                    .padding(.trailing, DockPill.ends + 2)
                    .zIndex(raised == .right ? 1 : 0)
            }
        }
        .frame(height: size.pill, alignment: .bottom)
        // Attached: room either side for the fillets that flare into the screen's edge, inside the ground.
        .padding(.horizontal, DockPill.flareRun(placement))
        // The widgets' measures follow the icons' size (Sven on build 2479: at Small they stayed Medium's).
        .environment(\.dockScale, DockScale.of(size))
        let shape = DockPill.shape(placement)
        let shown = style.shown(transparency: Look.shared.transparency)
        // On the bright stretches of a light wallpaper the widgets' labels and values washed out over clear glass, and on
        // a dark one the glass lifted the desktop into a grey plate (Sven on build 2550): the pill tones the wallpaper
        // under it as the top bar does, and its words are inked for that ground.
        // Only the row is inked, as the bar's slots are: the pill's own ground keeps the theme's tokens.
        let (inked, toned) = TopBarColour.ink(.theme, style: tokens, background: shown, wallpaper: wallpaper, look: Look.shared)
        let words = row.environment(\.barGround, toned.map { ($0.tone.ground, inked.dark) }).inked(inked)
        Group {
            if let backing, shown == .glass { backing(AnyView(words)) } else { words.modifier(DockBacking(shape: shape, style: shown, toned: toned)) }
        }
        // Solid: a ring in the ink. Glass at Blur Off: the macOS Dock's edge, a light inner hairline lit brighter along the
        // top, as Pilot's Frost draws one (Sven on build 2470); Liquid Glass draws its own specular rim, which a painted
        // ring over it flattened (round 2, Sven on build 2527), so none there. Clear is nothing, as the top bar's.
        .overlay {
            switch shown {
            case .solid: shape.strokeBorder(ink.text.opacity(0.16), lineWidth: 1).edgeRingCut(shape.edge, width: 1)
            case .glass where Look.shared.glassBlur == .off:
                shape.strokeBorder(.white.opacity(0.18), lineWidth: 1).litEdge(shape, .white.opacity(0.38)).edgeRingCut(shape.edge, width: 1)
            case .glass, .clear: EmptyView()
            }
        }
        .fixedSize()
    }

    /// The widgets at their own width while it fits `widgetsRoom`, else in a row that scrolls, its far end faded. The
    /// width is measured on the row itself, never the scroll's frame, so the fit never feeds back on itself.
    @ViewBuilder
    private func widgetRow(_ content: AnyView, width: Binding<CGFloat>) -> some View {
        let row = HStack(spacing: DockFaceMetrics.widgetGap * DockScale.of(size)) { content }
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width.wrappedValue = $0 }
        let room = room(width.wrappedValue)
        if width.wrappedValue > room {
            ScrollView(.horizontal, showsIndicators: false) { row }
                .frame(width: room)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.94),
                                             .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
        } else {
            row
        }
    }

    /// The icons at the fitted size, on one baseline; past the smallest size a row that scrolls, its far end faded.
    @ViewBuilder
    private func icons(_ fit: DockFit) -> some View {
        let icon = CGFloat(fit.icon), gap = (icon * DockPill.gapRatio).rounded()
        let inPlace = inPlace, places = DockRow.places(inPlace)
        let row = DockIconRow(apps: apps, icon: icon, gap: gap, magnifies: !fit.scrolls, hover: hover, magnify: magnify, windows: windows,
                              tiler: tiler, dock: dock, tint: tint, tintPoints: DockTinter.points(size, magnify), drag: drag, widgets: inPlace)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(DockPill.space)) } action: { if drag?.dragging != true { drag?.row = $0 } }
        .onChange(of: places, initial: true) { if let drag, !drag.dragging { drag.places = places } }
        .onChange(of: apps, initial: true) {
            guard let drag, !drag.dragging else { return }
            drag.apps = apps
            let ids = Set(apps.map(\.dragID))
            drag.icons = drag.icons.filter { ids.contains($0.key) }
        }
        .onChange(of: fit, initial: true) {
            drag?.slot = icon + gap
            drag?.widgetGap = DockFaceMetrics.widgetGap * DockScale.of(size)
        }
        .onChange(of: drag?.dragging == true) { _, now in
            if !now, leftWhileDragging { hover(.ended) }
        }
        .padding(.top, DockSize.top)
        .padding(.bottom, DockSize.bottom)
        .contentShape(Rectangle())
        // Off: no hover at all, so the box never grows over the windows below.
        .onContinuousHover(coordinateSpace: .named(DockPill.space)) { phase in if magnify != .off { hover(phase) } }
        if fit.scrolls {
            ScrollView(.horizontal, showsIndicators: false) { row }
                .frame(width: max(0, maxWidth - CGFloat(fixed)))
                .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.95),
                                             .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
        } else {
            row
        }
    }

    /// The pointer over the row, from the rest row's first icon. Leaving waits a beat before the box shrinks, so the
    /// window's resize under the pointer never flickers the hover off and on.
    private func hover(_ phase: HoverPhase) {
        // A drag holds the box as it is: shrinking it under the pointer would move every piece the drag measured.
        leftWhileDragging = false
        if drag?.dragging == true {
            if case .ended = phase { leftWhileDragging = true }
            return
        }
        switch phase {
        case .active(let at):
            leaving?.cancel()
            leaving = nil
            if hover.x == nil { onHover(true) }
            hover.x = at.x - origin - DockPill.flareRun(placement) - leftRun - DockPill.ends
        case .ended:
            hover.x = nil
            leaving?.cancel()
            leaving = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                onHover(false)
            }
        }
    }
}

/// The icons on one baseline, magnified about the pointer: the one view that reads the hover, so a move along the dock
/// redraws the icons, never the pill, its widgets or its ground (Sven, 2026-11-29: the zoom stuttered; a move rebuilt all
/// of it, 6.1 ms of update and layout a move at Large, 2.0 with the icons alone).
struct DockIconRow: View {
    let apps: [DockApp]
    let icon: CGFloat
    let gap: CGFloat
    /// Off while the row scrolls.
    let magnifies: Bool
    let hover: DockHover
    let magnify: DockMagnification
    let windows: (DockApp) -> [AeroWindow]
    let tiler: TilerService?
    let dock: DockPlace?
    let tint: DockIconTint
    let tintPoints: CGFloat
    let drag: DockDrag?
    /// The widget in each app's place, in the apps' order; nil for its icon (spec dock-widgets).
    var widgets: [DockAppWidget?] = []
    /// Pilot's own icon: a click on it opens Settings, so the pointer on it or on the icon beside it says that may come.
    var pilot = Bundle.main.bundleIdentifier
    /// What a click does in place of opening the app; a test's.
    var opens: ((DockApp) -> Void)? = nil
    var mayOpenSettings: () -> Void = { SettingsProcess.shared.mayOpen("the pointer is by its dock icon") }

    var body: some View {
        // The places each app takes at rest: the bell is measured from their middles.
        let centres = DockRow.centres(places: DockRow.places(apps.indices.map { widgets.indices.contains($0) ? widgets[$0] : nil }),
                                      icon: Double(icon), gap: Double(gap))
        // Each icon known by its app, so a drop slides it to its new place (spec drag-reorder).
        HStack(alignment: .bottom, spacing: gap) {
            ForEach(Array(apps.enumerated()), id: \.element.dragID) { i, app in
                let scale = magnifies ? scale(at: centres[i]) : 1
                Group {
                    if app.divider { DockDividerView(app: app, icon: icon, scale: scale, dock: dock) }
                    else {
                        DockAppIcon(app: app, icon: icon, scale: scale, windows: windows(app), tiler: tiler, dock: dock, tint: tint,
                                    tintPoints: tintPoints, widget: widgets.indices.contains(i) ? widgets[i] : nil, gap: gap, opens: opens)
                    }
                }
                .modifier(DockIconDragged(drag: drag, index: i, slot: icon + gap, id: app.dragID))
                .onHover { if $0 { entered(i) } }
            }
        }
        .animation(.spring(duration: 0.25, bounce: 0), value: hover.x == nil)
    }

    /// The pointer came onto app `i`.
    func entered(_ i: Int) {
        if let pilot, let at = apps.firstIndex(where: { $0.bundleID == pilot }), abs(i - at) <= 1 { mayOpenSettings() }
    }

    /// The Dock's bell: up to `magnify` at the pointer, falling to none three icons either side. A widget of several places
    /// grows by their middle, so the row grows no wider than one of icons, which the box has room for (DockSize.reach).
    private func scale(at places: [Double]) -> CGFloat {
        guard let x = hover.x, drag?.dragging != true else { return 1 }
        let grown = places.map { place in
            let d = abs(x - CGFloat(place)) / (icon * CGFloat(DockSize.reachIcons))
            return d < 1 ? (cos(d * .pi) + 1) / 2 : 0
        }
        return 1 + CGFloat(magnify.scale - 1) * grown.reduce(0, +) / CGFloat(places.count)
    }
}

/// Where the pointer is along the dock's icons, from the rest row's first icon; nil while it is off them. A model of its
/// own, read only by DockIconRow, so a move invalidates nothing else.
@Observable @MainActor
final class DockHover {
    var x: CGFloat?
    init(x: CGFloat? = nil) { self.x = x }
}

/// The pill's ground, the top bar's three (TopBarBackground, as shown at Look's Transparency): Solid the theme's bar
/// ground; Glass Liquid Glass whether Themes › Glass is on or not, untinted as the macOS Dock's (TopBarColour.tintsGlass;
/// clear at Full and Light as the Dock's, TopBarColour.barBlur; Off the bar's tint alone); Clear nothing the eye sees, yet the gaps between
/// icons still take the click (TopBarColour.clearGround).
struct DockBacking: ViewModifier {
    @Environment(\.style) private var tokens
    let shape: GrownEdgeShape
    let style: TopBarBackground
    /// The wallpaper's tone under the pill (TopBarColour.tone), drawn inside its glass or over Clear; nil for none.
    var toned: TopBarColour.Toned? = nil
    var look: Look = .shared

    func body(content: Content) -> some View {
        switch style {
        case .solid: content.background(shape.fill(TopBarColour.themeGround(tokens)))
        case .clear: content.background(ground(.clear, rim: false))
        case .glass:
            if let glass = TopBarColour.barBlur(look).glass {
                content.background(ground(.glass, rim: true))
                    .glassEffect(glass.tint(TopBarColour.glassTint(.theme, style: tokens, look: look)), in: shape)
            } else {
                content.background {
                    shape.fill(Color(nsColor: TopBarColour.tint(.theme, style: tokens, look: look)))
                    ground(.glass, rim: false)
                }
            }
        }
    }

    /// The tone in the pill's outline: the strip along the screen's foot, top first, the pill centred on its screen
    /// (DockWindow.fit) and standing on the strip's foot or its margin over it.
    private func ground(_ background: TopBarBackground, rim: Bool) -> some View {
        TopBarColour.toneGround(toned, background: background, at: nil, height: toned.map { CGFloat($0.tone.height) * WallpaperStrip.cell },
                                rim: rim ? .init(shape: AnyShape(shape), edge: shape.edge) : nil)
            .clipShape(shape)
    }
}

/// One app: its icon on nothing (no tile behind any icon), or its widget in the icon's place, an accent dot under it while it runs, the front app's a wider
/// capsule. A click opens it, focuses its one window, lists its windows over it to pick one, or with every window
/// minimized brings back the one minimized last (DockPress).
struct DockAppIcon: View {
    @Environment(\.ink) private var ink
    let app: DockApp
    let icon: CGFloat
    var scale: CGFloat = 1
    /// Its own windows, from Pilot's tiler.
    var windows: [AeroWindow] = []
    var tiler: TilerService? = nil
    /// Its Keep in Dock and Remove from Dock edit this dock's own pins; nil in a render.
    var dock: DockPlace? = nil
    /// Theme: drawn in the theme's colours (DockTinter), again when the theme changes; at `tintPoints`, the most the
    /// magnification draws it, so a magnified icon stays sharp.
    var tint: DockIconTint = .off
    var tintPoints: CGFloat = 0
    /// The widget in the icon's place (spec dock-widgets), its places `gap` apart; nil for the icon.
    var widget: DockAppWidget? = nil
    var gap: CGFloat = 0
    /// What a click does in place of opening the app; a test's.
    var opens: ((DockApp) -> Void)? = nil
    @State private var anchor = ScreenAnchor.Box()

    private var image: NSImage { Self.image(app, tint: tint, points: max(icon, tintPoints)) }

    static func image(_ app: DockApp, tint: DockIconTint, points: CGFloat) -> NSImage {
        let own = DockIcons.icon(app)
        guard tint == .theme else { return own }
        return DockTinter.tinted(own, key: app.url?.path(percentEncoded: false) ?? app.name, ends: DockTinter.ends(Look.shared.theme), points: points)
    }

    var body: some View {
        PressButton { if let opens { opens(app) } else { open() } } label: { iconAndDot.contentShape(Rectangle()) }
        .background(ScreenAnchor(box: anchor, rightClick: { showMenu() }))
        .help(app.name)
        .accessibilityLabel(app.front ? "\(app.name), in front" : app.running ? "\(app.name), open" : app.name)
        .modifier(DockAppWidgetWords(app: app, widget: widget))
    }

    /// The icon, or the widget in its place, over its dot's lane.
    private var iconAndDot: some View {
        VStack(spacing: DockSize.laneGap) {
            if let widget {
                DockAppWidgetView(app: app, widget: widget, icon: icon * scale, gap: gap, image: image)
            } else {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: icon * scale, height: icon * scale)
            }
            // A fixed lane, drawn or not, so every icon stands on one baseline.
            Color.clear.frame(width: DockAppWidgetView.width(widget?.size ?? .none, icon: icon, gap: gap), height: DockSize.lane).overlay {
                if app.running {
                    // In the theme's colour (rice round, Sven 2026-11-13); the front app's the wider capsule.
                    Capsule().fill(ink.accent).frame(width: app.front ? 16 : 5, height: DockSize.lane)
                }
            }
        }
    }

    /// Read as it is pressed (DockPress): a window minimized since the dock's listing is left out, and with none open the one
    /// minimized last comes back onto its workspace.
    private func open() {
        guard app.running, let tiler else { return press(.of(windows, minimized: [])) }
        Task { press(.of(windows, minimized: await minimized(tiler))) }
    }

    private func press(_ press: DockPress) {
        switch press {
        case .list(let open):
            BarPanel.shared.toggle(dock: app.bundleID ?? app.name, under: anchor.view,
                                   AnyView(DockWindowList(app: app.name, windows: open) { id in focus(id) }))
        case .focus(let id): focus(id)
        case .unminimize(let id):
            BarPanel.shared.close()
            if let tiler { Task { await run(.unminimize(id: id), "dock.unminimize:\(id)", tiler) } }
        case .activate: activate()
        }
    }

    /// The app's windows the tiler holds minimized now, the one minimized last at the end.
    private func minimized(_ tiler: TilerService) async -> [AeroWindow] {
        ((try? await tiler.runner.windows(.minimized)) ?? []).filter { $0.pid == app.pid }
    }

    /// The right-click menu (Sven on build 2454): Open, its windows and Move to workspace, Show in Finder, Keep in Dock or
    /// Remove from Dock (Pilot's own pins), Quit; over the icon. The tiler is read here only, at the click, so no workspace
    /// change redraws the dock.
    private func showMenu() {
        guard let view = anchor.view else { return }
        BarPanel.shared.close()
        let sections = DockMenuItem.menu(app, windows: windows, workspaces: tiler?.workspacesWhileTiling ?? [], docks: dock?.settings.docks ?? [],
                                         shown: dock?.settings.shownName ?? DockSet.all, widget: widgetKind.map { _ in dock?.settings.widgetSize(app) ?? .none })
            .map { $0.map(row) }
        BarMenu.show(Array(sections.joined(separator: [BarMenu.Row.separator])), under: view)
    }

    private func row(_ item: DockMenuItem) -> BarMenu.Row {
        switch item {
        case .moveTo(let workspaces, let marked):
            .submenu(item.title, workspaces.map { workspace in
                .pick(DockMenuItem.workspaceTitle(workspace), checked: marked.contains(workspace)) { send(to: workspace) }
            })
        case .open: .pick(item.title) { activate() }
        case .window(let id, _, _): .pick(item.title) { focus(id) }
        // Finder on the app's folder, the app selected.
        case .showInFinder: .pick(item.title) { [app] in if let url = app.url { NSWorkspace.shared.revealShowing([url]) } }
        case .keepInDock: .pick(item.title) { [app, dock] in dock?.keep(app) }
        case .removeFromDock: .pick(item.title) { [app, dock] in dock?.unpin(app) }
        case .quit: .pick(item.title) { [app] in if let pid = app.pid { NSRunningApplication(processIdentifier: pid)?.terminate() } }
        case .addDivider: .pick(item.title) { [app, dock] in dock?.addDivider(after: app) }
        case .removeDivider: .pick(item.title) { [app, dock] in dock?.removeDivider(app.key) }
        case .docks: DockMenuItem.row(item, dock: dock)
        case .widget(let shown):
            .submenu(item.title, DockAppWidgetSize.allCases.map { size in
                .pick(size.title, checked: size == shown) { [app, dock, widgetKind] in
                    if let widgetKind { dock?.settings.setWidget(size, kind: widgetKind, for: app) }
                }
            })
        }
    }

    /// The widget this app can have in its icon's place: its saved one's, else by its bundle id or as the app playing now.
    private var widgetKind: DockAppWidgetKind? {
        widget?.kind ?? DockAppWidgetKind.of(app.bundleID, playing: NowPlaying.shared.track?.bundle)
    }

    /// Move to workspace's pick: the app's windows go there as `pilot dock workspace` sends them.
    private func send(to workspace: String) {
        guard let bundle = app.bundleID, let drops = DesktopLists.live?.drops else { return }
        Task {
            do { try await drops.send(bundle, to: workspace) } catch {
                docklog.error("dock move \(bundle, privacy: .public) to \(workspace, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// A window from the list or the menu: one minimized since the listing is restored, not focused (which is refused).
    private func focus(_ id: Int) {
        BarPanel.shared.close()
        guard let tiler else { return activate() }
        Task {
            let held = await minimized(tiler).contains { $0.id == id }
            await run(held ? .unminimize(id: id) : .focusWindow(id: id), held ? "dock.unminimize:\(id)" : "dock.focusWindow:\(id)", tiler)
        }
    }

    /// A tiler call; refused (the window gone or not yet moved by the tiler), the app is brought forward as Open does.
    private func run(_ command: AeroCommand, _ id: String, _ tiler: TilerService) async {
        await tiler.perform(id) { runner in
            do { try await runner.run(command) } catch let refused as any AeroCallRefusal { activate(); throw refused }
        }
    }

    /// Opens the app, or brings it forward when it runs: macOS activates an app it is asked to open.
    private func activate() {
        BarPanel.shared.close()
        if let bundle = app.bundleID, RunCaller.with("dock", { AppsModule.open(bundle: bundle) }) { return }
        guard let url = app.url else { return }
        NSWorkspace.shared.openShowing(app: url) { _, error in
            if let error { docklog.error("dock open \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)") }
        }
    }
}

/// A divider (DockDivider): a thin line in the theme's ink, the icon's height, centred in one icon's place over an empty
/// dot lane, so the row keeps one baseline and the drag and the hover's bell their even places. No click; its right-click
/// offers Remove divider.
struct DockDividerView: View {
    @Environment(\.ink) private var ink
    let app: DockApp
    let icon: CGFloat
    var scale: CGFloat = 1
    var dock: DockPlace? = nil
    @State private var anchor = ScreenAnchor.Box()

    var body: some View {
        VStack(spacing: DockSize.laneGap) {
            Rectangle().fill(ink.text.opacity(0.3)).frame(width: 1.5, height: icon * scale).frame(width: icon * scale)
            Color.clear.frame(width: icon, height: DockSize.lane)
        }
        .contentShape(Rectangle())
        .background(ScreenAnchor(box: anchor, rightClick: { showMenu() }))
        .accessibilityLabel("Divider")
    }

    private func showMenu() {
        guard let view = anchor.view else { return }
        BarPanel.shared.close()
        let rows = DockMenuItem.menu(app, windows: [], docks: dock?.settings.docks ?? [], shown: dock?.settings.shownName ?? DockSet.all).map { $0.map { item in
            item == .removeDivider ? .pick(item.title) { [app, dock] in dock?.removeDivider(app.key) } : DockMenuItem.row(item, dock: dock)
        } }
        BarMenu.show(Array(rows.joined(separator: [BarMenu.Row.separator])), under: view)
    }
}

extension DockMenuItem {
    /// The Docks submenu: each dock, the shown one ticked; a pick shows it. Any other item is the app's or the divider's.
    @MainActor
    static func row(_ item: DockMenuItem, dock: DockPlace?) -> BarMenu.Row {
        guard case .docks(let docks, let shown) = item else { return .pick(item.title) {} }
        return .submenu(item.title, docks.map { name in .pick(name, checked: name == shown) { [dock] in dock?.show(name) } })
    }
}

/// An app's windows over its icon (round 1, look A): its name and count, then one row per window with its workspace;
/// a pick focuses that window through the tiler.
/// The notifications' bell at the dock's right end while they show in the dock (Sven, 2026-11-17): the count of new ones
/// inside its square, as the floating bell's (NotificationBadge); a click opens the list over it, and each card rises over
/// it (NotificationPanels.cardsFrame).
struct DockNotificationBell: View {
    @Environment(\.ink) private var ink
    let model: NotificationCardsModel
    let icon: CGFloat
    /// Tells the panels where it is; a render tells nothing.
    var tells = true
    @State private var anchor = ScreenAnchor.Box()

    var body: some View {
        PressButton { PilotNotifications.shared.toggleDrawer() } label: {
            Image(systemName: "bell.fill").font(.system(size: icon * 0.42)).foregroundStyle(ink.text)
                .frame(width: icon, height: icon)
                .overlay(alignment: .topTrailing) { NotificationBadge(unread: model.unread, side: icon) }
                .contentShape(Rectangle())
        }
        .background(ScreenAnchor(box: anchor))
        .onAppear { if tells { NotificationPanels.register(dock: anchor) } }
        .onDisappear { NotificationPanels.unregister(dock: anchor) }
        .help("Notifications")
        .accessibilityLabel(model.unread > 0 ? "Notifications, \(model.unread) new" : "Notifications")
    }
}

struct DockWindowList: View {
    @Environment(\.ink) private var ink
    let app: String
    let windows: [AeroWindow]
    let pick: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(app.uppercased()) · \(windows.count) WINDOWS")
                .font(ink.mono(11)).foregroundStyle(ink.muted)
                .padding(.horizontal, 10).padding(.bottom, 4)
            ForEach(windows, id: \.id) { window in
                Button { pick(window.id) } label: {
                    HStack(spacing: 10) {
                        Text(window.title.isEmpty ? app : window.title).font(ink.ui(13)).foregroundStyle(ink.text).lineLimit(1)
                        Spacer(minLength: 12)
                        Text("WS \(window.workspace)").font(ink.mono(11)).foregroundStyle(ink.text2)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(ink.line2, lineWidth: 1))
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 10)
        .barPopover(width: 340)
    }
}

/// App icons by path, read once each; bounded, so a day of launching apps never grows it past `limit`.
@MainActor
enum DockIcons {
    private static let made: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        return cache
    }()

    static func icon(_ app: DockApp) -> NSImage {
        let path = app.url?.path(percentEncoded: false) ?? ""
        if let image = made.object(forKey: path as NSString) { return image }
        let image = path.isEmpty ? NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage() : NSWorkspace.shared.icon(forFile: path)
        made.setObject(image, forKey: path as NSString)
        return image
    }
}

extension DockWindow {
    /// The pill the window shows: the apps and widgets of the dock its screen shows, fitting the window to its size; each
    /// drags by itself.
    func draw(_ dock: DockController, observers: EngineObservers, sources: BarSources, on screen: String = BarWallpapers.main) {
        let place = dock.place(screen), drag = DockDrag()
        drag.dock = place
        self.drag = drag
        placement = { [weak dock] in dock?.stored.placement ?? .attached }
        if screen != BarWallpapers.main { self.screen = { NSScreen.display(screen) } }
        // The closure holds only these, never the Engine.
        make = { [weak self] in
            let host = NSHostingView(rootView: DockView(place: place, screen: screen, tiler: observers.tiler, observers: observers, sources: sources, store: .shared,
                                                        drag: drag, fit: { self?.fit($0) }))
            host.sizingOptions = []
            return host
        }
        makeMirror = { id in
            let window = DockWindow()
            window.draw(dock, observers: observers, sources: sources, on: id)
            return window
        }
    }
}

extension NSScreen {
    /// The screen of a display UUID, while it is there.
    static func display(_ id: String) -> NSScreen? { screens.first { $0.displayUUID == id } }
    /// The screen a dock is on: the main one, or a display's by UUID.
    @MainActor static func dock(_ key: String) -> NSScreen? { key == BarWallpapers.main ? screens.first : display(key) }
}
