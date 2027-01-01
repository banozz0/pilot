import AppKit
import PilotCore
@testable import PilotTiler
import Testing

/// Option+Down (Sven, 2027-01-01): what he opens over the desktop comes back alone and fills the screen, the next press
/// puts it away too with the earlier windows still away, and only a press with none on show brings them all back.
extension TilerTreeTests {
    @MainActor
    @Suite
    struct ShownDesktopTests {
        private var tiler: InProcessTiler { testTiler() }

        /// Windows 1, 2 and 3 on the first display's workspace and 10 on the second's, 1 in front, then Show desktop pressed.
        private func putAway() async throws -> Workspace {
            unitTestScreen.withLock { $0.monitors = [testMonitorInfo, testSecondMonitorInfo] }
            gcMonitors()
            let held = Workspace.get(byName: name), side = Workspace.get(byName: "side")
            #expect(testMonitorInfo.setActiveWorkspace(held) && testSecondMonitorInfo.setActiveWorkspace(side))
            try TestWindow.new(id: 10, parent: side.rootTilingContainer)
            for id in [1, 2, 3] as [UInt32] { try TestWindow.new(id: id, parent: held.rootTilingContainer) }
            forgetNativeFocus() // the test before this one's
            try macOSFocuses(1)
            try await press()
            #expect(shown(held) == [] && held.showsDesktop)
            return held
        }

        private func press() async throws { try await tiler.run(.toggleDesktop) }
        private func shown(_ workspace: Workspace) -> [UInt32] { workspace.shownWindows.map(\.windowId) }
        private func window(_ id: UInt32) throws -> Window { try #require(Window.get(byId: id)) }

        /// macOS focuses window `id`, or none, and a complete refresh runs; `opened`, its app came to the front for it.
        private func macOSFocuses(_ id: UInt32?, opened: Bool = false, now: ContinuousClock.Instant = .now) throws {
            if opened { appFront.activated(TestApp.shared.pid) }
            try updateFocusCache(id.map(window))
            settlePutAway(now: now)
        }

        /// Window `id` closes and macOS goes on to `next` by itself: with its app's quit, as an app coming forward.
        private func close(_ id: UInt32, next: UInt32?, quits: Bool) throws {
            if quits { appFront.activated(TestApp.shared.pid) }
            try updateFocusCache(next.map(window))
            try window(id).closeAxWindow()
            settlePutAway()
        }

        @Test(arguments: [false, true]) func closingTheOneAppLeavesTheEarlierWindowsAway(_ quits: Bool) async throws {
            let held = try await putAway()
            try macOSFocuses(2, opened: true)
            #expect(shown(held) == [2])
            try close(2, next: 1, quits: quits)
            #expect(shown(held) == [], "macOS going on to the next app is no pick")
            try macOSFocuses(1)
            #expect(shown(held) == [], "nor at the next refresh")
            try macOSFocuses(3, opened: true)
            #expect(shown(held) == [3], "a pick after it is one")
        }

        /// The close is known first, the next app comes forward a moment later.
        @Test func theNextAppComingForwardLateIsNoPick() async throws {
            let held = try await putAway()
            try macOSFocuses(2, opened: true)
            try close(2, next: nil, quits: false)
            let now = ContinuousClock.now
            try macOSFocuses(3, opened: true, now: now + .milliseconds(300))
            #expect(shown(held) == [])
            try macOSFocuses(1, opened: true, now: now + .seconds(5))
            #expect(shown(held) == [1])
        }

        @Test func theSecondPressPutsTheAppAwayAndTheThirdBringsAllBack() async throws {
            let held = try await putAway()
            try macOSFocuses(2, opened: true)
            try await press()
            #expect(shown(held) == [], "the app goes, the earlier windows stay away")
            // Still in front, its app says so again.
            try macOSFocuses(2)
            try macOSFocuses(nil)
            try macOSFocuses(2)
            #expect(shown(held) == [])
            try await press()
            #expect(shown(held) == [1, 2, 3] && held.putAway == nil)
            #expect(focus.windowOrNil?.windowId == 2, "the one last in focus")
        }

        @Test func aSecondAppStandsBesideTheFirstAndBothGoAway() async throws {
            let held = try await putAway()
            try macOSFocuses(3, opened: true)
            try macOSFocuses(1, opened: true)
            #expect(shown(held) == [1, 3])
            #expect(try await tiler.run(.focus(.right)) == "")
            #expect(focus.windowOrNil?.windowId == 3, "a focus key goes over the one away between them")
            try await press()
            #expect(shown(held) == [])
        }

        /// The docks, the overview, the menu and the shelf all ask for a window by its id.
        @Test(arguments: [1, 2]) func pickingAWindowByItsIdBringsItBackAlone(_ id: Int) async throws {
            let held = try await putAway()
            var heard = 0
            showDesktopChanged = { heard += 1 }
            defer { showDesktopChanged = {} }
            try await tiler.run(.focusWindow(id: id))
            #expect(shown(held) == [UInt32(id)] && focus.windowOrNil?.windowId == UInt32(id))
            #expect(heard == 1, "the desktop's widgets hear it")
        }

        /// One app with several windows: the one it was opened at comes, another of its own once he goes to it, and its new
        /// one at once; closing one brings no other.
        @Test func anAppWithSeveralWindowsShowsTheOnesHeGoesTo() async throws {
            let held = try await putAway()
            try macOSFocuses(1, opened: true)
            #expect(shown(held) == [1], "the one in front at the press too")
            try macOSFocuses(2)
            #expect(shown(held) == [1, 2])
            try TestWindow.new(id: 4, parent: held.rootTilingContainer)
            try macOSFocuses(4)
            #expect(shown(held) == [1, 2, 4])
            try close(4, next: 3, quits: false)
            #expect(shown(held) == [1, 2])
            #expect(held.toLiveFocus().windowOrNil?.windowId == 2, "focus goes back to the one on show last in it")
        }

        @Test func anAppOnAnotherDisplayLeavesThemAway() async throws {
            let held = try await putAway(), side = Workspace.get(byName: "side")
            try await tiler.run(.focusWindow(id: 10))
            #expect(shown(held) == [])
            try await press()
            #expect(shown(side) == [] && shown(held) == [], "the press puts that one away")
            try await press()
            #expect(shown(side) == [10] && shown(held) == [], "and back; the first display waits for its own press")
        }

        @Test func anAppOnAnotherWorkspaceLeavesThemAway() async throws {
            let held = try await putAway(), other = Workspace.get(byName: "other")
            try TestWindow.new(id: 20, parent: other.rootTilingContainer)
            #expect(testMonitorInfo.setActiveWorkspace(other) && testMonitorInfo.setActiveWorkspace(held))
            try macOSFocuses(20, opened: true)
            #expect(focus.workspace === other)
            try await tiler.run(.workspace(held.name))
            #expect(shown(held) == [] && focus.windowOrNil == nil)
            try await press()
            #expect(shown(held) == [1, 2, 3])
        }

        /// Quick Look over the desktop, closed: Pilot gives the front back, and nothing was picked (review, 2026-12-31).
        @Test(arguments: [1, 2] as [UInt32]) func theFrontPilotGivesBackLeavesThemAway(_ id: UInt32) async throws {
            let held = try await putAway()
            try macOSFocuses(nil)
            TilerOwnWindows.handingBack(to: TestApp.shared.pid)
            try macOSFocuses(id, opened: true)
            #expect(shown(held) == [])
            try macOSFocuses(id, opened: true)
            #expect(shown(held) == [id], "Cmd+Tab to it later is a pick")
        }

        @Test func theAppFillsTheScreenAndEveryTileComesBackAsItWas() async throws {
            let held = try await putAway()
            try await press()
            try window(1).setWeight(.h, 900)
            try await held.layoutWorkspace()
            let before = [1, 2, 3].map { try? (window($0) as? TestWindow)?.axRect }
            try await press()
            try macOSFocuses(2, opened: true)
            try await held.layoutShown()
            let room = held.workspaceMonitor.visibleRectPaddedByOuterGaps
            let rect = try #require((window(2) as? TestWindow)?.axRect)
            #expect(rect.width == room.width && rect.height == room.height - 1 && rect.minX == room.minX)
            for change in [.move(id: 2, .left), .toggleScrolling(workspace: held.name), .arrange(workspace: held.name, .grid, windows: [2])] as [AeroCommand] {
                await #expect(throws: TilerCallRefused.self) { try await tiler.run(change) }
            }
            try await press()
            try await press()
            try await held.layoutWorkspace()
            #expect([1, 2, 3].map { try? (window($0) as? TestWindow)?.axRect } == before)
        }

        @Test func closeOthersLeavesTheOnesAway() async throws {
            let held = try await putAway()
            try macOSFocuses(1, opened: true)
            try macOSFocuses(2, opened: true)
            try await tiler.run(.closeAllButCurrent)
            #expect(held.laidOutWindows.map(\.windowId) == [2, 3], "3 is away, out of sight")
        }

        /// Pilot quits with windows away: each is in the tree for the unpark, and none is away when it starts again.
        @Test func quittingPilotForgetsThemAway() async throws {
            let held = try await putAway()
            try macOSFocuses(2, opened: true)
            tiler.stop()
            #expect(held.putAway == nil && shown(held) == [1, 2, 3])
        }
    }
}
