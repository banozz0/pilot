import AppKit
@testable import Clipboard
import Foundation
import PilotCore
import Testing
@testable import Pilot

/// The clipboard's image text read in pilot-text, the child that takes Vision's memory with it (story 142, 2026-10-11).
@Suite("Clipboard image text in pilot-text")
struct HelperTextTests {
    private final class Marker {}
    /// The PilotText binary SwiftPM built next to this test bundle.
    static let built = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appending(path: "PilotText").path

    @Test("Its box lines read back as the boxes written; a line that is not four numbers is skipped")
    func boxLines() {
        let boxes = [CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.05), CGRect(x: 0.15127950001936, y: 0.111296, width: 0.0291, height: 0.0228)]
        #expect(BoxLines.boxes(BoxLines.text(boxes)) == boxes)
        #expect(BoxLines.boxes("0.1 0.2 0.3 0.05\nnoise\n") == [boxes[0]])
        #expect(BoxLines.boxes("").isEmpty)
    }

    @Test("Without the helper in the bundle Vision reads in this process; a helper that fails throws, never no text")
    func fallbackAndFailure() async {
        #expect(HelperText.standard is VisionText)
        // A helper that exits non-zero gives no boxes, and Pilot carries on.
        await #expect(throws: (any Error).self) { try await HelperText(helper: "/usr/bin/false").text(in: Data([1, 2, 3])) }
        #expect(await HelperText(helper: "/usr/bin/false").boxes(of: ["x"], in: Data([1, 2, 3])).isEmpty)
    }

    @Test("A picture whose read failed is not stored as one with no text (W100: two were on 2026-12-24)")
    @MainActor func failedReadIsNotEmpty() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "HelperTextTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try ClipboardStore(path: folder.appending(path: "clipboard.sqlite"))
        try store.add(ClipItem(kind: .image, text: "", contents: [["public.png": Data([1])]], sourceApp: nil))
        await ClipboardOCR(store: store, recognizer: HelperText(helper: "/usr/bin/false")).read()
        #expect(try store.recent().map(\.recognised) == [nil])
    }

    @Test("pilot-text exits with an error when Vision cannot read a picture, and prints nothing for it (W100)")
    func visionFailure() async throws {
        // A home that takes no files, so Vision cannot keep the model it compiles and fails at once, as it does when macOS
        // deletes the model on a full disk.
        let home = FileManager.default.temporaryDirectory.appending(path: "HelperTextTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o555])
        defer { try? FileManager.default.removeItem(at: home) }
        let image = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Packaging/dmg/background.png").path
        for (mode, input) in [("text", try Data(contentsOf: URL(filePath: image))), ("batch", try JSONEncoder().encode(image) + Data("\n".utf8))] {
            await #expect(throws: ChildProcess.Failure.self, "\(mode)") {
                try await ChildProcess.run(Self.built, [mode], environment: ["CFFIXED_USER_HOME": home.path], input: input, timeout: .seconds(60))
            }
        }
    }

    /// Vision compiles its model on a new binary's first image (a minute or more), so this runs on request.
    @Test("The helper reads a rendered image's words and a searched word's box as Vision does",
          .enabled(if: ProcessInfo.processInfo.environment["PILOT_RENDER_OCR"] == "1"))
    func reads() async throws {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 160, bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 800, height: 160).fill()
        ("Pilot clipboard 42" as NSString).draw(at: NSPoint(x: 40, y: 50),
                                                withAttributes: [.font: NSFont.systemFont(ofSize: 56), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        let png = try #require(rep.representation(using: .png, properties: [:]))
        #expect(FileManager.default.isExecutableFile(atPath: Self.built))
        let helper = HelperText(helper: Self.built)
        #expect(try await helper.text(in: png) == "Pilot clipboard 42")
        let boxes = await helper.boxes(of: ["CLIP"], in: png)
        let box = try #require(boxes.first)
        #expect(boxes.count == 1)
        #expect(box.minX > 0.15 && box.maxX < 0.6 && box.minY > 0.1 && box.maxY < 0.9)
    }
}
