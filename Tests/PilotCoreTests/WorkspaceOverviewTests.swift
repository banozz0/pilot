import CoreGraphics
import Foundation
import Testing
@testable import PilotCore

/// The workspace overview's model (spec workspace-overview T1): desks from the tiler's listings, the filter's counts, the
/// spread and where a dropped window lands.
@Suite("Workspace overview")
struct WorkspaceOverviewTests {
    static func window(_ id: Int, _ app: String, _ workspace: String, title: String = "", layout: String = "h_tiles") -> AeroWindow {
        AeroWindow(id: id, appName: app, bundleId: "b.\(app)", pid: 1, workspace: workspace, monitorId: 1, layout: layout, title: title)
    }

    static let windows = [
        window(1, "Zed", "1", title: "Overview.swift"), window(2, "Safari", "2", title: "Capturing screen content"),
        window(3, "Safari", "2", title: "Pull request 412"), window(4, "Ghostty", "2"), window(5, "Safari", "4", title: "Read"),
        window(6, "Notes", "3", layout: "macos_native_minimized"),
    ]

    static let tiles = [
        AeroWorkspaceTiles(workspace: "2", rootLayout: "h_tiles", width: 3440, height: 1400, windows: [
            .init(id: 2, floating: false, rect: CGRect(x: 0, y: 0, width: 0.5, height: 1)),
            .init(id: 3, floating: false, rect: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)),
            .init(id: 4, floating: false, rect: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)),
        ]),
    ]

    @Test("every kept workspace is a desk, named, with its windows; a minimized one is left out")
    func desks() {
        let desks = WorkspaceOverview.desks(kept: ["1", "2", "3", "4", "5"], windows: Self.windows, tiles: Self.tiles, names: ["1": "Code"])
        #expect(desks.map(\.name) == ["Code", "Workspace 2", "Workspace 3", "Workspace 4", "Workspace 5"])
        #expect(desks.map { $0.windows.map(\.id) } == [[1], [2, 3, 4], [], [5], []])
        #expect(desks[1].room == CGSize(width: 3440, height: 1400))
    }

    @Test("the filter finds app names and titles, and each desk counts its matches")
    func filter() {
        let desks = WorkspaceOverview.desks(kept: ["1", "2", "4"], windows: Self.windows, tiles: Self.tiles)
        #expect(desks.map { $0.matches("saf") } == [0, 2, 1])
        #expect(desks.map { $0.matches("OVERVIEW") } == [1, 0, 0])
        #expect(desks.map { $0.matches("") } == [1, 3, 1])
        #expect(desks[1].reading("saf") == [2, 3])
        #expect(WorkspaceOverview.shown(matching: "saf", in: desks, picked: "2") == "2")
        #expect(WorkspaceOverview.shown(matching: "read", in: desks, picked: "2") == "4")
        #expect(WorkspaceOverview.shown(matching: "nothing", in: desks, picked: "2") == "2")
        #expect(WorkspaceOverview.shown(matching: "", in: desks, picked: "3") == "3")
    }

    @Test("an arrow goes to the nearest window that way in the same row or column, the most shared first; at the edge nowhere")
    func arrows() {
        // Three columns: one tall; a tall over a short; three rows. 7 floats over the first column's right half.
        let rects = [1: CGRect(x: 0, y: 0, width: 100, height: 100), 2: CGRect(x: 110, y: 0, width: 100, height: 55),
                     3: CGRect(x: 110, y: 65, width: 100, height: 35), 4: CGRect(x: 220, y: 0, width: 100, height: 30),
                     5: CGRect(x: 220, y: 35, width: 100, height: 30), 6: CGRect(x: 220, y: 70, width: 100, height: 30)]
        let order = [1, 2, 3, 4, 5, 6]
        let go = { (way: Direction, from: Int) in WorkspaceOverview.next(way, from: from, in: rects, order: order)?.id }
        #expect(go(.right, 1) == 2 && go(.right, 2) == 4 && go(.right, 3) == 6 && go(.right, 4) == nil)
        #expect(go(.left, 5) == 2 && go(.left, 6) == 3 && go(.left, 3) == 1 && go(.left, 1) == nil)
        #expect(go(.down, 2) == 3 && go(.down, 4) == 5 && go(.down, 6) == nil && go(.down, 1) == nil)
        #expect(go(.up, 3) == 2 && go(.up, 6) == 5 && go(.up, 2) == nil)
        // Among the filter's matches alone: past the ones left out, and to one off the row when none shares it.
        #expect(WorkspaceOverview.next(.right, from: 1, in: rects, order: [1, 6])?.id == 6)
        #expect(WorkspaceOverview.next(.down, from: 4, in: rects, order: [3, 4])?.id == 3)
        #expect(WorkspaceOverview.next(.up, from: 3, in: rects, order: [3, 4])?.id == 4)
    }

    /// Whether the arrows get from every window of `rects` to every other, each arrow carrying on from the last one's lane.
    static func reached(_ rects: [Int: CGRect], order: [Int]) -> Bool {
        struct Step: Hashable { let id: Int, lane: CGRect?, sideways: Bool? }
        return order.allSatisfy { start in
            var seen: Set<Step> = [], next: [(id: Int, lane: WorkspaceOverview.Lane?)] = [(start, nil)]
            while let at = next.popLast() {
                guard seen.insert(Step(id: at.id, lane: at.lane?.rect, sideways: at.lane?.sideways)).inserted else { continue }
                next += Direction.allCases.compactMap { WorkspaceOverview.next($0, from: at.id, lane: at.lane, in: rects, order: order) }
            }
            return Set(seen.map(\.id)) == Set(order)
        }
    }

    @Test("from every window the arrows reach every other: each preset's tiles and none, with floats over them, all and as a filter leaves them")
    func reachable() {
        let room = CGSize(width: 1600, height: 1000)
        let centre = CGRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4), off = CGRect(x: 0.2, y: 0.25, width: 0.45, height: 0.4)
        let small = CGRect(x: 0.05, y: 0.6, width: 0.15, height: 0.2)
        // Two that touch at a corner, and one apart from both (review round 2).
        let corners = [CGRect(x: 0, y: 0, width: 0.5, height: 0.5), CGRect(x: 0.45, y: 0.45, width: 0.5, height: 0.5), CGRect(x: 0.55, y: 0.15, width: 0.2, height: 0.27)]
        for (preset, count) in LayoutPreset.allCases.flatMap({ preset in (0...6).map { (preset, $0) } }) {
            let tiles = count == 0 ? [] : preset.tiles(count, in: CGRect(origin: .zero, size: room)).map { OverviewDesk.unit($0, in: room) }
            for floats in [[], [centre], [off], [small], [centre, off], [centre, centre], [off, small], [centre, off, small], corners] {
                let desk = OverviewDesk(workspace: "1", name: "", room: room, windows: (tiles + floats).enumerated().map { i, tile in
                    OverviewWindow(id: i, appName: "", bundleId: "", title: "", floating: i >= count, tile: tile)
                })
                let rects = WorkspaceOverview.spread(desk.places, room: room, in: CGRect(origin: .zero, size: room), gap: 13), order = desk.reading("")
                // Every window, then the matches a filter could leave: each one gone in turn, and every second one.
                for matches in [order] + order.map({ gone in order.filter { $0 != gone } }) + [order.filter { $0 % 2 == 0 }] {
                    #expect(Self.reached(rects, order: matches), "\(preset) \(count) tiles, floats \(floats), of \(matches)")
                }
            }
        }
    }

    @Test("and so they do over 2,000 made-up layouts, their windows lined up as snapped ones are")
    func reachableAnywhere() {
        var seed: UInt64 = 20_261_221
        func roll(_ below: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(below))
        }
        let room = CGSize(width: 1600, height: 1000), whole = CGRect(origin: .zero, size: room)
        for _ in 0..<2000 {
            let preset = LayoutPreset.allCases[roll(LayoutPreset.allCases.count)], count = roll(7), steps = [10, 12, 20][roll(3)]
            let tiles = count == 0 ? [] : preset.tiles(count, in: whole).map { OverviewDesk.unit($0, in: room) }
            let floats = (0..<(roll(5) + (count == 0 ? 1 : 0))).map { _ in
                let w = 1 + roll(steps / 2), h = 1 + roll(steps / 2), by = CGFloat(steps)
                return CGRect(x: CGFloat(roll(steps - w + 1)) / by, y: CGFloat(roll(steps - h + 1)) / by, width: CGFloat(w) / by, height: CGFloat(h) / by)
            }
            let desk = OverviewDesk(workspace: "1", name: "", room: room, windows: (tiles + floats).enumerated().map { i, tile in
                OverviewWindow(id: i, appName: "", bundleId: "", title: "", floating: i >= count, tile: tile)
            })
            let rects = WorkspaceOverview.spread(desk.places, room: room, in: whole, gap: 13), order = desk.reading("")
            for matches in [order, order.filter { _ in roll(3) > 0 }] {
                #expect(Self.reached(rects, order: matches), "\(preset) \(count) tiles, floats \(floats), of \(matches)")
            }
        }
    }

    @Test("windows on one spot, and one floating in the middle of another, are all reached")
    func arrowsOverlapping() {
        let full = CGRect(x: 0, y: 0, width: 100, height: 100)
        let stack = [1: full, 2: full, 3: full]
        #expect(WorkspaceOverview.next(.right, from: 1, in: stack, order: [1, 2, 3])?.id == 2)
        #expect(WorkspaceOverview.next(.right, from: 2, in: stack, order: [1, 2, 3])?.id == 3)
        #expect(WorkspaceOverview.next(.left, from: 3, in: stack, order: [1, 2, 3])?.id == 2)
        let floating = [1: full, 2: CGRect(x: 30, y: 30, width: 40, height: 40)]
        #expect(WorkspaceOverview.next(.down, from: 1, in: floating, order: [1, 2])?.id == 2)
        #expect(WorkspaceOverview.next(.up, from: 2, in: floating, order: [1, 2])?.id == 1)
        // Onto it and back, the lane carried, though both have one middle.
        for (there, back) in [(Direction.down, Direction.up), (.right, .left)] {
            let on = WorkspaceOverview.next(there, from: 1, in: floating, order: [1, 2])
            #expect(on?.id == 2 && WorkspaceOverview.next(back, from: 2, lane: on?.lane, in: floating, order: [1, 2])?.id == 1)
        }
        // A float over a grid of four: right goes onto it, right again on along the row left; the other way from it is its own.
        let grid = [1: CGRect(x: 0, y: 0, width: 50, height: 50), 2: CGRect(x: 0, y: 50, width: 50, height: 50), 3: CGRect(x: 50, y: 0, width: 50, height: 50),
                    4: CGRect(x: 50, y: 50, width: 50, height: 50), 5: CGRect(x: 30, y: 30, width: 40, height: 40)]
        let order = [1, 2, 5, 3, 4]
        for (from, way, to) in [(1, Direction.right, 3), (2, .right, 4), (3, .down, 4), (4, .left, 2), (4, .up, 3)] {
            let float = WorkspaceOverview.next(way, from: from, in: grid, order: order)
            #expect(float?.id == 5)
            #expect(WorkspaceOverview.next(way, from: 5, lane: float?.lane, in: grid, order: order)?.id == to)
        }
    }

    @Test("windows without a tile share the room after the tiled ones")
    func places() {
        let desk = OverviewDesk(workspace: "1", name: "Code", windows: [
            OverviewWindow(id: 1, appName: "A", bundleId: "a", title: "", tile: CGRect(x: 0, y: 0, width: 1, height: 1)),
            OverviewWindow(id: 2, appName: "B", bundleId: "b", title: ""),
            OverviewWindow(id: 3, appName: "C", bundleId: "c", title: "", floating: true),
        ])
        let places = desk.places
        #expect(places[1] == CGRect(x: 0, y: 0, width: 0.5, height: 1))
        #expect(places[2] == CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        #expect(places[3] == CGRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4))
    }

    @Test("a drop on a plain tree takes a new last column, the others squeezed; a preset takes its last tile")
    func landing() {
        let desk = WorkspaceOverview.desks(kept: ["2"], windows: Self.windows, tiles: Self.tiles)[0]
        let plain = desk.landing(of: 1)
        #expect(abs(plain.slot.minX - 2.0 / 3) < 1e-9 && abs(plain.slot.width - 1.0 / 3) < 1e-9 && plain.slot.height == 1)
        #expect(abs((plain.places[2]?.width ?? 0) - 1.0 / 3) < 1e-9 && plain.places[2]?.minX == 0)
        let rows = OverviewDesk(workspace: "2", name: "", rootLayout: "v_tiles", room: desk.room, windows: desk.windows)
        #expect(rows.landing(of: 1).slot.minY > 0.5)
        let grid = OverviewDesk(workspace: "2", name: "", preset: .grid, room: desk.room, windows: desk.windows).landing(of: 1)
        #expect(grid.slot == CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
        #expect(Set(grid.places.values).count == 3)
        // A window already on the desk is not counted twice.
        #expect(desk.landing(of: 4).places[4] == nil)
    }

    @Test("the spread keeps the room's shape, centred, each tile inset by the gap")
    func spread() {
        let out = WorkspaceOverview.spread([1: CGRect(x: 0, y: 0, width: 0.5, height: 1)], room: CGSize(width: 200, height: 100),
                                           in: CGRect(x: 0, y: 0, width: 400, height: 400), gap: 10)
        #expect(out[1] == CGRect(x: 10, y: 110, width: 180, height: 180))
    }
}
