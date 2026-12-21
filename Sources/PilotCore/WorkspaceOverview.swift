import CoreGraphics
import Foundation

// The workspace overview (spec workspace-overview, look B "Desks"): every kept workspace as a desk along the top, the
// focused one's windows spread out under it as Pilot tiled them. Pure: the tiler's listings in, places out, in unit
// space (fractions of a workspace's room, top left first), so the screen, `pilot overview` and the tests share it.

/// One window on a desk.
public struct OverviewWindow: Equatable, Sendable, Identifiable {
    public let id: Int
    public let appName: String
    public let bundleId: String
    public let title: String
    public let floating: Bool
    /// Where the tiler last laid it out, in unit space; nil when it holds none (OverviewDesk.places fills it in).
    public let tile: CGRect?

    public init(id: Int, appName: String, bundleId: String, title: String, floating: Bool = false, tile: CGRect? = nil) {
        self.id = id
        self.appName = appName
        self.bundleId = bundleId
        self.title = title
        self.floating = floating
        self.tile = tile
    }

    /// Its name for VoiceOver.
    public var spoken: String { title.isEmpty ? appName : "\(appName), \(title)" }

    /// Whether typed `text` finds it: in its app's name or its title, case and accents ignored. Empty finds every one.
    public func matches(_ text: String) -> Bool { FuzzyRanker.Filter(text).holds([appName, title]) }
}

/// One workspace as a desk: its name, its windows and how a window dropped on it would tile.
public struct OverviewDesk: Equatable, Sendable, Identifiable {
    public let workspace: String
    /// Its preset's name, else "Workspace N" (WorkspacePreset.unnamed's words).
    public let name: String
    /// The root's layout as the tiler names it: h_tiles, v_tiles, h_scrolling, h_stage.
    public let rootLayout: String
    /// Its preset while Keep this layout rebuilds it on each window that comes (WorkspaceArrangement's auto).
    public let preset: LayoutPreset?
    /// Its monitor's room in points: the desk's shape.
    public let room: CGSize
    public let windows: [OverviewWindow]
    /// Every window's place in unit space: its tile; a tiled one without one goes in an even row after the tiled ones
    /// that have one (sharing the room with them when none has), a floating one without one in the middle, 40 % of it.
    public let places: [Int: CGRect]

    public var id: String { workspace }

    public init(workspace: String, name: String, rootLayout: String = "h_tiles", preset: LayoutPreset? = nil,
                room: CGSize = CGSize(width: 16, height: 10), windows: [OverviewWindow]) {
        self.workspace = workspace
        self.name = name
        self.rootLayout = rootLayout
        self.preset = preset
        self.room = room
        self.windows = windows
        places = Self.places(of: windows)
    }

    /// Its name and what is on it, for VoiceOver.
    public var spoken: String { "\(name), " + (windows.isEmpty ? "no windows" : windows.count == 1 ? "1 window" : "\(windows.count) windows") }

    /// How many of its windows typed `text` finds.
    public func matches(_ text: String) -> Int { windows.count { $0.matches(text) } }

    /// Its windows typed `text` finds, in reading order: left to right, then top to bottom.
    public func reading(_ text: String) -> [Int] {
        windows.filter { $0.matches(text) }.sorted { Self.reads(places[$0.id], before: places[$1.id]) }.map(\.id)
    }

    private static func places(of windows: [OverviewWindow]) -> [Int: CGRect] {
        var out: [Int: CGRect] = [:]
        let tiled = windows.filter { !$0.floating }, known = tiled.filter { $0.tile != nil }, unknown = tiled.filter { $0.tile == nil }
        // Known tiles squeezed left as the tiler squeezes a root that gains columns; the unknown ones in the room freed.
        let share = unknown.isEmpty ? 1 : CGFloat(known.count) / CGFloat(tiled.count)
        for window in known { out[window.id] = window.tile.map { squeeze($0, to: share, sideways: true) } }
        let width = (1 - share) / CGFloat(max(unknown.count, 1))
        for (i, window) in unknown.enumerated() {
            out[window.id] = CGRect(x: share + width * CGFloat(i), y: 0, width: width, height: 1)
        }
        for window in windows where window.floating {
            out[window.id] = window.tile ?? CGRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4)
        }
        return out
    }

    /// The desk while a window is held over it: where its own windows go and the slot the newcomer takes. The tiler binds
    /// a moved window last in the root (moveToWorkspace); a workspace its preset rebuilds takes it as the preset's last
    /// tile for one more window, the others keeping their open order (read back from where they sit, as the preset's
    /// tree reads them: Centred main and Sven's split read in another order than they open); any other root gains a last
    /// column (a row, for a vertical root) a share as wide as the others, which squeeze to make room.
    public func landing(of moved: Int) -> (places: [Int: CGRect], slot: CGRect) {
        let others = windows.filter { $0.id != moved }
        let placed = places.filter { $0.key != moved }
        let tiled = others.filter { !$0.floating }
        if let preset {
            let tiles = preset.tiles(tiled.count + 1, in: CGRect(origin: .zero, size: room)).map { Self.unit($0, in: room) }
            let reading = tiled.sorted { Self.reads(placed[$0.id], before: placed[$1.id]) }
            let opened = preset.reading(of: Array(reading.indices), in: room)
            var out = placed
            for (window, index) in zip(reading, opened) where index < tiles.count { out[window.id] = tiles[index] }
            return (out, tiles.last ?? CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        guard !tiled.isEmpty else { return (placed, CGRect(x: 0, y: 0, width: 1, height: 1)) }
        let sideways = rootLayout != "v_tiles"
        let columns = Set(tiled.compactMap { placed[$0.id].map { ((sideways ? $0.minX : $0.minY) * 1000).rounded() } }).count
        let share = CGFloat(max(columns, 1)) / CGFloat(max(columns, 1) + 1)
        var out = placed
        for window in tiled { out[window.id] = placed[window.id].map { Self.squeeze($0, to: share, sideways: sideways) } }
        let slot = sideways ? CGRect(x: share, y: 0, width: 1 - share, height: 1) : CGRect(x: 0, y: share, width: 1, height: 1 - share)
        return (out, slot)
    }

    /// `rect` with the room it spans along one axis squeezed into the first `share` of it.
    static func squeeze(_ rect: CGRect, to share: CGFloat, sideways: Bool) -> CGRect {
        sideways ? CGRect(x: rect.minX * share, y: rect.minY, width: rect.width * share, height: rect.height)
                 : CGRect(x: rect.minX, y: rect.minY * share, width: rect.width, height: rect.height * share)
    }

    /// A unit-space `unit` laid into `frame`.
    public static func lay(_ unit: CGRect, in frame: CGRect) -> CGRect {
        CGRect(x: frame.minX + unit.minX * frame.width, y: frame.minY + unit.minY * frame.height,
               width: unit.width * frame.width, height: unit.height * frame.height)
    }

    static func unit(_ rect: CGRect, in room: CGSize) -> CGRect {
        CGRect(x: rect.minX / room.width, y: rect.minY / room.height, width: rect.width / room.width, height: rect.height / room.height)
    }

    /// Left to right, then top to bottom; a window with no place reads last.
    static func reads(_ a: CGRect?, before b: CGRect?) -> Bool {
        guard let a else { return false }
        guard let b else { return true }
        return abs(a.minX - b.minX) > 0.001 ? a.minX < b.minX : a.minY < b.minY
    }
}

/// The overview's reading of the tiler: every kept workspace as a desk.
public enum WorkspaceOverview {
    /// The desks for `kept` workspaces, in their order: each one's windows from `windows` (the tiler's listing; minimized,
    /// fullscreen and hidden apps' windows left out), their tiles from `tiles`, its name from `names` (else "Workspace N")
    /// and its preset from `layouts` while Keep this layout is on.
    public static func desks(kept: [String], windows: [AeroWindow], tiles: [AeroWorkspaceTiles], names: [String: String] = [:],
                             layouts: [String: WorkspaceLayout] = [:], room fallback: CGSize = CGSize(width: 16, height: 10)) -> [OverviewDesk] {
        kept.map { workspace in
            let listing = tiles.first { $0.workspace == workspace }
            let placed = Dictionary(listing?.windows.map { ($0.id, $0) } ?? [], uniquingKeysWith: { first, _ in first })
            // The tiler's tree order, the listing's; windows the listing lacks follow in the window list's order.
            let shown = windows.filter { $0.workspace == workspace && Self.shows($0) }
            let byId = Dictionary(shown.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let ordered = (listing?.windows ?? []).compactMap { byId[$0.id] } + shown.filter { placed[$0.id] == nil }
            let room = listing.map { CGSize(width: $0.width, height: $0.height) }.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil } ?? fallback
            let layout = layouts[workspace]
            return OverviewDesk(
                workspace: workspace, name: names[workspace] ?? WorkspacePreset.unnamed(workspace), rootLayout: listing?.rootLayout ?? "h_tiles",
                preset: layout?.auto == true ? layout?.preset.flatMap { $0 == .scrolling || $0 == .stage ? nil : $0 } : nil,
                room: room,
                windows: ordered.map { w in
                    OverviewWindow(id: w.id, appName: w.appName, bundleId: w.bundleId, title: w.title,
                                   floating: placed[w.id]?.floating ?? w.isFloating, tile: placed[w.id]?.rect)
                })
        }
    }

    /// A window the overview draws: one Pilot tiles or floats, never one macOS holds (minimized, fullscreen, hidden app).
    static func shows(_ window: AeroWindow) -> Bool {
        !window.isMinimized && !window.layout.hasPrefix("macos_") && !window.layout.hasPrefix("NULL")
    }

    /// `places` (unit space) laid into `area` at the room's shape `room`, centred and as large as fits, each tile then
    /// inset by `gap` on every side: the focused workspace's windows as tiled, spaced apart.
    public static func spread(_ places: [Int: CGRect], room: CGSize, in area: CGRect, gap: CGFloat) -> [Int: CGRect] {
        guard room.width > 0, room.height > 0, area.width > 0, area.height > 0 else { return [:] }
        let scale = min(area.width / room.width, area.height / room.height)
        let size = CGSize(width: room.width * scale, height: room.height * scale)
        let frame = CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
        return places.mapValues { unit in
            let r = OverviewDesk.lay(unit, in: frame)
            return r.width > gap * 4 && r.height > gap * 4 ? r.insetBy(dx: gap, dy: gap) : r
        }
    }

    /// The workspace whose windows show while `text` filters: `picked` while it has a match (or nothing is typed), else
    /// the first in the desks' order that has one, else `picked`.
    public static func shown(matching text: String, in desks: [OverviewDesk], picked: String) -> String {
        guard !text.isEmpty, desks.first(where: { $0.workspace == picked })?.matches(text) ?? 0 == 0 else { return picked }
        return desks.first { $0.matches(text) > 0 }?.workspace ?? picked
    }

    /// The row (`sideways`) or column the arrows walk along while they pass over windows lying on one another.
    public struct Lane: Equatable, Sendable {
        let rect: CGRect
        let sideways: Bool
    }

    /// The window an arrow goes to from `current`, by the drawn `rects` of the windows in `order` (their reading order):
    /// one whose middle lies that way and which shares some of `current`'s row (its column, for up and down), the nearest
    /// middle first, then the one sharing most; with none in the row, the nearest wholly past `current`; nil at the edge.
    /// Windows on one another whose middles are level (a stack, a float on a tile's centre) are walked one by one, right
    /// and down from the one sharing most of the row, left and up back. A window lying on `current` (a floating one) is
    /// stepped onto and then over: the `lane` handed back holds the row left, and the next arrow along it carries on to
    /// the window beyond, so a float in the middle hides none. Not `WindowGeometry.nearest`, which passes over a covered
    /// window. A heap of five floats can still, rarely, keep one from the arrows; typing its name selects it.
    public static func next(_ way: Direction, from current: Int, lane: Lane? = nil, in rects: [Int: CGRect], order: [Int]) -> (id: Int, lane: Lane?)? {
        guard let from = rects[current], let at = order.firstIndex(of: current) else { return nil }
        // Every way read as "right": the axis it moves along, then the one across it.
        let turned: (CGRect) -> CGRect = { r in
            switch way {
            case .right: r
            case .left: CGRect(x: -r.maxX, y: r.minY, width: r.width, height: r.height)
            case .down: CGRect(x: r.minY, y: r.minX, width: r.height, height: r.width)
            case .up: CGRect(x: -r.maxY, y: r.minX, width: r.height, height: r.width)
            }
        }
        let sideways = way == .left || way == .right, onward = way == .right || way == .down
        let row = lane.flatMap { $0.sideways == sideways ? $0.rect : nil } ?? from
        let a = turned(from), across = turned(row)
        let share: (CGRect) -> CGFloat = { (min(across.maxY, $0.maxY) - max(across.minY, $0.minY)).rounded() }
        var best: (id: Int, rank: [CGFloat])?
        for (i, id) in order.enumerated() where id != current {
            guard let b = rects[id].map(turned) else { continue }
            let ahead = b.midX - a.midX, shared = share(b), gap = max(0, b.minX - a.maxX).rounded()
            let rank: [CGFloat]
            if abs(ahead) < 1 {
                // Level with `current` and on it: the next in the walk over them, or the one before for left and up.
                let here = [-share(a), CGFloat(at)], there = [-shared, CGFloat(i)]
                guard shared > 0, b.intersects(a), onward ? here.lexicographicallyPrecedes(there) : there.lexicographicallyPrecedes(here) else { continue }
                rank = [0, 0] + (onward ? there : there.map { -$0 })
            } else if ahead > 0, shared > 0 {
                // In the row: the nearest middle, so nothing between is passed over, whether it lies on `current` or not.
                rank = [0, ahead.rounded(), -shared, CGFloat(onward ? i : -i)]
            } else if ahead > 0, b.minX >= a.maxX - 1 {
                rank = [1, gap - shared, CGFloat(abs(i - at))]
            } else {
                continue
            }
            if best.map({ rank.lexicographicallyPrecedes($0.rank) }) ?? true { best = (id, rank) }
        }
        return best.map { best in (best.id, rects[best.id]?.intersects(from) == true ? Lane(rect: row, sideways: sideways) : nil) }
    }
}
