import CoreGraphics
import Foundation
import PilotCore
import Testing

/// A canvas file (spec canvas T1, Q8): what is saved reads back the same, and a file this version wrote keeps loading in
/// every later build, since Sven's drawings live in it.
@Suite("Canvas file")
struct CanvasFileTests {
    @Test("Every kind of mark, the style and the view read back the same")
    func roundTrip() throws {
        let marks = [
            Mark(id: 1, kind: .arrow(from: CGPoint(x: 1, y: 2), to: CGPoint(x: 30, y: 40), curved: true), colour: 0xF0443A, size: 3),
            Mark(id: 2, kind: .rect(CGRect(x: -50, y: -20, width: 100, height: 60), filled: false), colour: 0x3A7BF2, size: 2),
            Mark(id: 3, kind: .text("Hello\ncanvas", at: CGPoint(x: 5, y: 6), pill: false), colour: 0xFFFFFF, size: 4,
                 face: TextFace(family: .marker, points: 28, bold: false, italic: true)),
            Mark(id: 4, kind: .pen([CGPoint(x: 0, y: 0), CGPoint(x: 1.5, y: 2.25)]), colour: 0x2FB566, size: 5),
            Mark(id: 5, kind: .step(2, at: CGPoint(x: 9, y: 9)), colour: 0xF5A524, size: 1),
        ]
        var file = CanvasFile(id: "A1", title: "19 Dec 26", created: Date(timeIntervalSince1970: 1_800_000_000),
                              style: .custom, marks: marks, view: CanvasViewport(offset: CGPoint(x: -100, y: 40), zoom: 1.5))
        file.marks[0].bend = CGPoint(x: 3, y: -4)
        let back = try CanvasFile.decoded(file.encoded())
        #expect(back == file)
    }

    /// Written by version 1 (2026-12-19). Never edit this text: change the reader instead, so an old canvas still opens.
    static let version1 = """
    {"created":"2026-12-19T01:00:00Z","edited":"2026-12-19T01:05:00Z","format":"pilot-canvas","id":"0D7E","marks":[\
    {"colour":15745082,"face":{"bold":true,"family":"system","italic":false},"id":1,"kind":{"rect":{"_0":[[10,20],[100,50]],\
    "filled":false}},"layer":{"capture":{}},"size":2},{"colour":16777215,"face":{"bold":true,"family":"marker","italic":false,\
    "points":24},"id":2,"kind":{"text":{"_0":"Plan","at":[12,80],"pill":false}},"layer":{"capture":{}},"size":3}],\
    "style":{"ground":1184536,"look":"sketch","pattern":"none","sketchy":true},"title":"ignored","version":1,\
    "view":{"offset":[-200,-100],"zoom":1}}
    """

    @Test("A version 1 file loads, its title taken from its file's name")
    func versionOneLoads() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "canvas-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CanvasStore(folder: folder)
        try store.make()
        let url = folder.appending(path: "Plan.pilotcanvas")
        try Data(Self.version1.utf8).write(to: url)
        let file = try store.load(url)
        #expect(file.title == "Plan")
        #expect(file.style == .sketch)
        #expect(file.marks.map(\.kind) == [.rect(CGRect(x: 10, y: 20, width: 100, height: 50), filled: false),
                                          .text("Plan", at: CGPoint(x: 12, y: 80), pill: false)])
        #expect(file.marks[1].face.family == .marker)
        #expect(store.list().map(\.title) == ["Plan"])
    }
}
