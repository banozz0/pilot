import AppKit
import ApplicationServices
import PilotCore
import Testing
@testable import Pilot

/// Sven's report 2026-10-17: the focused-window border lagged a dragged window, and a fast drag lagged the whole screen.
/// Each AX move re-read the focused window on the main thread (eight AX calls into the dragged app, on the key tap's
/// thread); FrameFollower reads the moved window's frame alone, off the main thread, at most once per display frame.
/// A fake clock and a fake reader: no real window is read, framed or drawn.
@MainActor
@Suite("Frame follower")
struct FrameFollowerTests {
    /// What a drag costs: AX calls on the main thread and off it, full reads, border redraws.
    final class Costs {
        var mainAX = 0, offMainAX = 0, fullReads = 0, frameReads = 0, shows = 0, boundsReads = 0, settleReads = 0, threadMoves = 0
    }

    final class CountingSurface: WindowBorderSurface {
        var shown: CGRect?
        let costs: Costs
        init(_ costs: Costs) { self.costs = costs }
        func show(frame: CGRect, width: Int, color: UInt32, above: CGWindowID?) { shown = frame; costs.shows += 1 }
        func hide() { shown = nil }
        /// The line a drag moves from its own thread (DragFollower), as the panel's is.
        func lend(above: CGWindowID) -> UInt32? { shown == nil ? nil : 99 }
    }

    /// A clock the test moves, and the work FrameFollower parks until a time on it: each runs at its own time, in
    /// order, so work it parks in turn (the settle reads' timer) lands where it would.
    @MainActor final class Clock {
        var now: TimeInterval = 0
        var due: [(at: TimeInterval, work: @MainActor () -> Void)] = []
        func advance(to t: TimeInterval) {
            while let i = due.indices.filter({ due[$0].at <= t }).min(by: { due[$0].at < due[$1].at }) {
                let item = due.remove(at: i)
                now = max(now, item.at)
                item.work()
            }
            now = t
        }
    }

    /// Stand-ins for two windows: distinct AX elements, never asked anything.
    static let dragged = AXUIElementCreateApplication(1), other = AXUIElementCreateApplication(2)
    /// AX calls in one full read of the focused window (EngineObservers.axFocusedWindow): the focused window, the
    /// window's six attributes in one, _AXUIElementGetWindow. A frame read is one (FrameFollower.frame).
    static let fullReadCalls = 3

    /// The left button and the display link DragFollower would start: the test ticks it.
    @MainActor final class Mouse {
        var held = false
        var tick: (@MainActor () -> Void)?
        var links = 0
        /// Where the drag's thread last put the border's corner (window-server coordinates).
        var corner: CGPoint?
    }

    struct Rig {
        let observers: EngineObservers, clock: Clock, costs: Costs, surface: CountingSurface, mouse: Mouse
        /// Where the dragged window is now.
        let frame: () -> CGRect
        let move: (CGRect) -> Void
        /// Where the window server draws it, when that is not where the app says it is (Photo Booth).
        let draw: (CGRect?) -> Void
    }

    /// The windows other than the dragged one (7) the window server draws: 8, the one staleAndOtherWindows focuses.
    static let otherWindows: [CGWindowID: CGRect] = [8: CGRect(x: 1000, y: 50, width: 800, height: 600)]

    static func rig(frame fps: Double = 120, settle: [TimeInterval] = FrameFollower.settleDelays) -> Rig {
        let clock = Clock(), costs = Costs()
        nonisolated(unsafe) let shared = costs
        nonisolated(unsafe) var current = CGRect(x: 100, y: 50, width: 800, height: 600)
        var drawn: CGRect?? // nil: where AX says; .some(nil): drawn nowhere
        let follower = FrameFollower(reader: { element, done in
            costs.offMainAX += 1; costs.frameReads += 1
            done(CFEqual(element, dragged) ? current : nil)
        }, now: { clock.now }, after: { delay, work in clock.due.append((clock.now + delay, work)) }, frame: 1 / fps,
           bounds: { id, done in costs.settleReads += 1; done(id == 7 ? drawn ?? current : otherWindows[id]) }, settleDelays: settle)
        let mouse = Mouse()
        // The test ticks on the main thread, so the drag's own thread is this one; the pointer holds the title bar.
        let drag = DragFollower(reader: { id, done in shared.boundsReads += 1; done(id == 7 ? current : nil) },
                                ticker: { tick in mouse.tick = tick; mouse.links += 1; return { mouse.tick = nil } },
                                mover: { _, corner in shared.threadMoves += 1; MainActor.assumeIsolated { mouse.corner = corner } },
                                held: { MainActor.assumeIsolated { mouse.held } }, pointer: { CGPoint(x: current.minX + 400, y: current.minY + 14) },
                                now: { MainActor.assumeIsolated { clock.now } })
        let observers = EngineObservers(follower: follower, drag: drag)
        observers.seed(focusedApp: .current)
        observers.readFocusedWindow = EngineObservers.inPlace { _ in
            costs.mainAX += fullReadCalls; costs.fullReads += 1
            return ("Editor", WindowBorder.Window(frame: current, subrole: "AXStandardWindow", fullScreen: false, minimised: false, windowID: 7), dragged)
        }
        let surface = CountingSurface(costs)
        let border = WindowBorderController(surface: surface, look: WindowBorderControllerTests.look(),
                                            screens: { [CGRect(x: 0, y: 0, width: 3840, height: 2160)] }, primaryHeight: { 2160 })
        observers.onFocusedWindow = { border.update($0) }
        drag.border = { border.lend($0, revoke: $1) }
        drag.giveBack = { border.giveBack() }
        observers.refreshFocusedWindow() // focus lands on it, as kAXFocusedWindowChanged does
        return Rig(observers: observers, clock: clock, costs: costs, surface: surface, mouse: mouse, frame: { current }, move: { current = $0 },
                   draw: { drawn = .some($0) })
    }

    /// A 200 ms drag sending AX a move per millisecond (a 1000 Hz mouse), the window 4 points further each time.
    /// `perMove` is what Pilot does with each move; returns the costs and the main thread's time for the whole drag.
    static func drag(_ rig: Rig, moves: Int = 200, perMove: (Rig) -> Void) -> (costs: Costs, main: Duration) {
        rig.costs.fullReads = 0; rig.costs.mainAX = 0; rig.costs.shows = 0 // the focus read before the drag
        let clock = ContinuousClock()
        let main = clock.measure {
            for i in 1...moves {
                rig.clock.advance(to: Double(i) / 1000)
                rig.move(CGRect(x: 100 + 4 * i, y: 50, width: 800, height: 600))
                perMove(rig)
            }
            rig.clock.advance(to: Double(moves) / 1000 + 1) // the drag stops: whatever is parked runs
        }
        return (rig.costs, main)
    }

    /// The border's panel frame for a window frame: AppKit coordinates, grown by the 2-point line.
    static func border(_ f: CGRect) -> CGRect { CGRect(x: f.minX - 2, y: 2160 - f.maxY - 2, width: f.width + 4, height: f.height + 4) }

    @Test("A 200-move drag: before, 200 full reads on the main thread (600 AX calls); after, one frame read per 120 Hz frame, none on the main thread")
    func dragCost() {
        let before = Self.drag(Self.rig()) { $0.observers.refreshFocusedWindow() } // what the AX callback did with each move
        let after = Self.drag(Self.rig()) { $0.observers.windowMoved(Self.dragged) }
        print("[border-drag] before: \(before.costs.mainAX) AX calls on main in \(before.costs.fullReads) full reads, \(before.costs.shows) border moves, main \(before.main)")
        print("[border-drag] after: \(after.costs.mainAX) AX calls on main, \(after.costs.offMainAX) off main in \(after.costs.frameReads) frame reads, \(after.costs.shows) border moves, main \(after.main)")
        #expect(before.costs.mainAX == 200 * Self.fullReadCalls && before.costs.shows == 200)
        #expect(after.costs.mainAX == 0 && after.costs.fullReads == 0)
        // 200 ms at one read per 8.3 ms frame: 24 frames, plus the first move's read at once
        #expect(after.costs.frameReads <= 26 && after.costs.frameReads >= 24, "\(after.costs.frameReads)")
        #expect(after.costs.shows == after.costs.frameReads)
    }

    /// Sven on build 62: the border did not stick to a dragged window. A 200 ms drag whose app reports a move only every
    /// 50 ms (the pace a busy app may send AX moves at; the real pace is unmeasured): through AX the border moves at
    /// the app's pace; held by the mouse it moves every display frame, from the drag's own thread, led by the pointer
    /// and corrected by the window server's reads (drag-3), and never asks the app.
    @Test("Held by the mouse, the border moves every display frame from the drag's thread, whatever pace AX reports moves at; a held resize hands it back to the main thread")
    func heldFollowsEveryFrame() {
        /// `resize`: the edge is dragged instead, the window 4 points wider each millisecond. `whileHeld`: the main
        /// thread's border moves before the release.
        func run(held: Bool, resize: Bool = false) -> (costs: Costs, rig: Rig, whileHeld: Int) {
            let rig = Self.rig()
            rig.mouse.held = held
            rig.costs.fullReads = 0; rig.costs.mainAX = 0; rig.costs.shows = 0
            var nextFrame = 1.0 / 120
            for ms in 1...200 {
                rig.clock.advance(to: Double(ms) / 1000)
                rig.move(resize ? CGRect(x: 100, y: 50, width: 800 + 4 * ms, height: 600) : CGRect(x: 100 + 4 * ms, y: 50, width: 800, height: 600))
                if ms % 50 == 1 { rig.observers.windowMoved(Self.dragged) }
                if rig.clock.now >= nextFrame { rig.mouse.tick?(); nextFrame += 1.0 / 120 }
            }
            let whileHeld = rig.costs.shows
            rig.mouse.held = false
            rig.mouse.tick?() // the frame after the release ends the drag
            rig.clock.advance(to: 1)
            return (rig.costs, rig, whileHeld)
        }
        let ax = run(held: false), held = run(held: true), resized = run(held: true, resize: true)
        print("[border-drag] AX moves every 50 ms, through AX: \(ax.costs.shows) border moves in 200 ms")
        print("[border-drag] held: \(held.costs.threadMoves) border moves on the drag's thread, \(held.costs.shows) on main, \(held.costs.boundsReads) window server reads, \(held.costs.frameReads) AX frame reads (the release's), \(held.costs.mainAX) AX calls on main")
        // Four AX moves, and the settle read after the last puts the border where the window went on to (tester bug 9)
        #expect(ax.costs.shows == 5)
        #expect(ax.rig.surface.shown == Self.border(ax.rig.frame()))
        // Every 120 Hz frame reads; every one after the first read moves the border, on the drag's thread
        #expect(held.costs.boundsReads == 24 && held.costs.threadMoves == 23, "every 120 Hz frame")
        #expect(held.costs.shows <= 2, "on main only at the release: its last spot, then the settle's AX read")
        #expect(held.rig.observers.drag.lastDrag?.led == 23, "each led by the pointer")
        #expect(held.costs.mainAX == 0 && held.costs.frameReads == 1, "the app is asked once, at the release")
        #expect(held.rig.surface.shown == Self.border(held.rig.frame()))
        #expect(held.rig.mouse.tick == nil && held.rig.mouse.links == 1, "one display link per drag, stopped at the release")
        #expect(held.rig.observers.drag.lastDrag?.moves == 4)
        // popup-drag (Sven on build 3216, a Ghostex page window's edge resize lost the border): lent to the drag, which
        // stops moving it on a resize, the line stayed put until the release; handed back, each read places it
        print("[border-drag] held resize: \(resized.whileHeld) border moves on main while held, \(resized.costs.threadMoves) on the drag's thread")
        #expect(resized.whileHeld >= 20, "every read after the first size change places the line")
        #expect(resized.rig.surface.shown == Self.border(resized.rig.frame()))
    }

    @Test("The border ends exactly on the window when the drag stops")
    func settlesOnTheLastMove() {
        let rig = Self.rig()
        _ = Self.drag(rig, moves: 37) { $0.observers.windowMoved(Self.dragged) }
        #expect(rig.surface.shown == Self.border(rig.frame()))
        #expect(rig.observers.focusedWindowFrame == rig.frame())
        #expect(rig.clock.due.isEmpty, "idle once the drag stopped")
    }

    @Test("A move read while focus went to another window is dropped, held by the mouse too; a move of another window re-reads the focused one, once per frame")
    func staleAndOtherWindows() {
        let rig = Self.rig()
        rig.costs.fullReads = 0
        // Another window of the app moves (the tiler laying it out): the focused one is re-read whole, coalesced
        for i in 1...8 { // within one 8.3 ms frame
            rig.clock.advance(to: Double(i) / 1000)
            rig.observers.windowMoved(Self.other)
        }
        rig.clock.advance(to: 1)
        #expect(rig.costs.fullReads == 2, "the first at once, the other seven a frame later")
        // A read lands after focus moved on: the border keeps the new focused window
        rig.observers.readFocusedWindow = EngineObservers.inPlace { _ in
            ("Other", WindowBorder.Window(frame: CGRect(x: 1000, y: 50, width: 800, height: 600), subrole: "AXStandardWindow",
                                          fullScreen: false, minimised: false, windowID: 8), Self.other)
        }
        rig.observers.refreshFocusedWindow()
        rig.observers.windowMoved(Self.dragged) // its frame read lands for a window no longer focused
        rig.clock.advance(to: 2)
        #expect(rig.surface.shown == Self.border(CGRect(x: 1000, y: 50, width: 800, height: 600)))
        focusMovesMidDrag()
    }

    /// drag-3: the drag's thread moves the border it was lent; focus moving on mid-drag takes it back, so the line
    /// stays on the newly focused window and the drag moves it no more.
    private func focusMovesMidDrag() {
        let rig = Self.rig()
        rig.mouse.held = true
        rig.observers.windowMoved(Self.dragged)
        for ms in 1...40 {
            rig.clock.advance(to: Double(ms) / 1000)
            rig.move(CGRect(x: 100 + 4 * ms, y: 50, width: 800, height: 600))
            if ms % 8 == 0 { rig.mouse.tick?() }
        }
        let lent = rig.costs.threadMoves
        let other = CGRect(x: 1000, y: 50, width: 800, height: 600)
        rig.observers.readFocusedWindow = EngineObservers.inPlace { _ in
            ("Other", WindowBorder.Window(frame: other, subrole: "AXStandardWindow", fullScreen: false, minimised: false, windowID: 8), Self.other)
        }
        rig.observers.refreshFocusedWindow()
        for ms in 41...80 {
            rig.clock.advance(to: Double(ms) / 1000)
            rig.move(CGRect(x: 100 + 4 * ms, y: 50, width: 800, height: 600))
            if ms % 8 == 0 { rig.mouse.tick?() }
        }
        rig.mouse.held = false
        rig.mouse.tick?()
        rig.clock.advance(to: 2)
        #expect(lent >= 3, "the drag moved the lent border: \(lent)")
        #expect(rig.costs.threadMoves == lent, "none once focus moved on")
        #expect(rig.surface.shown == Self.border(other))
    }

    /// Live bug 2026-11-16 and tester bug 9 (2026-11-19): a move read takes the app's frame, which it has at once (the
    /// window server's comes only once the app commits it, and a read of it right after the move found the frame
    /// before it); the window server's is read once the moves stop, and wins where it differs (Photo Booth drawn off
    /// its tile). With no settle reads the border stays at AX's frame, ringing empty space.
    @Test("Moves follow AX's frame; once they stop the window server's frame is read twice and wins (Photo Booth)")
    func settlesOnTheDrawnFrame() {
        func run(settle: [TimeInterval]) -> Rig {
            let rig = Self.rig(settle: settle)
            rig.clock.advance(to: 1)
            rig.costs.settleReads = 0; rig.costs.shows = 0
            rig.move(CGRect(x: 0, y: 30, width: 1920, height: 1050)) // the tile, as AX reports it
            rig.draw(CGRect(x: 400, y: 300, width: 640, height: 480)) // where the window server draws it
            rig.observers.windowMoved(Self.dragged)
            #expect(rig.surface.shown == Self.border(rig.frame()), "the move: AX's frame at once")
            rig.clock.advance(to: 3)
            return rig
        }
        let before = run(settle: []), after = run(settle: FrameFollower.settleDelays)
        let drawn = Self.border(CGRect(x: 400, y: 300, width: 640, height: 480))
        print("[border-settle] no settle reads: border \(before.surface.shown.map { "\($0)" } ?? "nil"), drawn \(drawn)")
        print("[border-settle] settle reads: border \(after.surface.shown.map { "\($0)" } ?? "nil"), \(after.costs.settleReads) window server reads")
        #expect(before.surface.shown != drawn)
        #expect(after.surface.shown == drawn)
        #expect(after.costs.settleReads == FrameFollower.settleDelays.count && after.costs.shows == 2, "two reads, one move")
        #expect(after.clock.due.isEmpty, "idle")
    }

    /// Tester bug 9: a window read the moment it opens is not on screen yet, and one left on another Space is not either.
    @Test("A window not drawn yet has no border until the window server draws it; one drawn nowhere (another Space) loses it")
    func ringsOnceDrawn() {
        let rig = Self.rig()
        rig.clock.advance(to: 1)
        var read = WindowBorder.Window(frame: rig.frame(), subrole: "AXStandardWindow", fullScreen: false, minimised: false, windowID: 7)
        read.drawn = false
        rig.observers.readFocusedWindow = EngineObservers.inPlace { _ in ("Editor", read, Self.dragged) }
        rig.draw(nil)
        rig.observers.refreshFocusedWindow() // it just opened
        #expect(rig.surface.shown == nil, "not drawn yet: no border")
        rig.draw(rig.frame()) // the app commits it
        rig.clock.advance(to: 2)
        #expect(rig.surface.shown == Self.border(rig.frame()), "drawn: the settle reads ring it")
        rig.draw(nil) // a Space switch leaves it on the other Space
        rig.observers.refreshFocusedWindow()
        #expect(rig.surface.shown == nil)
        rig.clock.advance(to: 3)
        #expect(rig.surface.shown == nil, "drawn nowhere: no border")
    }

    @Test("FrameFollower: one read in flight, a pending move waits for it, and the last move is always read")
    func oneAtATime() {
        let clock = Clock()
        var parked: [@MainActor (CGRect?) -> Void] = [], landed: [CGRect?] = []
        let f = FrameFollower(reader: { _, done in parked.append(done) }, now: { clock.now },
                              after: { d, w in clock.due.append((clock.now + d, w)) }, frame: 0.01)
        f.landed = { _, frame in landed.append(frame) }
        f.moved(.frame(Self.dragged))
        f.moved(.frame(Self.dragged))
        clock.advance(to: 0.002)
        #expect(parked.count == 1, "the second move waits for the read in flight")
        parked.removeFirst()(CGRect(x: 1, y: 1, width: 50, height: 50))
        #expect(landed.count == 1 && parked.count == 0)
        clock.advance(to: 0.009)
        #expect(parked.count == 0, "no sooner than a frame after the last read began, at 0")
        clock.advance(to: 0.01)
        #expect(parked.count == 1, "the pending move is read")
        parked.removeFirst()(nil)
        #expect(landed.count == 2 && landed[1] == nil)
        clock.advance(to: 1)
        #expect(parked.isEmpty && clock.due.isEmpty, "idle")
    }

    /// The window server's bounds for a real on-screen window: what a held drag's frame read costs. Reads only, no
    /// Accessibility needed. `PILOT_LIVE=1 swift test --filter FrameFollowerTests`.
    @Test("Live: the window server's bounds of an on-screen window, and their cost",
          .enabled(if: ProcessInfo.processInfo.environment["PILOT_LIVE"] == "1"))
    func liveBounds() throws {
        let window = try #require(EngineObservers.onScreen().first { $0.layer == 0 && $0.info.frame.width > 100 }?.info)
        let clock = ContinuousClock(), n = 500
        let cost = clock.measure { for _ in 0..<n { _ = DragFollower.bounds(of: window.id) } }
        #expect(DragFollower.bounds(of: window.id) == window.frame)
        print("[border-drag] live: window server bounds read \(cost / n) each")
    }

    /// Real AX against the focused window of the frontmost app: what one full read and one frame read cost on this Mac.
    /// Reads only; needs the test runner to have Accessibility. `PILOT_LIVE=1 swift test --filter FrameFollowerTests`.
    @Test("Live: a full read and a frame read of the frontmost app's focused window",
          .enabled(if: ProcessInfo.processInfo.environment["PILOT_LIVE"] == "1"))
    func liveCost() throws {
        try #require(AXIsProcessTrusted(), "the test runner has no Accessibility")
        let app = try #require(NSWorkspace.shared.frontmostApplication)
        let pid = app.processIdentifier
        let read = try #require(try EngineObservers.axFocusedWindow(pid))
        let element = try #require(read.element)
        let clock = ContinuousClock(), n = 200
        let full = clock.measure { for _ in 0..<n { _ = try? EngineObservers.axFocusedWindow(pid) } }
        let frame = clock.measure { for _ in 0..<n { _ = FrameFollower.frame(of: element) } }
        #expect(FrameFollower.frame(of: element) == read.window.frame)
        print("[border-drag] live, \(app.localizedName ?? "?"): full read \(full / n) each, frame read \(frame / n) each")
    }
}
