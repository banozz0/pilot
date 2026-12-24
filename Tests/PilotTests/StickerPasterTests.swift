import AppKit
@testable import Clipboard
@testable import Pilot
import PilotCore
import Testing

/// A sticker's paste and what comes back after it (card agent-bo-95423130), on a pasteboard of its own: no key posted.
@Suite("Sticker paster")
@MainActor
struct StickerPasterTests {
    let board = NSPasteboard.withUniqueName()
    let gif = FileManager.default.temporaryDirectory.appending(path: "pilot-sticker-\(UUID().uuidString).gif")

    /// The sticker pasted; what it returns runs the second's end.
    private func paste() throws -> () -> Void {
        try Data("GIF89a".utf8).write(to: gif)
        defer { try? FileManager.default.removeItem(at: gif) }
        var later: [() -> Void] = [], posted = false
        StickerPaster.paste(.image(gif.path), on: board, post: { posted = true }, later: { later.append($1) })
        #expect(posted && board.data(forType: .init("com.compuserve.gif")) == Data("GIF89a".utf8))
        return { later.forEach { $0() } }
    }

    @Test("The pasteboard gets back exactly what it held, marked transient, unless something was copied meanwhile")
    func restore() throws {
        defer { board.releaseGlobally() }
        board.clearContents()
        let first = NSPasteboardItem(), second = NSPasteboardItem()
        first.setString("copied text", forType: .string)
        first.setData(Data("<b>copied</b>".utf8), forType: .html)
        second.setString("https://example.com", forType: .URL)
        // An app's own undeclared type comes back as a dyn. type; it is the copy's data, so it is kept.
        second.setData(Data("private".utf8), forType: .init("dyn.ah62d4rv4gu8yc6durvwwa3xmrvw1gkdusm1044pxqyuha2pxsvw0e55bsmwca7d3sbwu"))
        board.writeObjects([first, second])
        try paste()()
        let items = try #require(board.pasteboardItems)
        #expect(items.count == 2)
        #expect(items[0].string(forType: .string) == "copied text")
        #expect(items[0].data(forType: .html) == Data("<b>copied</b>".utf8))
        #expect(items[1].string(forType: .URL) == "https://example.com")
        #expect(items[1].data(forType: .init("dyn.ah62d4rv4gu8yc6durvwwa3xmrvw1gkdusm1044pxqyuha2pxsvw0e55bsmwca7d3sbwu")) == Data("private".utf8))
        #expect(board.types?.contains(.init("org.nspasteboard.TransientType")) == true)
        #expect(board.data(forType: .init("com.compuserve.gif")) == nil)

        let end = try paste()
        board.clearContents()
        board.setString("copied meanwhile", forType: .string)
        end()
        #expect(board.string(forType: .string) == "copied meanwhile")
    }

    @Test("After a sticker, a private copy is still private, and his copy under a take is still his (dictation clean-up T11)")
    func hisCopy() throws {
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("made-up words", forType: .string)
        PasteBack.look(at: board, from: "com.example.vault", neverRecorded: ["com.example.vault"])
        let end = try paste()
        #expect(PasteBack.words(on: board) == .isPrivate)
        end()
        PasteBack.look(at: board, from: "com.example.chat", neverRecorded: ["com.example.vault"])
        #expect(board.string(forType: .string) == "made-up words" && PasteBack.words(on: board) == .isPrivate)

        board.clearContents()
        board.setString("his words", forType: .string)
        PasteBack.copy("a take", to: board)
        let after = try paste()
        #expect(PasteBack.words(on: board) == .text("his words"))
        after()
        #expect(board.string(forType: .string) == "a take" && PasteBack.words(on: board) == .text("his words"))
    }
}
