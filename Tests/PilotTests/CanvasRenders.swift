#if DEBUG
import AppKit
import Foundation
import PilotCore
import Testing
@testable import Pilot

/// A canvas's picture in each style (spec canvas, Q8): the same marks on Whiteboard, Sketch and Custom with dots, as
/// Copy as image and Export draw them, for Sven's eye. Opt-in like the other renders:
/// `CFFIXED_USER_HOME=<fresh dir> PILOT_RENDER_DIR=<fresh dir> swift test --filter CanvasRenders`
@MainActor
@Suite("Canvas renders")
struct CanvasRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment

    @Test("A canvas draws in Whiteboard, Sketch and Custom",
          .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil))
    func render() throws {
        let dir = URL(fileURLWithPath: try #require(Self.env["PILOT_RENDER_DIR"])).appendingPathComponent("canvas")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let marks: [[String: Any]] = [
            ["kind": "rectangle", "x": 0.0, "y": 0.0, "width": 220.0, "height": 120.0],
            ["kind": "ellipse", "x": 300.0, "y": 10.0, "width": 160.0, "height": 100.0, "filled": true],
            ["kind": "diamond", "x": 540.0, "y": 0.0, "width": 140.0, "height": 120.0],
            ["kind": "arrow", "x": 220.0, "y": 60.0, "x2": 300.0, "y2": 60.0],
            ["kind": "line", "x": 0.0, "y": 200.0, "x2": 680.0, "y2": 200.0],
            ["kind": "text", "x": 20.0, "y": 240.0, "text": "Plan for Monday"],
        ]
        for look in CanvasStyle.Look.allCases {
            let style = CanvasStyle.preset(look)
            let made = marks.compactMap { CanvasMarks.mark($0, colour: style.ink) }
            #expect(made.count == marks.count)
            var page = MarkupDocument(size: CGSize(width: 1, height: 1), marks: [])
            for mark in made { _ = page.add(mark.kind, colour: mark.colour, size: mark.size, face: mark.face) }
            let file = CanvasFile(id: "R\(look.rawValue)", title: look.name, created: Date(), style: style, marks: page.marks)
            let image = try #require(CanvasRender.picture(file, picture: nil, scale: 2))
            try #require(CanvasRender.png(image)).write(to: dir.appendingPathComponent("canvas-\(look.rawValue).png"))
        }
    }

    /// The window as it opens (spec canvas T3): title, tool pill on top, the canvas, the footer; then with ⌘K's list and
    /// with Style… up; on Sketch and on Whiteboard. Laid out offscreen, never shown.
    @Test("The canvas window, its ⌘K list and Style…",
          .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil))
    func window() async throws {
        testApp()
        let dir = URL(fileURLWithPath: try #require(Self.env["PILOT_RENDER_DIR"])).appendingPathComponent("canvas")
        let store = CanvasStore(folder: dir.appendingPathComponent("canvases"))
        for look in [CanvasStyle.Look.sketch, .whiteboard] {
            let style = CanvasStyle.preset(look)
            let marks: [[String: Any]] = [
                ["kind": "rectangle", "x": 0.0, "y": 0.0, "width": 220.0, "height": 120.0],
                ["kind": "diamond", "x": 300.0, "y": 0.0, "width": 140.0, "height": 120.0],
                ["kind": "arrow", "x": 220.0, "y": 60.0, "x2": 300.0, "y2": 60.0],
                ["kind": "text", "x": 20.0, "y": 180.0, "text": "Plan for Monday"],
            ]
            var page = MarkupDocument(size: CGSize(width: 1, height: 1), marks: [])
            for mark in marks.compactMap({ CanvasMarks.mark($0, colour: style.ink) }) {
                _ = page.add(mark.kind, colour: mark.colour, size: mark.size, face: mark.face)
            }
            let made = try store.create(title: "Plan \(look.name)", style: style, marks: page.marks)
            let controller = CanvasWindowController(store: store, url: made.url, file: made.file, screen: nil)
            controller.show(offscreen: true)
            defer { controller.window.close() }
            for (name, panel) in [("", nil), ("-actions", CanvasChrome.Panel.actions), ("-style", .style)] as [(String, CanvasChrome.Panel?)] {
                controller.chrome.panel = panel
                try await Task.sleep(for: .milliseconds(200))
                let content = try #require(controller.window.contentView)
                content.layoutSubtreeIfNeeded()
                let rep = try #require(snapshot(content, scale: 2))
                try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("window-\(look.rawValue)\(name).png"))
            }
        }
    }

    /// T4's far marks: groups at (−5000, −5000) and (5000, 5000), the whole canvas at 50%.
    @Test("Far marks at 50%", .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil))
    func far() throws {
        let dir = URL(fileURLWithPath: try #require(Self.env["PILOT_RENDER_DIR"])).appendingPathComponent("canvas")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let style = CanvasStyle.whiteboard
        var page = MarkupDocument(size: CGSize(width: 1, height: 1), marks: [])
        for (x, y) in [(-5000.0, -5000.0), (5000.0, 5000.0)] {
            for spec in [["kind": "rectangle", "x": x, "y": y, "width": 600.0, "height": 400.0] as [String: Any],
                         ["kind": "text", "x": x + 40, "y": y + 160, "text": "(\(Int(x)), \(Int(y)))"]] {
                let mark = try #require(CanvasMarks.mark(spec, colour: style.ink))
                _ = page.add(mark.kind, colour: mark.colour, size: mark.size, face: mark.face)
            }
        }
        let file = CanvasFile(id: "Rfar", title: "Far", created: Date(), style: style, marks: page.marks)
        let image = try #require(CanvasRender.picture(file, picture: nil, scale: 0.5))
        try #require(CanvasRender.png(image)).write(to: dir.appendingPathComponent("far-50.png"))
    }
}
#endif
