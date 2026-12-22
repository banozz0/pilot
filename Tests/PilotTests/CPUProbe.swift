// CPU probe (W14, 2026-12-22: Pilot at 12 to 63% CPU while Sven works): what the bar and the pointer's effects cost, in
// a hidden test process, so a change is compared the same way before and after. Alone (its own event loop upsets others). Env-gated: PILOT_CPUPROBE=<defaults
// plist with the bar's keys>, PILOT_STORE=<folder>. Its windows are off every screen or wholly clear and never key; it
// posts no event outside this process. Each line is `[cpu-probe] <what> <ms>`.
import AppKit
import Darwin
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

@MainActor
@Suite(.serialized) struct CPUProbe {
    nonisolated static let file = ProcessInfo.processInfo.environment["PILOT_CPUPROBE"]

    /// This process's CPU time so far, in ms.
    static func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e6 }

    /// Runs the app's own event loop for `seconds`.
    static func pump(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while true {
            let more = autoreleasepool { () -> Bool in
                guard let event = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) else { return false }
                NSApp.sendEvent(event)
                return true
            }
            if !more { return }
        }
    }

    static func say(_ what: String, _ value: Double, _ unit: String = "ms") { print(String(format: "[cpu-probe] %@ %.2f %@", what, value, unit)) }

    @MainActor final class Rig {
        @MainActor final class Front { var pid: pid_t? = AppMenusTests.textEdit }
        let front: Front, menus: AppMenus, readings: BarReadings, sources: BarSources, store: BarItemsStore
        var windows: [NSWindow] = []

        init(file: String) throws {
            let front = Front()
            self.front = front
            let fake = MenuAppsTests.FakeExtras()
            // Two everyday apps' menu bars, a browser's and an editor's.
            fake.trees = [AppMenusTests.textEdit: AppMenusTests.menuBar(["Apple", "Chrome", "File", "Edit", "View", "History", "Bookmarks", "Profiles", "Tab", "Window", "Help"]),
                          AppMenusTests.finder: AppMenusTests.menuBar(["Apple", "Code", "File", "Edit", "Selection", "View", "Go", "Run", "Terminal", "Window", "Help"])]
            menus = AppMenus(reader: fake, front: { front.pid }, center: NotificationCenter())
            readings = BarReadings(sound: SetupSound(audio: SetupSoundTests.FakeAudio()), look: Look(inputSources: SetupKeepAwakeTests.FakeSources()),
                                   menuApps: MenuApps(reader: MenuAppsTests.FakeExtras(), ownPid: 13), appMenus: menus, readBattery: { nil }, readWatts: { 21 },
                                   readWiFi: { nil }, watchStats: { _ in Task {} })
            sources = BarSources(readings: readings, observers: EngineObservers(), sampler: SystemSampler.shared,
                                 keepAwake: KeepAwake(power: SetupKeepAwakeTests.FakePower()), timer: ExtensionTimer(), pilotTitle: { "2" })
            let suite = "pilot.cpu-probe", defaults = try #require(UserDefaults(suiteName: suite))
            defaults.removePersistentDomain(forName: suite)
            let keys = try #require(NSDictionary(contentsOfFile: file) as? [String: Any])
            for (key, value) in keys where key.hasPrefix("bar.") { defaults.set(value, forKey: key) }
            store = BarItemsStore(defaults: defaults) { [:] }
            store.settings.set(.modes, on: false)   // its lights read this Mac
        }

        /// The islands' windows as TopBarWindows makes them, three a screen, off every screen.
        func show(_ sides: [TopBarSide], screens: [CGFloat]) {
            for (i, width) in screens.enumerated() {
                for side in sides {
                    let host = NSHostingView(rootView: TopBarView(screen: "probe \(i)", sources: sources, store: store, own: side, reportIsland: { _, _ in }))
                    host.sizingOptions = []
                    let frame = CGRect(x: -20_000, y: CGFloat(i) * 100, width: width, height: 40)
                    let clip = TopBarIslandClip(host)
                    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.alphaValue = 0
                    window.contentView = clip
                    clip.canvas = CGRect(origin: .zero, size: frame.size)
                    clip.crop = CGRect(x: side == .left ? 0 : side == .centre ? width / 3 : width * 2 / 3, y: 0, width: width / 3, height: 40)
                    window.orderFrontRegardless()
                    windows.append(window)
                }
            }
        }

        func close() { windows.forEach { $0.close() }; windows = [] }
    }

    static func values(_ i: Int) -> (SystemStats.Values, SystemStats.Raw?) {
        let d = Double(i % 40)
        return (SystemStats.Values(cpu: 10 + d, ram: 40 + d, gpu: 5, down: 1_000 + d * 900, up: 500, cores: nil, diskRead: 0, diskWrite: 0, heat: 50 + d / 2),
                SystemSampler.shared.latest)
    }

    @Test("What the bar costs an app switch and a readings tick", .enabled(if: file != nil))
    func bar() async throws {
        testApp()
        let rig = try Rig(file: #require(Self.file))
        await rig.menus.refresh().value
        for (name, sides, screens) in [("0 bars", [], []), ("6 bars", TopBarSide.allCases, [3440, 1920])] as [(String, [TopBarSide], [CGFloat])] {
            let before = Diagnostics.footprintMB() ?? 0
            rig.show(sides, screens: screens)
            Self.pump(1.5)
            Self.say("\(name): footprint added", (Diagnostics.footprintMB() ?? 0) - before, "MB")
            var idle = Self.cpu()
            Self.pump(1)
            idle = Self.cpu() - idle   // a second's
            for round in 0..<2 {
                let start = Self.cpu(), switches = 10
                for i in 0..<switches {
                    rig.front.pid = i.isMultiple(of: 2) ? AppMenusTests.finder : AppMenusTests.textEdit
                    await rig.menus.refresh().value
                    Self.pump(0.1)
                }
                if round == 1 { Self.say("\(name): an app switch", (Self.cpu() - start - idle * 0.1 * Double(switches)) / Double(switches)) }
            }
            for round in 0..<2 {
                let start = Self.cpu(), ticks = 10
                for i in 0..<ticks {
                    let (values, raw) = Self.values(i)
                    SystemSampler.shared.seed(history: [values], latest: raw, rows: [], busiest: [:])
                    Self.pump(0.1)
                }
                if round == 1 { Self.say("\(name): a readings tick", (Self.cpu() - start - idle * 0.1 * Double(ticks)) / Double(ticks)) }
            }
            rig.close()
            Self.pump(0.3)
        }
    }
}
