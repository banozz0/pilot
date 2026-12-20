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
}
#endif
