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
        private let a = TestApp(pid: 101), b = TestApp(pid: 102), c = TestApp(pid: 103)

        /// Windows 1 and 2 of app a, 3 of b and 4 of c on the first display's workspace, 10 of b on the second's, 1 in
        /// front, then Show desktop pressed.
        private func putAway() async throws -> Workspace {
            unitTestScreen.withLock { $0.monitors = [testMonitorInfo, testSecondMonitorInfo] }
            gcMonitors()
            let held = Workspace.get(byName: name), side = Workspace.get(byName: "side")
            #expect(testMonitorInfo.setActiveWorkspace(held) && testSecondMonitorInfo.setActiveWorkspace(side))
            try TestWindow.new(id: 10, parent: side.rootTilingContainer, app: b)
            for (id, app) in [(1, a), (2, a), (3, b), (4, c)] as [(UInt32, TestApp)] {
                try TestWindow.new(id: id, parent: held.rootTilingContainer, app: app)
            }
            forgetNativeFocus() // the test before this one's
            appForTests = a
            try macOS(1)
            try await press()
            #expect(shown(held) == [] && held.showsDesktop)
            return held
        }

        private func press() async throws {
            let front = lastFocused
            try await tiler.run(.toggleDesktop)
            if let front, Window.get(byId: front) != nil { try macOS(front) } // the refresh after it
        }
        private func shown(_ workspace: Workspace) -> [UInt32] { workspace.shownWindows.map(\.windowId) }
        private func window(_ id: UInt32) throws -> Window { try #require(Window.get(byId: id)) }
        private var lastFocused: UInt32? { (appForTests as? TestApp)?.focusedWindow?.windowId }

        /// A complete refresh with macOS's focus on window `id`, or none told (an app too slow to answer); `closing` is found
        /// closed by it, as a dead window is: after the focus was read.
        private func macOS(_ id: UInt32?, closing: UInt32? = nil, now: ContinuousClock.Instant = .now) throws {
            let native = try id.map(window)
            if let app = native?.app as? TestApp { (appForTests, app.focusedWindow) = (app, native) }
            try updateFocusCache(native)
            try closing.map(window)?.closeAxWindow()
            _ = try settlePutAway(native, now: now)
            #expect(focus.windowOrNil?.isPutAway != true, "the tiler's focus is on a window out of sight")
        }

        /// He goes to window `id` of another app: Cmd+Tab, the Dock, a click.
        private func opens(_ id: UInt32) throws {
            appFront.activated(try window(id).app.pid)
            try macOS(id)
        }

        /// The app in front quits or is hidden and macOS goes on to window `next` by itself, each way round the two can be told.
        enum Told: CaseIterable { case first, seen, after, afterARefresh, late, latest, slowly }
        private func leaves(_ app: TestApp, closing: UInt32?, next: UInt32, told: Told) throws {
            let pid = try window(next).app.pid
            if told == .slowly { try macOS(nil, closing: closing) } // its window goes long before it does
            if told == .first { appFront.left(app.pid, quits: false) }
            let now = ContinuousClock.now // and the quit after it, as long as seen: most within 70 ms, a slow one in 2.5 s
            let quit = now + (told == .latest ? .milliseconds(2_500) : told == .late ? .milliseconds(650) : .milliseconds(70))
            appFront.activated(pid, frontLeft: told == .seen || told == .slowly, now: now)
            if told == .after { appFront.left(app.pid, quits: true, now: quit) }
            try macOS(next, closing: told == .slowly ? nil : closing, now: now)
            if [.afterARefresh, .late, .latest].contains(told) {
                try macOS(next, now: now + .milliseconds(60))
                appFront.left(app.pid, quits: true, now: quit)
                try macOS(next, now: quit)
            }
        }

        // MARK: macOS goes on by itself: the earlier windows stay away

        @Test(arguments: Told.allCases) func quittingTheOneAppLeavesTheEarlierWindowsAway(_ told: Told) async throws {
            let held = try await putAway()
            try opens(3)
            #expect(shown(held) == [3])
            try leaves(b, closing: 3, next: 4, told: told)
            #expect(shown(held) == [], "macOS going on to the next app is no pick")
            try macOS(nil)
            try macOS(4)
            #expect(shown(held) == [], "nor told again, its app slow in between")
            try opens(1)
            #expect(shown(held) == [1], "a pick after it is one")
        }

        @Test(arguments: Told.allCases) func quittingTheHiddenAppInFrontShowsNothing(_ told: Told) async throws {
            let held = try await putAway()
            try leaves(a, closing: 1, next: 4, told: told)
            #expect(shown(held) == [])
            try opens(3)
            #expect(shown(held) == [3])
        }

        /// The last window away: nothing is left away as the close is found, and it still goes back.
        @Test func theOnlyEarlierWindowGoesBackToo() async throws {
            let held = try await putAway()
            for id in [3, 4] as [UInt32] { try window(id).closeAxWindow() }
            appFront.activated(900)
            try opens(1)
            try macOS(2)
            #expect(held.putAway == nil)
            try macOS(2, closing: 1)
            #expect(shown(held) == [] && held.showsDesktop)
        }

        @Test(arguments: [false, true]) func closingAWindowShowsNoOtherOfItsApp(_ late: Bool) async throws {
            let held = try await putAway()
            appFront.activated(900)
            try opens(1)
            #expect(shown(held) == [1])
            try macOS(2, closing: late ? nil : 1)
            if late { try macOS(2, closing: 1) }
            #expect(shown(held) == [], "its next window is no pick")
            try macOS(2)
            #expect(shown(held) == [])
        }

        /// Quick Look over the desktop, closed: Pilot gives the front back, and nothing was picked (review, 2026-12-31).
        @Test func theFrontPilotGivesBackLeavesThemAway() async throws {
            let held = try await putAway()
            appFront.activated(900)
            TilerOwnWindows.handingBack(to: a.pid)
            try opens(1)
            #expect(shown(held) == [])
            appFront.activated(900)
            try opens(1)
            #expect(shown(held) == [1], "Cmd+Tab to it later is a pick")
        }

        // MARK: His picks, however soon

        @Test func anAppPickedRightAfterACloseComesBack() async throws {
            let held = try await putAway()
            try opens(3)
            try macOS(nil, closing: 3)
            try opens(4)
            #expect(shown(held) == [4], "its app stayed in front: going to another is his")
        }

        /// Cmd+Q and at once Cmd+Tab, the app still quitting, told as macOS's own move is but for his keys (reviews 2 and 3);
        /// or a switch and at once Hide Others. Told before the refresh the switch asked for, its app slow to answer, or after it.
        @Test(arguments: [nil, 20, 650, 2_500], [true, false]) func theAppBeforeAPickMayGoRightAfterIt(_ quitsIn: Int?, _ refreshed: Bool) async throws {
            let held = try await putAway()
            try opens(3)
            let quits = quitsIn != nil, now = ContinuousClock.now, gone = now + .milliseconds(quitsIn ?? 20)
            appFront.activated(c.pid, keys: quits ? HandKeys(count: 7, switchesApps: true) : nil, now: now)
            if refreshed { try macOS(4, now: now) }
            appFront.left(b.pid, quits: quits, now: gone)
            try macOS(4, closing: 3, now: gone)
            #expect(shown(held) == [4])
        }

        /// A Command-Tab explains the one change it made: not the next app's, as the one he went to then quits, nor any once
        /// he clicked (Quit in the menu).
        @Test(arguments: [true, false]) func aCommandTabExplainsOneChange(_ clicks: Bool) async throws {
            let held = try await putAway(), keys = HandKeys(count: 7, switchesApps: true)
            if clicks { try opens(3) } else {
                appFront.activated(b.pid, keys: keys)
                try macOS(3)
            }
            if clicks { appFront.clicked(keys) }
            #expect(shown(held) == [3])
            let now = ContinuousClock.now
            appFront.activated(c.pid, keys: keys, now: now)
            try macOS(4, now: now)
            appFront.left(b.pid, quits: true, now: now + .milliseconds(650))
            try macOS(4, closing: 3, now: now + .milliseconds(650))
            #expect(shown(held) == [])
        }

        /// Cmd+Q on a slow app, macOS shows the next, and he goes on to a third before the quit is told (review 4): the one
        /// between goes away, unless he went back to it, by Command-Tab or a click on its window (review 5).
        @Test(arguments: [650, 2_500], [nil, HandKeys(count: 8, switchesApps: true), HandKeys(count: 7, switchesApps: true)])
        func theOneMacOSShowedGoesThoughHeMovedOn(_ quitsIn: Int, _ back: HandKeys?) async throws {
            let comesBack = back != nil
            let held = try await putAway(), now = ContinuousClock.now, gone = now + .milliseconds(quitsIn)
            try opens(3)
            appFront.activated(c.pid, now: now)
            try macOS(4, now: now)
            appFront.activated(a.pid, keys: HandKeys(count: 7, switchesApps: true), now: now + .milliseconds(300))
            try macOS(1, now: now + .milliseconds(300))
            #expect(shown(held) == [1, 3, 4])
            if comesBack {
                appFront.activated(c.pid, keys: back, now: now + .milliseconds(500))
                try macOS(4, now: now + .milliseconds(500))
            }
            appFront.left(b.pid, quits: true, now: gone)
            try macOS(comesBack ? 4 : 1, closing: 3, now: gone)
            #expect(shown(held) == (comesBack ? [1, 4] : [1]))
            #expect(focus.windowOrNil?.windowId == (comesBack ? 4 : 1), "the focus stays where he went")
        }

        /// The third quits slowly too and macOS brings the one between back: it is not his then either.
        @Test func theOneMacOSShowedTwiceGoes() async throws {
            let held = try await putAway(), now = ContinuousClock.now
            func at(_ ms: Int) -> ContinuousClock.Instant { now + .milliseconds(ms) }
            try opens(3)
            appFront.activated(c.pid, now: now)
            try macOS(4, now: now)
            appFront.activated(a.pid, keys: HandKeys(count: 7, switchesApps: true), now: at(300))
            try macOS(1, now: at(300))
            appFront.activated(c.pid, keys: HandKeys(count: 8, switchesApps: false), now: at(600))
            try macOS(4, now: at(600))
            appFront.left(b.pid, quits: true, now: at(650))
            try macOS(4, closing: 3, now: at(650))
            appFront.left(a.pid, quits: true, now: at(1_250))
            try macOS(4, closing: 1, now: at(1_250))
            #expect(shown(held) == [])
        }

        /// A panel of Pilot's over the one macOS showed gives the front back: still not his. Pilot focusing it for a key is.
        @Test(arguments: [true, false]) func theOneMacOSShowedGoesAfterAPanelOfPilots(_ givesBack: Bool) async throws {
            let held = try await putAway(), now = ContinuousClock.now
            try opens(3)
            appFront.activated(c.pid, now: now)
            try macOS(4, now: now)
            appFront.activated(900, now: now + .milliseconds(200))
            if givesBack { TilerOwnWindows.handingBack(to: c.pid) } else { appFront.handed(to: c.pid) }
            appFront.activated(c.pid, now: now + .milliseconds(400))
            try macOS(4, now: now + .milliseconds(400))
            appFront.left(b.pid, quits: true, now: now + .milliseconds(650))
            try macOS(4, closing: 3, now: now + .milliseconds(650))
            #expect(shown(held) == (givesBack ? [] : [4]))
        }

        /// He opens an app another way, goes back to the one before and quits that, all at once (review 5): the first stays.
        @Test func anAppHeOpenedStaysThoughTheOneBeforeQuitsLater() async throws {
            let held = try await putAway(), now = ContinuousClock.now
            try opens(3)
            for (app, id, ms) in [(c, 4, 0), (b, 3, 500), (c, 4, 1_000)] as [(TestApp, UInt32, Int)] {
                appFront.activated(app.pid, now: now + .milliseconds(ms))
                try macOS(id, now: now + .milliseconds(ms))
            }
            appFront.left(b.pid, quits: true, now: now + .milliseconds(1_070))
            try macOS(4, closing: 3, now: now + .milliseconds(1_070))
            #expect(shown(held) == [4])
        }

        /// Cmd+Q, then Cmd+Tab, and the app goes before he lets go: macOS's next app waits for that (reviews 4 and 5). Let go
        /// on it no switch follows, and it is his; on another it stays away. The quit told before or after.
        @Test(arguments: [true, false], [true, false]) func theSwitcherOpenAsAnAppQuits(_ onIt: Bool, _ toldFirst: Bool) async throws {
            let held = try await putAway(), now = ContinuousClock.now, quit = now + .milliseconds(toldFirst ? 20 : 650)
            func quits() throws {
                appFront.left(b.pid, quits: true, now: quit)
                try macOS(lastFocused, closing: 3, now: quit)
            }
            try opens(3)
            appFront.activated(c.pid, keys: HandKeys(count: 7, switchesApps: false, switcherOpen: true), now: now)
            try macOS(4, now: now)
            #expect(shown(held) == [3], "the switcher is still open")
            if toldFirst { try quits() }
            let keys = HandKeys(count: 7, switchesApps: true)
            if !onIt {
                appFront.activated(a.pid, keys: keys, now: now + .milliseconds(300))
                try macOS(1, now: now + .milliseconds(300))
            }
            // What showPutAwayLetGoOn does, less the refresh it asks for: that would outlive the test and read the real screen.
            let pid = appFront.letGo(keys)
            #expect(pid == (onIt ? c.pid : nil))
            if let pid {
                appFront.opens(pid)
                showPutAway(try window(4))
            }
            try macOS(lastFocused, now: now + .milliseconds(600))
            if !toldFirst { try quits() }
            #expect(shown(held) == [onIt ? 4 : 1])
        }

        /// A Dock click, its app known before it came forward, before its window is told or only after.
        @Test(arguments: 0...2) func anAppClickedOnTheDockStays(_ known: Int) async throws {
            let held = try await putAway(), now = ContinuousClock.now
            try opens(3)
            if known == 0 { appFront.opens(c.pid) }
            appFront.activated(c.pid, now: now)
            if known == 1 { appFront.opens(c.pid) }
            try macOS(4, now: now)
            if known == 2 { appFront.opens(c.pid) }
            appFront.left(b.pid, quits: true, now: now + .milliseconds(650))
            try macOS(4, closing: 3, now: now + .milliseconds(650))
            #expect(shown(held) == [4])
        }

        /// The launcher opens it as Pilot gives the front back to that same app.
        @Test func anAppPilotOpensIsAPickWhateverElseIsTrue() async throws {
            let held = try await putAway()
            appFront.activated(900)
            TilerOwnWindows.handingBack(to: a.pid)
            appFront.opens(a.pid)
            appFront.activated(a.pid, frontLeft: true)
            appFront.left(900, quits: true)
            try macOS(1)
            #expect(shown(held) == [1])
        }

        /// Its app comes forward at another window of its own first: no second one comes.
        @Test func aWindowPickedByItsIdComesAloneOfItsApp() async throws {
            let held = try await putAway()
            try opens(4)
            try await tiler.run(.focusWindow(id: 2))
            appFront.activated(a.pid)
            try macOS(1)
            #expect(shown(held) == [2, 4])
        }

        @Test func theSecondPressPutsTheAppAwayAndTheThirdBringsAllBack() async throws {
            let held = try await putAway()
            try opens(3)
            try await press()
            #expect(shown(held) == [], "the app goes, the earlier windows stay away")
            try macOS(nil)
            try macOS(3)
            #expect(shown(held) == [], "still in front, its app says so again")
            try await press()
            #expect(shown(held) == [1, 2, 3, 4] && held.putAway == nil)
            #expect(focus.windowOrNil?.windowId == 3, "the one last in focus")
        }

        @Test func aSecondAppStandsBesideTheFirstAndBothGoAway() async throws {
            let held = try await putAway()
            try opens(4)
            try opens(1)
            #expect(shown(held) == [1, 4])
            #expect(try await tiler.run(.focus(.right)) == "")
            #expect(focus.windowOrNil?.windowId == 4, "a focus key goes over the ones away between them")
            try await press()
            #expect(shown(held) == [])
        }

        /// The docks, the overview, the menu and the shelf all ask for a window by its id.
        @Test(arguments: [1, 3]) func pickingAWindowByItsIdBringsItBackAlone(_ id: Int) async throws {
            let held = try await putAway()
            var heard = 0
            showDesktopChanged = { heard += 1 }
            defer { showDesktopChanged = {} }
            try await tiler.run(.focusWindow(id: id))
            #expect(shown(held) == [UInt32(id)] && focus.windowOrNil?.windowId == UInt32(id))
            #expect(heard == 1, "the desktop's widgets hear it")
        }

        /// One app with several windows: the one it was opened at comes, another of its own once he goes to it, a new one at once.
        @Test func anAppWithSeveralWindowsShowsTheOnesHeGoesTo() async throws {
            let held = try await putAway()
            appFront.activated(900)
            try opens(1)
            #expect(shown(held) == [1], "the one in front at the press too")
            try macOS(2)
            #expect(shown(held) == [1, 2])
            try TestWindow.new(id: 5, parent: held.rootTilingContainer, app: a)
            try macOS(5)
            #expect(shown(held) == [1, 2, 5])
            try macOS(2, closing: 5)
            #expect(shown(held) == [1, 2])
            #expect(held.toLiveFocus().windowOrNil?.windowId == 2, "focus goes back to the one on show last in it")
        }

        // MARK: Nothing acts on a window out of sight

        @Test func keysLeaveTheWindowsOutOfSightAlone() async throws {
            let held = try await putAway()
            #expect(focus.windowOrNil == nil && focus.workspace === held)
            for change in [.setFloating(id: 1, true), .setPinned(id: 1, true), .closeAllButCurrent, .focus(.right)] as [AeroCommand] {
                await #expect(throws: TilerCallRefused.self) { try await tiler.run(change) }
            }
            #expect(shown(held) == [] && held.laidOutWindows.count == 4)
            #expect(isPutAway(1) && hasWindowsAway(on: held.name) && !hasWindowsAway(on: "side"))
        }

        /// A new window whose app's rule keeps the focus where it was: never on one put away.
        @Test func aKeptFocusIsNeverAWindowAway() async throws {
            let held = try await putAway()
            try TestWindow.new(id: 5, parent: held.rootTilingContainer, app: c)
            keepingFocus = (5, 1, .now)
            appFront.activated(c.pid)
            try macOS(5)
            #expect(focus.windowOrNil?.windowId == 5 && shown(held) == [5])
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
            try TestWindow.new(id: 20, parent: other.rootTilingContainer, app: c)
            #expect(testMonitorInfo.setActiveWorkspace(other) && testMonitorInfo.setActiveWorkspace(held))
            try opens(20)
            #expect(focus.workspace === other)
            try await tiler.run(.workspace(held.name))
            #expect(shown(held) == [] && focus.windowOrNil == nil)
            try await press()
            #expect(shown(held) == [1, 2, 3, 4])
        }

        @Test func theAppFillsTheScreenAndEveryTileComesBackAsItWas() async throws {
            let held = try await putAway()
            try await press()
            try window(1).setWeight(.h, 900)
            try await held.layoutWorkspace()
            let before = [1, 2, 3, 4].map { try? (window($0) as? TestWindow)?.axRect }
            try await press()
            try opens(3)
            try await held.layoutShown()
            let room = held.workspaceMonitor.visibleRectPaddedByOuterGaps
            let rect = try #require((window(3) as? TestWindow)?.axRect)
            #expect(rect.width == room.width && rect.height == room.height - 1 && rect.minX == room.minX)
            for change in [.move(id: 3, .left), .toggleScrolling(workspace: held.name), .arrange(workspace: held.name, .grid, windows: [3])] as [AeroCommand] {
                await #expect(throws: TilerCallRefused.self) { try await tiler.run(change) }
            }
            try await press()
            try await press()
            try await held.layoutWorkspace()
            #expect([1, 2, 3, 4].map { try? (window($0) as? TestWindow)?.axRect } == before)
        }

        @Test func closeOthersLeavesTheOnesAway() async throws {
            let held = try await putAway()
            try opens(3)
            try opens(4)
            try await tiler.run(.closeAllButCurrent)
            #expect(held.laidOutWindows.map(\.windowId) == [1, 2, 4], "1 and 2 are away, out of sight")
        }

        /// In full screen it stays in sight on a Space of its own, there at the press or since: the keys still reach it.
        @Test func aWindowInFullScreenIsNotAway() async throws {
            let held = try await putAway()
            try await press()
            try TestWindow.new(id: 6, parent: held.macOsNativeFullscreenWindowsContainer, app: c)
            try await press()
            #expect(held.showsDesktop && isPutAway(4) && !isPutAway(6))
            try window(4).bind(to: held.macOsNativeFullscreenWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
            try opens(3)
            #expect(shown(held) == [3] && isPutAway(1) && !isPutAway(4))
        }

        /// Pilot quits with windows away: each is in the tree for the unpark, and none is away when it starts again.
        @Test func quittingPilotForgetsThemAway() async throws {
            let held = try await putAway()
            try opens(3)
            tiler.stop()
            #expect(held.putAway == nil && shown(held) == [1, 2, 3, 4])
        }
    }
}
