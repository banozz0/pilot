#if DEBUG
import AppKit
import Clipboard
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// Auto-redact and Blur's Text only (story 195) on the editor's billing page: OCR is faked from the page's own runs, each
/// word measured in the face it is drawn in, as pilot-text would box it.
extension SharedLook {
@MainActor
@Suite("Capture redact")
struct CaptureRedactTests {
    /// What pilot-text would read off CaptureFixture's page: a line a run, each word boxed.
    static var read: [ReadLine] {
        let size = CaptureFixture.size
        func unit(_ r: CGRect) -> CGRect { CGRect(x: r.minX / size.width, y: r.minY / size.height, width: r.width / size.width, height: r.height / size.height) }
        return CaptureFixture.runs.map { run in
            let words = ReadLine.wordRanges(run.text).map { range -> CGRect in
                let before = (String(run.text[..<range.lowerBound]) as NSString).size(withAttributes: [.font: run.font]).width
                let word = (String(run.text[range]) as NSString).size(withAttributes: [.font: run.font])
                return unit(CGRect(x: run.at.x + before, y: run.at.y, width: word.width, height: word.height))
            }
            return ReadLine(text: run.text, box: unit(run.rect), words: words)
        }
    }

    static func model(_ capture: CGImage, accent: UInt32 = 0x3A7BF2, dark: Bool = true) -> EditorModel {
        let model = EditorModel(image: capture, scale: 2, accent: accent, dark: dark)
        model.readCapture = { Self.read }
        return model
    }

    /// Waits for the model's read to come back, on the main run loop.
    static func settle(_ model: EditorModel) async {
        for _ in 0..<200 where model.finding { try? await Task.sleep(for: .milliseconds(5)) }
        try? await Task.sleep(for: .milliseconds(5))
    }

    static func boxes(_ model: EditorModel) -> [CGRect] {
        model.document.marks.compactMap { if case .box(let r, _) = $0.kind { r } else { nil } }
    }

    @Test("Redact covers the page's email and live key, a mark each in one undo step, and a second press adds none")
    func redact() async throws {
        let model = Self.model(try #require(CaptureFixture.image()))
        model.redactSensitive()
        await Self.settle(model)
        let covers = Self.boxes(model)
        #expect(covers.count == 2)
        #expect(covers.contains { $0.contains(CaptureFixture.run("maya.lind@northwind.studio").rect.insetBy(dx: 1, dy: 1)) })
        #expect(covers.contains { $0.contains(CaptureFixture.run("nw_live_7f3a9c2e81d4b6a0f5e2c9d7").rect.insetBy(dx: 1, dy: 1)) })
        #expect(model.tool == .select)
        #expect(model.hint == "Covered 1 email, 1 key")

        model.redactSensitive()
        await Self.settle(model)
        #expect(Self.boxes(model).count == 2)
        #expect(model.hint == "Everything sensitive is already covered")

        // One away with a click and ⌫; the rest stay. Undo brings it back, a second undo takes both.
        let email = CaptureFixture.run("maya.lind@northwind.studio").rect
        model.begin(CGPoint(x: email.midX, y: email.midY)); model.end(CGPoint(x: email.midX, y: email.midY))
        #expect(model.key(.delete))
        #expect(Self.boxes(model).count == 1)
        model.undo()
        #expect(Self.boxes(model).count == 2)
        model.undo()
        #expect(Self.boxes(model).isEmpty)
    }

    @Test("Text only blurs the lines inside the drag and nothing else; an area without text adds nothing")
    func textOnly() async throws {
        let model = Self.model(try #require(CaptureFixture.image()))
        model.pick(.blur)
        model.setTextOnly(true)
        let card = CaptureFixture.planCard
        model.begin(CGPoint(x: card.minX, y: card.minY)); model.end(CGPoint(x: card.maxX, y: card.maxY))
        await Self.settle(model)
        let mark = try #require(model.document.marks.first)
        guard case .blurText(let area, let boxes, false) = mark.kind else { Issue.record("not a text blur: \(mark.kind)"); return }
        #expect(area == card)
        // PRO PLAN, $12 / month, the renewal line and the two buttons' words: five lines, every box inside the card.
        #expect(boxes.count == 5)
        #expect(boxes.allSatisfy { card.insetBy(dx: -3, dy: -3).contains($0) })

        model.begin(CGPoint(x: 300, y: 411)); model.end(CGPoint(x: 500, y: 428))
        await Self.settle(model)
        #expect(model.document.marks.count == 1)
        #expect(model.hint == "No text in that area")
    }

    @Test("A read that fails says so: Redact and a Text only drag never claim there was nothing to cover; the next press reads again")
    func failedRead() async throws {
        let model = Self.model(try #require(CaptureFixture.image()))
        var reads = 0
        model.readCapture = { reads += 1; return nil }
        model.redactSensitive()
        await Self.settle(model)
        #expect(model.hint == "Couldn't read the text")
        #expect(Self.boxes(model).isEmpty)
        model.pick(.blur)
        model.setTextOnly(true)
        let card = CaptureFixture.planCard
        model.begin(CGPoint(x: card.minX, y: card.minY)); model.end(CGPoint(x: card.maxX, y: card.maxY))
        await Self.settle(model)
        #expect(model.document.marks.isEmpty)
        #expect(model.hint == "Couldn't read the text")
        #expect(reads >= 2, "a failed read is not kept")
    }

}
}
#endif
