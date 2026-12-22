// pages-memory probe (Sven, 2026-12-12: "pages are slow to load and also using a lottt of memory"): per page of the app
// window, what it adds while kept and what stays once only it is left, in a hidden test process, as D2's MemDayProbe
// (branch memory-readings) did. Env-gated: PILOT_MEMPROBE_PAGES=1, PILOT_STORE=<folder> (every store and the defaults),
// PILOT_MEMPROBE_OUT=<folder>, PILOT_MEMPROBE_WARM=1 to open as the settings process's window does (the warm set built
// ahead), PILOT_MEMPROBE_SNAP=1 for `heap -s` per stage, PILOT_MEMPROBE_ONLY=<place,place> for only those places (a page
// or a tab, as `pilot open` names them: `rings` is Launcher › Rings), in that order,
// PILOT_MEMPROBE_HOVER=<ms> for a pointer resting on each row that long before its click, and with it
// PILOT_MEMPROBE_PRESS=<ms> for the button going down that long before it comes up, PILOT_MEMPROBE_SAMPLE=<file> for `sample`
// of this process from the open for PILOT_MEMPROBE_SAMPLE_SECS (20) seconds (speed spec T22's Kit shares),
// PILOT_MEMPROBE_VISITS=<page:count,…> for the window's switch counts before the open (the warm set's order, T19),
// PILOT_MEMPROBE_REST=<page,page> for the pointer resting on each row 1 s with no click, after the open (T19). The time to drawn comes from the window log's own lines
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

    static func mallocMB() -> Double { malloc().mb }

    static func malloc() -> (mb: Double, blocks: Int) {
        var s = malloc_statistics_t()
        malloc_zone_statistics(nil, &s)
        return (Double(s.size_in_use) / 1_048_576, Int(s.blocks_in_use))
    }

    static func line(_ label: String, parts: Int) {
        let text = String(format: "[DEBUG-mp] %@ %-30@ parts %2d  footprint %7.1f MB  malloc in use %7.1f MB",
                          ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withTime, .withFractionalSeconds]) as NSString,
                          label as NSString, parts, Diagnostics.footprintMB() ?? -1, mallocMB())
        print(text)
    }

    /// The deck whose display links the pump stands in for, 240 times a second as Sven's displays refresh: off every screen
    /// they never fire, so its builds in view and ahead and its hidden parts' pause would wait forever.
    static weak var ticked: PageDeck?

    /// A refresh for each link the deck holds now.
    static func tick() {
        guard let deck = ticked else { return }
        let links = Mirror(reflecting: deck).children
        for (link, selector) in [("passLink", "pass:"), ("aheadLink", "aheadPass:"), ("leftLink", "tellLeft:")] {
            if links.first(where: { $0.label == link })?.value as? CADisplayLink != nil { deck.perform(Selector((selector)), with: nil) }
        }
    }

    static func pump(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        var last = Date.distantPast
        while Date() < end {
            autoreleasepool { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.004)) }
            if Date().timeIntervalSince(last) >= 1 / 240 { last = Date(); autoreleasepool { tick() } }
        }
    }

    /// A press as the window's monitors see it, dispatched to no window.
    static func mouseDown() {
        // Pooled: left in the test's own pool, the event kept the closed window and every page (199 MB, not 67).
        autoreleasepool {
            guard let event = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            NSApp.sendEvent(event)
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

        // The app's own faces: without its Resources each text tries the missing file again (DisplayFaces.file), which
        // was 60 to 70 % of a page's heaviest frame here and none of it in Pilot.app, where a file is read once.
        DisplayFaces.directory = LookThemeTests.fonts
        // The window log's lines are read by it: another test process on the Mac writes the same ones.
        print("[DEBUG-mp] pid \(ProcessInfo.processInfo.processIdentifier)")
        let warm = Self.env["PILOT_MEMPROBE_WARM"] == "1"
        // This process is not the settings process: the switch on builds nothing ahead here, off builds the warm set as the
        // settings process's own window does (PageDeck.warm).
        let suite = try #require(UserDefaults.runStore, "PILOT_STORE is required")
        suite.set(!warm, forKey: SettingsProcess.switchKey)
        if let visits = Self.env["PILOT_MEMPROBE_VISITS"] {
            let counts = visits.split(separator: ",").compactMap { pair -> (String, Int)? in
                let parts = pair.split(separator: ":")
                guard parts.count == 2, let page = AppPage(rawValue: String(parts[0])), let n = Int(parts[1]) else { return nil }
                return (page.rawValue, n)
            }
            suite.set(Dictionary(counts, uniquingKeysWith: +), forKey: PageVisits.key)
        }
        #expect(PageDeck.warm(settingsProcess: SettingsProcess.isOn, inSettingsProcess: PilotFolder.readOnly) == (warm ? PageDeck.warm : 0))

        let engine = Engine()
        AISettings.shared.checkCLI = { _ in .signedIn(path: "/usr/bin/false") }
        Self.pump(3)
        Self.line("0-engine", parts: 0)
        Self.snapshot("0-engine")

        // From a child never waited on until the pages are shown, so the main thread it samples is building them.
        let sampler = Self.env["PILOT_MEMPROBE_SAMPLE"].map { Self.spawn("/usr/bin/sample", [String(getpid()), Self.env["PILOT_MEMPROBE_SAMPLE_SECS"] ?? "20", "-file", $0]) } ?? 0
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
        print("[DEBUG-mp] kept after the open: \(deck()?.order ?? [])")
        for page in (Self.env["PILOT_MEMPROBE_REST"] ?? "").split(separator: ",").compactMap({ AppPage(rawValue: String($0)) }) {
            model.prefetch(page)
            Self.pump(1)
            print("[DEBUG-mp] rested on \(page.rawValue): kept \(deck()?.order ?? [])")
        }
        model.prefetch(nil)
        Self.line("1-open-home", parts: deck()?.order.count ?? 0)
        Self.snapshot("1-open-home")

        deck()?.trimAfter = 2
        let only = Self.env["PILOT_MEMPROBE_ONLY"]?.split(separator: ",").compactMap { AppPlace.named(String($0)) }
        for place in only ?? Self.shown.map({ AppPlace($0) }) {
            let page = place.page
            // `late`: how long the click waited for the main thread, which the window log's switch time, from the pick, does
            // not see.
            if let hover = Self.env["PILOT_MEMPROBE_HOVER"].flatMap(Double.init) {
                let press = Self.env["PILOT_MEMPROBE_PRESS"].flatMap(Double.init) ?? 0
                model.prefetch(page)
                let click = Date().addingTimeInterval(hover / 1000)
                Self.pump(max(hover - press, 0) / 1000)
                if press > 0 {
                    Self.mouseDown()
                    Self.pump(click.timeIntervalSinceNow)
                }
                print(String(format: "[DEBUG-mp] click %@ late %.1f ms", page.rawValue as NSString, -click.timeIntervalSinceNow * 1000))
            }
            autoreleasepool { model.go(place) }
            Self.settle(deck, quiet: 2.5, limit: 20)
            let name = place.section?.rawValue ?? page.rawValue
            Self.line("kept " + name, parts: deck()?.order.count ?? 0)
            Self.snapshot("kept-" + name)
            guard !warm else { continue }
            // Out of use past trimAfter: the deck keeps only the part shown (PageDeck.live), so this is the page alone.
            model.isKey = false
            Self.pump(4)
            Self.line("alone " + name, parts: deck()?.order.count ?? 0)
            model.isKey = true
            Self.pump(0.5)
        }
        if sampler > 0 { var status: Int32 = 0; waitpid(sampler, &status, 0) }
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
