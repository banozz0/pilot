import AppKit
import Testing
@testable import Clipboard

/// "My clipboard" in dictation (dictation clean-up T11): what he copied last as words to type, whatever Pilot wrote over it
/// since. A private pasteboard and made-up text; nothing is posted or waited for.
@Suite("Clipboard his own copy")
@MainActor
struct HisCopyTests {
    let board = NSPasteboard.makePrivate()

    func copy(_ text: String, _ type: NSPasteboard.PasteboardType = .string) {
        board.clearContents()
        board.setString(text, forType: type)
    }

    /// A take pasted, left on the pasteboard or not, its half second over.
    func take(_ text: String, stays: Bool) {
        var later: [() -> Void] = []
        PasteBack.paste(text, to: board, thenCopy: stays ? text : nil, covers: stays, post: {}, later: { later.append($1) })
        later.forEach { $0() }
    }

    @Test("Text is trimmed, files are their paths, a picture and nothing say so")
    func kinds() {
        #expect(PasteBack.words(on: board) == .nothing)
        copy("  https://example.com/a \n")
        #expect(PasteBack.words(on: board) == .text("https://example.com/a"))
        copy(" \n ")
        #expect(PasteBack.words(on: board) == .nothing)
        board.clearContents()
        board.writeObjects([URL(filePath: "/tmp/one file.txt") as NSURL, URL(filePath: "/tmp/two.txt") as NSURL])
        #expect(PasteBack.words(on: board) == .text("/tmp/one file.txt\n/tmp/two.txt"))
        board.clearContents()
        board.setData(Data([1, 2, 3]), forType: .png)
        #expect(PasteBack.words(on: board) == .picture)
        // Under a take the picture stays one, and goes back on; its TIFF is not held meanwhile.
        board.setData(Data([4, 5, 6]), forType: .tiff)
        take("a take", stays: true)
        #expect(PasteBack.words(on: board) == .picture && PasteBack.hisCopy(on: board).his == [[NSPasteboard.PasteboardType.png.rawValue: Data([1, 2, 3])]])
        PasteBack.uncover(on: board)
        #expect(board.data(forType: .png) == Data([1, 2, 3]))
    }

    @Test("Never text the check for secrets did not read, that it finds a key in, or that is marked hidden")
    func refused() {
        let line = "made-up words "
        copy(String(repeating: line, count: 1000).prefix(9_999) + "x")
        #expect(PasteBack.words(on: board) == .text(String(repeating: line, count: 1000).prefix(9_999) + "x"))
        copy(String(repeating: "a b ", count: 2500) + "c")
        #expect(PasteBack.words(on: board) == .tooLong(10_001))
        copy("password: " + "Zq7" + "xK29bTr4LmW8vN3s")
        #expect(PasteBack.words(on: board) == .isPrivate)
        copy("hunter")
        board.setString("", forType: ClipboardCapture.concealed)
        #expect(PasteBack.words(on: board) == .isPrivate)
        // Still hidden once Pilot put it back after a paste, and once a take covers it.
        take("a take", stays: false)
        #expect(PasteBack.words(on: board) == .isPrivate)
        take("a take", stays: true)
        #expect(PasteBack.words(on: board) == .isPrivate)
        // Not kept meanwhile: its app may have cleared it since.
        PasteBack.uncover(on: board)
        #expect(board.string(forType: .string) == "a take")
    }

    @Test("A copy made in an app that is never recorded stays private through Pilot's own pastes, until he copies again")
    func neverRecorded() throws {
        let database = TemporaryDatabase()
        var app = "com.example.vault"
        var capture = ClipboardCapture()
        capture.ignoredApps = ["com.example.vault"]
        let watcher = ClipboardWatcher(pasteboard: board, store: try ClipboardStore(path: database.path), capture: capture, sourceApp: { app })
        copy("made-up words")
        watcher.poll()
        #expect(PasteBack.words(on: board) == .isPrivate)
        take("a take", stays: false)
        watcher.poll()
        #expect(PasteBack.words(on: board) == .isPrivate)
        take("a take", stays: true)
        watcher.poll()
        #expect(PasteBack.words(on: board) == .isPrivate)
        app = "com.example.notes"
        copy("made-up words")
        watcher.poll()
        #expect(PasteBack.words(on: board) == .text("made-up words"))
        // A take put on while that app is in front makes his own copy no secret.
        app = "com.example.vault"
        take("a take", stays: false)
        watcher.poll()
        #expect(PasteBack.words(on: board) == .text("made-up words"))
    }

    @Test("Private however fast he switches: looked at as he leaves its app, and before Pilot pastes, copies or reads; the history says the same app")
    func leaving() throws {
        let vault = "com.example.vault", chat = "com.example.chat", apps = NotificationCenter()
        var app = vault
        func go(to next: String) {
            app = next
            apps.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        }
        let database = TemporaryDatabase(), store = try ClipboardStore(path: database.path)
        var capture = ClipboardCapture()
        capture.ignoredApps = [vault]
        let watcher = ClipboardWatcher(pasteboard: board, store: store, capture: capture, sourceApp: { app })
        PasteBack.begin(on: board, front: { app }, apps: apps) { [vault] }
        copy("made-up words")
        go(to: chat)
        #expect(PasteBack.words(on: board) == .isPrivate)
        watcher.poll()
        #expect(try store.recent().isEmpty && PasteBack.words(on: board) == .isPrivate)

        // A take, or a copy of Pilot's own, before anything looked.
        for write in [{ take("a take", stays: false) }, { take("a take", stays: true) }, { PasteBack.copy("fixed", to: board) }] {
            go(to: vault)
            copy("made-up words")
            write()
            go(to: chat)
            #expect(PasteBack.words(on: board) == .isPrivate)
        }

        // His own copy, then into the vault: his, and the history's.
        copy("his words")
        go(to: vault)
        #expect(PasteBack.words(on: board) == .text("his words"))
        watcher.poll()
        #expect(try store.recent().map(\.text) == ["his words"])
    }

    @Test("Takes left on the clipboard never stand in for his copy, one after another, during the half second too; it can go back on")
    func covered() {
        copy("his words")
        let id = PasteBack.id(on: board)
        take("one", stays: true)
        take("two", stays: true)
        PasteBack.copy("three", to: board)
        #expect(board.string(forType: .string) == "three" && PasteBack.words(on: board, id: id) == .text("his words"))
        #expect(ClipboardCapture().capture(board, sourceApp: nil)?.text == "three", "an ordinary copy, which the history keeps")
        var later: [() -> Void] = []
        PasteBack.paste("four", to: board, post: {}, later: { later.append($1) })
        #expect(PasteBack.words(on: board, id: id) == .text("his words"))
        later.forEach { $0() }
        #expect(board.string(forType: .string) == "three" && PasteBack.words(on: board, id: id) == .text("his words"))
        PasteBack.uncover(on: board)
        #expect(board.string(forType: .string) == "his words" && PasteBack.words(on: board, id: id) == .text("his words"))
        copy("newer")
        #expect(PasteBack.words(on: board, id: id) == .changed && PasteBack.words(on: board) == .text("newer"))
    }

    @Test("After Pilot starts there is no copy of his until he makes one: what is on may be a take")
    func launched() {
        copy("a take from before")
        PasteBack.begin(on: board, front: { nil }, apps: NotificationCenter()) { [] }
        #expect(PasteBack.words(on: board) == .nothing)
        take("one", stays: false)
        #expect(PasteBack.words(on: board) == .nothing && board.string(forType: .string) == "a take from before")
        copy("his")
        #expect(PasteBack.words(on: board) == .text("his"))
    }
}
