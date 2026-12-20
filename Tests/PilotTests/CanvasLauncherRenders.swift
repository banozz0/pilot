#if DEBUG
import AppKit
import Foundation
import PilotCore
import Testing
@testable import Pilot

extension SharedLook {
/// The launcher's Canvases branch (spec canvas, decision 13): the list beside the chosen canvas's preview. Opt-in like the
/// other renders, and in the shared look suite since it sets the theme:
/// `CFFIXED_USER_HOME=<fresh dir> PILOT_RENDER_DIR=<fresh dir> swift test --filter CanvasLauncherRenders`
@MainActor
@Suite("Canvas launcher renders")
struct CanvasLauncherRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment

    /// The launcher's Canvases branch in Hub, Sven's look (spec canvas, decision 13): a canvas chosen, then New canvas;
    /// dark and light. Its canvases go to the test run's own folder, with the pictures their windows would leave.
    @Test("The Canvases branch in the launcher", .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil))
    func render() async throws {
        let home = try #require(Self.env["CFFIXED_USER_HOME"])
        let moved = URL(filePath: NSHomeDirectory()).resolvingSymlinksInPath().path == URL(filePath: home).resolvingSymlinksInPath().path
        try #require(moved, "the home directory did not move (\(NSHomeDirectory())); refusing to touch Sven's data")
        testApp()
        let store = CanvasStore()
        let own = store.folder.resolvingSymlinksInPath().path.hasPrefix(URL(filePath: home).resolvingSymlinksInPath().path)
        try #require(own, "the canvas folder is not the run's own: \(store.folder.path)")
        try? FileManager.default.removeItem(at: store.folder)
        let drawings: [(String, CanvasStyle.Look, [[String: Any]])] = [
            ("Launch plan", .sketch, [
                ["kind": "rectangle", "x": 0.0, "y": 0.0, "width": 220.0, "height": 120.0],
                ["kind": "diamond", "x": 300.0, "y": 0.0, "width": 140.0, "height": 120.0],
                ["kind": "arrow", "x": 220.0, "y": 60.0, "x2": 300.0, "y2": 60.0],
                ["kind": "text", "x": 20.0, "y": 180.0, "text": "Ship on Friday"]]),
            ("20 Dec 26", .whiteboard, [
                ["kind": "ellipse", "x": 0.0, "y": 0.0, "width": 160.0, "height": 160.0],
                ["kind": "line", "x": 200.0, "y": 80.0, "x2": 420.0, "y2": 80.0],
                ["kind": "text", "x": 220.0, "y": 100.0, "text": "notes"]]),
            ("Sign-in flow", .custom, [
                ["kind": "rectangle", "x": 0.0, "y": 0.0, "width": 140.0, "height": 80.0],
                ["kind": "rectangle", "x": 220.0, "y": 0.0, "width": 140.0, "height": 80.0],
                ["kind": "rectangle", "x": 440.0, "y": 0.0, "width": 140.0, "height": 80.0],
                ["kind": "arrow", "x": 140.0, "y": 40.0, "x2": 220.0, "y2": 40.0],
                ["kind": "arrow", "x": 360.0, "y": 40.0, "x2": 440.0, "y2": 40.0]]),
        ]
        for (n, (title, look, marks)) in drawings.enumerated() {
            let style = CanvasStyle.preset(look)
            var page = MarkupDocument(size: CGSize(width: 1, height: 1), marks: [])
            for mark in marks.compactMap({ CanvasMarks.mark($0, colour: style.ink) }) {
                _ = page.add(mark.kind, colour: mark.colour, size: mark.size, face: mark.face)
            }
            let made = try store.create(title: title, style: style, now: Date().addingTimeInterval(Double(-n) * 7_200), marks: page.marks)
            try FileManager.default.createDirectory(at: store.previews, withIntermediateDirectories: true)
            let picture = try #require(CanvasRender.picture(made.file, picture: nil, scale: 1, maxSide: CanvasRender.previewSide))
            try #require(CanvasRender.png(picture)).write(to: store.preview(made.file.id))
        }
        let look = Look.shared
        let (style, theme, glass) = (look.style, look.themeID, look.glass)
        defer { look.style = style; look.themeID = theme; look.glass = glass }
        look.style = .instrument
        // Solid, as the other menu renders: glass draws grey offscreen.
        look.glass = false
        for themeID in ["tokyo-night", "porcelain"] {
            look.themeID = themeID
            let dir = URL(fileURLWithPath: try #require(Self.env["PILOT_RENDER_DIR"])).appendingPathComponent("canvas")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // Column (LineMenu) hosts the same pane: once, dark.
            let shown: [(String, Int, LauncherLook)] = themeID == "porcelain" ? [("", 1, .hub), ("-new", 0, .hub)]
                : [("", 1, .hub), ("-new", 0, .hub), ("-column", 1, .column)]
            for (name, row, launcherLook) in shown {
                var nav = MenuNavigator(entries: [], branch: .canvases, hub: launcherLook == .hub)
                nav.provide(.action, home: .canvases, CanvasLauncher.rows())
                nav.point(at: row)
                let model = MenuModel(nav: nav)
                model.look = launcherLook
                model.ownKey = "Hyper+Space"
                try await SharedLook.LineMenuRenders.render(model, "launcher-\(themeID == "porcelain" ? "light" : "dark")\(name)", in: dir, wait: 3)
            }
        }
    }
}
}
#endif
