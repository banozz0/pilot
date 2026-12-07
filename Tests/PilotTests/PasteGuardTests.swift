import AppKit
import PilotCore
import Testing
@testable import Pilot

/// Cmd+V in Pilot's own fields (2026-12-06: three pastes of a browser's copied picture froze the Mac 63 s each, AppKit
/// importing its HTML on the main thread, where the key tap runs). Every board is the test's own, never Sven's clipboard.
@Suite("Paste guard")
@MainActor
struct PasteGuardTests {
    /// Hands each type only when asked, and remembers which were asked.
    final class Lazy: NSObject, NSPasteboardItemDataProvider {
        var asked: [NSPasteboard.PasteboardType] = []
        let html = Data("<img src=\"https://example.invalid/a.png\">".utf8)
        let png: Data = {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            return rep.representation(using: .png, properties: [:])!
        }()

        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            asked.append(type)
            switch type {
            case .html: item.setData(html, forType: type)
            case .png: item.setData(png, forType: type)
            case .string: item.setString("words", forType: type)
            default: break
            }
        }
        func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {}
    }

    private func board(_ types: [NSPasteboard.PasteboardType], _ lazy: Lazy) -> NSPasteboard {
        let board = NSPasteboard.withUniqueName()
        board.clearContents()
        let item = NSPasteboardItem()
        item.setDataProvider(lazy, forTypes: types)
        board.writeObjects([item])
        return board
    }

    @Test("A browser's copied picture (HTML and PNG, no text) goes to the AI chat as a picture; in another field nothing pastes; its HTML is never read")
    func browserPicture() {
        let lazy = Lazy()
        let copied = board([.html, .png], lazy)
        defer { copied.releaseGlobally() }
        #expect(PasteGuard.outcome(copied, chat: true, viewTakesPictures: false) == .picture(.data(lazy.png)))
        #expect(PasteGuard.outcome(copied, chat: false, viewTakesPictures: false) == .nothing)
        // Notes' editor saves the picture itself, from the PNG.
        #expect(PasteGuard.outcome(copied, chat: false, viewTakesPictures: true) == .pass)
        #expect(!lazy.asked.contains(.html))
    }

    @Test("The AI page's chat takes a picture pasted from clipboard history: the panel had the keyboard, so the chat's input had none (check 8)")
    func fromHistory() throws {
        let page = AppWindowModel(defaults: try #require(UserDefaults(suiteName: testSuite())))
        page.go(AppPlace(.ai))
        page.onScreen = true
        let app = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [], backing: .buffered, defer: true)
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [], backing: .buffered, defer: true)
        let panel = AIChatPanel(drops: BarDropPanelTests.drops(), page: { false })
        #expect(panel.takesPictures(in: app, app: app, page: page))
        #expect(!panel.takesPictures(in: other, app: app, page: page))
        // AI › Setup's fields are no chat.
        page.go(AppPlace(.aiSetup))
        #expect(!panel.takesPictures(in: app, app: app, page: page))
        page.go(AppPlace(.ai))
        page.onScreen = false
        #expect(!panel.takesPictures(in: app, app: app, page: page))
    }

    @Test("Cmd+V in the open clipboard panel's search gives a picture to the AI page's chat behind it (check 8)")
    func panelOverChat() {
        let app = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [], backing: .buffered, defer: true)
        let history = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [], backing: .buffered, defer: true)
        let chat: (NSWindow) -> Bool = { $0 === app }
        #expect(PasteGuard.chatTakes(history, main: app, takes: chat))
        #expect(PasteGuard.chatTakes(app, main: nil, takes: chat))
        #expect(!PasteGuard.chatTakes(history, main: history, takes: chat))
        #expect(!PasteGuard.chatTakes(history, main: nil, takes: chat))
    }

    @Test("Text on the board pastes as AppKit pastes it; a copied screenshot (PNG alone) goes to the AI chat")
    func textAndScreenshot() {
        let lazy = Lazy()
        let text = board([.html, .string], lazy)
        defer { text.releaseGlobally() }
        #expect(PasteGuard.outcome(text, chat: true, viewTakesPictures: false) == .pass)
        #expect(PasteGuard.outcome(text, chat: false, viewTakesPictures: false) == .pass)
        let pixels = Lazy()
        let shot = board([.png], pixels)
        defer { shot.releaseGlobally() }
        #expect(PasteGuard.outcome(shot, chat: true, viewTakesPictures: false) == .picture(.data(pixels.png)))
        #expect(PasteGuard.outcome(shot, chat: false, viewTakesPictures: false) == .pass)
        #expect(!lazy.asked.contains(.html))
    }
}
