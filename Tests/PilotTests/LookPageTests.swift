#if DEBUG
import AppKit
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// The Themes page (card agent-bo-95422896): a theme card's press picks its theme. The real page is drawn offscreen on a Look of its own (a fake Ghostty, its own defaults), and clicked where it draws the words, as a mouse would (offscreen SwiftUI builds no accessibility
/// tree to press).
@MainActor
@Suite("Look page")
struct LookPageTests {
    func look() -> (Look, LookTests.FakeGhostty) {
        let ghostty = LookTests.FakeGhostty()
        return (Look(themes: LookTests.themes, ghostty: ghostty, defaults: LookTests.defaults()), ghostty)
    }

    /// `view` hosted in a borderless window that is never shown; the window stays open while `body` runs.
    func hosted(_ view: some View, height: CGFloat = 900, _ body: (NSView) throws -> Void) throws {
        testApp()
        let host = NSHostingView(rootView: view)
        host.frame.size = CGSize(width: 1000, height: height)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        // On the window list but far off every screen: SwiftUI takes clicks only in a window that is on it. A borderless
        // window never becomes key, so nothing of Sven's loses focus and nothing shows.
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        defer { window.close() }
        PanelTestSupport.pump()
        host.layoutSubtreeIfNeeded()
        try body(host)
    }

    /// Clicks the middle of the words `label` where the page draws them: found by reading the page back with Vision,
    /// then a mouse down and up sent to the window, as a click arrives. False when the words are not on the page.
    /// Vision reads a row's ⓘ into its label's line ("Border width ©"), so a label is matched as a line's start.
    static func click(_ label: String, in host: NSView) throws -> Bool {
        let text = try recognisedText(in: try #require(snapshot(host, scale: 2)))
        guard let box = text.first(where: { Self.reads($0.text, label) })?.box, let window = host.window else { return false }
        let size = host.bounds.size
        let local = CGPoint(x: box.midX * size.width, y: host.isFlipped ? (1 - box.midY) * size.height : box.midY * size.height)
        let point = host.convert(local, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
            PanelTestSupport.pump(0.05)
        }
        PanelTestSupport.pump(0.2)
        return true
    }

    /// Whether Vision's `line` is the words `label`, alone or with the ⓘ beside them read as one more mark.
    static func reads(_ line: String, _ label: String) -> Bool { line == label || line.hasPrefix(label + " ") && line.count <= label.count + 2 }

    /// Every run, without reading words: a theme card takes a mouse press as a click, and the page is drawn for a Look
    /// twice, then with another theme picked, the other style and Glass on, so each choice is seen to change the page.
    /// Clicking the page's own cards and switches, and reading the border's width, need Vision: the opt-in tests below.
    @Test("A theme card is pressed by a mouse click")
    func cardPress() throws {
        var picks = 0
        let card = ThemeCard(theme: try #require(PilotTheme.designed.first), picked: false) { picks += 1 }.frame(width: 220, height: 110)
        try hosted(card) { (host: NSView) throws in
            let window = try #require(host.window)
            let point = host.convert(CGPoint(x: host.bounds.midX, y: host.bounds.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                window.sendEvent(event)
                PanelTestSupport.pump(0.05)
            }
        }
        #expect(picks == 1)
    }

    /// Themes › Catalogue's dead Get and Apply (Sven on build 3995): a catalogue tile's desk wears a 1 pt clear wallpaper
    /// filled to its width, a square that ran past the 150 pt desk and took the click meant for the button of the tile
    /// above it. A desk takes no click outside itself.
    @Test("A desk's wallpaper takes no click outside the desk")
    func deskKeepsItsClicks() throws {
        var presses = 0
        let theme = try #require(PilotTheme.designed.first)
        let page = VStack(spacing: 0) {
            Button { presses += 1 } label: { Color.gray.frame(width: 300, height: 60) }.buttonStyle(.plain)
            LookDesk(colors: ThemeColors(theme), picture: Image(nsImage: NSImage(size: NSSize(width: 1, height: 1))))
                .frame(width: 300, height: 150)
        }
        try hosted(page, height: 210) { (host: NSView) throws in
            // The button's middle, 30 pt above the desk.
            let point = host.convert(CGPoint(x: host.bounds.midX, y: host.isFlipped ? 30 : host.bounds.height - 30), to: nil)
            PanelTestSupport.click(try #require(host.window), at: point)
        }
        #expect(presses == 1)
    }

    /// The Themes page's first pass gave its desk no room, and a width that was not a number ended the app (1 January 2027).
    @Test("A desk without room has real sizes", arguments: [CGSize.zero, CGSize(width: 300, height: 0), CGSize(width: 18, height: 200), CGSize(width: 300, height: 200)])
    func deskWithoutRoom(size: CGSize) {
        let desk = LookDesk.Layout(size)
        for rect in [desk.editor, desk.terminal, desk.graph] {
            #expect([rect.origin.x, rect.origin.y, rect.size.width, rect.size.height].allSatisfy { $0.isFinite && $0 >= 0 }, "\(rect)")
        }
    }

    @Test("The page draws the picked theme and its material")
    func pageDrawsChoices() throws {
        func page(_ change: (Look) -> Void = { _ in }) throws -> some View {
            let (look, _) = look()
            change(look)
            return LookPage(look: look)
                .frame(width: 1000, height: CGFloat(height)).clipped().pilotTheme(look: look)
        }
        // Tall enough for the theme cards and their window pictures.
        let height = 1600
        // One render in one main-actor turn, so every page sees the same moment and no other suite runs between; a gap
        // between pages, as a page drew some of its neighbour's edge without one.
        let pages = [try page(), try page(), try page { $0.pick("garnet") }, try page { $0.glass = true }]
        let gap = 200
        let view = VStack(spacing: CGFloat(gap)) { ForEach(pages.indices, id: \.self) { pages[$0] } }
        let rep = try #require(snapshot(drawing: view, scale: 1))
        let data = try #require(rep.bitmapData), row = rep.bytesPerRow
        // Pixels that differ from the first page's. The same Look's glyphs land up to about 200 pixels apart from one page
        // to the next (the theme names shrink to fit); a switch flipped moves over 1,100.
        func differing(_ i: Int, from first: Int = 0) -> Int {
            let a = UnsafeRawPointer(data + first * (height + gap) * row).bindMemory(to: UInt32.self, capacity: height * row / 4)
            let b = UnsafeRawPointer(data + i * (height + gap) * row).bindMemory(to: UInt32.self, capacity: height * row / 4)
            return (0..<height * row / 4).count { a[$0] != b[$0] }
        }
        #expect(differing(1) < 500, "the same Look draws differently")
        for (i, change) in ["theme", "material"].enumerated() {
            #expect(differing(i + 2) > 500, "the \(change) draws nothing new")
        }
    }

    /// Opt-in: Vision finds the words to click on the main actor and, on a loaded Mac, stalls it for minutes (e5rt
    /// errors), starving every other suite; `cardPress` and `pageDrawsChoices` stand in for it in every run.
    @Test("A theme card's press picks its theme and restyles Ghostty",
          .enabled(if: ProcessInfo.processInfo.environment["PILOT_LIVE"] == "1"))
    func picks() throws {
        let (look, ghostty) = look()
        // Tall enough for the rows under the style picker (story 137).
        let page = LookPage(look: look).frame(width: 1000, height: 1600).pilotTheme(look: look)
        try hosted(page, height: 1600) { (host: NSView) throws in
            #expect(look.themeID == PilotTheme.defaultID)
            #expect(try Self.click("Garnet", in: host), "no Garnet card on the page")
            #expect(look.themeID == "garnet")
            #expect(ghostty.written.last?.theme?.id == PilotTheme.named("garnet")?.source)
        }
    }

    /// Tiling's focused window, Border and Dim other windows each with its preset (page map, Sven 2026-10-17; the Tiling
    /// pass), drawn on their own for `look`.
    func focusedWindow(_ look: Look) -> some View {
        VStack(alignment: .leading, spacing: 16) { FocusedWindowBlock(look: look, place: .focusedBorder); FocusedWindowBlock(look: look, place: .focusedDim) }.padding(20).frame(width: 1000, height: 760, alignment: .top).pilotTheme(look: look)
    }

    /// The Focused window's exact rows (pilot-ui-redesign T16; on Tiling's front since pages-fill), drawn on their own for `look`.
    func focusedWindowMore(_ look: Look) -> some View {
        VStack(alignment: .leading, spacing: 16) { FocusedWindowBlock(look: look, place: .focusedBorder); FocusedWindowBlock(look: look, place: .focusedDim) }.padding(20).frame(width: 1000, height: 760, alignment: .top).pilotTheme(look: look)
    }

    /// Card agent-bo-95422950's row, on Tiling's Focused window block: the border as a preset on the front, Off its switch
    /// (pilot-ui-redesign T16), and its width on More.
    @Test("Focused window shows the border and its width", .enabled(if: ProcessInfo.processInfo.environment["PILOT_LIVE"] == "1"))
    func border() throws {
        let (look, _) = look()
        look.windowBorderWidth = 3
        try hosted(focusedWindowMore(look), height: 760) { (host: NSView) throws in
            let words = try recognisedText(in: try #require(snapshot(host, scale: 2))).map(\.text)
            #expect(words.contains { Self.reads($0, "Width") }, "no border width row on More: \(words)")
            // Vision may read the stepper's arrows into the same line ("3 pt *").
            #expect(words.contains { $0.hasPrefix("3 pt") }, "no border width on More: \(words)")
        }
        try hosted(focusedWindow(look), height: 760) { (host: NSView) throws in
            let words = try recognisedText(in: try #require(snapshot(host, scale: 2))).map(\.text)
            #expect(words.contains { Self.reads($0, "Border") }, "no border row on the front: \(words)")
            #expect(look.windowBorder)
            // The first Off read is the Border row's, above Dim other windows'.
            #expect(try Self.click("Off", in: host))
            #expect(!look.windowBorder && look.windowBorderWidth == 3)
        }
    }

    @Test("Renders: the border's colour row with Custom picked (Sven, 2026-10-10)")
    func borderColourRender() throws {
        guard ProcessInfo.processInfo.environment["PILOT_RENDER_DIR"] != nil else { return }
        let (look, _) = look()
        look.windowBorderColour = .custom(0xC62828)
        try StripStyleTests.write(try rendered(focusedWindowMore(look), wait: 0.8), "look-border")
    }
}
#endif
