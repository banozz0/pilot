import AppKit
import PilotCore
import SwiftUI

/// The Dock page's dock: the real one's own drawing (DockStrip) over this screen's wallpaper, and a drawn panel over it
/// that takes the presses, drags and VoiceOver. It is a picture that moves: nothing in it opens an app or reads anything.
final class DockStage: NSView {
    static let height: CGFloat = 180

    /// The presses over it; the page writes it.
    let over = DrawnPanel("Your dock")
    let drag = DockDrag()
    let desk = DrawnDesk(radius: 0)
    private let state: DockPageState
    private let shade = CAGradientLayer(), shadeView = Passive()
    private var host: DockStageHost?
    private var grid: (key: String, task: Task<Void, Never>)?
    /// The strip laid its pieces out anew.
    var measured: () -> Void = {}

    private final class Passive: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    init(state: DockPageState) {
        self.state = state
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        // A flipped view's first rows are its layer's top.
        layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        shade.colors = [NSColor.black.withAlphaComponent(0).cgColor, NSColor.black.withAlphaComponent(0.28).cgColor]
        shadeView.wantsLayer = true
        shadeView.layer?.addSublayer(shade)
        addSubview(desk)
        addSubview(shadeView)
        drag.measured = { [weak self] in self?.measured() }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not from a nib") }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        desk.frame = bounds
        shadeView.frame = CGRect(x: 0, y: bounds.height - 120, width: bounds.width, height: 120)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.frame = shadeView.bounds
        CATransaction.commit()
        over.frame = bounds
        if host == nil {
            let host = DockStageHost(rootView: AnyView(DockStageView(state: state, drag: drag)
                .environment(\.inTopBar, true).environment(\.takesKeyboard, false).environment(\.barItemColours, BarItemsStore.shared.itemColours)
                .styled(.topBar).pilotTheme().environment(state.engine)))
            host.sizingOptions = []
            addSubview(host, positioned: .below, relativeTo: over)
            self.host = host
        }
        host?.frame = bounds
        tone()
    }

    /// The wallpaper along the stage's foot, for the pill's tone on Glass and Clear.
    private func tone() {
        guard desk.still == nil, state.backing == nil, let screen = NSScreen.main, let url = WallpaperSwitch.current(on: screen) else { return }
        let size = bounds.size, shown = state.drawn.shown, strip = Double(shown.room)
        let key = "\(url.path)|\(size.width)|\(strip)"
        guard grid?.key != key else { return }
        grid?.task.cancel()
        grid = (key, Task { [weak self] in
            let grid = await Task.detached { WallpaperStrip.grid(url, screen: size, strip: strip, y: Double(size.height) - strip) }.value
            if !Task.isCancelled { self?.state.ground = grid }
        })
    }

    // MARK: A dock wider than the page

    private var row: NSScrollView? { host.flatMap(Self.scroll) }
    private static func scroll(in view: NSView) -> NSScrollView? {
        for view in view.subviews { if let found = view as? NSScrollView ?? scroll(in: view) { return found } }
        return nil
    }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY), let row { row.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }

    /// Brings `frame` (the stage's space) into the scrolling row's sight.
    func reveal(_ frame: CGRect) {
        guard let row, let page = row.documentView else { return }
        page.scrollToVisible(page.convert(frame, from: self).insetBy(dx: -12, dy: 0))
    }

    /// Every icon and widget as it stands now, in the stage's space.
    var ground: DockGround {
        let editing = state.editing, shown = editing.shown
        var ground = DockGround()
        ground.apps = state.apps.compactMap { app in drag.icons[app.dragID].map { (app.key, $0) } }
        ground.widgets = shown.widgets.compactMap { slot in drag.frames[slot].map { (slot, shown.side(slot), $0) } }
        ground.pill = pill
        return ground
    }
    var pill: CGRect {
        let settings = state.drawn.shown, height = settings.size.pill
        return CGRect(x: 0, y: bounds.height - DockStageView.margin(settings.placement) - height, width: bounds.width, height: height)
    }
}

private final class DockStageHost: NSHostingView<AnyView> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    /// The panel over it says each piece by name.
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }
}

/// The dock as it is set, or as a drag would leave it.
struct DockStageView: View {
    let state: DockPageState
    let drag: DockDrag

    static func margin(_ placement: DockPlacement) -> CGFloat { placement == .attached ? 0 : CGFloat(DockSize.margin(placement)) }

    var body: some View {
        GeometryReader { room in
            let settings = state.drawn.shown
            let left = settings.widgets(on: .left), right = settings.widgets(on: .right)
            DockStrip(size: settings.size, apps: state.apps, hasWidgets: !right.isEmpty, maxWidth: max(200, room.size.width - 2 * DockPill.sideMargin),
                      style: settings.style, magnify: .off, backing: state.backing, placement: settings.placement, tint: settings.tint, drag: drag,
                      leftWidgets: left.isEmpty ? nil : AnyView(ForEach(left, id: \.self, content: widget)), wallpaper: state.ground,
                      appWidgets: settings.appWidgets) {
                ForEach(right, id: \.self, content: widget)
            }
            .padding(.bottom, Self.margin(settings.placement))
            .frame(width: room.size.width, height: room.size.height, alignment: .bottom)
            .environment(\.dockHollow, hollow).environment(\.dockAppSaid, DockShownFaces.shared.shown.beside)
        }
        .coordinateSpace(.named(DockPill.space))
    }

    /// The piece carried, by what the strip knows it as.
    private var hollow: String? {
        switch state.hollow {
        case .app(let key)?: key
        case .widget(let slot)?: slot.name
        case nil: nil
        }
    }

    private func widget(_ slot: DockSlot) -> some View {
        DockWidgetBodyView(title: state.title(slot), symbol: slot.widget?.symbol ?? "puzzlepiece.extension", shown: state.face(slot))
            .modifier(DockDragged(slot: slot, drag: drag))
    }
}

extension EnvironmentValues {
    /// What the Dock page's drag carries, faint where it would land: an app's key or a widget's name; nil everywhere else.
    @Entry var dockHollow: String? = nil
}
