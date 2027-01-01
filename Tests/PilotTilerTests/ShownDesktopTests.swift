import AppKit
import PilotCore
@testable import PilotTiler
import Testing

/// Show desktop ends when one of the windows it put away is picked, the one in front at the press too (Sven, 2026-12-31:
/// after Option+Down, the app he had just used stayed off screen from the dock and from the overview).
extension TilerTreeTests {
    @MainActor
    @Suite
    struct ShownDesktopTests {
        /// Windows 1 and 2 on the first display's workspace and 10 on the second's, 1 in front, then Show desktop pressed.
        private func putAway() async throws -> (tiler: InProcessTiler, held: Workspace) {
            unitTestScreen.withLock { $0.monitors = [testMonitorInfo, testSecondMonitorInfo] }
            gcMonitors()
            let held = Workspace.get(byName: name), side = Workspace.get(byName: "side")
            #expect(testMonitorInfo.setActiveWorkspace(held) && testSecondMonitorInfo.setActiveWorkspace(side))
            try TestWindow.new(id: 10, parent: side.rootTilingContainer)
            let front = try TestWindow.new(id: 1, parent: held.rootTilingContainer)
            try TestWindow.new(id: 2, parent: held.rootTilingContainer)
            #expect(try front.focusWindow())
            try updateFocusCache(front)
            let tiler = testTiler()
            try await tiler.run(.toggleDesktop)
            #expect(workspaceShowingDesktop() === held)
            return (tiler, held)
        }

        /// The docks, the overview, the menu and the shelf all ask for a window by its id.
        @Test(arguments: [1, 2]) func pickingAWindowPutAwayBringsItBack(_ id: Int) async throws {
            let (tiler, held) = try await putAway()
            var heard = 0
            showDesktopEnded = { heard += 1 }
            defer { showDesktopEnded = {} }
            try await tiler.run(.focusWindow(id: id))
            #expect(workspaceShowingDesktop() == nil)
            #expect(focus.windowOrNil?.windowId == UInt32(id) && focus.workspace === held)
            #expect(heard == 1, "the desktop's widgets hear it")
        }

        /// Option+Down, then Close window: the app in front closed a window nobody saw (review, 2027-01-01).
        @Test func keysThatCloseLeaveOutTheWindowsPutAway() async throws {
            let (tiler, held) = try await putAway()
            #expect(isHeldByShowDesktop(1) && isHeldByShowDesktop(2))
            try await tiler.run(.closeAllButCurrent)
            #expect(held.allLeafWindowsRecursive.map(\.windowId).sorted() == [1, 2], "Close other windows too")
            try TestWindow.new(id: 3, parent: held.macOsNativeFullscreenWindowsContainer)
            #expect(!isHeldByShowDesktop(3), "in full screen it stays in sight")
            #expect(!isHeldByShowDesktop(10), "the other display's windows are in sight")
            #expect(!isHeldByShowDesktop(nil))
            try await tiler.run(.toggleDesktop)
            #expect(!isHeldByShowDesktop(1), "all back")
        }

        @Test func aWindowOnAnotherDisplayLeavesThemAway() async throws {
            let (tiler, held) = try await putAway()
            try await tiler.run(.focusWindow(id: 10))
            #expect(workspaceShowingDesktop() === held)
            try await tiler.run(.focusWindow(id: 1))
            #expect(workspaceShowingDesktop() == nil, "picked from the other display")
        }

        /// Cmd+Tab, a notification or a link back to the app in front at the press, after a click on the desktop.
        @Test func theAppInFrontAtThePressComingForwardBringsItBack() async throws {
            let (_, held) = try await putAway()
            try updateFocusCache(nil) // the desktop clicked: Finder in front, no window
            #expect(workspaceShowingDesktop() === held, "a click on the desktop keeps them away")
            shownDesktop?.activated(TestApp.shared.pid)
            try updateFocusCache(Window.get(byId: 1))
            #expect(workspaceShowingDesktop() == nil)
        }

        /// Quick Look over the desktop, closed: Pilot gives the front back, and nothing was picked (review, 2026-12-31).
        @Test func theFrontPilotGivesBackLeavesThemAway() async throws {
            let (_, held) = try await putAway()
            try updateFocusCache(nil) // Quick Look has the front
            TilerOwnWindows.handingBack(to: TestApp.shared.pid)
            shownDesktop?.activated(TestApp.shared.pid)
            try updateFocusCache(Window.get(byId: 1))
            #expect(workspaceShowingDesktop() === held)
            shownDesktop?.activated(TestApp.shared.pid)
            try updateFocusCache(Window.get(byId: 1))
            #expect(workspaceShowingDesktop() == nil, "Cmd+Tab to it later is a pick")
        }

        /// An app whose new windows keep focus where it was opens one: focus stays at the press's window, the new one shows.
        @Test func aNewWindowThatTakesNoFocusBringsThemBack() async throws {
            let (_, held) = try await putAway()
            let opened = try TestWindow.new(id: 3, parent: held.rootTilingContainer)
            keepingFocus = (opened: 3, kept: 1, at: .now)
            try updateFocusCache(opened)
            #expect(focus.windowOrNil?.windowId == 1)
            #expect(workspaceShowingDesktop() == nil)
        }

        /// An app too slow to answer has no focused window for a session (AxTimeout): its answer later is no pick.
        @Test func aSlowAnswerLeavesThemAway() async throws {
            let (_, held) = try await putAway()
            try updateFocusCache(nil)
            try updateFocusCache(Window.get(byId: 1))
            #expect(workspaceShowingDesktop() === held)
        }
    }
}
