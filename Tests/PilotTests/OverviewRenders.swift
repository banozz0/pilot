#if DEBUG
import AppKit
import Foundation
@testable import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// The workspace overview drawn offscreen (spec workspace-overview T7), beside design B's stills: Void, Sven's 3440 × 1440
/// at 1x, at rest, filtered and mid-drag, with the shelf renders' mock windows as stills. Also prints what the stills
/// hold and the process footprint before, while drawn and after the release (the cost the spec names). Opt-in:
/// `CFFIXED_USER_HOME=<tmp> PILOT_RENDER_DIR=<tmp> swift test --filter OverviewRenders`.
extension SharedLook {
@MainActor
@Suite("Overview renders")
struct OverviewRenders {
    nonisolated static let enabled = ShelfRenderKit.vars["PILOT_RENDER_DIR"] != nil && ShelfRenderKit.vars["CFFIXED_USER_HOME"] != nil
    static let size = CGSize(width: 3440, height: 1440)
    static let room = CGSize(width: 3440, height: 1400)

    static func window(_ id: Int, _ app: String, _ bundle: String, _ title: String, _ tile: CGRect) -> OverviewWindow {
        OverviewWindow(id: id, appName: app, bundleId: bundle, title: title, tile: tile)
    }

    /// Five desks as the design's: Code, Pilot (focused, laid out as B's), Notes, Read and an empty fifth.
    static let desks: [OverviewDesk] = {
        let third = 1.0 / 3
        let pilot = [
            window(101, "Zed", "dev.zed.Zed", "Overview.swift — pilot", CGRect(x: 0, y: 0, width: third, height: 1)),
            window(102, "Safari", "com.apple.Safari", "Capturing screen content in macOS", CGRect(x: third, y: 0, width: third, height: 0.6)),
            window(103, "Safari", "com.apple.Safari", "Overview: drag a window onto a workspace #412", CGRect(x: third, y: 0.6, width: third, height: 0.4)),
            window(104, "Ghostty", "com.mitchellh.ghostty", "~/code/pilot — swift build", CGRect(x: 2 * third, y: 0, width: third, height: 0.4)),
            window(105, "Notes", "com.apple.Notes", "Shelf ideas", CGRect(x: 2 * third, y: 0.4, width: third, height: 0.3)),
            window(106, "Finder", "com.apple.finder", "Downloads", CGRect(x: 2 * third, y: 0.7, width: third, height: 0.3)),
        ]
        return [
            OverviewDesk(workspace: "1", name: "Code", room: room, windows: [
                window(201, "Zed", "dev.zed.Zed", "main.swift", CGRect(x: 0, y: 0, width: 0.66, height: 1)),
                window(202, "Ghostty", "com.mitchellh.ghostty", "zsh", CGRect(x: 0.66, y: 0, width: 0.34, height: 1))]),
            OverviewDesk(workspace: "2", name: "Pilot", room: room, windows: pilot),
            OverviewDesk(workspace: "3", name: "Notes", room: room, windows: [
                window(301, "Notes", "com.apple.Notes", "Week", CGRect(x: 0, y: 0, width: 0.5, height: 1)),
                window(302, "Obsidian", "md.obsidian", "Vault", CGRect(x: 0.5, y: 0, width: 0.5, height: 1))]),
            OverviewDesk(workspace: "4", name: "Read", room: room, windows: [
                window(401, "Safari", "com.apple.Safari", "Read later", CGRect(x: 0, y: 0, width: 0.6, height: 1)),
                window(402, "Music", "com.apple.Music", "Now playing", CGRect(x: 0.6, y: 0, width: 0.4, height: 1))]),
            OverviewDesk(workspace: "5", name: "Workspace 5", room: room, windows: []),
        ]
    }()

    /// Each window's still: a shelf render's mock window of its kind, as ScreenCaptureKit would hand it over.
    static func stills() -> [Int: ShelfStill] {
        let kinds: [Int: Int] = [101: 11, 102: 21, 103: 22, 104: 42, 105: 31, 106: 41, 201: 11, 202: 42, 301: 31, 302: 21, 401: 23, 402: 41]
        return kinds.compactMapValues { source in
            ShelfRenderKit.sources[source].flatMap { ShelfStill(capture: $0, width: min($0.width, 1100)) }
        }
    }

    @Test("Void at 3440 × 1440: at rest, two arrows on, desk 4 shown from desk 2, filtered by saf, Ghostty held over desk 1", .enabled(if: enabled))
    func desks() async throws {
        let home = try #require(ShelfRenderKit.vars["CFFIXED_USER_HOME"])
        try #require((NSHomeDirectory() as NSString).resolvingSymlinksInPath == (home as NSString).resolvingSymlinksInPath,
                     "the home directory did not move; refusing to draw on Sven's data")
        let dir = URL(fileURLWithPath: try #require(ShelfRenderKit.vars["PILOT_RENDER_DIR"])).appendingPathComponent("overview")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        testApp()
        DisplayFaces.directory = LookThemeTests.fonts
        DisplayFaces.register()
        let look = Look.shared
        let saved = (look.style, look.themeID, look.glass)
        defer { (look.style, look.themeID, look.glass) = saved }
        (look.style, look.themeID, look.glass) = (.instrument, "void", false)

        let before = ProcessCost.now()
        let model = OverviewController(tiler: TilerService(engine: TilerFixture(folder: URL(filePath: NSTemporaryDirectory()).appending(path: "overview-renders-none")), tip: { _ in }), names: { _ in nil }, layout: { _ in .unset },
                                       pictures: OverviewPictures(capture: SCShelfCapture()))
        model.pictures.seed(Self.stills())
        let view = { OverviewView(model: model).styled(.overlay).pilotTheme() }
        model.seed(Self.desks, focused: "2", size: Self.size)
        try ShelfRenderKit.write(#require(snapshot(drawing: view(), scale: 1)), dir.appendingPathComponent("rest.png"))
        model.step(.right)
        model.step(.right)
        try ShelfRenderKit.write(#require(snapshot(drawing: view(), scale: 1)), dir.appendingPathComponent("selected.png"))
        model.number("4")
        try ShelfRenderKit.write(#require(snapshot(drawing: view(), scale: 1)), dir.appendingPathComponent("shown.png"))
        model.seed(Self.desks, focused: "2", size: Self.size, filter: "saf")
        try ShelfRenderKit.write(#require(snapshot(drawing: view(), scale: 1)), dir.appendingPathComponent("filter.png"))
        let deskOne = OverviewController.deskFrames(5, room: Self.room, in: Self.size)[0]
        model.seed(Self.desks, focused: "2", size: Self.size, drag: (104, CGPoint(x: deskOne.minX + deskOne.width * 0.3, y: deskOne.midY + 10)), target: "1")
        try ShelfRenderKit.write(#require(snapshot(drawing: view(), scale: 1)), dir.appendingPathComponent("drag.png"))
        // What Pilot itself would hold for these desks: each still at its drawn pixels, 4 bytes each, at 1x and 2x.
        model.seed(Self.desks, focused: "2", size: Self.size)
        let drawn = Array(model.spread().values) + Array(model.deskTiles().values)
        let kb1 = drawn.reduce(0) { $0 + Int($1.width * $1.height) * 4 } / 1024
        print("OVERVIEW-STILLS count=\(drawn.count) pilotKB@1x=\(kb1) pilotKB@2x=\(kb1 * 4)")
        let open = ProcessCost.now()
        let held = model.pictures.held, kb = model.pictures.heldKB
        model.close()
        let after = ProcessCost.now()
        print("OVERVIEW-COST stills=\(held) heldKB=\(kb) footprint before=\(before.megabytes) drawn=\(open.megabytes) released=\(after.megabytes) heldAfter=\(model.pictures.held)")
        #expect(model.pictures.held == 0)
    }
}
}

#endif
