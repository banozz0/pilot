// Memory probe (Q785, 2026-12-22: Pilot at 109 to 185 MB while Sven works): what each lasting owner of the main app adds,
// in a hidden test process, so a change is compared the same way before and after. Alone. Env-gated:
// PILOT_MEMOWNERS=<defaults plist with the bar, dock, look and launcher keys>, PILOT_STORE=<folder>,
// PILOT_MEMOWNERS_ONLY=<stage,stage> for only those, PILOT_MEMOWNERS_OPENS=<n,n> for the launcher's opens, PILOT_MEMOWNERS_HOLD=<seconds> to stand still at the end, for
// `leaks --outputGraph` or `heap` from outside. Its windows are off every screen, wholly clear and never key; it writes
// nothing outside the store. Each line is `[mem] <stage>: footprint <MB>, live <MB>, blocks <n>`, each added by the stage.
import AppKit
import Clipboard
import Darwin
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

@MainActor
@Suite(.serialized) struct MemOwnersProbe {
    nonisolated static let env = ProcessInfo.processInfo.environment
    nonisolated static let file = env["PILOT_MEMOWNERS"]

    static func live() -> (mb: Double, blocks: Int) {
        var s = malloc_statistics_t()
        malloc_zone_statistics(nil, &s)
        return (Double(s.size_in_use) / 1_048_576, Int(s.blocks_in_use))
    }

    /// What `work` added once the loop has run `settle` seconds more.
    static func stage(_ name: String, settle: TimeInterval = 2, _ work: () async throws -> Void) async rethrows {
        if let only = env["PILOT_MEMOWNERS_ONLY"], !only.split(separator: ",").contains(Substring(name.split(separator: " ")[0])) { return }
        let foot = Diagnostics.footprintMB() ?? 0, before = live()
        try await work()
        CPUProbe.pump(settle)
        let after = live()
        print(String(format: "[mem] %@: footprint %+.1f MB, live %+.1f MB, blocks %+d (now %.1f MB)", name,
                     (Diagnostics.footprintMB() ?? 0) - foot, after.mb - before.mb, after.blocks - before.blocks, Diagnostics.footprintMB() ?? 0))
        fflush(stdout)
    }

    @Test("What each lasting owner holds", .enabled(if: file != nil))
    func owners() async throws {
        testApp()
        DisplayFaces.directory = LookThemeTests.fonts
        let file = try #require(Self.file), keys = try #require(NSDictionary(contentsOfFile: file) as? [String: Any])
        for (key, value) in keys { UserDefaults.pilot().set(value, forKey: key) }
        var kept: [AnyObject] = []
        let rig = try CPUProbe.Rig(file: file)
        await rig.menus.refresh().value
        CPUProbe.pump(1)
        await Self.stage("bars six islands") { rig.show(TopBarSide.allCases, screens: [3440, 1920]) }
        await Self.stage("switches 40 app switches") {
            for i in 0..<40 {
                rig.front.pid = i.isMultiple(of: 2) ? AppMenusTests.finder : AppMenusTests.textEdit
                await rig.menus.refresh().value
                CPUProbe.pump(0.05)
            }
        }
        await Self.stage("ticks 60 readings") {
            for i in 0..<60 {
                let (values, raw) = CPUProbe.values(i)
                SystemSampler.shared.seed(history: [values], latest: raw, rows: [], busiest: [:])
                CPUProbe.pump(0.03)
            }
        }
        var engine: Engine!
        await Self.stage("engine") { engine = Engine(); kept.append(engine) }
        guard let engine else { return }
        DockFixture.install(nil, on: engine.dock)
        await Self.stage("dock two docks") {
            for (i, screen) in [BarWallpapers.main, "probe"].enumerated() {
                let place = engine.dock.place(screen), drag = DockDrag()
                drag.dock = place
                let host = NSHostingView(rootView: DockView(place: place, screen: screen, tiler: engine.observers.tiler, observers: engine.observers,
                                                            sources: rig.sources, store: rig.store, drag: drag))
                host.sizingOptions = []
                kept.append(Self.window(host, CGRect(x: -20_000, y: 300 + CGFloat(i) * 200, width: 1400, height: 100)))
            }
        }
        // Sven's docks hold 24 icons each (2026-12-22): the Mac's own pins, then apps running beside them.
        let running = AppsModule.installedApps().prefix(40).enumerated().map { i, app in
            DockRunning(bundleID: app.bundle, url: NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundle), name: app.name, pid: Int32(90_000 + i))
        }
        await Self.stage("apps running, 14 in each dock") { engine.dock.readRunning = { Array(running.prefix(14)) }; engine.dock.refreshRunning() }
        await Self.stage("churn 40 apps opened and quit") {
            for i in 0..<40 {
                engine.dock.readRunning = { Array(running.dropFirst(i % 20).prefix(14)) }
                engine.dock.refreshRunning()
                CPUProbe.pump(0.05)
            }
            engine.dock.readRunning = { Array(running.prefix(14)) }
            engine.dock.refreshRunning()
        }
        await Self.stage("reorder the windows out and back, 5 times") {
            for _ in 0..<5 {
                for window in NSApp.windows where window.alphaValue == 0 { window.orderOut(nil) }
                CPUProbe.pump(0.1)
                for window in NSApp.windows where window.alphaValue == 0 { window.orderFrontRegardless() }
                CPUProbe.pump(0.1)
            }
        }
        let menu = PilotMenu()
        await Self.stage("entries the launcher's rows") { _ = PilotMenu.entries(engine, scripts: ScriptCommand.find(), extensions: Extension.find().extensions) }
        await Self.stage("launcher built, never opened") { kept.append(menu.keptPanel(KeptMenu.blank())) }
        for opens in (Self.env["PILOT_MEMOWNERS_OPENS"] ?? "1,1,10").split(separator: ",").compactMap({ Int($0) }) {
            await Self.stage("opens the launcher, \(opens) more") {
                for _ in 0..<opens { autoreleasepool { MemPagesProbe.launcher(engine, menu, "open") } }
            }
        }
        if let hold = Self.env["PILOT_MEMOWNERS_HOLD"].flatMap(Double.init) {
            print("[mem] holding, pid \(getpid())"); fflush(stdout)
            CPUProbe.pump(hold)
        }
        rig.close()
        withExtendedLifetime(kept) {}
    }

    static func window(_ view: NSView, _ frame: CGRect) -> NSWindow {
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = view
        window.orderFrontRegardless()
        return window
    }
}
