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
        let go = { (way: Direction, from: Int) in WorkspaceOverview.next(way, from: from, in: rects, order: order) }
        #expect(go(.right, 1) == 2 && go(.right, 2) == 4 && go(.right, 3) == 6 && go(.right, 4) == nil)
        #expect(go(.left, 5) == 2 && go(.left, 6) == 3 && go(.left, 3) == 1 && go(.left, 1) == nil)
        #expect(go(.down, 2) == 3 && go(.down, 4) == 5 && go(.down, 6) == nil && go(.down, 1) == nil)
        #expect(go(.up, 3) == 2 && go(.up, 6) == 5 && go(.up, 2) == nil)
        // Among the filter's matches alone: past the ones left out, and to one off the row when none shares it.
        #expect(WorkspaceOverview.next(.right, from: 1, in: rects, order: [1, 6]) == 6)
        #expect(WorkspaceOverview.next(.down, from: 4, in: rects, order: [3, 4]) == 3)
        #expect(WorkspaceOverview.next(.up, from: 3, in: rects, order: [3, 4]) == 4)
    }

    @Test("windows on one spot, and one floating in the middle of another, are all reached")
    func arrowsOverlapping() {
        let full = CGRect(x: 0, y: 0, width: 100, height: 100)
        let stack = [1: full, 2: full, 3: full]
        #expect(WorkspaceOverview.next(.right, from: 1, in: stack, order: [1, 2, 3]) == 2)
        #expect(WorkspaceOverview.next(.right, from: 2, in: stack, order: [1, 2, 3]) == 3)
        #expect(WorkspaceOverview.next(.left, from: 3, in: stack, order: [1, 2, 3]) == 2)
        let floating = [1: full, 2: CGRect(x: 30, y: 30, width: 40, height: 40)]
        #expect(WorkspaceOverview.next(.down, from: 1, in: floating, order: [1, 2]) == 2)
        #expect(WorkspaceOverview.next(.up, from: 2, in: floating, order: [1, 2]) == 1)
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
