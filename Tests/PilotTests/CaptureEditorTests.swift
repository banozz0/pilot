import AppKit
import Foundation
import PilotCore
import Testing
@testable import Pilot

/// The capture editor's behaviour on its model (spec `capture.html` CP6, CP7), no window: the number keys pick tools,
/// a drag draws with the picked one, text is typed then kept, ⌘Z undoes, Escape asks twice when there are marks,
/// Return is Done, the select tool moves a mark and the slider resizes it, and the export is the crop's size.
@MainActor
@Suite("Capture editor")
struct CaptureEditorTests {
    static func model() -> EditorModel {
        EditorModel(image: CaptureGrabTests.image(400, 300), scale: 2, accent: 0x3CD2DB, dark: true)
    }

    /// 2x: white, with a blue button from (20, 10) to (60, 30) in points, top left origin.
    static func page() -> CGImage {
        let w = 200, h = 100
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 40, y: h - 60, width: 80, height: 40))
        return ctx.makeImage()!
    }

    @Test("1 to 9, 0, C and F pick tools; other letters are not the editor's")
    func keysPickTools() {
        let m = Self.model()
        #expect(m.key(.char("3")) && m.tool == .rect)
        #expect(m.key(.char("0")) && m.tool == .box)
        #expect(m.key(.char("c")) && m.tool == .crop)
        #expect(m.key(.char("f")) && m.tool == .spotlight)
        #expect(!m.key(.char("q")))
    }

    @Test("A drag draws with the picked tool in its colour, size and style; a click leaves no shape")
    func drag() {
        let m = Self.model()
        m.pick(.ellipse); m.setStyle(1); m.setColour(3); m.setSize(7)
        m.begin(CGPoint(x: 10, y: 10)); m.drag(CGPoint(x: 40, y: 30)); m.end(CGPoint(x: 60, y: 50))
        #expect(m.document.marks.count == 1)
        #expect(m.document.marks[0].kind == .ellipse(CGRect(x: 10, y: 10, width: 50, height: 40), filled: true))
        #expect(m.document.marks[0].colour == EditorModel.green && m.document.marks[0].size == 7)
        m.begin(CGPoint(x: 80, y: 80)); m.end(CGPoint(x: 81, y: 81))
        #expect(m.document.marks.count == 1, "a click is no shape")
    }

    @Test("Text is typed into its mark and kept on Return; an empty one is dropped; keys go to the field meanwhile")
    func text() {
        let m = Self.model()
        m.pick(.text)
        m.begin(CGPoint(x: 20, y: 40))
        #expect(m.typing != nil)
        #expect(!m.key(.char("3")), "a digit typed into the text, not a tool")
        m.typed = "Look here"
        #expect(m.key(.enter))
        #expect(m.typing == nil)
        guard case .text("Look here", _, _) = m.document.marks.first?.kind else { Issue.record("no text mark"); return }
        m.begin(CGPoint(x: 20, y: 80))
        _ = m.key(.escape)
        #expect(m.document.marks.count == 1, "the empty one went")
    }

    @Test("A text picked with Select is typed into again on Return, its face, size and colour kept")
    func textEditedAgain() {
        let m = Self.model()
        m.pick(.text); m.setColour(3); m.setSize(7)
        m.begin(CGPoint(x: 20, y: 40))
        m.typed = "Look here"
        _ = m.key(.enter)
        let before = m.document.marks[0]
        m.pick(.select)
        m.begin(CGPoint(x: 25, y: 40)); m.end(CGPoint(x: 25, y: 40))
        #expect(m.selected == before.id)
        #expect(m.key(.enter))
        #expect(m.typing == before.id, "Return on a picked text edits it, not Done")
        #expect(m.typed == "Look here")
        m.typed = "Look there"
        _ = m.key(.enter)
        let after = m.document.marks[0]
        guard case .text("Look there", _, _) = after.kind else { Issue.record("text not changed: \(after.kind)"); return }
        #expect(after.colour == before.colour && after.size == before.size && after.face == before.face)
        m.clicks = 2
        m.begin(CGPoint(x: 25, y: 40))
        #expect(m.typing == before.id && m.typed == "Look there", "a double-click with Select types into it again")
        m.clicks = 1
        m.pick(.text)
        m.begin(CGPoint(x: 25, y: 40))
        #expect(m.typing == before.id && m.document.marks.count == 1, "a click with Text on a text types into it, no new one")
    }

    @Test("⌘Z undoes and ⌘⇧Z redoes")
    func undo() {
        let m = Self.model()
        m.pick(.step)
        m.begin(CGPoint(x: 10, y: 10)); m.end(CGPoint(x: 10, y: 10))
        #expect(m.document.marks.count == 1)
        #expect(m.key(.char("z", command: true)))
        #expect(m.document.marks.isEmpty)
        #expect(m.key(.char("z", command: true, shift: true)))
        #expect(m.document.marks.count == 1)
    }

    @Test("Escape cancels at once with no marks; with marks it warns first, then cancels")
    func escape() {
        var outcomes: [EditorModel.Outcome] = []
        let clean = Self.model()
        clean.finish = { outcomes.append($0) }
        _ = clean.key(.escape)
        #expect(outcomes == [.cancel])
        outcomes = []
        let marked = Self.model()
        marked.finish = { outcomes.append($0) }
        marked.pick(.step); marked.begin(.zero); marked.end(.zero)
        _ = marked.key(.escape)
        #expect(outcomes.isEmpty && marked.hint == "Press Esc again to throw away your marks")
        _ = marked.key(.escape)
        #expect(outcomes == [.cancel])
    }

    @Test("Return is Done, ⌘C copies and ⌘S saves a copy, each saying so")
    func outcomes() {
        var outcomes: [EditorModel.Outcome] = []
        let m = Self.model()
        m.finish = { outcomes.append($0) }
        _ = m.key(.char("c", command: true))
        #expect(m.hint == "Copied")
        _ = m.key(.char("s", command: true))
        #expect(m.hint == "Saved a copy")
        _ = m.key(.enter)
        #expect(outcomes == [.copy, .saveCopy, .done])
    }

    @Test("The select tool moves a mark, the slider resizes it, Delete removes it")
    func select() {
        let m = Self.model()
        m.pick(.rect)
        m.begin(CGPoint(x: 10, y: 10)); m.end(CGPoint(x: 50, y: 50))
        m.pick(.select)
        m.begin(CGPoint(x: 10, y: 30)); m.drag(CGPoint(x: 40, y: 40)); m.end(CGPoint(x: 50, y: 50))
        #expect(m.document.marks[0].kind == .rect(CGRect(x: 50, y: 30, width: 40, height: 40), filled: false))
        m.setSize(9)
        #expect(m.document.marks[0].size == 9)
        #expect(m.key(.delete))
        #expect(m.document.marks.isEmpty)
    }

    @Test("The export is the crop's size at the capture's pixels, and the capture itself when nothing changed")
    func export() async {
        let m = Self.model()
        let plain = await m.export()
        #expect(plain === m.image)
        m.pick(.crop)
        m.begin(CGPoint(x: 10, y: 20)); m.end(CGPoint(x: 110, y: 70))
        #expect(m.exportSize == CGSize(width: 200, height: 100))
        let cropped = await m.export()
        #expect(cropped?.width == 200 && cropped?.height == 100)
    }

    @Test("Saving a copy goes beside the capture as its name plus ' edited', never over a file")
    func copyName() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "editor-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Capture 2026-10-16 at 14.03.22.png")
        let png = Data("png".utf8)
        let first = PilotCapture.write(png, near: file, in: folder, suffix: " edited")
        let second = PilotCapture.write(png, near: file, in: folder, suffix: " edited")
        #expect(first?.lastPathComponent == "Capture 2026-10-16 at 14.03.22 edited.png")
        #expect(second?.lastPathComponent == "Capture 2026-10-16 at 14.03.22 edited 2.png")
    }

    @Test("The ruler: a click stamps the two lines across the colour under it; a drag stamps its own length")
    func ruler() async {
        let m = EditorModel(image: Self.page(), scale: 2, accent: 0x3CD2DB, dark: true)
        m.pick(.ruler)
        await CaptureGrabTests.settle { m.hover(CGPoint(x: 30, y: 20)); return !m.hovering.isEmpty }
        #expect(m.hovering.map(\Mark.kind) == [Mark.Kind.measure(from: CGPoint(x: 20, y: 20.25), to: CGPoint(x: 60, y: 20.25), points: false),
                                           .measure(from: CGPoint(x: 30.25, y: 10), to: CGPoint(x: 30.25, y: 30), points: false)])
        m.begin(CGPoint(x: 30, y: 20)); m.end(CGPoint(x: 30, y: 20))
        #expect(m.document.marks.count == 2)
        m.begin(CGPoint(x: 0, y: 40)); m.drag(CGPoint(x: 50, y: 40)); m.end(CGPoint(x: 90, y: 40))
        #expect(m.document.marks.last?.kind == Mark.Kind.measure(from: CGPoint(x: 0, y: 40), to: CGPoint(x: 90, y: 40), points: false))
    }

    @Test("The backdrop: picked with nothing selected, it pads the export, maps clicks through its preview, and comes off")
    func backdrop() {
        let m = Self.model()
        m.pick(.select)
        m.setBackdrop(Backdrop(fill: .gradient([0xF7B267, 0xF25F5C])))
        m.setBackdrop { $0.pad = 40 }
        #expect(m.document.backdrop?.fill == .gradient([0xF7B267, 0xF25F5C]) && m.document.backdrop?.pad == 40)
        #expect(m.exportSize == CGSize(width: 400 + 160, height: 300 + 160))
        let p = CGPoint(x: 37, y: 81)
        let back = m.capturePoint(m.canvasPoint(p))
        #expect(abs(back.x - p.x) < 0.001 && abs(back.y - p.y) < 0.001, "a click lands where it shows")
        #expect(m.preview.k < 1)
        m.setBackdrop { $0.ratio = .wide }
        #expect(m.exportSize == CGSize(width: 818, height: 460), "16:9 grows the canvas")
        let wide = m.capturePoint(m.canvasPoint(p))
        #expect(abs(wide.x - p.x) < 0.001 && abs(wide.y - p.y) < 0.001, "a click lands where it shows in a ratio")
        m.setBackdrop(nil)
        #expect(m.document.backdrop == nil && m.capturePoint(p) == p)
    }

    @Test("The editors' opening size is one whatever the capture's shape (the capture editor's most), never narrower than its tools (build 76)")
    func layout() {
        let tokens = StyleTokens.of(.instrument, theme: .designed[0])
        // A thin strip on Sven's 3440 × 1440 screen (visible 3440 × 1410) gets the same window as any capture.
        let open = EditorLayout.opening(room: CGSize(width: 3440, height: 1410), least: EditorLayout.least)
        #expect(open.width == 1600 && abs(open.height - 987) < 0.01)
        let room = EditorLayout.room(in: open, tokens: tokens).size
        let inside = CGSize(width: room.width - 2 * EditorLayout.margin, height: room.height - 2 * EditorLayout.margin)
        #expect(EditorLayout.fit(CGSize(width: 1345, height: 380), inside: inside) == 1)
        #expect(EditorLayout.fit(CGSize(width: 3000, height: 1000), inside: inside) < 0.6)
        let laptop = CGSize(width: 1200, height: 800)
        #expect(EditorLayout.opening(room: laptop, least: EditorLayout.least) == CGSize(width: EditorLayout.minWidth, height: EditorLayout.minHeight))
        // A dragged size wins, held to the screen and over the smallest.
        #expect(EditorLayout.opening(room: laptop, least: EditorLayout.least, saved: CGSize(width: 1150, height: 900)) == CGSize(width: 1150, height: 760))
    }

    @Test("The editor opens over the area captured, sized to its picture, inside the top bar and the dock (Sven, 2026-12-08)")
    func placement() {
        let tokens = StyleTokens.of(.instrument, theme: .designed[0])
        // Sven's 3440 × 1440 ultrawide, its top bar and dock left clear; AppKit's coordinates, y up.
        let usable = CGRect(x: 0, y: 70, width: 3440, height: 1330)
        // A 713 × 344 area of the right-hand window, as in his screenshot: the editor sits over it, not across the seam.
        let right = CGRect(x: 2380, y: 700, width: 713, height: 344)
        let over = EditorLayout.placement(content: right.size, over: right, in: usable, tokens: tokens)
        #expect(abs(over.midX - right.midX) < 0.5 && abs(over.midY - right.midY) < 0.5, "centred on the capture, not the screen: \(over)")
        #expect(over.size == EditorLayout.least, "a small capture gets the smallest window, not 70 % of the screen")
        // Sized to the picture with its chrome, up to the most it opens at.
        let mid = CGSize(width: 1300, height: 700)
        let sized = EditorLayout.placement(content: mid, over: nil, in: usable, tokens: tokens).size
        #expect(sized.width == mid.width + 2 * EditorLayout.margin)
        let room = EditorLayout.room(in: sized, tokens: tokens).size
        #expect(EditorLayout.fit(mid, inside: CGSize(width: room.width - 2 * EditorLayout.margin, height: room.height - 2 * EditorLayout.margin)) == 1,
                "the picture shows whole at actual size")
        // A capture at an edge: the window stays on the screen, clear of the top bar and the dock.
        let corner = CGRect(x: 10, y: 75, width: 300, height: 200)
        let held = EditorLayout.placement(content: corner.size, over: corner, in: usable, tokens: tokens)
        #expect(held.minX == usable.minX && held.minY == usable.minY)
        let top = CGRect(x: 3200, y: 1300, width: 200, height: 90)
        let high = EditorLayout.placement(content: top.size, over: top, in: usable, tokens: tokens)
        #expect(high.maxX == usable.maxX && high.maxY == usable.maxY)
        // The whole screen, or no capture rect: the most it opens at, centred on the usable area.
        let whole = EditorLayout.placement(content: CGSize(width: 3440, height: 1440), over: nil, in: usable, tokens: tokens)
        #expect(whole.size == EditorLayout.opening(room: usable.size, least: EditorLayout.least))
        #expect(abs(whole.midX - usable.midX) < 0.5 && abs(whole.midY - usable.midY) < 0.5)
        // The area's place on the screens comes from its grab: pixels from the display's top left, flipped to AppKit's y up.
        let still = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        let grab = CaptureGrab(image: still, taken: CGRect(x: 4760, y: 600, width: 1426, height: 688), scale: 2, display: CGPoint(x: -1440, y: 0))
        #expect(grab.takenOnScreen(primary: 1440) == CGRect(x: 940, y: 796, width: 713, height: 344))
        #expect(CaptureGrab(image: still, taken: .zero, scale: 1).takenOnScreen(primary: 1440) == nil)
    }

    @Test("The editor, the video editor and the viewer resize from an 8 pt band at every edge and corner, never under their least size")
    func resizeBand() throws {
        CaptureEditor.onScreen = false; VideoEditor.onScreen = false; ImageViewer.onScreen = false
        defer {
            CaptureEditor.closeAll(); ImageViewer.closeAll()
            NSApp.windows.compactMap { $0 as? VideoEditorPanel }.filter { $0.model?.url.lastPathComponent.hasPrefix("Resize band ") == true }.forEach(VideoEditor.close)
            CaptureEditor.onScreen = true; VideoEditor.onScreen = true; ImageViewer.onScreen = true
        }
        // Only the windows this test opens, by their own file or model: other suites' panels, open or closed and kept,
        // are in NSApp.windows too while the suites run in parallel.
        let id = UUID().uuidString
        let capture = URL(filePath: "/tmp/caps/Resize band \(id).png"), movie = URL(filePath: "/tmp/caps/Resize band \(id).mov")
        CaptureEditor.show(CaptureGrabTests.image(800, 600), scale: 2, file: capture, capture: .shared)
        VideoEditor.open(movie)
        let picture = FileManager.default.temporaryDirectory.appending(path: "resize-band-\(id).png")
        defer { try? FileManager.default.removeItem(at: picture) }
        try NSBitmapImageRep(cgImage: CaptureGrabTests.image(400, 300)).representation(using: .png, properties: [:])!.write(to: picture)
        let viewer = try #require(ImageViewer.show(picture))
        let editor = try #require(NSApp.windows.compactMap { $0 as? EditorPanel }.first { $0.file == capture })
        let video = try #require(NSApp.windows.compactMap { $0 as? VideoEditorPanel }.first { $0.model?.url == movie })
        let shown = try #require(NSApp.windows.compactMap { $0 as? ImageViewerPanel }.first { $0.model === viewer })
        let windows: [any EdgeBandWindow] = [editor, video, shown]
        for panel in windows {
            let size = panel.frame.size, inset: CGFloat = 7, name = String(describing: type(of: panel))
            #expect(panel.styleMask.contains(.resizable) && panel.minSize.width >= 600, "\(name)")
            #expect(panel.acceptsMouseMovedEvents, "\(name): the edges' cursors show while Pilot is inactive")
            #expect(panel.grabbedEdges(at: CGPoint(x: inset, y: size.height / 2)) == .left, "\(name)")
            #expect(panel.grabbedEdges(at: CGPoint(x: size.width - inset, y: size.height / 2)) == .right, "\(name)")
            #expect(panel.grabbedEdges(at: CGPoint(x: size.width / 2, y: size.height - inset)) == .top, "\(name): over the top bar's drag area too")
            #expect(panel.grabbedEdges(at: CGPoint(x: size.width / 2, y: inset)) == .bottom, "\(name)")
            #expect(panel.grabbedEdges(at: CGPoint(x: size.width - inset, y: size.height - inset)) == [.top, .right], "\(name)")
            #expect(panel.grabbedEdges(at: CGPoint(x: inset, y: inset)) == [.bottom, .left], "\(name)")
            #expect(panel.grabbedEdges(at: CGPoint(x: 20, y: size.height / 2)) == nil, "\(name): past the band the content has the press")
        }
        #expect(editor.minSize == EditorLayout.least)
    }

    @Test("With the colour picker on, the loupe follows each move the editor window sees, and leaves off the canvas")
    func loupeFollowsWindowMoves() throws {
        // Sven on build 3676, "doesnt follow mouse": the loupe hides the pointer, and the canvas's SwiftUI hover then
        // heard 0 to 9 of the window's ~100 moves a second (loupe trace). An unshown window gets no SwiftUI hover at all.
        CaptureEditor.onScreen = false
        defer { CaptureEditor.closeAll(); CaptureEditor.onScreen = true }
        let capture = URL(filePath: "/tmp/caps/Loupe \(UUID().uuidString).png")
        CaptureEditor.show(CaptureGrabTests.image(800, 600), scale: 2, file: capture, capture: .shared)
        let panel = try #require(NSApp.windows.compactMap { $0 as? EditorPanel }.first { $0.file == capture })
        let model = try #require(panel.model), height = try #require(panel.contentView?.bounds.height)
        if model.room == .zero { model.setRoom(CGRect(x: 0, y: 60, width: panel.frame.width, height: height - 160)) }
        model.pick(.eyedropper)
        model.loadGridNow()
        func move(_ at: CGPoint) {
            panel.sendEvent(NSEvent.mouseEvent(with: .mouseMoved, location: at, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                               context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!)
        }
        let room = model.room, t = model.taken
        for d in [CGPoint(x: t.minX + 40, y: t.minY + 30), CGPoint(x: t.maxX - 40, y: t.maxY - 30), CGPoint(x: t.midX, y: t.midY)] {
            let r = model.roomPoint(d)
            move(CGPoint(x: room.minX + r.x, y: height - (room.minY + r.y)))
            let at = try #require(model.loupeAt, "a move over the capture at \(d) shows the loupe")
            #expect(abs(at.x - d.x) < 1 && abs(at.y - d.y) < 1, "the loupe at \(at), the pointer over \(d)")
        }
        move(CGPoint(x: room.midX, y: height - room.minY + 20))
        #expect(model.loupeAt == nil, "over the top bar the loupe goes and the pointer shows")
    }
}
