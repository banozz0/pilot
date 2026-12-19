import Foundation
import Testing
@testable import PilotCore

/// File rings (spec better-rings): how rings.json gains and keeps them, and a wedge that does not take the files in hand.
@Suite("File rings")
struct FileRingsTests {
    private func load(_ json: String) throws(Rings.LoadError) -> Rings { try Rings(json: Data(json.utf8)) }

    @Test("A version 4 file keeps its rings and gains the seven file rings, one on a free id where a ring of its own has it")
    func upgrade() throws {
        let rings = try load(#"{"version": 4, "rings": [{"id": "images", "name": "My images", "slices": []}]}"#)
        #expect(rings.rings.map(\.id).contains("images"))
        #expect(rings.ring(id: "images")?.name == "My images")
        #expect(rings.fileRings.compactMap(\.files) == FileRingKind.allCases)
        #expect(rings.fileRing(.images)?.id == "images-2")
    }

    @Test("A file ring of an unknown kind, a second of one kind or a copy on its id makes the file unreadable, so it is never written over")
    func refuses() {
        #expect(throws: Rings.LoadError.self) {
            try load(#"{"version": 5, "rings": [{"id": "pdfs", "name": "PDFs", "files": "pdfs", "slices": []}, {"id": "pdfs", "name": "PDFs", "files": "pdfs", "slices": []}]}"#)
        }
        #expect(throws: Rings.LoadError.self) { try load(#"{"version": 5, "rings": [{"id": "x", "name": "X", "files": "spreadsheets", "slices": []}]}"#) }
        #expect(throws: Rings.LoadError.self) {
            try load(#"{"version": 5, "rings": [{"id": "a", "name": "A", "files": "pdfs", "slices": []}, {"id": "b", "name": "B", "files": "pdfs", "slices": []}]}"#)
        }
    }

    @Test("A version 5 file missing a kind's file ring gets Pilot's back")
    func refills() throws {
        let rings = try load(#"{"version": 5, "rings": [{"id": "pdfs", "name": "PDFs", "files": "pdfs", "slices": []}]}"#)
        #expect(rings.fileRings.compactMap(\.files).sorted { $0.rawValue < $1.rawValue } == FileRingKind.allCases.sorted { $0.rawValue < $1.rawValue })
        #expect(rings.fileRing(.pdfs)?.count == 0, "the listed ring keeps its own wedges")
    }

    @Test("A dimmed wedge runs nothing on release and is not runnable; a lit one runs")
    func dims() throws {
        let ring = Ring(id: "f", name: "F", files: .images, slices: [RingSlice("file.compress:small"), RingSlice("file.quickLook")])
        var session = RingSession(wheel: [ring])
        session.dims = ["file.compress:small"]
        session.pick(path: [], place: 0)
        #expect(session.release(held: 1, flickRuns: true) == .stay)
        #expect(session.runnable == nil)
        session.pick(path: [], place: 1)
        #expect(session.release(held: 1, flickRuns: true) == .run("file.quickLook"))
        #expect(session.runnable == "file.quickLook")
    }
}
