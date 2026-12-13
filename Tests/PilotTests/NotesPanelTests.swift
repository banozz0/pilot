import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// Quick notes' panel side (card agent-bo-95423042): its bind, and the model the panel edits through, on a fresh folder.
@MainActor
@Suite("Quick notes panel")
struct NotesPanelTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "pilot-notes-\(UUID().uuidString)")

    /// A defaults domain of the test's own, so the note open last never lands in the runner's real defaults.
    let defaults = UserDefaults(suiteName: testSuite())!

    /// What the trash seam was handed.
    final class Trashed: @unchecked Sendable { var names: [String] = [] }

    @Test("notes.toggle is registered with its default key")
    func bind() {
        var registry = ActionRegistry()
        NotesPanel.register(into: &registry)
        let action = registry.actions["notes.toggle"]
        #expect(action?.label == "Quick notes" && action?.tier == .v1)
        #expect(registry.defaults["notes.toggle"] == Key("n", .shift))
    }

    @Test("The Hyper+Space menu, the clipboard and the tips open above the notes panel, never hidden under it")
    func hudsAboveNotes() {
        let panel = HUD.makePanel(Text("menu"))
        #expect(panel.level.rawValue > NotesPanel.level.rawValue)
        #expect(NotesPanel.level == .popUpMenu)
    }

    @Test("The note open last is where the panel opens after Pilot quits and starts again; a note gone since opens Scratch")
    func lastNoteRemembered() throws {
        let store = NoteStore(folder: folder)
        let first = NotesModel(store: store, defaults: defaults)
        first.reload()
        first.new(); first.text = "Plan"; first.flush()
        let plan = first.current
        let relaunched = NotesModel(store: store, defaults: defaults)
        relaunched.reload()
        #expect(relaunched.current == plan && relaunched.text == "Plan")
        try FileManager.default.removeItem(at: folder.appending(path: plan))
        let again = NotesModel(store: store, defaults: defaults)
        again.reload()
        #expect(again.current == "Scratch.md")
    }

    @Test("The panel opens on Scratch; text typed is on disk once the panel saves, and a new first line renames the note")
    func typeThenSave() throws {
        let model = NotesModel(store: NoteStore(folder: folder), defaults: defaults)
        model.reload()
        #expect(model.current == "Scratch.md")
        model.new()
        model.text = "Shopping\n- [ ] milk"
        model.flush()
        let note = try #require(model.note)
        #expect(note.title == "Shopping" && note.id.hasPrefix("shopping-"))
        #expect(try String(contentsOf: folder.appending(path: note.id), encoding: .utf8) == "Shopping\n- [ ] milk")
        // Shown again (reload), it stays on the same note.
        model.reload()
        #expect(model.current == note.id && model.text == "Shopping\n- [ ] milk")
    }

    @Test("The list's filter ranks titles; Cmd+Backspace asks first, then moves the note through the trash seam and lands on Scratch")
    func filterAndTrash() throws {
        let trashed = Trashed()
        let model = NotesModel(store: NoteStore(folder: folder, trash: { trashed.names.append($0.lastPathComponent); try FileManager.default.removeItem(at: $0) }), defaults: defaults)
        model.reload()
        model.new(); model.text = "Groceries"; model.flush()
        model.new(); model.text = "Plan"; model.flush()
        model.focusList()
        model.queryField = "groc"
        #expect(model.rows.first?.title == "Groceries" && model.selectedNote?.title == "Groceries")
        model.openSelection()
        #expect(model.note?.title == "Groceries" && !model.listFocused && model.query.isEmpty)
        model.confirmTrash()
        #expect(trashed.names.isEmpty)
        model.askTrash()
        model.confirmTrash()
        #expect(trashed.names.count == 1 && trashed.names[0].hasPrefix("groceries-"))
        #expect(model.current == "Scratch.md" && !model.notes.contains { $0.title == "Groceries" })
    }

    @Test("The Notes page pins and unpins any note, open or not; Scratch is never pinned")
    func pinAny() throws {
        let model = NotesModel(store: NoteStore(folder: folder), defaults: defaults)
        model.reload()
        model.new(); model.text = "Plan"; model.flush()
        let plan = model.current
        model.open(NoteStore.scratch)
        model.pin(plan, true)
        #expect(model.notes.first { $0.id == plan }?.pinned == true && model.current == NoteStore.scratch)
        model.pin(plan, false)
        #expect(model.notes.first { $0.id == plan }?.pinned == false)
        model.pin(NoteStore.scratch, true)
        #expect(model.notes.first?.isScratch == true && model.notes.first?.pinned == false)
    }

    @Test("A picture pasted into the editor is saved in attachments/, linked on a line of its own and drawn under it; a click on it opens the image viewer, the caret kept")
    func pastePicture() throws {
        _ = try NoteStore(folder: folder).load()
        let editor = NotesTextView(usingTextLayoutManager: false)
        editor.layoutManager?.delegate = editor
        editor.isRichText = false
        editor.textContainer?.lineFragmentPadding = 0
        editor.frame = NSRect(x: 0, y: 0, width: 500, height: 400)
        editor.folder = folder
        editor.string = "# Trip"
        editor.setSelectedRange(NSRange(location: 6, length: 0))
        let board = NSPasteboard(name: NSPasteboard.Name("pilot-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let image = NSImage(size: NSSize(width: 80, height: 40), flipped: false) { rect in NSColor.systemTeal.setFill(); rect.fill(); return true }
        board.clearContents()
        let tiff = try #require(image.tiffRepresentation)
        board.setData(try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])), forType: .png)
        #expect(editor.insertPictures(from: board))
        let name = try #require(NoteAttachments.references(in: editor.string).first)
        #expect(editor.string == "# Trip\n![](attachments/\(name))\n" && name.hasPrefix("image-") && name.hasSuffix(".png"))
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "attachments/\(name)").path))
        editor.restyle()
        let drawn = try #require(editor.pictureRects().first)
        #expect(drawn.rect.width > 0 && drawn.rect.minY > 30)
        // A click on the picture (Sven, 2026-11-21): the viewer opens on its file, never on screen, and the caret stays.
        // The release is handed to the press's tracking, as AppKit's queue would.
        ImageViewer.onScreen = false
        defer { ImageViewer.closeAll() }
        let window = NSWindow(contentRect: editor.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = editor
        let file = folder.appending(path: "attachments/\(name)").standardizedFileURL.resolvingSymlinksInPath()
        func click(_ at: NSPoint, release: NSPoint) throws {
            func event(_ type: NSEvent.EventType, _ p: NSPoint) throws -> NSEvent {
                try #require(NSEvent.mouseEvent(with: type, location: editor.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            }
            var queued = [try event(.leftMouseUp, release)]
            NotesTextView.nextPress = { _ in queued.popLast() }
            defer { NotesTextView.nextPress = { $0.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) } }
            editor.mouseDown(with: try event(.leftMouseDown, at))
        }
        let caret = editor.selectedRange(), centre = NSPoint(x: drawn.rect.midX, y: drawn.rect.midY)
        #expect(editor.viewablePicture(at: centre) == file)
        try click(centre, release: NSPoint(x: centre.x + 1, y: centre.y))
        let viewer = try #require(ImageViewer.model(showing: file), "a click on the picture opened no viewer")
        print("NOTES CLICK: viewer on \(viewer.file.lastPathComponent), closes on a click outside \(viewer.closesOnClickOutside), caret \(caret) -> \(editor.selectedRange()), text unchanged \(editor.string == "# Trip\n![](attachments/\(name))\n")")
        #expect(viewer.closesOnClickOutside && ImageViewer.openCount == 1)
        #expect(editor.selectedRange() == caret && editor.string == "# Trip\n![](attachments/\(name))\n")
        ImageViewer.closeAll()
        // The list's read-only preview opens nothing: a click there picks the note.
        editor.isEditable = false
        #expect(editor.viewablePicture(at: centre) == nil)
        editor.isEditable = true
        // A drag from the picture goes on to NSTextView's own tracking and still selects (run once: viewers 0, selection
        // {0, 49}); not kept here, as that tracking pulls from AppKit's queue, which stops the test process's main run loop.
        // Text on the clipboard pastes as text: nothing saved.
        board.clearContents()
        board.setString("just words", forType: .string)
        #expect(!editor.insertPictures(from: board))
    }

    /// A Notes editor on this folder at `width`, styled.
    func pictureEditor(_ text: String, width: CGFloat) -> NotesTextView {
        let editor = NotesTextView(usingTextLayoutManager: false)
        editor.layoutManager?.delegate = editor
        editor.isRichText = false
        editor.textContainer?.lineFragmentPadding = 0
        editor.frame = NSRect(x: 0, y: 0, width: width, height: 600)
        editor.folder = folder
        editor.string = text
        editor.restyle()
        return editor
    }

    /// A wide, short PNG in attachments/ (2400 by 300 px), so the 280 pt cap never decides its size.
    func widePicture() throws -> String {
        let dir = folder.appending(path: "attachments")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2400, pixelsHigh: 300, bitsPerSample: 8, samplesPerPixel: 4,
                                                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appending(path: "wide.png"))
        return "attachments/wide.png"
    }

    @Test("A picture inside an open toggle starts under the toggle's words and fits its width, its shape kept, and grows with the note; one pasted on a toggle's line stays in the toggle")
    func pictureInToggle() throws {
        _ = try NoteStore(folder: folder).load()
        let link = try widePicture()
        let text = "- ▾ Trip\n  ![](\(link))\n  words\n"
        let editor = pictureEditor(text, width: 420)
        let layout = try #require(editor.layoutManager), container = try #require(editor.textContainer)
        let words = layout.glyphIndexForCharacter(at: (text as NSString).range(of: "words").location)
        let wordsX = layout.lineFragmentRect(forGlyphAt: words, effectiveRange: nil).minX + layout.location(forGlyphAt: words).x + editor.textContainerOrigin.x
        let right = editor.textContainerOrigin.x + container.size.width
        let narrow = try #require(editor.pictureRects().first?.rect)
        print("NOTES TOGGLE PICTURE: \(narrow) words at \(wordsX) right edge \(right)")
        #expect(abs(narrow.minX - wordsX) < 1, "the picture starts at \(narrow.minX), the toggle's words at \(wordsX)")
        #expect(narrow.maxX <= right + 0.5, "the picture ends at \(narrow.maxX), past the text's right edge \(right)")
        #expect(abs(narrow.width / narrow.height - 8) < 0.2, "shape kept: \(narrow.size)")
        editor.setFrameSize(NSSize(width: 700, height: 600))
        let wide = try #require(editor.pictureRects().first?.rect)
        #expect(wide.width > narrow.width && wide.maxX <= editor.textContainerOrigin.x + container.size.width + 0.5, "\(wide)")
        // Pasted on a child line, the picture keeps the line's indent, so it stays in the toggle.
        let pasting = pictureEditor("- ▾ Trip\n  ", width: 420)
        pasting.setSelectedRange(NSRange(location: (pasting.string as NSString).length, length: 0))
        let board = NSPasteboard(name: NSPasteboard.Name("pilot-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setData(try Data(contentsOf: folder.appending(path: link)), forType: .png)
        #expect(pasting.insertPictures(from: board))
        let name = try #require(NoteAttachments.references(in: pasting.string).first)
        #expect(pasting.string == "- ▾ Trip\n  ![](attachments/\(name))\n  ", "\(pasting.string.debugDescription)")
    }

    @Test("Copying a picture puts the picture on the clipboard (PNG, TIFF and its file), never its link; with words beside it RTFD and plain words too; pasted back into Notes it is the picture again")
    func copyPicture() throws {
        _ = try NoteStore(folder: folder).load()
        let link = try widePicture()
        let text = "Trip\n![](\(link))\nafter\n"
        let editor = pictureEditor(text, width: 420)
        let board = NSPasteboard(name: NSPasteboard.Name("pilot-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        // The picture's line alone.
        editor.setSelectedRange((text as NSString).range(of: "![](\(link))"))
        #expect(editor.writeSelection(to: board, types: editor.writablePasteboardTypes))
        let types = board.types ?? []
        print("NOTES COPY PICTURE: \(types.map(\.rawValue))")
        #expect(types.contains(.png) && types.contains(.tiff) && types.contains(.fileURL), "\(types)")
        #expect(board.string(forType: .string) == nil, "a picture alone copies no link text")
        let file = try #require(board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])?.first as? URL)
        #expect(file.standardizedFileURL == folder.appending(path: link).standardizedFileURL)
        #expect(NSBitmapImageRep(data: try #require(board.data(forType: .png)))?.pixelsWide == 2400)
        // Words and the picture (Sven, build 3659: a whole note pasted as pictures alone): one item, RTFD with the
        // picture inline first, then RTF and the words as plain text; no picture type an app would take over the words.
        editor.setSelectedRange(NSRange(location: 0, length: (text as NSString).length))
        #expect(editor.writeSelection(to: board, types: editor.writablePasteboardTypes))
        let mixed = board.types ?? []
        print("NOTES COPY MIXED: \(mixed.map(\.rawValue)) items \(board.pasteboardItems?.count ?? 0) string \(String(describing: board.string(forType: .string)?.debugDescription))")
        #expect(board.pasteboardItems?.count == 1 && mixed.first == .rtfd, "\(mixed)")
        #expect(!mixed.contains(.png) && !mixed.contains(.tiff) && !mixed.contains(.fileURL), "a mixed copy carries no picture type: \(mixed)")
        #expect(mixed.contains(.rtf) && board.string(forType: .string) == "Trip\nafter\n")
        let rtfd = try #require(board.data(forType: .rtfd))
        let rich = try #require(NSAttributedString(rtfd: rtfd, documentAttributes: nil))
        #expect(rich.string.contains("Trip") && rich.containsAttachments)
        // Pasted back into a note: the words and the picture, as they were.
        let back = pictureEditor("", width: 420)
        #expect(back.readSelection(from: board))
        #expect(back.string == text, "\(back.string.debugDescription)")
    }

    @Test("Paste is offered for a copied screenshot (PNG and TIFF, no text), a TIFF alone and a file copied in Finder, and each lands in attachments/")
    func pasteOffered() throws {
        _ = try NoteStore(folder: folder).load()
        let editor = NotesTextView(usingTextLayoutManager: false)
        editor.isRichText = false
        // AppKit enables Paste, the menu item Cmd+V goes through, only for a type the view reads (build 15: greyed out
        // for a screenshot, so `paste` never ran). No folder, nothing to save a picture in: no picture types.
        #expect(!editor.readablePasteboardTypes.contains(.png))
        editor.folder = folder
        let board = NSPasteboard(name: NSPasteboard.Name("pilot-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let image = NSImage(size: NSSize(width: 80, height: 40), flipped: false) { rect in NSColor.systemTeal.setFill(); rect.fill(); return true }
        let tiff = try #require(image.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))

        // Cmd+Ctrl+Shift+4's shape, as read off the clipboard on 2026-10-10.
        board.clearContents()
        board.setData(png, forType: .png)
        board.setData(tiff, forType: .tiff)
        #expect(board.availableType(from: editor.readablePasteboardTypes) != nil)
        #expect(editor.insertPictures(from: board))

        board.clearContents()
        board.setData(tiff, forType: .tiff)
        #expect(board.availableType(from: editor.readablePasteboardTypes) != nil)
        #expect(editor.insertPictures(from: board))

        // Finder's: the file, its name as text and its icon.
        let file = folder.appending(path: "Holiday Shot.png")
        try png.write(to: file)
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString(file.absoluteString, forType: .fileURL)
        item.setString(file.lastPathComponent, forType: .string)
        item.setData(tiff, forType: .tiff)
        board.writeObjects([item])
        #expect(board.availableType(from: editor.readablePasteboardTypes) != nil)
        #expect(editor.insertPictures(from: board))

        let names = NoteAttachments.references(in: editor.string)
        #expect(names.count == 3 && names[0].hasPrefix("image-") && names[1].hasPrefix("image-") && names[1].hasSuffix(".png"))
        #expect(names[2] == "holiday-shot.png")
        for name in names { #expect(FileManager.default.fileExists(atPath: folder.appending(path: "attachments/\(name)").path), "\(name)") }
    }

    @Test("The Notes page takes the panel's keys: Escape gives the list the keyboard, ↓ previews, Return opens; Escape in the list goes back to the note")
    func pageKeys() throws {
        let model = NotesModel(store: NoteStore(folder: folder), defaults: defaults)
        model.reload()
        model.new(); model.text = "Alpha"; model.flush()
        model.new(); model.text = "Beta"; model.flush()
        #expect(model.groups.map(\.title) == ["Scratch", "Today"] && model.groups.flatMap(\.notes).map(\.title) == ["Scratch", "Beta", "Alpha"])
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ key: String? = nil) -> NotesKey? {
            NotesKey(code: code, flags: flags, key: key, list: model.listFocused, confirming: model.confirmingTrash, actions: model.actions != nil)
        }
        NotesPage.perform(try #require(key(53)), on: model)
        #expect(model.listFocused && model.selectedNote?.title == "Beta")
        NotesPage.perform(try #require(key(125)), on: model)
        #expect(model.selectedNote?.title == "Alpha" && model.note?.title == "Beta")
        NotesPage.perform(try #require(key(53)), on: model)
        #expect(!model.listFocused && model.note?.title == "Beta", "Escape in the list goes back to the note, not past it")
        NotesPage.perform(.list, on: model)
        NotesPage.perform(.step(1), on: model)
        NotesPage.perform(try #require(key(36)), on: model)
        #expect(model.note?.title == "Alpha" && !model.listFocused)
        // ⌘⇧P pins the open note (Q317), ⌘⌫ from the list asks, Return answers.
        NotesPage.perform(try #require(key(35, [.command, .shift], "p")), on: model)
        #expect(model.note?.pinned == true)
        NotesPage.perform(.list, on: model)
        NotesPage.perform(try #require(key(51, .command)), on: model)
        #expect(model.confirmingTrash && key(36) == .confirmTrash && key(53) == .keep)
        NotesPage.perform(.keep, on: model)
        #expect(!model.confirmingTrash && model.note?.title == "Alpha")
    }

    @Test("Escape in the note gives the list the keyboard on the open note; ↓ previews the next row, Return opens it and the editor has the keyboard again; Escape in the list hides")
    func listFocus() throws {
        let model = NotesModel(store: NoteStore(folder: folder), defaults: defaults)
        model.reload()
        model.new(); model.text = "Alpha"; model.flush()
        model.new(); model.text = "Beta"; model.flush()
        #expect(model.rows.map(\.title) == ["Scratch", "Beta", "Alpha"] && model.note?.title == "Beta")
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ key: String? = nil) -> NotesKey? {
            NotesKey(code: code, flags: flags, key: key, list: model.listFocused, confirming: model.confirmingTrash)
        }
        // In the note: Return, arrows and Cmd+Backspace (delete to the line's start, P56) are the editor's; Escape goes to the list.
        #expect(key(36) == nil && key(125) == nil && key(51, .command) == nil && key(53) == .list)
        model.perform(.list)
        #expect(model.listFocused && model.selection == model.current && model.selectedNote?.title == "Beta")
        #expect(key(125) == .step(1) && key(126) == .step(-1) && key(36) == .open && key(51, .command) == .askTrash && key(53) == .hide)
        model.perform(try #require(key(125)))
        // The pane previews Alpha; Beta stays the open note until Return.
        #expect(model.selectedNote?.title == "Alpha" && model.note?.title == "Beta")
        model.perform(.step(1))
        #expect(model.selectedNote?.title == "Alpha")
        model.perform(try #require(key(36)))
        #expect(model.note?.title == "Alpha" && model.text == "Alpha" && !model.listFocused && model.selection == nil)
        // Under the Trash question Escape keeps the note, from the note or the list alike.
        model.askTrash()
        #expect(key(53) == .keep && key(36) == .confirmTrash)
        model.perform(.keep)
        #expect(!model.confirmingTrash && model.note?.title == "Alpha" && !model.listFocused)
    }

    @Test("Cmd+Shift+P pins and unpins the open note (the highlighted one while the list has the keyboard, Cmd+K's while it is open), in the panel and on the Notes page; Cmd+P pins the panel on screen (Q317), never on the page; Scratch is never pinned and says so")
    func cmdPPins() throws {
        let model = NotesModel(store: NoteStore(folder: folder), defaults: defaults)
        model.reload()
        model.new(); model.text = "Alpha"; model.flush()
        model.new(); model.text = "Beta"; model.flush()
        let beta = model.current
        #expect(NotesKey(code: 35, flags: [.command, .shift], key: "p", list: false, confirming: false) == .pin)
        #expect(NotesKey(code: 35, flags: .command, key: "p", list: false, confirming: false) == .pinOnScreen)
        #expect(NotesKey(code: 35, flags: [.command, .option], key: "p", list: false, confirming: false) == nil)
        #expect(model.note.map { NoteAction.choices(for: $0).first } == .pin)
        model.perform(.pin)
        #expect(model.notes.first { $0.id == beta }?.pinned == true)
        #expect(model.note.map { NoteAction.choices(for: $0).first } == .unpin)
        model.perform(.pin)
        #expect(model.notes.first { $0.id == beta }?.pinned == false)
        // From the list: the highlighted row, not the open one.
        model.perform(.list)
        model.perform(.step(1))
        let alpha = try #require(model.selectedNote?.id)
        model.perform(.pin)
        #expect(model.notes.first { $0.id == alpha }?.pinned == true && model.notes.first { $0.id == beta }?.pinned == false)
        #expect(model.current == beta)
        model.open(NoteStore.scratch)
        var tips: [String] = []
        model.tip = { tips.append($0) }
        model.perform(.pin)
        #expect(model.notes.first { $0.id == NoteStore.scratch }?.pinned == false && tips == [NotesText.scratchUnpinned])
        // The editor holding the keyboard, in the panel and on the Notes page alike, the pinned note goes to Pinned.
        model.open(beta)
        let editor = NotesTextView(usingTextLayoutManager: false)
        #expect(NotesKey.pressed(35, [.command, .shift], "P", model: model, responder: editor) == .pin)
        let page = try #require(NotesPageKeys.key(35, [.command, .shift], "P", model: model, responder: editor))
        NotesPage.perform(page, on: model)
        #expect(model.notes.first { $0.id == beta }?.pinned == true && model.groups.first { $0.section == .pinned }?.notes.map(\.id).contains(beta) == true)
        // Cmd+P in the panel pins it on screen; on the page, which is no panel, the key goes on.
        var screen = 0
        model.toggleOnScreen = { screen += 1 }
        model.perform(try #require(NotesKey.pressed(35, .command, "p", model: model, responder: editor)))
        #expect(screen == 1 && NotesPageKeys.key(35, .command, "p", model: model, responder: editor) == nil)
        // Cmd+K's rows show ⌘⇧P for the note and, in the panel alone, ⌘P for the screen; each key works with it open.
        model.openActions()
        #expect(model.actions?.choices.contains(.screen(false)) == false)
        model.perform(.closeActions)
        model.panelIsKey = { true }
        model.openActions()
        #expect(model.actions?.choices.prefix(2) == [.unpin, .screen(false)] && NoteAction.unpin.key == "⌘⇧P" && NoteAction.screen(true).key == "⌘P")
        #expect(NoteAction.screen(true).title == "Unpin from screen")
        model.perform(try #require(NotesKey.pressed(35, .command, "p", model: model, responder: editor)))
        #expect(model.actions == nil && screen == 2)
        model.openActions()
        let held = try #require(NotesKey.pressed(35, [.command, .shift], "P", model: model, responder: editor))
        #expect(held == .pin)
        model.perform(held)
        #expect(model.actions == nil && model.notes.first { $0.id == beta }?.pinned == false)
    }

    @Test("A press and release in one place outside the panel is a click that hides it; one dragged away (a picture from Finder) is not")
    func clickOutside() {
        #expect(NotesPanel.isClick(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 102, y: 101)))
        #expect(!NotesPanel.isClick(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 140, y: 100)))
        #expect(!NotesPanel.isClick(from: nil, to: CGPoint(x: 100, y: 100)))
    }

    @Test("The notes key reopens the note left within the reopen window (1 min: the note; 16 min: Scratch); 0 minutes, or the note gone, is Scratch")
    func reopenLastNote() throws {
        let model = NotesModel(store: NoteStore(folder: folder), defaults: defaults)
        model.reload()
        model.new(); model.text = "Plan\nstep one"; model.flush()
        let plan = model.current
        let left = Date(timeIntervalSinceReferenceDate: 800_000_000)
        model.left(at: left)
        model.open(NoteStore.scratch)
        model.open(plan)
        #expect(model.reopening(now: left.addingTimeInterval(60), minutes: 15) == plan)
        #expect(model.reopening(now: left.addingTimeInterval(15 * 60), minutes: 15) == plan)
        #expect(model.reopening(now: left.addingTimeInterval(16 * 60), minutes: 15) == NoteStore.scratch)
        #expect(model.reopening(now: left.addingTimeInterval(60), minutes: 0) == NoteStore.scratch)
        // A clock that went back is no reason to reopen.
        #expect(model.reopening(now: left.addingTimeInterval(-60), minutes: 15) == NoteStore.scratch)
        // After a relaunch, the left time read back from the defaults.
        let relaunched = NotesModel(store: NoteStore(folder: folder), defaults: defaults)
        relaunched.reload()
        #expect(relaunched.reopening(now: left.addingTimeInterval(60), minutes: 15) == plan)
        try FileManager.default.removeItem(at: folder.appending(path: plan))
        relaunched.reload()
        #expect(relaunched.reopening(now: left.addingTimeInterval(60), minutes: 15) == NoteStore.scratch)
    }

    @Test("Pin quick notes is an action with no default key")
    func pinAction() {
        var registry = ActionRegistry()
        NotesPanel.register(into: &registry)
        #expect(registry.actions[NotesPanel.pinID]?.label == "Pin quick notes")
        #expect(registry.defaults[NotesPanel.pinID] == nil)
    }

    @Test("A pinned panel that lost the keyboard to another app refuses it until clicked, so a Pilot pop-up closing over that app hands the keyboard back there, not to the note")
    func pinnedGivesUpKeyboard() {
        let panel = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        // Lost to Hyper+V's clipboard over the note: it takes the keyboard back when that closes, so the paste lands in it.
        PinnedKeyboard.lost(panel, pinned: true, to: .pilot)
        #expect(panel.canBecomeKey)
        // Lost to Safari: the clipboard closing over Safari must not hand the note the keyboard (Sven, 2026-12-08).
        PinnedKeyboard.lost(panel, pinned: true, to: .otherApp)
        #expect(!panel.canBecomeKey)
        // A press in the note takes it again.
        PinnedKeyboard.takes(panel)
        #expect(panel.canBecomeKey)
        // Unpinned, losing the keyboard hides the panel instead.
        PinnedKeyboard.lost(panel, pinned: false, to: .otherApp)
        #expect(panel.canBecomeKey)
    }

    @Test("A click in the panel's own windows (a child, the selection pill) is not outside it; in another window it is")
    func keyWindowsKept() {
        let panel = NSPanel(), child = NSPanel(), pill = NSPanel(), other = NSWindow()
        panel.addChildWindow(child, ordered: .above)
        defer { panel.removeChildWindow(child) }
        pill.identifier = SelectionTools.panelID
        #expect(NotesPanel.keeps(child, panel: panel) && NotesPanel.keeps(pill, panel: panel) && NotesPanel.keeps(panel, panel: panel))
        #expect(!NotesPanel.keeps(other, panel: panel))
        // The image viewer a note's picture opened: a zoom there keeps the note.
        let viewer = ImageViewerPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        #expect(NotesPanel.keeps(viewer, panel: panel))
    }

    @Test("A click outside leaves the panel up while a sheet is over it (Picture…'s file picker), pinned or tiled; otherwise it hides it")
    func sheetKeepsPanel() {
        final class SheetPanel: NSPanel { var over: NSWindow?; override var attachedSheet: NSWindow? { over } }
        let panel = SheetPanel()
        #expect(NotesPanel.clickHides(panel, stays: false))
        #expect(!NotesPanel.clickHides(panel, stays: true))
        panel.over = NSWindow()
        #expect(!NotesPanel.clickHides(panel, stays: false))
    }

    func file(_ id: String) -> String? { try? String(contentsOf: folder.appending(path: id), encoding: .utf8) }

    @Test("Typing in Scratch makes a note of its own at once, with the caret staying in it; Scratch's file stays empty, and words left in the old Scratch move out on the next read")
    func scratchMovesToANote() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("# Scratch\n\nbuy oat milk\n".utf8).write(to: folder.appending(path: "Scratch.md"))
        let model = NotesModel(store: NoteStore(folder: folder), defaults: defaults)
        model.reload()
        #expect(file("Scratch.md") == "" && model.notes.contains { $0.title == "buy oat milk" }, "the old Scratch's words moved to a note")
        model.open(NoteStore.scratch)
        #expect(model.text == "" && model.note?.isScratch == true)
        model.text = "C"
        let id = model.current
        #expect(id != NoteStore.scratch && file(id) == "C" && file("Scratch.md") == "")
        #expect(model.text == "C" && model.notes.contains { $0.id == id && !$0.pinned })
        // Typing goes on in that note; Scratch stays empty and listed on top, in its own section, never pinned.
        model.text = "Call the bank\n"
        model.flush()
        #expect(model.note?.title == "Call the bank" && file(model.current) == "Call the bank\n" && file("Scratch.md") == "")
        #expect(model.rows.first?.isScratch == true && model.rows.first?.pinned == false && model.groups.first?.section == .scratch)
        // Opening Scratch again: empty. Blank keys alone make no note.
        model.open(NoteStore.scratch)
        model.text = "  \n"
        #expect(model.current == NoteStore.scratch && model.notes.count == 3)
        // Words another app wrote into Scratch.md while it sat open are moved, never written over, by the next key.
        try Data("from Obsidian\n".utf8).write(to: folder.appending(path: "Scratch.md"))
        model.text = "  \nD"
        #expect(model.current != NoteStore.scratch && file(model.current) == "  \nD" && file("Scratch.md") == "")
        #expect(model.notes.contains { $0.title == "from Obsidian" } && model.notes.count == 5)
    }

    @Test("Cmd+K lists a note's actions with the formats, typing searches them, ↑↓ choose and Return runs one; Escape closes it; Scratch has only its own")
    func cmdKActions() throws {
        let model = NotesModel(store: NoteStore(folder: folder), defaults: defaults)
        let board = NSPasteboard(name: NSPasteboard.Name("pilot-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        model.pasteboard = board
        var tips: [String] = []
        model.tip = { tips.append($0) }
        model.reload()
        model.new(); model.text = "# Plan\nship it"; model.flush()
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ key: String? = nil) -> NotesKey? {
            NotesKey(code: code, flags: flags, key: key, list: model.listFocused, confirming: model.confirmingTrash, actions: model.actions != nil)
        }
        #expect(key(40, .command, "k") == .actions)
        model.perform(.actions)
        #expect(model.actions?.choices.map(\.title) == ["Pin", "Rename", "Duplicate", "Copy as Markdown", "Reveal in Finder",
                                                       "Title", "Heading", "Subheading", "Body", "Bulleted List", "Dashed List", "Numbered List",
                                                       "Bold", "Italic", "Underline", "Code", "Checklist", "Toggle", "Edit link…", "New note", "Move to Trash"])
        #expect(model.actions?.choices.compactMap(\.key) == ["⌘⇧P", "⌘⇧T", "⌘⇧H", "⌘⇧J", "⌘⇧B", "⌘⇧7", "⌘⇧8", "⌘⇧9", "⌘B", "⌘I", "⌘U", "⌘E", "⌘⇧L", "⌘⇧D", "⌘N", "⌘⌫"])
        #expect(key(125) == .stepActions(1) && key(36) == .runAction && key(53) == .closeActions && key(1, .command, "s") == .held)
        // Typing searches: "bol" leaves Bold; Backspace takes a letter off.
        model.perform(try #require(key(11, [], "b"))); model.perform(try #require(key(31, [], "o"))); model.perform(try #require(key(37, [], "l")))
        #expect(model.actions?.visible == [.format(.bold)] && model.actions?.index == 0)
        model.perform(try #require(key(51))); model.perform(try #require(key(51))); model.perform(try #require(key(51)))
        #expect(model.actions?.query == "" && model.actions?.visible.count == 21)
        model.perform(.stepActions(3))
        model.perform(.runAction)
        #expect(model.actions == nil && board.string(forType: .string) == "# Plan\nship it" && tips == ["Copied “Plan” as Markdown"])
        // Duplicate: a note of its own, its title marked as the copy, opened.
        model.perform(.actions); model.perform(.stepActions(2)); model.perform(.runAction)
        #expect(model.note?.title == "Plan copy" && model.text == "# Plan copy\nship it" && file(model.current) == "# Plan copy\nship it")
        // Pin from Cmd+K, then it offers Unpin.
        model.perform(.actions); model.perform(.runAction)
        #expect(model.note?.pinned == true)
        model.perform(.actions)
        #expect(model.actions?.choices.first == .unpin)
        model.perform(.closeActions)
        #expect(model.actions == nil)
        // Rename picks the title words, past the heading's marks.
        #expect(MarkdownFormat.titleRange("# Plan copy\nship it") == NSRange(location: 2, length: 9))
        #expect(MarkdownFormat.titleRange("") == NSRange(location: 0, length: 0))
        model.open(NoteStore.scratch)
        model.perform(.actions)
        #expect(model.actions?.choices == [.copy, .reveal] + MarkdownFormat.keyed.map(NoteAction.format) + [.editLink, .new])
        // From the list, on a highlighted row, the formats stay out: no editor is being written in.
        model.perform(.closeActions)
        model.perform(.list)
        model.perform(.actions)
        #expect(model.actions?.choices == [.copy, .reveal, .new])
    }

    @Test("An emptied note offers Delete: Cmd+Backspace moves its file to the Trash with no question; Return in it is the editor's newline")
    func emptyNoteDeletes() throws {
        let trashed = Trashed()
        let model = NotesModel(store: NoteStore(folder: folder, trash: { trashed.names.append($0.lastPathComponent); try FileManager.default.removeItem(at: $0) }), defaults: defaults)
        model.reload()
        model.new(); model.text = "Plan"; model.flush()
        let plan = model.current
        #expect(!model.isEmptyNote)
        model.text = "\n  "
        #expect(model.isEmptyNote)
        #expect(NotesKey(code: 36, flags: [], key: "\r", list: false, confirming: false) == nil, "Return types a newline")
        #expect(NotesKey(code: 51, flags: .command, key: nil, list: false, confirming: false, empty: true) == .askTrash)
        model.perform(.askTrash)
        #expect(!model.confirmingTrash && trashed.names == [plan] && file(plan) == nil && model.current == NoteStore.scratch)
        // Scratch is never an empty note to delete.
        #expect(!model.isEmptyNote)
    }

    /// Build 3649: an unpinned tiled note showed on every workspace; it belongs to the one it was tiled on.
    @Test("an unpinned tiled note parks off its workspace and comes back on it; a pinned one stays")
    func tiledNoteHome() {
        let home = NotesTileHome(workspace: "2", monitor: "Studio Display")
        #expect(home.move(shown: "3", on: "Studio Display", pinned: false, parked: false) == .park)
        #expect(home.move(shown: "2", on: "Studio Display", pinned: false, parked: true) == .unpark)
        #expect(home.move(shown: "3", on: "Studio Display", pinned: true, parked: false) == .stay)
        #expect(home.move(shown: "3", on: "Built-in Retina Display", pinned: false, parked: false) == .stay)
        #expect(home.move(shown: "4", on: "Studio Display", pinned: false, parked: true) == .stay)
        #expect(home.move(shown: "2", on: "Studio Display", pinned: false, parked: false) == .stay)
    }

    /// Build 3737 (Sven): a floating note could not be dragged. Its head now drags the window itself (WindowDragArea),
    /// rather than leaning on AppKit's background drag through the hosting view; the note's words never drag it.
    @Test("a floating note's head drags the window; its words do not")
    func headDrags() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let model = NotesModel(store: NoteStore(folder: folder), defaults: defaults)
        model.reload()
        model.open(NoteStore.scratch)
        let panel = HUD.makePanel(NotesPanelView(model: model), surface: .notes)
        panel.setFrame(CGRect(x: 0, y: 0, width: 760, height: 480), display: false)
        panel.contentView?.layoutSubtreeIfNeeded()
        func hit(_ x: CGFloat, _ y: CGFloat) -> NSView? {
            guard let content = panel.contentView else { return nil }
            return content.hitTest(content.convert(CGPoint(x: x, y: y), from: nil))
        }
        // The head's empty room, between the breadcrumb and the buttons, 17 pt under the top.
        #expect(hit(380, 480 - 17) is WindowDragArea.Handle)
        #expect(!(hit(380, 240) is WindowDragArea.Handle))
        // Armed as the floating note is, the resize band takes the face's rim alone, never the head's middle: a press
        // there reaches the drag area rather than starting a resize.
        NotesPanel.armResize(panel)
        let top = 480 - panel.margins.top
        #expect(panel.grabbedEdges(at: CGPoint(x: 380, y: top - 17)) == nil)
        #expect(panel.grabbedEdges(at: CGPoint(x: 380, y: top - 2)) != nil)
    }
}
