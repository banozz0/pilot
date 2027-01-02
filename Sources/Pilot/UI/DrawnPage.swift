import AppKit
import PilotCore
import SwiftUI

// The base of what is drawn by hand in the settings window (speed spec T30): a view of panels, each written again only once
// something it read changes; the tab bar as one; and a page of them, its own bar over its parts and its blocks.

/// Runs a piece of code and says once when something observable it read has changed; a later run takes its place.
@MainActor
final class DrawnReads {
    private var turn = 0
    func during<T>(_ make: () -> T, changed: @escaping @MainActor () -> Void) -> T {
        turn += 1
        let now = turn
        return withObservationTracking(make) { [weak self] in Task { @MainActor in if self?.turn == now { changed() } } }
    }
}

/// A view of drawn panels. One overrides `compose`, which writes them, and `place`, which stands them.
@MainActor
class DrawnView: NSView {
    let engine: Engine
    var style: StyleTokens { didSet { if style != oldValue { redoAll() } } }
    private(set) var width: CGFloat = 0
    /// Every panel, in the order Tab goes through them under full keyboard access.
    var panels: [DrawnPanel] { own }
    private var own: [DrawnPanel] = []
    private var dirty = true

    init(engine: Engine, style: StyleTokens) {
        (self.engine, self.style) = (engine, style)
        super.init(frame: .zero)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not from a nib") }
    override var isFlipped: Bool { true }

    func add(_ panels: DrawnPanel..., to parent: NSView? = nil) {
        own += panels
        panels.forEach((parent ?? self).addSubview)
    }

    // MARK: Writing

    /// Writes the panels with `write`, which leaves one alone that nothing changed for.
    func compose() {}
    func place() {}
    /// The width, the look or the screen changed: what was measured for the old one goes.
    func forget() { for panel in panels { panel.stale = true } }

    var kit: DrawnParts { DrawnParts(style: style, layerKeys: engine.settings.layerKeys) }

    func again() { dirty = true; needsLayout = true }
    func redo(_ panel: DrawnPanel) { panel.stale = true; again() }
    func redoAll() { forget(); again() }

    func write(_ panel: DrawnPanel, _ make: () -> Piece) {
        guard panel.stale else { return }
        panel.stale = false
        panel.owner = self
        panel.sheet = panel.reads.during({
            let sheet = DrawnSheet(style), piece = make()
            piece.put(sheet, .zero)
            sheet.size = piece.size
            return sheet
        }, changed: { [weak self, weak panel] in panel.map { self?.redo($0) } })
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        if bounds.width != width { width = bounds.width; forget(); dirty = true }
        if dirty { dirty = false; PageBench.part("compose") { compose() } }
        place()
        furnish()
    }

    /// The system's own controls are made once their panel is in sight.
    func furnish() {
        for panel in panels where panel.enclosingScrollView.map({ panel.frame.intersects($0.documentVisibleRect) }) ?? true { panel.furnish() }
    }

    func put(_ view: NSView, _ frame: CGRect) { if view.frame != frame { view.frame = frame } }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); matchScreen() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); matchScreen() }
    /// Words are laid out to the window's own pixels.
    private func matchScreen() {
        guard let scale = window?.backingScaleFactor, scale != DrawnWords.scale else { return }
        DrawnWords.scale = scale
        redoAll()
    }

    // MARK: Keys

    /// A key without Command, Option or Control; true once it is used.
    func take(_ event: NSEvent) -> Bool { false }

    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }

    /// A click, a drag, a key or VoiceOver's press on one of its panels.
    func touched() {}

    override func keyDown(with event: NSEvent) {
        touched()
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return super.keyDown(with: event) }
        if event.keyCode == 48, NSApp.isFullKeyboardAccessEnabled { return step(event.modifierFlags.contains(.shift) ? -1 : 1) }
        if let focus, event.keyCode == 49 || event.keyCode == 36 { return event.isARepeat ? () : focus.panel.press(focus.spot) }
        if !take(event) { super.keyDown(with: event) }
    }

    /// Full keyboard access: Tab goes through everything that can be pressed, ringed; Space or Return presses it.
    private var focus: (panel: DrawnPanel, spot: Int)? {
        panels.lazy.compactMap { panel in panel.ringed.flatMap { panel.sheet.spots.indices.contains($0) ? (panel, $0) : nil } }.first
    }
    /// Return is not for what Tab was on now: the mouse, another view or the page's own pick took over. `keeping`: Tab goes on from there.
    func unring(keeping: Bool = false) {
        left = keeping ? focus ?? left : nil
        panels.forEach { $0.ringed = nil }
    }
    private var left: (panel: DrawnPanel, spot: Int)?
    override func resignFirstResponder() -> Bool { unring(); return super.resignFirstResponder() }

    private func step(_ by: Int) {
        let all = panels.filter { !$0.isHidden }.flatMap { panel in panel.sheet.spots.indices.map { (panel: panel, spot: $0) } }
        let at = (focus ?? left).flatMap { now in all.firstIndex { $0.panel === now.panel && $0.spot == now.spot } }
        let next = at.map { $0 + by } ?? (by > 0 ? 0 : all.count - 1)
        unring()
        guard all.indices.contains(next) else { return by > 0 ? window!.selectNextKeyView(self) : window!.selectPreviousKeyView(self) }
        let (panel, spot) = all[next]
        panel.ringed = spot
        panel.scrollToVisible(panel.sheet.spots[spot].rect.insetBy(dx: 0, dy: -20))
    }
}

// MARK: - The tab bar

/// PanelTabBar, drawn.
struct DrawnTabs: NSViewRepresentable {
    @Environment(Engine.self) private var engine
    @Environment(\.style) private var style
    let model: AppWindowModel
    let more: PanelMore
    let open: AppArea

    func makeNSView(context: Context) -> DrawnTabBar { DrawnTabBar(engine: engine, model: model, more: more, open: open, style: style) }
    func updateNSView(_ view: DrawnTabBar, context: Context) { view.style = style; view.open = open }
}

final class DrawnTabBar: DrawnView {
    private let model: AppWindowModel
    private let more: PanelMore
    var open: AppArea { didSet { if open != oldValue { redoAll() } } }
    private let bar = DrawnPanel("Tabs", movesWindow: true)

    init(engine: Engine, model: AppWindowModel, more: PanelMore, open: AppArea, style: StyleTokens) {
        (self.model, self.more, self.open) = (model, more, open)
        super.init(engine: engine, style: style)
        add(bar)
    }

    override func compose() { write(bar, tabs) }
    override func place() { put(bar, bounds) }

    private func tabs() -> Piece {
        let kit = kit, colors = style.colors, model = model, more = more, width = width
        let split = AppArea.tabs(count: more.tabs), keysShown = more.keysShown
        var faces = split.tabs.map { area in
            let paint = area == open ? colors.text : colors.text3
            return tab(area.symbol, kit.text(area.title, \.caption, paint), key: keysShown ? area.key.uppercased() : nil,
                       DrawnSpot(label: area.title, tip: "\(area.title)  \(area.keyHint)", on: area == open, shrinks: true,
                                 act: { model.go(AppPlace(area.pages[0])) }, pointed: { model.prefetch($0 ? area.pages[0] : nil) }))
        }
        if !split.more.isEmpty {
            let inside = split.more.contains(open), on = inside || more.open, paint = on ? colors.text : colors.text3
            let name = Piece.row([kit.text(inside ? open.title : "More", \.caption, paint), kit.symbol("chevron.down", size: 8, weight: .semibold, paint)], gap: 2)
            faces.append(tab("square.grid.2x2", name, key: nil,
                             DrawnSpot(label: inside ? "More, \(open.title) open" : "More", tip: "More areas", on: on, shrinks: true, act: { more.open.toggle() })))
        }
        let strip = Piece.row(faces, gap: PanelTabStrip.spacing)
        return Piece(size: CGSize(width: width, height: PanelTabBar.height)) { sheet, at in
            strip.put(sheet, CGPoint(x: at.x + PanelTabBar.lights + (PanelTabBar.room(width) - strip.size.width) / 2, y: at.y + (PanelTabBar.height - strip.size.height) / 2))
            sheet.edge(at.x, at.y + PanelTabBar.height - 1, width)
        }
    }

    /// An icon over the area's name, or `key`'s cap in the icon's place while Command is held (PanelKeyCap); raised while open.
    private func tab(_ symbol: String, _ name: Piece, key: String?, _ spot: DrawnSpot) -> Piece {
        let kit = kit, colors = style.colors, radius = style.radii.control + 1
        let icon = kit.icon(symbol, spot.on ? colors.text : colors.text3).cut(to: 18)
        var role = style.type.key
        role.size = 11.5 * style.scale
        let cap = key.map { key in
            kit.plain(key, role, spot.on ? colors.onInverse : colors.text).boxed(side: 5, width: 22, height: 20) { sheet, box in
                sheet.fill(box, 4, spot.on ? colors.inverse : colors.raised)
                if !spot.on { sheet.ring(box, 4, colors.line2) }
            }
        }
        // The icon's size either way, so no tab moves.
        let marked = Piece(size: icon.size) { sheet, at in
            guard let cap else { return icon.put(sheet, at) }
            cap.put(sheet, CGPoint(x: at.x + (icon.size.width - cap.size.width) / 2, y: at.y + (icon.size.height - cap.size.height) / 2))
        }
        return Piece.column([marked, name], gap: 3, centred: true).boxed(side: 9, rise: 6, width: 54) { sheet, box in
            guard spot.on else { return }
            sheet.fill(box, radius, colors.raised)
            sheet.ring(box, radius, colors.line)
        }.pressed(spot)
    }
}

// MARK: - A page

/// A block under a page's own parts: drawn, or a SwiftUI view, for one seen once in a while.
@MainActor
struct DrawnBlock {
    enum Content { case drawn(() -> Piece), hosted(AnyView) }
    let place: AppSection
    let content: Content

    static func drawn(_ place: AppSection, _ make: @escaping () -> Piece) -> DrawnBlock { DrawnBlock(place: place, content: .drawn(make)) }
    static func hosted(_ place: AppSection, _ width: CGFloat, _ view: some View) -> DrawnBlock {
        DrawnBlock(place: place, content: .hosted(AnyView(view.frame(width: width).fixedSize(horizontal: false, vertical: true))))
    }
}

/// A block's SwiftUI view; the page stands its blocks again as it grows.
private final class DrawnHost: NSHostingView<AnyView> {
    var grew: () -> Void = {}
    override func invalidateIntrinsicContentSize() { super.invalidateIntrinsicContentSize(); grew() }
}

/// What is drawn and never pressed: a drawn panel over it says each piece by name.
class PassiveHost: NSHostingView<AnyView> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }
}

/// What a drag carries, under the pointer.
final class DrawnGhost: PassiveHost {
    func follow(_ point: CGPoint) { setFrameOrigin(CGPoint(x: point.x - frame.width / 2, y: point.y - frame.height / 2)) }
}

/// The wallpaper behind a stage's bar, for its tone on Glass and Clear: read anew once the wallpaper or a size changes.
@MainActor
final class StageTone {
    private var key = "", task: Task<Void, Never>?
    func read(_ screen: CGSize, strip: Double, y: Double, _ got: @escaping @MainActor (WallpaperStrip.Grid?) -> Void) {
        guard let main = NSScreen.main, let url = WallpaperSwitch.current(on: main) else { return }
        let now = "\(url.path)|\(screen.width)|\(strip)"
        guard now != key else { return }
        key = now
        task?.cancel()
        task = Task {
            let grid = await Task.detached { WallpaperStrip.grid(url, screen: screen, strip: strip, y: y) }.value
            if !Task.isCancelled { got(grid) }
        }
    }
}

/// A drawn page: its bar over a scroll view, its own parts in that, its blocks under them. A page overrides `bar`, `writeParts`,
/// `blocks` and `stand`, and `attend` where it listens to something while it shows.
@MainActor
class DrawnPageView: DrawnView, NSPopoverDelegate {
    let model: AppWindowModel
    var shown = true { didSet { if shown != oldValue { attend() } } }
    /// The block a link or the search asked for: scrolled to once it stands.
    var landing: BlockLanding? {
        didSet {
            if landing?.place != nil { again() } else { arrivedAt = nil }
        }
    }
    /// The link just landed on, until the window lets go of it: SwiftUI can hand the same one over once more before that,
    /// which lands again but arrives once.
    private var arrivedAt: AppSection?
    /// Where the last link landed: kept there as what is above it grows, until the page is scrolled or
    /// used, so it never moves under a hand.
    private var landed: (place: AppSection, y: CGFloat)?
    override func touched() { landed = nil }
    /// Any press inside counts, the system's own controls and hosted blocks too.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit != nil, [.leftMouseDown, .rightMouseDown].contains(NSApp.currentEvent?.type) { touched() }
        return hit
    }

    let scroll = NSScrollView()
    /// What scrolls.
    let page = Flipped()
    private let top = DrawnPanel("Page", movesWindow: true)
    /// What scrolls fades out under the bar.
    private let fade = ScrollFade()
    private var standing: [(place: AppSection, view: NSView)] = []
    private let listed = DrawnReads()
    /// The first frame is on its way to the screen: the blocks come after it, unless a link lands on one.
    private(set) var framed = false
    private var watchers: [(NotificationCenter, any NSObjectProtocol)] = []
    private var popover: NSPopover?
    private(set) var ghost: DrawnGhost?
    private var waits = false

    final class Flipped: NSView { override var isFlipped: Bool { true } }

    init(engine: Engine, model: AppWindowModel, style: StyleTokens) {
        self.model = model
        super.init(engine: engine, style: style)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = page
        addSubview(scroll)
        if hasBar { add(top) }
        scroll.contentView.postsBoundsChangedNotifications = true
        watch(.default, NSView.boundsDidChangeNotification, scroll.contentView) { [weak self] in self?.scrolled(); self?.fadeTop(); self?.furnish() }
        watch(.default, NSScroller.preferredScrollerStyleDidChangeNotification) { [weak self] in self?.redoAll() }
    }

    /// A page without a bar fills its window: a new height is a new page.
    override func setFrameSize(_ size: NSSize) {
        let old = frame.height
        super.setFrameSize(size)
        if !hasBar, size.height != old { again() }
    }

    // MARK: What a page says

    /// Its part's key (PageView.key), for the time it took to be complete.
    var part: String { "" }
    /// The page's bar: its title and what the page keeps there.
    func bar() -> Piece { .space(width) }
    /// Off where the window's own frame draws the page's bar.
    var hasBar: Bool { true }
    /// Writes the page's own panels.
    func writeParts() {}
    var blocks: [DrawnBlock] { [] }
    /// Where in the page the part `place` names stands, for a link to it; a block's is known.
    func frame(of place: AppSection) -> CGRect? { nil }
    /// Stands the parts, then the blocks with `standBlocks`; how tall the page is.
    func stand() -> CGFloat { standBlocks(x: 0, y: 0, width: width - track) }
    /// The page shows or hides, or its window came or went.
    func attend() {}
    /// The page scrolled, or stands anew.
    func scrolled() {}
    /// A link landed on the page's own part `place`.
    func arrived(at place: AppSection) {}

    // MARK: Writing and standing

    override var panels: [DrawnPanel] { super.panels + standing.compactMap { $0.view as? DrawnPanel } }

    /// The room a scroll bar that always shows takes from the page.
    var track: CGFloat { NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0 }

    /// The page's column, centred: where it starts, and how wide it is.
    var middle: (x: CGFloat, width: CGFloat) {
        let room = width - track, wide = min(room - style.density.page * 2, HomeGrid.most)
        return (((room - wide) / 2).rounded(), wide)
    }

    override final func compose() {
        if hasBar { write(top) {
            let bar = self.bar(), width = width
            return Piece(size: CGSize(width: width, height: bar.size.height + 1)) { bar.put($0, $1); $0.edge($1.x, $1.y + bar.size.height, width) }
        } }
        writeParts()
        if framed || landing != nil { writeBlocks(); return PageSwitchTiming.drew(part) }
        PageSwitchTiming.drawing.insert(part)
        _ = AfterCommit.observe(repeats: false) { [weak self] in self?.framed = true; self?.again() }
    }

    private func writeBlocks() {
        framed = true
        let list = listed.during({ blocks }, changed: { [weak self] in self?.again() }), old = standing
        standing = list.map { block in
            let known = old.first { $0.place == block.place }?.view
            switch block.content {
            case .drawn(let make):
                let panel = known as? DrawnPanel ?? DrawnPanel(block.place.title)
                write(panel, make)
                return (block.place, panel)
            case .hosted(let view):
                let whole = AnyView(view.styled(.window).pilotWindowStyles().pilotTheme().environment(engine))
                let host = known as? DrawnHost ?? DrawnHost(rootView: whole)
                if known === host { host.rootView = whole }
                host.grew = { [weak self] in self?.needsLayout = true }
                return (block.place, host)
            }
        }
        for block in old where !standing.contains(where: { $0.view === block.view }) { block.view.removeFromSuperview() }
        for block in standing where block.view.superview == nil { page.addSubview(block.view, positioned: .below, relativeTo: nil) }
    }

    private func fadeTop() { fade.follow(scroll) }

    override final func place() {
        let kept = landed.flatMap { $0.y == scroll.contentView.bounds.minY ? $0.place : nil }
        landed = nil
        put(top, CGRect(x: 0, y: 0, width: width, height: top.sheet.size.height))
        put(scroll, CGRect(x: 0, y: top.frame.maxY, width: width, height: max(0, bounds.height - top.frame.maxY)))
        put(page, CGRect(x: 0, y: 0, width: width - track, height: max(stand(), scroll.frame.height)))
        scrolled()
        fadeTop()
        let asked = landing?.place == nil ? nil : landing
        guard let place = asked?.place ?? kept else { return }
        if let at = standing.first(where: { $0.place == place })?.view.frame ?? frame(of: place) {
            scroll.contentView.scroll(to: CGPoint(x: 0, y: min(at.minY, max(0, page.frame.height - scroll.contentView.bounds.height))))
            scroll.reflectScrolledClipView(scroll.contentView)
            landed = (place, scroll.contentView.bounds.minY)
        }
        guard let asked else { return }
        let again = arrivedAt == place
        landing = nil
        if !again { arrived(at: place) }
        arrivedAt = place
        Task { asked.landed() }
    }

    /// The blocks one under the other from `y`; where the last ends.
    func standBlocks(x: CGFloat, y: CGFloat, width: CGFloat) -> CGFloat {
        var y = y
        for (_, view) in standing {
            put(view, CGRect(x: x, y: y, width: width, height: (view as? DrawnPanel)?.sheet.size.height ?? view.fittingSize.height))
            y = view.frame.maxY
        }
        return y
    }

    // MARK: What a page's own parts share

    func say(_ words: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Runs `act` on the next turn, once however often it is asked for until then.
    func nextTurn(_ act: @escaping @MainActor () -> Void) {
        guard !waits else { return }
        waits = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                self?.waits = false
                act()
            }
        }
    }

    /// One popup at a time, gone with a press outside it.
    func pop(_ panel: DrawnPanel, _ rect: CGRect, _ view: some View) {
        unpop()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: view.floating().styled(.window).pilotWindowStyles().pilotTheme().environment(engine))
        popover.show(relativeTo: rect, of: panel, preferredEdge: .maxY)
        self.popover = popover
    }
    func unpop() { popover?.close() }
    /// What it showed goes with it, so nothing of it keeps the page.
    func popoverDidClose(_ note: Notification) { if note.object as? NSPopover === popover { popover = nil } }

    func showGhost(_ view: some View, at: CGPoint) {
        hideGhost()
        let ghost = DrawnGhost(rootView: AnyView(view))
        ghost.frame.size = ghost.fittingSize
        addSubview(ghost)
        ghost.follow(convert(at, from: nil))
        self.ghost = ghost
    }
    func hideGhost() {
        ghost?.removeFromSuperview()
        ghost = nil
    }

    /// A drag at the page's top or foot scrolls it, so what it carries reaches a part that is out of sight.
    func edgeScroll(_ at: CGPoint) {
        let y = convert(at, from: nil).y, clip = scroll.contentView, step: CGFloat = y < 40 ? -14 : y > bounds.height - 40 ? 14 : 0
        let to = min(max(clip.bounds.minY + step, 0), max(0, page.frame.height - clip.bounds.height))
        guard step != 0, to != clip.bounds.minY else { return }
        clip.scroll(to: CGPoint(x: 0, y: to))
        scroll.reflectScrolledClipView(clip)
    }

    // MARK: The window

    func watch(_ center: NotificationCenter, _ name: Notification.Name, _ object: Any? = nil, _ act: @escaping @MainActor () -> Void) {
        watchers.append((center, center.addObserver(forName: name, object: object, queue: .main) { _ in MainActor.assumeIsolated(act) }))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attend()
        guard window == nil else { return }
        for (center, watcher) in watchers { center.removeObserver(watcher) }
        watchers = []
    }

    /// The page takes its own keys, so a click on it gives it the keyboard.
    override var acceptsFirstResponder: Bool { true }
    func takeKeys() { if window?.firstResponder !== self { window?.makeFirstResponder(self) } }
}

// MARK: - The system's own controls

/// A menu row that runs what it is given.
final class DrawnMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void
    init(_ title: String, deletes: Bool = false, _ run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(act), keyEquivalent: "")
        target = self
        if deletes { attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: NSColor.systemRed, .font: NSFont.menuFont(ofSize: 0)]) }
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError("not from a nib") }
    @objc private func act() { let run = run; MainActor.assumeIsolated { run() } }
}

/// The system's own pop-up button, as SwiftUI's Picker shows one.
final class DrawnPopUp: NSPopUpButton {
    private var pick: ((Int) -> Void)?
    /// What it says: the page may not draw it anew after a pick.
    private var shown = -1
    convenience init(_ label: String, _ titles: [String], at index: Int, pick: @escaping (Int) -> Void) {
        self.init(frame: .zero, pullsDown: false)
        // `addItems(withTitles:)` drops a repeated title, and the rows below it would be off by one.
        titles.forEach { menu?.addItem(NSMenuItem(title: $0, action: nil, keyEquivalent: "")) }
        selectItem(at: index)
        (self.pick, shown) = (pick, index)
        target = self
        action = #selector(picked)
        setAccessibilityLabel(label)
    }
    /// Picked by keyboard too: the page counts as used. A pick of what it says already changes nothing: the page may say
    /// None or the default while a choice that can't be used now stays saved.
    @objc private func picked() {
        sequence(first: self as NSView, next: \.superview).lazy.compactMap { $0 as? DrawnView }.first?.touched()
        guard indexOfSelectedItem != shown else { return }
        shown = indexOfSelectedItem
        pick?(shown)
    }

    private static var sizes: [[String]: CGSize] = [:]
    static func size(_ titles: [String]) -> CGSize {
        if let known = sizes[titles] { return known }
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.addItems(withTitles: titles)
        let size = button.intrinsicContentSize
        sizes[titles] = size
        return size
    }
}
