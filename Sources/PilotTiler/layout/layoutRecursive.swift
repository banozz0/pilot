// Vendored from AeroSpace (MIT, nikitabobko/AeroSpace) at 74a1bf17: Sources/AppBundle/layout/layoutRecursive.swift
import AppKit
import PilotCore

extension Workspace {
    /// Pilot: `unhidingColumns`, the tiler is stopping: a scrolling strip lays every column on screen, a stage every
    /// group. `slide`, the display just switched to this workspace (spaceSlide.swift). A stage keeps the shelf's room.
    /// `found`, every tiled window's frame before the refresh's first pass (tiledFrames); taken now when nil.
    @MainActor
    func layoutWorkspace(unhidingColumns: Bool = false, slide: SpaceSlide? = nil, found: [(id: UInt32, rect: Rect)]? = nil) async throws {
        if isEffectivelyEmpty { return }
        let layout = try rootTilingContainer.layout
        let padded = workspaceMonitor.visibleRectPaddedByOuterGaps
        // Centred main keeps its main in the middle half (layouts round 1): with one or two windows its tiles take part of it.
        let rect = unhidingColumns ? padded : layout == .stage ? padded.leavingShelf() : try arrangedRoom(padded)
        // If monitors are aligned vertically and the monitor below has smaller width, then macOS may not allow the
        // window on the upper monitor to take full width. rect.height - 1 resolves this problem
        // But I also faced this problem in monitors horizontal configuration. ¯\_(ツ)_/¯
        let context = try LayoutContext(self, layout: layout, room: padded, unhidingColumns: unhidingColumns, slide: slide,
                                        found: found ?? tiledFrames())
        try await OwnApp.lastInPass {
            try await layoutRecursive(rect.topLeftCorner, width: rect.width, height: rect.height - 1, virtual: rect, context)
        }
    }

    /// Pilot (Show desktop): only the windows on show, the tiled ones side by side at equal widths over the whole room,
    /// whatever the layout. No weight, container or strip offset is touched, so the rest comes back as it was.
    @MainActor
    func layoutShown(slide: SpaceSlide? = nil, found: [(id: UInt32, rect: Rect)]? = nil) async throws {
        let room = workspaceMonitor.visibleRectPaddedByOuterGaps
        let context = LayoutContext(self, layout: .tiles, room: room, unhidingColumns: false, slide: slide, found: found ?? tiledFrames())
        try await OwnApp.lastInPass {
            try await layoutEqualColumns(shownWindows.filter { $0.parent is TilingContainer }, in: shownRoom, context)
            try await floatingWindowsContainer.layoutRecursive(room.topLeftCorner, width: room.width, height: room.height, virtual: room, context)
        }
    }
}

extension Workspace {
    @MainActor
    private var shownRoom: Rect {
        let room = workspaceMonitor.visibleRectPaddedByOuterGaps
        return Rect(topLeftX: room.minX, topLeftY: room.minY, width: room.width, height: room.height - 1) // as layoutWorkspace's
    }

    /// Pilot (Show desktop): the frame `layoutShown` gives `window` dropped here, last of those on show.
    @MainActor
    func shownLanding(besides window: Window) -> Rect {
        let count = shownWindows.count { $0.parent is TilingContainer && $0 != window } + 1
        let gap = CGFloat(ResolvedGaps(gaps: config.gaps, monitor: workspaceMonitor).inner.horizontal)
        return Strip(fractions: Array(repeating: 1 / CGFloat(count), count: count), usable: shownRoom, gap: gap)
            .frames(at: 0, on: workspaceMonitor.rect, sliver: 0)[count - 1]
    }
}

/// Pilot (speed T35): every tiled window's frame as its last layout set it, on every workspace, before a refresh's passes
/// overwrite them: a window sent to another workspace still leaves its old tile, and a hidden one holds none.
@MainActor
func tiledFrames() -> [(id: UInt32, rect: Rect)] {
    glidingUntil = glidingUntil.filter { $0.value > .now }
    guard glidesAllowed else { return [] }
    // The tiling containers there are: `rootTilingContainer` makes one where a workspace has none.
    return Workspace.all.flatMap { $0.children.filterIsInstance(of: TilingContainer.self) }.flatMap(\.allLeafWindowsRecursive)
        .compactMap { window in window.lastAppliedLayoutPhysicalRect.map { (window.windowId, $0) } }
}

/// Pilot (speed T35): until when each window's last layout glide runs, set as layout hands it out.
@MainActor var glidingUntil: [UInt32: ContinuousClock.Instant] = [:]

extension TreeNode {
    @MainActor
    fileprivate func layoutRecursive(_ point: CGPoint, width: CGFloat, height: CGFloat, virtual: Rect, _ context: LayoutContext) async throws {
        let physicalRect = Rect(topLeftX: point.x, topLeftY: point.y, width: width, height: height)
        switch try nodeCases {
            case .workspace(let workspace):
                lastAppliedLayoutPhysicalRect = physicalRect
                lastAppliedLayoutVirtualRect = virtual
                try await workspace.rootTilingContainer.layoutRecursive(point, width: width, height: height, virtual: virtual, context)
                try await workspace.floatingWindowsContainer.layoutRecursive(point, width: width, height: height, virtual: virtual, context)
            case .floatingWindowsContainer(let container):
                for window in container.children.filterIsInstance(of: Window.self) where !window.isPutAway {
                    window.lastAppliedLayoutPhysicalRect = nil
                    window.lastAppliedLayoutVirtualRect = nil
                    try await skippingSlowApp { try await window.layoutFloatingWindow(context) } // Pilot (AC6): its app is hung, it stays put
                }
            case .window(let window):
                if window.windowId != currentlyManipulatedWithMouseWindowId {
                    lastAppliedLayoutVirtualRect = virtual
                    if try window.isFullscreen && window == context.workspace.rootTilingContainer.mostRecentWindowRecursive {
                        lastAppliedLayoutPhysicalRect = nil
                        window.layoutFullscreen(context)
                    } else {
                        // Pilot: from where it was laid out last, it glides (card agent-bo-95423033)
                        let previous = lastAppliedLayoutPhysicalRect
                        lastAppliedLayoutPhysicalRect = physicalRect
                        window.isFullscreen = false
                        if previous == nil, let slide = context.slide, slide.hidden.contains(window.windowId), let window = window as? MacWindow {
                            window.slideIn(to: physicalRect, slide) // Pilot (space-switch slide)
                        } else {
                            window.setAxFrame(point, CGSize(width: width, height: height),
                                              glidingFrom: context.glideStart(window.windowId, from: previous, to: physicalRect),
                                              duration: context.glideDuration, span: context.span, screen: context.glideScreen)
                        }
                    }
                }
            case .tilingContainer(let container):
                lastAppliedLayoutPhysicalRect = physicalRect
                lastAppliedLayoutVirtualRect = virtual
                switch container.layout {
                    case .tiles:
                        try await container.layoutTiles(point, width: width, height: height, virtual: virtual, context)
                    case .scrolling:
                        try await container.layoutScrolling(point, width: width, height: height, context)
                    case .stage:
                        try await container.layoutStage(point, width: width, height: height, context)
                }
            case .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer,
                 .macosPopupWindowsContainer, .macosHiddenAppsWindowsContainer:
                return // Nothing to do for weirdos
        }
    }
}

private struct LayoutContext {
    let workspace: Workspace
    let resolvedGaps: ResolvedGaps
    /// Pilot (card agent-bo-95423033): windows glide from their last frame, except with Glide windows off, under Reduce
    /// Motion or Low Power Mode (Sven's Q147), and while the mouse resizes a window or holds a gap (its neighbours follow the mouse at once, card agent-bo-95423035); a drag's live
    /// swap glides (card agent-bo-95423034).
    let glides: Bool
    /// How long a glide runs: a scrolling strip's setting (zero for instant: it jumps), else a tile's 90 ms (GlideSet.tiles).
    let glideDuration: Duration
    /// The workspace's screen, whose refresh paces its glides; nil when nothing glides.
    let glideScreen: GlideScreen?
    let unhidingColumns: Bool
    /// A scrolling strip's or a stage's: the x its windows keep within, clear of the displays beside its monitor (FrameSteps);
    /// wider for a column that straddles a bordered edge under separate Spaces (layoutScrolling).
    var span: ClosedRange<CGFloat>?
    /// Pilot (space-switch slide): the display just switched to this workspace; its windows out of a hide corner slide in.
    let slide: SpaceSlide?
    /// Pilot (tile-gap): the room inside the outer gaps, and how much of the edge gap a split reaching its side may take
    /// back when its windows cannot fit (TileFit.squeeze), down to the floor.
    let room: Rect
    let edgeSlack: CGFloat
    /// Pilot (speed T35): every tiled window's frame before the refresh's passes (tiledFrames); nil when nothing glides,
    /// and for a scrolling strip, whose columns peek at the display's edge and move together.
    let found: [(id: UInt32, rect: Rect)]?

    @MainActor
    init(_ workspace: Workspace, layout: Layout, room: Rect, unhidingColumns: Bool, slide: SpaceSlide?, found: [(id: UInt32, rect: Rect)]) {
        let scrolling = layout == .scrolling
        self.workspace = workspace
        self.resolvedGaps = ResolvedGaps(gaps: config.gaps, monitor: workspace.workspaceMonitor)
        self.glideDuration = scrolling ? config.scrollingGlide ?? .zero : GlideSet.tiles
        self.glides = glidesAllowed && glideDuration > .zero
            && (currentlyManipulatedWithMouseWindowId == nil || currentlyManipulatedWithMouseWindowId == (draggedWindowId ?? cancelledDragWindowId))
        self.glideScreen = glides ? GlideScreen(workspace.workspaceMonitor) : nil
        self.unhidingColumns = unhidingColumns
        self.span = layout.isRow ? workspace.workspaceMonitor.columnSpan(among: monitorInfos) : nil
        self.slide = slide
        self.room = room
        self.edgeSlack = max(0, CGFloat(config.gaps.edge) - TileFit.gapFloor)
        self.found = glides && layout != .scrolling ? found : nil
    }

    /// Where window `id` glides to `to` from, nil to jump: from `previous`, its last frame, when glides are on and it
    /// moved, unless it only grows into room no one holds. Pilot (speed T35; Sven 2026-12-20: after a close or a minimise
    /// the other windows were slow to take the screen): a window whose new frame holds its old one, overlapping no other
    /// tiled window's frame as the pass began and with none still gliding, takes it at once: the room a closed or
    /// minimised window left. One growing into a neighbour's room glides and grows as it lands, so it never covers a
    /// neighbour still on its way out (tile-gap, Sven 2026-12-02); one gliding from this pass's start moved out of its
    /// own frame, so the overlap covers it. A glide counts from when layout hands it out (`glidingUntil`): an app's AX
    /// thread marks it only once it starts.
    @MainActor
    func glideStart(_ id: UInt32, from previous: Rect?, to: Rect) -> Rect? {
        guard glides, let previous, !previous.isClose(to: to) else { return nil }
        if let found, to.holds(previous), !found.contains(where: { other in
            other.id != id && (other.rect.overlaps(to) || isGliding(other.id) || glidingUntil[other.id].map { $0 > .now } == true)
        }) { return nil }
        glidingUntil[id] = .now + glideDuration
        return previous
    }

    /// The edge gap a split from `start`, `extent` long along `orientation`, may take back beyond each end: the slack
    /// where it reaches the room's side, none inside it.
    func edgeRoom(from start: CGFloat, extent: CGFloat, _ orientation: Orientation) -> (lead: CGFloat, trail: CGFloat) {
        let low = room.topLeftCorner.getProjection(orientation), high = low + room.getDimension(orientation)
        return (abs(start - low) < 1.5 ? edgeSlack : 0, abs(start + extent - high) < 1.5 ? edgeSlack : 0)
    }
}

extension Window {
    @MainActor
    fileprivate func layoutFloatingWindow(_ context: LayoutContext) async throws {
        let workspace = context.workspace
        let windowRect = try await getAxRect(.cancellable) // Probably not idempotent
        let currentMonitor = windowRect?.center.monitorApproximation
        // Pilot: never pulled back while the mouse holds it; the move rebinds it (moveFloatingWindow, live bug 2026-10-17)
        let held = isLeftMouseButtonDown && self == focus.windowOrNil
        if let currentMonitor, let windowRect, workspace != currentMonitor.activeWorkspace, !held {
            let windowTopLeftCorner = windowRect.topLeftCorner
            let xProportion = (windowTopLeftCorner.x - currentMonitor.visibleRect.topLeftX) / currentMonitor.visibleRect.width
            let yProportion = (windowTopLeftCorner.y - currentMonitor.visibleRect.topLeftY) / currentMonitor.visibleRect.height

            let workspaceRect = workspace.workspaceMonitor.visibleRectBelowBar // Pilot: never under the top bar
            var newX = workspaceRect.topLeftX + xProportion * workspaceRect.width
            var newY = workspaceRect.topLeftY + yProportion * workspaceRect.height

            let windowWidth = windowRect.width
            let windowHeight = windowRect.height
            newX = newX.coerce(in: workspaceRect.minX ... max(workspaceRect.minX, workspaceRect.maxX - windowWidth))
            newY = newY.coerce(in: workspaceRect.minY ... max(workspaceRect.minY, workspaceRect.maxY - windowHeight))

            setAxFrame(CGPoint(x: newX, y: newY), nil)
        } else if let windowRect, let currentMonitor, !isFullscreen {
            keepBelowBar(windowRect, on: currentMonitor) // Pilot (Sven on build 21): the top bar is a hard edge
        }
        if isFullscreen {
            layoutFullscreen(context)
            isFullscreen = false
        }
    }

    @MainActor
    fileprivate func layoutFullscreen(_ context: LayoutContext) {
        let monitorRect = noOuterGapsInFullscreen
            ? context.workspace.workspaceMonitor.visibleRectBelowBar // Pilot: the top gap holds the bar; this keeps it
            : context.workspace.workspaceMonitor.visibleRectPaddedByOuterGaps
        setAxFrame(monitorRect.topLeftCorner, CGSize(width: monitorRect.width, height: monitorRect.height))
    }
}

extension TilingContainer {
    @MainActor
    fileprivate func layoutTiles(_ point: CGPoint, width: CGFloat, height: CGFloat, virtual: Rect, _ context: LayoutContext) async throws {
        let extent = orientation == .h ? width : height
        guard let delta = (extent - CGFloat(try children.sumOfDouble { try $0.getWeight(orientation) })).div(children.count) else { return }

        for child in children { try child.setWeight(orientation, try child.getWeight(orientation) + delta) }
        // Pilot (live bug 2026-11-16): a window that cannot shrink to its tile gets its least size, the tiles beside it
        // giving way (TileFit, WindowMinimums); the weights stay the preset's, so its shares come back once it goes. Leasts
        // that outgrow the room take it from the gaps first, the edge's then their own (TileFit.squeeze, tile-gap
        // 2026-12-03), and overlap inside it only past that (bug 10, 2026-11-18).
        var rawGap = CGFloat(context.resolvedGaps.inner.get(orientation))
        var weights = try children.map { try $0.getWeight(orientation) }
        let minimums = WindowMinimums.isEmpty ? [] : children.map { $0.leastExtent(orientation, gap: rawGap) }
        var origin = point, virtualOrigin = virtual.topLeftCorner
        if extent > 0, minimums.contains(where: { $0 > 0 }) {
            let ends = context.edgeRoom(from: point.getProjection(orientation), extent: extent, orientation)
            let squeeze = TileFit.squeeze(minimums, extent: extent, gap: rawGap, lead: ends.lead, trail: ends.trail)
            rawGap = squeeze.gap
            if squeeze.lead + squeeze.trail > 0 {
                weights = weights.map { $0 * (extent + squeeze.lead + squeeze.trail) / extent }
                origin = origin.addingOffset(orientation, -squeeze.lead)
                virtualOrigin = virtualOrigin.addingOffset(orientation, -squeeze.lead)
            }
        }
        let spans = TileFit.spans(weights, gap: rawGap, minimums: minimums)
        for (i, (child, span)) in zip(children, spans).enumerated() {
            let size = span.size
            let point = origin.addingOffset(orientation, span.start), virtualPoint = virtualOrigin.addingOffset(orientation, span.start)
            // Gaps: half the inner gap is each side's that has a neighbour (TileFit.gapShare)
            let gap = TileFit.gapShare(i, of: children.count, gap: rawGap)
            func along(_ extent: CGFloat) -> CGSize { orientation == .h ? CGSize(width: extent, height: height) : CGSize(width: width, height: extent) }
            let laid = along(size - gap)
            try await child.layoutRecursive(
                i == 0 ? point : point.addingOffset(orientation, rawGap / 2),
                width: laid.width,
                height: laid.height,
                virtual: Rect(
                    topLeftX: virtualPoint.x,
                    topLeftY: virtualPoint.y,
                    width: orientation == .h ? size : width,
                    height: orientation == .v ? size : height,
                ),
                context,
            )
            // Pilot (tile-gap): a window its least gave more than its tile asks for its tile once, in place, so a least
            // that no longer holds gives the room back (WindowMinimums.claimCheck); only just written at `laid`, never
            // fullscreen nor while the mouse holds a window or a gap
            if let window = child as? Window, minimums.indices.contains(i), minimums[i] > 0, size - gap <= minimums[i] + 1,
               !window.isFullscreen, currentlyManipulatedWithMouseWindowId == nil, gapDrag == nil {
                var others = minimums
                others[i] = 0
                let own = TileFit.spans(weights, gap: rawGap, minimums: others)[i].size - gap
                if own < minimums[i] - 1, WindowMinimums.claimCheck(window.windowId, at: along(own)) { window.checkLeast(along(own), laid: laid) }
            }
        }
    }

    /// Pilot (scrolling layout): each child a column on the strip (scrolling.swift), scrolled the least that shows the
    /// focused one whole. A column the strip would put over another display peeks at its whole width when Displays have
    /// separate Spaces is on and its centre is on this display, since macOS then draws it here alone (Rect.straddle);
    /// otherwise cut back to its part on this one (Rect.peek, ADR 0014 as amended 2026-11-12 and 2026-11-13); with too
    /// little left it hides in the hide corner, a jump, and comes back with a jump, so a glide only runs between two
    /// frames that each show on this display alone and none ever crosses. On
    /// a space switch the columns on screen slide in from the display's edge (spaceSlide.swift), within the same rule.
    @MainActor
    fileprivate func layoutScrolling(_ point: CGPoint, width: CGFloat, height: CGFloat, _ context: LayoutContext) async throws {
        let monitor = context.workspace.workspaceMonitor, monitors = monitorInfos
        fitColumnWidths()
        let strip = strip(usable: Rect(topLeftX: point.x, topLeftY: point.y, width: width, height: height),
                          gap: CGFloat(context.resolvedGaps.inner.horizontal), equalWidths: context.unhidingColumns)
        stripOffset = context.unhidingColumns ? 0 : strip.offset(showing: focusedColumnIndex, from: stripOffset, centre: config.scrollingCentre)
        let others = monitors.filter { $0.rect.topLeftCorner != monitor.rect.topLeftCorner }.map(\.rect)
        let corner = optimalHideCorner(of: monitor, among: monitors)
        for (child, frame) in zip(children, strip.frames(at: stripOffset, on: monitor.rect, sliver: config.scrollingSliver)) {
            if !others.contains(where: { $0.overlaps(frame) }) {
                try await child.layoutColumn(frame, context)
            } else if screensHaveSeparateSpaces(), let wide = context.span.flatMap(frame.straddle(within:)) {
                var straddling = context
                straddling.span = wide
                try await child.layoutColumn(frame, straddling)
            } else if let peek = context.span.flatMap(frame.peek(within:)), !others.contains(where: { $0.overlaps(peek) }) {
                try await child.layoutColumn(peek, context)
            } else {
                child.hideColumn(frame.size, in: corner, of: monitor, span: context.span)
            }
        }
    }

    /// Pilot (Stage layout, ADR 0015): the staged groups (stage.swift) side by side at equal widths in the room right of
    /// the shelf; every other group shelved in the hide corner as a strip's hidden column is, at the stage's size, a jump
    /// either way, so no frame crosses onto another display (ADR 0014). Tiling off, every group is staged. A stage's
    /// children keep their weights: the tree lets only a tiles parent change them.
    @MainActor
    fileprivate func layoutStage(_ point: CGPoint, width: CGFloat, height: CGFloat, _ context: LayoutContext) async throws {
        let monitor = context.workspace.workspaceMonitor
        let staged = context.unhidingColumns ? children : stagedChildren
        if staged.count < children.count {
            let corner = optimalHideCorner(of: monitor, among: monitorInfos), ids = Set(staged.map(ObjectIdentifier.init))
            for child in children where !ids.contains(ObjectIdentifier(child)) {
                child.hideColumn(CGSize(width: width, height: height), in: corner, of: monitor, span: context.span)
            }
        }
        try await layoutEqualColumns(staged, in: Rect(topLeftX: point.x, topLeftY: point.y, width: width, height: height), context)
    }
}

/// Pilot: `nodes` side by side at equal widths over `usable`, whatever their weights: a stage's groups, Show desktop's tiles.
@MainActor
private func layoutEqualColumns(_ nodes: [TreeNode], in usable: Rect, _ context: LayoutContext) async throws {
    let strip = Strip(fractions: nodes.map { _ in 1 / CGFloat(nodes.count) }, usable: usable, gap: CGFloat(context.resolvedGaps.inner.horizontal))
    for (node, frame) in zip(nodes, strip.frames(at: 0, on: context.workspace.workspaceMonitor.rect, sliver: 0)) {
        try await node.layoutColumn(frame, context)
    }
}

extension TreeNode {
    /// Pilot (live bug 2026-11-16): the least room this node's windows take along `orientation` (WindowMinimums), with
    /// `gap` between those side by side that way; zero where none is known.
    @MainActor
    fileprivate func leastExtent(_ orientation: Orientation, gap: CGFloat) -> CGFloat {
        if let window = self as? Window { return WindowMinimums.least(window.windowId).map { orientation == .h ? $0.width : $0.height } ?? 0 }
        guard let container = self as? TilingContainer, container.layout == .tiles else { return 0 }
        return TileFit.least(container.children.map { $0.leastExtent(orientation, gap: gap) }, along: container.orientation == orientation, gap: gap)
    }

    /// Pilot: one column of a strip or group of a stage laid out at `frame`, half the inner gap on each side its own.
    @MainActor
    fileprivate func layoutColumn(_ frame: Rect, _ context: LayoutContext) async throws {
        let gap = CGFloat(context.resolvedGaps.inner.horizontal)
        let virtual = Rect(topLeftX: frame.minX - gap / 2, topLeftY: frame.minY, width: frame.width + gap, height: frame.height)
        try await layoutRecursive(frame.topLeftCorner, width: frame.width, height: frame.height, virtual: virtual, context)
    }
}
