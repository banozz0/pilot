import AppKit
@testable import PilotTiler
import Testing

/// W50: the others take a gone window's room before every other app has answered, in the frames the complete refresh alone
/// gives them. Made-up apps with a set answer delay; PILOT_RETILE=1 prints the timings of both ways.
extension TilerTreeTests {
    @MainActor
    @Suite
    struct LeftWindowTests {
        private final class Process: NSRunningApplication, @unchecked Sendable {
            let id: pid_t
            var quit = false
            init(_ id: pid_t) { self.id = id; super.init() }
            override var processIdentifier: pid_t { id }
            override var isTerminated: Bool { quit }
            override var isHidden: Bool { false }
            override var bundleIdentifier: String? { nil }
            override var localizedName: String? { "App \(id)" }
        }

        /// Answers each question after `delay`, one window, and keeps every frame it is given.
        private final class SlowApp: MacApp {
            let delay: Duration, process: Process, window: UInt32
            var isOpen = true, isMinimised = false
            var frames: [(at: ContinuousClock.Instant, rect: CGRect)] = []
            /// When it answered which windows it has.
            var answers: [ContinuousClock.Instant] = []

            init(_ id: Int, answersIn delay: Duration) {
                (self.delay, process, window) = (delay, Process(pid_t(2_000_000_200 + id)), UInt32(5_000 + id))
                super.init(process, AXUIElementCreateApplication(process.id), [], nil)
            }
            static func make(_ id: Int, answersIn delay: Duration) -> SlowApp {
                $axTaskLocalAppThreadToken.withValue(AxAppThreadToken(pid: pid_t(2_000_000_200 + id), idForDebug: "app \(id)")) {
                    let app = SlowApp(id, answersIn: delay)
                    app.destroyAxValues()
                    return app
                }
            }
            override func refreshAndGetAliveWindowIds(frontmostAppBundleId: String?) async throws -> [UInt32] {
                try await Task.sleep(for: delay)
                answers.append(.now)
                return isOpen ? [window] : []
            }
            override func isMacosNativeFullscreen(_: UInt32, _: CancellationMode) async throws -> Bool? { try await Task.sleep(for: delay); return false }
            override func isMacosNativeMinimized(_: UInt32, _: CancellationMode) async throws -> Bool? { try await Task.sleep(for: delay); return isMinimised }
            override func getAxRect(_: UInt32, _: CancellationMode) async throws -> Rect? { nil }
            override func getAxSize(_: UInt32, _: CancellationMode) async throws -> CGSize? { nil }
            override func getFocusedWindow(_: CancellationMode) async throws -> Window? { nil }
            override func nativeFocus(_: UInt32, raising _: Bool) {}
            override func checkLeast(_: UInt32, _: CGSize, laid _: CGSize) {}
            override func setAxFrame(_: UInt32, _ topLeft: CGPoint?, _ size: CGSize?, glidingFrom _: Rect?, duration _: Duration,
                                     span _: ClosedRange<CGFloat>?, screen _: GlideScreen?, fromCorner _: Bool, then _: CGPoint?) {
                if let topLeft, let size { frames.append((.now, CGRect(origin: topLeft, size: size))) }
            }
        }

        enum Way: CaseIterable { case closed, minimised, quit }

        /// One window goes, `told` at once or found by the complete refresh: when the others had their last frame, and the frames.
        private func leave(_ way: Way, _ delays: [Duration], told: Bool, switching: Bool = false) async throws -> (took: Duration, beforeTheSlowest: Bool, beforeItsApp: Bool, frames: [CGRect], writes: Int, minimised: Bool) {
            try setUpWorkspacesForTests()
            isTilerEnabled = true
            leftApps = [:]
            resetClosedWindowsCache()
            let apps = delays.enumerated().map { SlowApp.make($0.offset, answersIn: $0.element) }
            MacApp.refreshesInTests = true
            for app in apps {
                MacApp.allAppsMap[app.pid] = app
                _ = try MacWindow.unitTestWindow(id: app.window, app, parent: focus.workspace.rootTilingContainer)
            }
            defer {
                MacApp.refreshesInTests = false
                for app in apps { MacApp.allAppsMap[app.pid] = nil; MacWindow.allWindowsMap[app.window] = nil }
                leftApps = [:]
                isTilerEnabled = false
            }
            await runHeavyCompleteRefreshSession(.pilotCall("test"), assumeCancellable: false)
            for app in apps { (app.frames, app.answers) = ([], []) }

            let going = apps[0], stay = apps.dropFirst()
            switch way {
                case .closed: going.isOpen = false
                case .minimised: going.isMinimised = true
                case .quit:
                    going.process.quit = true
                    going.isOpen = false
            }
            let start = ContinuousClock.now
            if told { windowLeft(going.pid) }
            await runHeavyCompleteRefreshSession(.pilotCall("test"), assumeCancellable: false, optimisticallyPreLayoutWorkspaces: switching)
            #expect(leftApps.isEmpty)
            let last = try stay.map { app in
                let end = try #require(app.frames.last?.rect)
                return try #require(app.frames.first { $0.rect == end }).at
            }
            let end = try #require(last.max())
            let drawn = try #require(stay.compactMap(\.frames.first?.at).max())
            return (end - start, end < (try #require(stay.compactMap(\.answers.last).max())), going.answers.first.map { drawn < $0 } ?? true, stay.compactMap(\.frames.last?.rect), stay.map(\.frames.count).max() ?? 0,
                    MacWindow.allWindowsMap[going.window]?.parent is MacosMinimizedWindowsContainer)
        }

        @Test(arguments: Way.allCases) func theOthersDoNotWaitForASlowApp(_ way: Way) async throws {
            let delays: [Duration] = [.milliseconds(2), .milliseconds(2), .milliseconds(100)]
            let before = try await leave(way, delays, told: false), after = try await leave(way, delays, told: true)
            // By order, not by the clock: a busy Mac stretches every time here.
            #expect(after.beforeTheSlowest && !before.beforeTheSlowest, "\(before.took) before, \(after.took) after")
            #expect(after.frames == before.frames && after.writes == 1)
            #expect(after.minimised == (way == .minimised) && before.minimised == after.minimised)
        }

        /// Another app comes forward as the window goes: what he switched to does not wait for a busy app's answer.
        @Test func anAppSwitchDoesNotWaitForTheAppThatLostAWindow() async throws {
            #expect(try await leave(.closed, [.milliseconds(100), .milliseconds(2), .milliseconds(2)], told: true, switching: true).beforeItsApp)
        }

        @Test(.enabled(if: ProcessInfo.processInfo.environment["PILOT_RETILE"] != nil)) func timings() async throws {
            func ms(_ d: Duration) -> Int { Int((d / .milliseconds(1)).rounded()) }
            for (label, delays) in [("4 apps, 2 ms an answer", Array(repeating: Duration.milliseconds(2), count: 4)),
                                    ("12 apps, 2 ms", Array(repeating: .milliseconds(2), count: 12)),
                                    ("12 apps, 2 ms, one 100 ms", Array(repeating: .milliseconds(2), count: 11) + [.milliseconds(100)])] {
                for way in Way.allCases {
                    var old: [Int] = [], new: [Int] = []
                    for _ in 0 ..< 7 {
                        old.append(ms(try await leave(way, delays, told: false).took))
                        new.append(ms(try await leave(way, delays, told: true).took))
                    }
                    print("RETILE \(label) | \(way) | before \(old.sorted()[3]) [\(old.min()!)-\(old.max()!)] | after \(new.sorted()[3]) [\(new.min()!)-\(new.max()!)]")
                }
            }
        }
    }
}
