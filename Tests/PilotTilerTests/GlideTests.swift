// Card agent-bo-95423033: tiled windows glide 90 ms (180 until Sven's Q727; ease-out) to their new frames on their app's AX thread, the
// position alone, the size shrunk before the move and grown after it (Sven's Q147). The glide set on a fake clock, and
// layout's choice of where a glide starts.
import AppKit
@testable import PilotTiler
import Testing

@Suite struct GlideSetTests {
    let a = Rect(topLeftX: 0, topLeftY: 0, width: 960, height: 1080)
    let b = Rect(topLeftX: 960, topLeftY: 0, width: 960, height: 1080)
    let c = Rect(topLeftX: 0, topLeftY: 540, width: 1920, height: 540)
    let t0 = ContinuousClock.now

    @Test func easesOutOver180Milliseconds() {
        #expect(GlideSet.frame(from: a, to: b, progress: 0) == a)
        #expect(GlideSet.frame(from: a, to: b, progress: 1) == b)
        // Half the time, seven eighths of the way: 1 - (1 - 0.5)^3
        #expect(GlideSet.frame(from: a, to: b, progress: 0.5).minX == 840)
        var set = GlideSet()
        #expect(set.retarget(1, from: a, to: b, now: t0) == true)
        #expect(set.step(t0 + .milliseconds(90)).map(\.frame) == [GlideSet.frame(from: a, to: b, progress: 0.5)])
        #expect(set.step(t0 + .milliseconds(180)).map(\.frame) == [b]) // lands exactly on the target
        #expect(set.isEmpty)
    }

    /// The size never eases: the smaller one on each side until the window lands, so an app relayouts at most twice a
    /// glide, never once a frame (gliding windows report: a heavy layout missed 50 of 66 frames resized every frame).
    @Test func onlyThePositionEases() {
        let mid = GlideSet.frame(from: a, to: c, progress: 0.5)
        #expect(mid.minY == 472.5 && mid.width == 960 && mid.height == 540) // 7/8 of the way down, narrow and short
        #expect(GlideSet.frame(from: a, to: c, progress: 0.99).size == mid.size)
        #expect(GlideSet.frame(from: a, to: c, progress: 1) == c)
    }

    @Test func aNewTargetStartsFromWhereTheWindowIs() {
        var set = GlideSet()
        _ = set.retarget(1, from: a, to: b, now: t0)
        let there = set.step(t0 + .milliseconds(30))[0].frame
        #expect(set.retarget(1, from: b, to: c, now: t0 + .milliseconds(30)) == true)
        // Not from a, not from b: from where it is, shrunk to c's height before it moves on
        #expect(set.step(t0 + .milliseconds(30))[0].frame == Rect(topLeftX: there.minX, topLeftY: there.minY, width: 960, height: 540))
        #expect(set.step(t0 + .milliseconds(210)).map(\.frame) == [c])
    }

    @Test func aBurstRetargetsOneGlide() {
        var set = GlideSet()
        let targets = (1...10).map { Rect(topLeftX: CGFloat($0) * 10, topLeftY: 0, width: 500, height: 500) }
        for (i, target) in targets.enumerated() {
            _ = set.retarget(1, from: a, to: target, now: t0 + .milliseconds(5 * i))
            #expect(set.step(t0 + .milliseconds(5 * i)).count == 1)
        }
        #expect(set.step(t0 + .milliseconds(45 + 180)).map(\.frame) == [targets[9]])
        #expect(set.isEmpty)
    }

    @Test func theSameTargetAgainKeepsTheGlide() {
        var set = GlideSet()
        _ = set.retarget(1, from: a, to: b, now: t0)
        #expect(set.retarget(1, from: nil, to: b, now: t0 + .milliseconds(50)) == true)
        #expect(set.step(t0 + .milliseconds(90)).map(\.frame) == [GlideSet.frame(from: a, to: b, progress: 0.5)])
    }

    @Test func aJumpEndsTheGlide() {
        var set = GlideSet()
        _ = set.retarget(1, from: a, to: b, now: t0)
        #expect(set.retarget(1, from: nil, to: c, now: t0 + .milliseconds(10)) == false)
        #expect(set.isEmpty)
        #expect(set.retarget(2, from: a, to: a, now: t0) == false) // already there
        let wide = Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080)
        #expect(set.retarget(3, from: wide, to: a, now: t0) == false, "a shrink in place has nothing to wait for")
        // A grow in place waits for the glide's end, when the neighbour gliding out of its way lands (tile-gap)
        #expect(set.retarget(4, from: a, to: wide, now: t0) == true)
        #expect(set.step(t0 + .milliseconds(90)).first { $0.id == 4 }?.frame == a)
        #expect(set.step(t0 + .milliseconds(180)).first { $0.id == 4 }?.frame == wide)
    }
}

@Suite struct GliderTests {
    @Test func aGlidingWindowsOwnMovesAreNotNews() {
        let glider = Glider()
        let a = Rect(topLeftX: 0, topLeftY: 0, width: 960, height: 1080)
        _ = glider.retarget(901, from: a, to: Rect(topLeftX: 960, topLeftY: 0, width: 960, height: 1080), now: .now)
        #expect(isGliding(901) && !isGliding(902) && !isGliding(nil))
        glider.stop(901)
        #expect(!isGliding(901))
        _ = glider.retarget(901, from: nil, to: a, now: .now) // a jump never glides
        #expect(!isGliding(901))
    }
}

/// The timer's ticks with a fake frame writer and a fake clock (AC3): what the app's AX thread would write each frame.
@Suite struct GliderTickTests {
    let a = Rect(topLeftX: 0, topLeftY: 0, width: 960, height: 1080)
    let t0 = ContinuousClock.now

    @Test func aBurstOfTenBindsEndsAtTheLastTargetWithOneGlide() {
        let glider = Glider()
        var writes: [(id: UInt32, frame: Rect, resized: Bool)] = []
        let targets = (0..<10).map { Rect(topLeftX: CGFloat($0 + 1) * 50, topLeftY: 0, width: 960, height: 1080) }
        for (i, target) in targets.enumerated() { // ten binds within 50 ms, a tick between each
            #expect(glider.retarget(911, from: a, to: target, now: t0 + .milliseconds(5 * i)))
            _ = glider.tick(t0 + .milliseconds(5 * i + 2)) { writes.append(($0.id, $0.frame, $0.frame.size != $0.from.size)) }
        }
        #expect(Set(writes.map(\.id)) == [911] && writes.count == 10, "one glide, one write per tick")
        var landed = false
        for frame in 1...15 where !landed {
            landed = glider.tick(t0 + .milliseconds(45 + 16 * frame)) { writes.append(($0.id, $0.frame, $0.frame.size != $0.from.size)) }
        }
        #expect(landed && writes.last?.frame == targets[9] && !isGliding(911))
        #expect(writes.allSatisfy { !$0.resized }, "a pure move never writes a size")
    }

    /// What the run hands TilerFrames, so Pilot's border re-reads a window whose glide it skipped (Sven's test 2026-10-09).
    @Test func eachLandingIsReportedOnce() {
        let glider = Glider()
        _ = glider.retarget(913, from: a, to: Rect(topLeftX: 960, topLeftY: 0, width: 960, height: 1080), now: t0)
        _ = glider.retarget(914, from: a, to: Rect(topLeftX: 0, topLeftY: 540, width: 960, height: 540), now: t0 + .milliseconds(50))
        _ = glider.tick(t0 + .milliseconds(60)) { _ in }
        #expect(glider.takeLanded().isEmpty, "mid-glide")
        _ = glider.tick(t0 + .milliseconds(190)) { _ in }
        #expect(glider.takeLanded() == [913])
        #expect(glider.takeLanded().isEmpty)
        #expect(glider.tick(t0 + .milliseconds(240)) { _ in })
        #expect(glider.takeLanded() == [914])
    }

    /// The AX writes a glide makes, as Glider.run hands each tick to FrameSteps: "size" or "move".
    private func writes(from: Rect, to: Rect) -> [String] {
        let glider = Glider()
        var writes: [String] = []
        #expect(glider.retarget(912, from: from, to: to, now: t0))
        var landed = false
        for frame in 1...30 where !landed {
            landed = glider.tick(t0 + .microseconds(8333 * frame)) { step in
                _ = FrameSteps(current: step.from, target: step.frame, resetSize: false).run(
                    setSize: { _, _ in writes.append("size"); return nil }, setPosition: { _ in writes.append("move") })
            }
        }
        #expect(landed)
        return writes
    }

    @Test func aShrinkingWindowShrinksOnceBeforeItMoves() {
        let w = writes(from: a, to: Rect(topLeftX: 960, topLeftY: 0, width: 640, height: 1080))
        #expect(w.first == "size" && w.dropFirst().allSatisfy { $0 == "move" } && w.count > 15, "\(w)")
    }

    @Test func aGrowingWindowGrowsOnceAfterItMoves() {
        let w = writes(from: a, to: Rect(topLeftX: 480, topLeftY: 0, width: 1440, height: 1080))
        #expect(w.last == "size" && w.dropLast().allSatisfy { $0 == "move" } && w.count > 15, "\(w)")
    }

    @Test func aJumpLeavesNothingToTick() {
        let glider = Glider()
        _ = glider.retarget(912, from: a, to: Rect(topLeftX: 480, topLeftY: 0, width: 640, height: 1080), now: t0)
        _ = glider.retarget(912, from: nil, to: a, now: t0 + .milliseconds(20))
        #expect(glider.tick(t0 + .milliseconds(36)) { _ in Issue.record("a jump leaves nothing to tick") })
    }

    /// What this card adds to each move of a dragged window: the engine's and Pilot's border observer's gliding checks.
    @Test func aDragMovePaysAlmostNothingForGlides() {
        let glider = Glider()
        let element = AXUIElementCreateApplication(getpid())
        let clock = ContinuousClock()
        // The fastest of five runs: a loaded Mac only adds time to a run, so the fastest is the checks' own cost.
        func fastest(_ checks: () -> Void) -> Duration { (0..<5).map { _ in clock.measure(checks) }.min()! }
        let idle = fastest { for i in 0..<10_000 { _ = isGliding(UInt32(i)) || tilerIsGliding(element) } }
        // Each gliding window's element, as the glide writes to it; never asked anything (another process's: never Pilot's, T59)
        let elements = (UInt32(941)...952).map { (id: $0, element: AXUIElementCreateApplication(pid_t($0))) }
        for (id, ax) in elements { _ = glider.retarget(id, element: ax, from: a, to: Rect(topLeftX: CGFloat(id), topLeftY: 0, width: 480, height: 540), now: t0) }
        // A glide's own move is known by its element, with no call into the app it glides (move-lag: that call held
        // Pilot's main thread 1.2 to 1.9 ms per move at the median)
        #expect(tilerIsGliding(elements[3].element) && !tilerIsGliding(AXUIElementCreateApplication(960)))
        let gliding = fastest { for i in 0..<10_000 { _ = isGliding(UInt32(i)) || tilerIsGliding(elements[i % 12].element) } }
        for id in UInt32(941)...952 { glider.stop(id) }
        #expect(!tilerIsGliding(elements[3].element))
        print("drag move, gliding checks: \(idle / 10_000) per move with nothing gliding, \(gliding / 10_000) with 12 windows gliding")
        #expect(idle / 10_000 < .microseconds(5) && gliding / 10_000 < .microseconds(5))
    }

    @Test func aTickOfTwelveGlidingWindowsIsCheap() {
        let glider = Glider()
        for id in UInt32(921)...932 {
            _ = glider.retarget(id, from: a, to: Rect(topLeftX: CGFloat(id), topLeftY: 0, width: 480, height: 540), now: t0)
        }
        let clock = ContinuousClock()
        var writes = 0
        let elapsed = clock.measure { for i in 0..<100 { _ = glider.tick(t0 + .microseconds(i * 100)) { _ in writes += 1 } } }
        print("glide tick, 12 windows: \(elapsed / 100) per tick, before AX")
        #expect(writes == 1200 && elapsed / 100 < .microseconds(200))
        for id in UInt32(921)...932 { glider.stop(id) }
    }
}

extension TilerTreeTests {
    @MainActor
    @Suite
    struct GlideLayoutTests {
        private func twoWindows() async throws -> (Workspace, TestWindow) {
            let (workspace, all) = try await windows(2)
            return (workspace, all[0])
        }

        /// `n` windows across the workspace, ids 1 to `n`, laid out once.
        private func windows(_ n: Int) async throws -> (Workspace, [TestWindow]) {
            let workspace = try Workspace.get(byName: name)
            let all = try (1...n).map { try TestWindow.new(id: UInt32($0), parent: workspace.rootTilingContainer) }
            #expect(workspace.focusWorkspace())
            try await workspace.layoutWorkspace()
            return (workspace, all)
        }

        @Test func layoutGlidesFromWhereItLaidTheWindowOutLast() async throws {
            reduceMotion = { false }
            let (workspace, first) = try await twoWindows()
            #expect(first.lastGlidingFrom == nil) // never laid out: it jumps
            let before = try #require(first.lastAppliedLayoutPhysicalRect)
            try first.setWeight(.h, 1500)
            try await workspace.layoutWorkspace()
            #expect(first.lastGlidingFrom == before)
        }

        @Test func aLayoutPassOfTwelveWindowsStaysCheap() async throws {
            reduceMotion = { false }
            let workspace = try Workspace.get(byName: name)
            for id in UInt32(1)...12 { _ = try TestWindow.new(id: id, parent: workspace.rootTilingContainer) }
            #expect(workspace.focusWorkspace())
            try await workspace.layoutWorkspace()
            let clock = ContinuousClock()
            let elapsed = try await clock.measure {
                for i in 0..<100 {
                    try workspace.rootTilingContainer.children[0].setWeight(.h, CGFloat(100 + i))
                    try await workspace.layoutWorkspace()
                }
            }
            print("layout pass with glides, 12 windows: \(elapsed / 100) per pass on the main thread")
            #expect(elapsed / 100 < .milliseconds(1))
        }

        @Test func reduceMotionJumps() async throws {
            reduceMotion = { true }
            defer { reduceMotion = { false } }
            let (workspace, first) = try await twoWindows()
            try first.setWeight(.h, 1500)
            try await workspace.layoutWorkspace()
            #expect(first.lastGlidingFrom == nil)
        }

        @Test func lowPowerModeJumps() async throws {
            lowPowerMode = { true }
            defer { lowPowerMode = { false } }
            let (workspace, first) = try await twoWindows()
            try first.setWeight(.h, 1500)
            try await workspace.layoutWorkspace()
            #expect(first.lastGlidingFrom == nil)
        }

        @Test func glideWindowsOffJumps() async throws {
            config.glide = false
            let (workspace, first) = try await twoWindows()
            try first.setWeight(.h, 1500)
            try await workspace.layoutWorkspace()
            #expect(first.lastGlidingFrom == nil)
        }

        /// Speed T35 (Sven 2026-12-20: after a close or a minimise the other windows are slow to take the screen): a
        /// window grows as its glide lands, 90 ms on (tile-gap), so it never covers a neighbour still gliding out of its
        /// way. The room a closed window leaves is no one's: one that only grows into it takes it at once (of two, either
        /// one closed; of three, the middle one).
        @Test(arguments: [(2, 0), (2, 1), (3, 1)])
        func aWindowGrowingIntoAClosedOnesRoomTakesItAtOnce(count: Int, closing: Int) async throws {
            let (workspace, all) = try await windows(count)
            let kept = all.indices.filter { $0 != closing }.map { all[$0] }
            let widths = kept.map { $0.lastAppliedLayoutPhysicalRect?.width ?? 0 }
            try all[closing].closeAxWindow()
            try await workspace.layoutWorkspace()
            for (window, width) in zip(kept, widths) {
                #expect(window.lastGlidingFrom == nil)
                #expect((window.lastAppliedLayoutPhysicalRect?.width ?? 0) > width + 100)
            }
        }

        /// A window sent to another workspace leaves its tile only as its own glide or hide runs, so the one beside it
        /// still glides into that room (tile-gap): T35's free room is a closed or minimised window's alone.
        @Test func aWindowSentElsewhereStillHoldsItsRoom() async throws {
            let (workspace, two) = try await windows(2)
            try two[1].moveToWorkspace(try Workspace.get(byName: "elsewhere"))
            try await workspace.layoutWorkspace()
            #expect(two[0].lastGlidingFrom != nil)
        }

        /// Three across, the left one closed: the right one's new room is the middle one's, still gliding out of its way,
        /// so it glides and grows as it lands (tile-gap, Sven 2026-12-02); so does the middle one, which moves.
        @Test func aWindowGrowingIntoANeighboursRoomStillGlides() async throws {
            let (workspace, three) = try await windows(3)
            try three[0].closeAxWindow()
            try await workspace.layoutWorkspace()
            #expect(three[1].lastGlidingFrom != nil && three[2].lastGlidingFrom != nil)
            // Sven Q727, 2026-12-20: a tile's glide is 90 ms, half the strip's and the space slide's.
            #expect(three[1].lastGlideDuration == .milliseconds(90) && three[2].lastGlideDuration == .milliseconds(90))
        }

        /// T35's number, n=5: from a close to every other window at its whole frame, layout run for real and each glide
        /// on the real clock at 120 Hz as an app's AX thread runs it (GlideSet). Of two, the right one closed (188 ms
        /// before T35); of three, the left one (both others glide: 192.91 ms at 180 ms, before Sven's Q727 halved it).
        /// The AX notification, the session's refresh of every app and each app's frame writes are not in it: no
        /// Accessibility in the test runner.
        @Test(arguments: [(2, 1), (3, 0)])
        func closeToWholeFrame(count: Int, closing: Int) async throws {
            var times: [Double] = []
            for _ in 0..<5 {
                try setUpWorkspacesForTests()
                let (workspace, all) = try await windows(count)
                let start = ContinuousClock.now
                try all[closing].closeAxWindow()
                try await workspace.layoutWorkspace()
                var whole = ContinuousClock.now, glide = GlideSet()
                for (index, window) in all.enumerated() where index != closing {
                    guard let from = window.lastGlidingFrom else { continue }
                    _ = glide.retarget(window.windowId, from: from, to: try #require(window.axRect), now: whole,
                                       duration: window.lastGlideDuration)
                }
                while !glide.isEmpty {
                    try await Task.sleep(for: .microseconds(8_333))
                    whole = ContinuousClock.now
                    _ = glide.step(whole)
                }
                times.append((whole - start) / .milliseconds(1))
            }
            print("[T35] \(count) across, #\(closing + 1) closed, to whole frames, n=5: "
                  + times.map { String(format: "%.2f", $0) }.joined(separator: " ") + String(format: " ms, median %.2f ms", times.sorted()[2]))
        }

        @Test func aMouseResizeMovesTheNeighboursAtOnce() async throws {
            reduceMotion = { false }
            let (workspace, first) = try await twoWindows()
            currentlyManipulatedWithMouseWindowId = 2
            try first.setWeight(.h, 1500)
            try await workspace.layoutWorkspace()
            #expect(first.lastGlidingFrom == nil)
        }
    }
}
