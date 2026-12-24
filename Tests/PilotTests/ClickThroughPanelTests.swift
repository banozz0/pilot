import AppKit
import Testing
@testable import Pilot

/// Sven, 2026-12-24: 11% CPU while the mouse moved. Measured on a bare app: under a click-through window as big as the
/// screen 394 of 528 moves reached the app, under one of these none.
@MainActor
@Suite("Click-through panels")
struct ClickThroughPanelTests {
    @Test("A click-through overlay leaves out AppKit's ask for every mouse move, which macOS still has; one that takes clicks keeps it")
    func asksForNoMoves() throws {
        let ask = NSSelectorFromString("_updateMouseMovedState")
        try #require(NSPanel.instancesRespond(to: ask), "this macOS asks another way: overlays bring Pilot every mouse move again")
        func own(_ panel: NSPanel) -> Bool { type(of: panel).instanceMethod(for: ask) != NSPanel.instanceMethod(for: ask) }
        #expect(own(WindowBorderPanel.overlay()))
        #expect(!own(GapHandlePanels.panel()) && !GapHandlePanels.panel().ignoresMouseEvents)
    }
}
