import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

extension SharedLook {
/// Sven, 2026-10-07: Arrow Down onto the last row of a long search (Search files for "…") left it under the list's
/// edge; only the scroll wheel showed it. The real panel and view, hidden (alpha 0, no mouse), in the styles named
/// (card agent-bo-95423182), each picked here: Look.shared's defaults domain is the test runner's, shared by every run.
@MainActor
@Suite("Menu scroll", .serialized)
struct MenuScrollTests {
    /// Draws `style`'s menu while `body` runs, then puts the pick back.
    static func picking(_ style: PilotStyle, _ body: () throws -> Void) rethrows {
        let look = Look.shared
        let was = look.style
        look.style = style
        defer { look.style = was }
        try body()
    }

    /// Sven, 2026-10-07: an app's ten Cmd+K actions rode over the search line and the kind tabs, the last one hidden with
    /// no hint. They stay under the search line's hairline and scroll there, Arrow Down bringing the last one whole into view.
    @Test("Cmd+K's actions stay under the search line and Arrow Down scrolls the last one into view",
          arguments: PilotStyle.allCases)
    func actionsStayUnderTheSearchLine(_ style: PilotStyle) throws { try Self.picking(style) { try actionsStayUnderTheSearchLine() } }

    func actionsStayUnderTheSearchLine() throws {
        testApp()
        var nav = MenuNavigator(entries: [MenuEntry(title: "Finder", target: .app("com.apple.finder"), home: .apps, running: true)])
        nav.query = "finder"
        _ = nav.handle(.commandK)
        let model = MenuModel(nav: nav)
        // Twelve since Hide on a running app (Sven, 2026-12-09); Pin to the top came and went (Sven 2026-10-20).
        #expect(model.nav.actions?.visible.count == 12)
        let panel = Self.panel(model)
        defer { panel.orderOut(nil) }
        panel.orderFront(nil)
        PanelTestSupport.pump()
        // The list's scroll is the panel's width; the popover's is its own, narrower.
        let scroll = try #require(Self.scrollViews(in: panel.contentView).min { $0.frame.width < $1.frame.width })
        let content = try #require(panel.contentView)
        // Instrument's popover is a ViewThatFits: the plain list when every action fits whole, its scroll only when they do
        // not. C3's bigger panel holds all eleven, so no scroll of the popover's own is the proof that none is cut; Arrow
        // Down still walks to the last one.
        if Look.shared.style == .instrument {
            #expect(scroll.frame.width >= content.bounds.width, "Instrument's eleven actions no longer fit whole: they scroll")
            for _ in 1...10 {
                _ = model.nav.handle(.down)
                PanelTestSupport.pump(0.05)
            }
            #expect(model.nav.actions?.selection == 10)
            return
        }
        #expect(scroll.frame.width < content.bounds.width, "no scroll inside the popover: \(Self.scrollViews(in: panel.contentView).map(\.frame))")
        let searchLine: CGFloat = 62
        let top = scroll.convert(scroll.bounds, to: content).maxY
        #expect(top <= content.bounds.height - searchLine, "the actions start \(content.bounds.height - top) pt from the top")
        // To the one before the last: in view with the list's end at most a hairline below it.
        for _ in 1..<10 {
            _ = model.nav.handle(.down)
            PanelTestSupport.pump(0.15)
        }
        #expect(model.nav.actions?.selection == 9)
        let document = try #require(scroll.documentView)
        let visible = scroll.documentVisibleRect
        #expect(Self.bottomGap(scroll) <= 7, "visible \(visible), document \(document.bounds), flipped \(document.isFlipped)")
        // B3 (Sven, 2026-10-09): the last action, Set Hyper bind, sat under the bottom fade and its chevron. Reaching it
        // scrolls to the list's very end, so nothing is cut below and no fade draws over it.
        _ = model.nav.handle(.down)
        PanelTestSupport.pump(0.15)
        #expect(model.nav.actions?.selection == 10)
        #expect(Self.bottomGap(scroll) <= 1, "last action: visible \(scroll.documentVisibleRect), document \(document.bounds)")
    }

    /// A list can give up room to two rows, as the bind editor's search does under a warning: the pick stays whole there,
    /// also when the next row is taller than what is left, as one with its heading is (review of the faded edges, 2027-01-01).
    @Test("A pick in a list two rows high stays whole")
    func picksWholeInALowList() async throws {
        testApp()
        // Other work on the main thread while the list scrolls: without it each step is drawn in time anyway. Before each step
        // waited for the one before to be drawn, 7 of 20 picks stayed cut beside 5 ms pieces of it and 9 beside 8 ms ones
        // (2027-01-02), so twelve rounds.
        for round in 1...12 {
            let pick = LowPick()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 72), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: LowList(pick: pick))
            (window.alphaValue, window.ignoresMouseEvents) = (0, true)
            defer { window.close() }
            window.orderFront(nil)
            PanelTestSupport.pump(0.1)
            let scroll = try #require(Self.scrollViews(in: window.contentView).first)
            let busy = Task { @MainActor in
                while !Task.isCancelled {
                    let end = Date.now + (round.isMultiple(of: 2) ? 0.008 : 0.005)
                    while Date.now < end {}
                    await Task.yield()
                }
            }
            defer { busy.cancel() }
            pick.at = 2
            // The last step leaves the pick at the top, 72; the ones before it stand at 36, the pick whole there too, and at 100.
            let end = ContinuousClock.now + .seconds(10)
            while abs(scroll.documentVisibleRect.minY - 72) > 0.5, ContinuousClock.now < end {
                PanelTestSupport.pump(0.03)
                try await Task.sleep(for: .milliseconds(10))
            }
            let seen = scroll.documentVisibleRect
            try #require(seen.minY <= 72.5 && seen.maxY >= 107.5, "round \(round): the picked row, 72 to 108, is cut: \(seen)")
        }
    }

    @Observable @MainActor final class LowPick { var at = 0 }

    private struct LowList: View {
        let pick: LowPick
        var body: some View {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(0..<8, id: \.self) { row in
                            VStack(spacing: 0) {
                                if row == 3 { Color.clear.frame(height: 28) }
                                Color.gray.frame(height: 36)
                            }
                            .id(row)
                        }
                    }
                }
                .frame(height: 72)
                .onChange(of: pick.at) { _, new in Cut.near(proxy, to: new, in: 0..<8) }
            }
        }
    }

    /// A list scrolled away by hand, then Arrow Down: the row now picked comes into view clear of the faded edge, not only
    /// the one after it, so Return never runs a row nobody sees (review of the faded edges, 2027-01-01).
    @Test("Arrow Down brings the picked row into view after the list was scrolled away")
    func picksInViewAfterScrollingAway() async throws {
        testApp()
        let look = Look.shared, was = look.style
        look.style = .instrument
        defer { look.style = was }
        var nav = MenuNavigator(entries: (1...40).map { MenuEntry(title: "Sample \($0)", target: .app("dev.sample.\($0)"), home: .apps) })
        nav.query = "sample"
        let model = MenuModel(nav: nav)
        try #require(model.nav.rows.count >= 20)
        let panel = Self.panel(model)
        defer { panel.orderOut(nil) }
        panel.orderFront(nil)
        PanelTestSupport.pump()
        let scroll = try #require(Self.scrollViews(in: panel.contentView).max { $0.documentView?.frame.height ?? 0 < $1.documentView?.frame.height ?? 0 })
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 400))
        scroll.reflectScrolledClipView(scroll.contentView)
        PanelTestSupport.pump()
        _ = model.nav.handle(.down)
        #expect(model.nav.selection == 1)
        // The row over it shows too, so the list stands less than a row down. Its scroll comes a turn later, and a turn only
        // comes while the test waits.
        for _ in 0..<40 where scroll.documentVisibleRect.minY >= MenuPanelSize.instrumentRow {
            PanelTestSupport.pump(0.05)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(scroll.documentVisibleRect.minY < MenuPanelSize.instrumentRow, "the second row is not clear of the top: \(scroll.documentVisibleRect)")
    }

    /// The menu's panel as PilotMenu.makePanel builds it, hidden, on a pointer that never moves. Its default reads the real
    /// one: Sven's or another agent's mouse moving over where the hidden panel sits hovers the rows the keys scroll under
    /// it, and the selection follows the pointer back up the list (the full runs' 3-in-5 flake, 2026-10-12).
    static func panel(_ model: MenuModel) -> NSPanel {
        PanelTestSupport.hide(HUD.makePanel(MenuView(model: model, pointer: PointerTrack { .zero }), surface: .menu))
    }

    /// How far the document's end lies past what shows.
    static func bottomGap(_ scroll: NSScrollView) -> CGFloat {
        guard let document = scroll.documentView else { return .infinity }
        let visible = scroll.documentVisibleRect
        return document.isFlipped ? document.bounds.maxY - visible.maxY : visible.minY - document.bounds.minY
    }

    static func scrollViews(in view: NSView?) -> [NSScrollView] {
        guard let view else { return [] }
        if let scroll = view as? NSScrollView, scroll.documentView != nil { return [scroll] }
        return view.subviews.flatMap { scrollViews(in: $0) }
    }
}
}
