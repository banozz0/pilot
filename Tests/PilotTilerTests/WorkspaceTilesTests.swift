@testable import PilotCore
@testable import PilotTiler
import Testing

/// The workspace overview's read (spec workspace-overview T2): a hidden workspace's desk is drawn from the tiles its
/// windows were last laid out in, which hiding in the corner keeps (only the frame goes).
extension TilerTreeTests {
    @MainActor
    @Suite
    struct WorkspaceTilesTests {
        @Test func aHiddenWorkspaceKeepsItsLastTiles() async throws {
            let shown = try Workspace.get(byName: name).with {
                try $0.rootTilingContainer.with { root in
                    try TestWindow.new(id: 1, parent: root)
                    try TestWindow.new(id: 2, parent: root)
                }
            }
            #expect(shown.focusWorkspace())
            try await shown.layoutWorkspace()
            #expect(Workspace.get(byName: "other").focusWorkspace())
            // As hideInCorner leaves them: the frame gone, the tile kept.
            for id in [UInt32(1), 2] { Window.get(byId: id)?.lastAppliedLayoutPhysicalRect = nil }

            let tiles = try AeroWorkspaceTiles.parse(await perform(.listTiles))
            let row = try #require(tiles.first { $0.workspace == name })
            #expect(row.rootLayout == "h_tiles")
            #expect(row.windows.map(\.id) == [1, 2])
            let rects = row.windows.compactMap(\.rect)
            #expect(rects.count == 2)
            #expect(rects.allSatisfy { abs($0.width - 0.5) < 0.01 && abs($0.height - 1) < 0.01 })
            #expect(rects[0].minX < rects[1].minX)
        }
    }
}
