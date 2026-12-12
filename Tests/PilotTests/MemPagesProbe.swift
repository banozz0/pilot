// pages-memory probe (Sven, 2026-12-12: "pages are slow to load and also using a lottt of memory"): per page of the app
// window, what it adds while kept and what stays once only it is left, in a hidden test process, as D2's MemDayProbe
// (branch memory-readings) did. Env-gated: PILOT_MEMPROBE_PAGES=1, PILOT_STORE=<folder> (every store and the defaults),
// PILOT_MEMPROBE_OUT=<folder>, PILOT_MEMPROBE_WARM=1 to open as the settings process's window does (the warm set built
// ahead), PILOT_MEMPROBE_SNAP=1 for `heap -s` per stage. The time to drawn comes from the window log's own lines
// ("page switch: …", "page built in view: …"). Draws nothing on screen: borderless at x -20000, alpha 0, never key.
// Pages shown are those whose start reads no permission (System, Voice, Captures and Dock are measured only built hidden).
import AppKit
import Darwin
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

@MainActor
@Suite struct MemPagesProbe {
    nonisolated static let env = ProcessInfo.processInfo.environment
    nonisolated static let out = env["PILOT_MEMPROBE_OUT"] ?? NSTemporaryDirectory()

    static func mallocMB() -> Double {
        var s = malloc_statistics_t()
        malloc_zone_statistics(nil, &s)
        return Double(s.size_in_use) / 1_048_576
    }

    static func line(_ label: String, parts: Int) {
        let text = String(format: "[DEBUG-mp] %@ %-30@ parts %2d  footprint %7.1f MB  malloc in use %7.1f MB",
                          ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withTime, .withFractionalSeconds]) as NSString,
                          label as NSString, parts, Diagnostics.footprintMB() ?? -1, mallocMB())
        print(text)
    }

    /// The deck whose display links the pump stands in for (PILOT_MEMPROBE_TICK): off every screen they never fire, so
    /// its in-view and ahead builds and its hidden parts' pause would wait forever.
    static weak var ticked: PageDeck?
    /// The refresh rate the pump stands in for (PILOT_MEMPROBE_TICK=<Hz>, 0 for none); Sven's displays run at 240 Hz.
    static let tick = env["PILOT_MEMPROBE_TICK"].flatMap(Double.init) ?? 0

    static func pump(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        var last = Date.distantPast
        while Date() < end {
            autoreleasepool { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.004)) }
            if tick > 0, Date().timeIntervalSince(last) >= 1 / tick { last = Date(); autoreleasepool { ticked?.probeTick() } }
        }
    }

    static func deck(in view: NSView?) -> PageDeck? {
        guard let view else { return nil }
        if let d = view as? PageDeck { return d }
        for sub in view.subviews { if let d = deck(in: sub) { return d } }
        return nil
    }

    /// `heap -s` and `vmmap --summary` of this process into `out` (posix_spawn: Process stopped the runner's loop).
    static func snapshot(_ tag: String) {
        guard env["PILOT_MEMPROBE_SNAP"] == "1" else { return }
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        for (tool, args, name) in [("/usr/bin/heap", ["-s", pid], "heap"), ("/usr/bin/vmmap", ["--summary", pid], "vmmap")] {
            var actions: posix_spawn_file_actions_t?
            posix_spawn_file_actions_init(&actions)
            posix_spawn_file_actions_addopen(&actions, 1, out + "/\(tag)-\(name).txt", O_WRONLY | O_CREAT | O_TRUNC, 0o644)
            posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
            let argv: [UnsafeMutablePointer<CChar>?] = ([tool] + args).map { strdup($0) } + [nil]
            var child: pid_t = 0
            if posix_spawn(&child, tool, &actions, nil, argv, environ) == 0 {
                var status: Int32 = 0
                waitpid(child, &status, 0)
            }
            argv.forEach { free($0) }
            posix_spawn_file_actions_destroy(&actions)
        }
    }

    /// Pumps until the deck's part count has not changed for `quiet` seconds, or `limit`.
    static func settle(_ deck: () -> PageDeck?, quiet: TimeInterval = 2, limit: TimeInterval = 30) {
        let start = Date()
        var last = -1, stable = Date()
        while Date().timeIntervalSince(start) < limit {
            pump(0.25)
            let n = deck()?.order.count ?? 0
            if n != last { last = n; stable = Date() }
            if Date().timeIntervalSince(stable) > quiet { break }
        }
    }

    @MainActor final class Open {
        let window: PilotWindow
        let model: AppWindowModel
        init(model: AppWindowModel, engine: Engine) {
            self.model = model
            window = AppWindowController.makeWindow(content: NSHostingView(rootView: AppWindowView(model: model).environment(engine)),
                                                   styleMask: [.borderless])
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.setFrame(NSRect(x: -20000, y: -20000, width: 1296, height: 838), display: false)
            window.orderFront(nil)
            model.onScreen = true
            model.isKey = true
        }
        var deck: PageDeck? { MemPagesProbe.deck(in: window.contentView) }
        func close() {
            model.isKey = false
            model.onScreen = false
            window.orderOut(nil)
            window.contentView = nil
        }
    }

    static let shown: [AppPage] = [.binds, .menu, .workspaces, .tiling, .menuBar, .look, .widgets, .clipboard, .snippets, .notes, .ai, .general]

    @Test(.enabled(if: env["PILOT_MEMPROBE_PAGES"] == "1"))
    func pages() throws {
        ProcessInfo.processInfo.disableAutomaticTermination("memory probe")
        ProcessInfo.processInfo.disableSuddenTermination()
        let keepAlive = Timer(timeInterval: 3600, repeats: true) { _ in }
        RunLoop.main.add(keepAlive, forMode: .common)
        defer { keepAlive.invalidate() }

        let warm = Self.env["PILOT_MEMPROBE_WARM"] == "1"
        // This process is not the settings process: the switch on builds nothing ahead here, off builds the warm set as the
        // settings process's own window does (PageDeck.warm).
        let suite = try #require(UserDefaults.runStore, "PILOT_STORE is required")
        suite.set(!warm, forKey: SettingsProcess.switchKey)
        #expect(PageDeck.warm(settingsProcess: SettingsProcess.isOn, inSettingsProcess: PilotFolder.readOnly) == (warm ? PageDeck.warm : 0))

        let engine = Engine()
        AISettings.shared.checkCLI = { _ in .signedIn(path: "/usr/bin/false") }
        Self.pump(3)
        Self.line("0-engine", parts: 0)
        Self.snapshot("0-engine")

        let model = AppWindowModel()
        model.go(AppPlace(Self.env["PILOT_MEMPROBE_OPEN"].flatMap(AppPage.init(rawValue:)) ?? .home))
        let open = autoreleasepool { Open(model: model, engine: engine) }
        let deck = { open.deck }
        Self.pump(0.05)
        Self.ticked = deck()
        // Warm: until the warm set is built (D2's wait); its build starts only once the window is quiet.
        let opened = Date()
        while warm, Date().timeIntervalSince(opened) < 60, (deck()?.order.count ?? 0) < PageDeck.warm + 1 { Self.pump(0.25) }
        Self.settle(deck, quiet: 3, limit: 60)
        Self.pump(2)
        Self.line("1-open-home", parts: deck()?.order.count ?? 0)
        Self.snapshot("1-open-home")

        deck()?.trimAfter = 2
        for page in Self.shown {
            // PILOT_MEMPROBE_HOVER=<ms>: the pointer rests on the page's row that long before the click (AppWindowModel.prefetch).
            if let hover = Self.env["PILOT_MEMPROBE_HOVER"].flatMap(Double.init) {
                model.prefetch(page)
                Self.pump(hover / 1000)
            }
            autoreleasepool { model.go(AppPlace(page)) }
            Self.settle(deck, quiet: 2.5, limit: 20)
            Self.line("kept " + page.rawValue, parts: deck()?.order.count ?? 0)
            Self.snapshot("kept-" + page.rawValue)
            guard !warm else { continue }
            // Out of use past trimAfter: the deck keeps only the part shown (PageDeck.live), so this is the page alone.
            model.isKey = false
            Self.pump(4)
            Self.line("alone " + page.rawValue, parts: deck()?.order.count ?? 0)
            model.isKey = true
            Self.pump(0.5)
        }
        Self.pump(2)
        Self.line("2-all-shown", parts: deck()?.order.count ?? 0)
        Self.snapshot("2-all-shown")

        autoreleasepool { open.close() }
        Self.pump(13)
        Self.line("3-closed-13s", parts: 0)
        Self.snapshot("3-closed")
        _ = engine
    }
}
