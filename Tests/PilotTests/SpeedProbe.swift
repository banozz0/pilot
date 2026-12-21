// Speed probe (speed spec T1; Fable's analysis, 2026-12-20): what a page costs the main thread built a piece a frame
// against built whole in one frame, and what a theme change costs the window with few and with many kept pages, in a
// hidden test process beside MemPagesProbe, with its 240 Hz pump. Env-gated: PILOT_SPEEDPROBE=1, PILOT_STORE=<folder>;
// PILOT_SPEEDPROBE_WHOLE=1 builds each page whole (the path a landing takes). Scripts/speed-bench runs it and reads the
// window log's lines by this process's pid. Draws nothing on screen (MemPagesProbe.Open).
import AppKit
import Darwin
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

extension MemPagesProbe {
    static func mainCPU() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000 }

    /// Main-thread CPU ms over `seconds` of pumping after `work`, and what an idle pump of that length cost just before.
    static func cost(_ seconds: TimeInterval, _ work: () -> Void) -> (cpu: Double, idle: Double) {
        let a = mainCPU()
        pump(seconds)
        let idle = mainCPU() - a
        let b = mainCPU()
        autoreleasepool { work() }
        pump(seconds)
        return (mainCPU() - b, idle)
    }

    static func ms(_ value: Double) -> String { String(format: "%.1f", value) }

    static func footprint() -> String { String(format: "%.1f MB", Diagnostics.footprintMB() ?? -1) }

    /// A counter's rise over `work` (SpeedCounts).
    static func counted(_ name: String, _ work: () -> Void) -> Int {
        let before = SpeedCounts.now()[name] ?? 0
        work()
        return (SpeedCounts.now()[name] ?? 0) - before
    }

    /// `tool` with `args`, its output dropped, not waited on: its pid, 0 when it did not start.
    static func spawn(_ tool: String, _ args: [String]) -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for fd in [Int32(1), 2] { posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", O_WRONLY, 0) }
        let argv: [UnsafeMutablePointer<CChar>?] = ([tool] + args).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var child: pid_t = 0
        return posix_spawn(&child, tool, &actions, nil, argv, environ) == 0 ? child : 0
    }

    /// The window's layers as committed now, RGBA at 1x, glass and backdrops aside (speed spec T23's picture check).
    static func pixels(_ window: NSWindow) -> [UInt8] {
        guard let layer = window.contentView?.layer else { return [] }
        let width = Int(layer.bounds.width), height = Int(layer.bounds.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            layer.render(in: context)
        }
        return bytes
    }

    /// `image`'s pixels as `pixels` lays them out.
    static func bytes(_ image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }

    /// The share of pixels two pictures differ in, in %: a channel more than 8 apart.
    static func unlike(_ a: [UInt8], _ b: [UInt8]) -> String {
        guard a.count == b.count, !a.isEmpty else { return "n/a" }
        var differ = 0
        for i in stride(from: 0, to: a.count, by: 4)
        where abs(Int(a[i]) - Int(b[i])) > 8 || abs(Int(a[i + 1]) - Int(b[i + 1])) > 8 || abs(Int(a[i + 2]) - Int(b[i + 2])) > 8 {
            differ += 1
        }
        return String(format: "%.2f", Double(differ) * 400 / Double(a.count))
    }

    /// A key or a scroll due `delay` after the pick, sent once the main thread is free (R25): how late it came. The page's
    /// monitors see it as Sven's would (MemPagesProbe.mouseDown), and a part built in view finishes at once.
    static func input(_ kind: String, after delay: Double, to page: AppPage, model: AppWindowModel, window: NSWindow? = nil,
                      at point: NSPoint = .zero) {
        let picked = ProcessInfo.processInfo.systemUptime
        var sent: Double?
        var handled: Double?
        let timer = Timer(timeInterval: delay / 1000, repeats: false) { _ in
            MainActor.assumeIsolated {
                let now = ProcessInfo.processInfo.systemUptime
                sent = (now - picked) * 1000 - delay
                let event = kind == "key"
                    // In the deck's window, so a page cut at its fold builds its next screen for it (speed spec T20).
                    ? NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: picked + delay / 1000,
                                       windowNumber: window?.windowNumber ?? 0, context: nil,
                                       characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 113)
                    // A scroll made here names no window (NSEvent(cgEvent:) reads 0), so the deck builds nothing for it.
                    : CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:))
                let start = ProcessInfo.processInfo.systemUptime
                if kind == "click" {
                    // A click in the deck's window at `point` (its own coordinates), down and up.
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                            .map(NSApp.sendEvent)
                    }
                } else if let event {
                    NSApp.sendEvent(event)
                }
                handled = (ProcessInfo.processInfo.systemUptime - start) * 1000
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        model.go(AppPlace(page))
        pump(2.5)
        print("[DEBUG-sp] input \(kind) at \(Int(delay)) ms to \(page.rawValue): waited \(sent.map(ms) ?? "never") ms, handled \(handled.map(ms) ?? "never") ms")
    }

    /// The launcher's open as Hyper+Space builds it, entries, model and panel, offscreen and never key, to its first commit
    /// (R31): the providers a real open starts and its key panel are left out. The panel is `menu`'s kept one (speed T27),
    /// as `show` takes it: the first open builds it, a warm one shows in it.
    static func launcher(_ engine: Engine, _ menu: PilotMenu, _ label: String) {
        let start = ContinuousClock.now
        var drawn: Duration?
        let entries = PilotMenu.entries(engine, scripts: ScriptCommand.find(), extensions: Extension.find().extensions)
        let listed = ContinuousClock.now - start
        let nav = MenuNavigator(entries: entries, branch: nil, frecency: Frecency(), favourites: FavouriteBook.shared.rows,
                                aliases: AliasBook.shared.aliases, root: MenuRootSettings.shared.root, hub: Look.shared.launcherLook == .hub)
        let model = MenuModel(nav: nav)
        let panel = menu.keptPanel(model)
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        panel.orderFront(nil)
        AfterCommit.observe(repeats: false) { drawn = ContinuousClock.now - start }
        let until = Date().addingTimeInterval(5)
        while drawn == nil, Date() < until { pump(0.004) }
        print("[DEBUG-sp] launcher \(label): entries \(ms(listed / .milliseconds(1))) ms, drawn \(drawn.map { ms($0 / .milliseconds(1)) } ?? "never") ms, \(entries.count) entries")
        panel.orderOut(nil)
        menu.putAway()
        pump(0.5)
    }

    /// The main thread's wait for the focused window of an app that never answers, as a focus change reads it (R30).
    static func hungFocus() {
        guard AXIsProcessTrusted() else { return print("[DEBUG-sp] hung focus: untrusted, no Accessibility for this runner") }
        let hung = Process(), out = Pipe()
        hung.executableURL = AXTimeoutTests.fixture
        hung.arguments = ["30"]
        hung.standardOutput = out
        guard (try? hung.run()) != nil else { return print("[DEBUG-sp] hung focus: no fixture") }
        defer { hung.terminate() }
        _ = out.fileHandleForReading.availableData
        AXTimeout.applyEverywhere()
        for _ in 0..<5 {
            let start = ContinuousClock.now
            _ = try? EngineObservers.drawnFocusedWindow(hung.processIdentifier)
            print("[DEBUG-sp] hung focus: main thread \(ms((ContinuousClock.now - start) / .milliseconds(1))) ms")
        }
    }

    @Test(.enabled(if: env["PILOT_SPEEDPROBE"] == "1"))
    func speed() throws {
        ProcessInfo.processInfo.disableAutomaticTermination("speed probe")
        ProcessInfo.processInfo.disableSuddenTermination()
        let keepAlive = Timer(timeInterval: 3600, repeats: true) { _ in }
        RunLoop.main.add(keepAlive, forMode: .common)
        defer { keepAlive.invalidate() }
        DisplayFaces.directory = LookThemeTests.fonts
        print("[DEBUG-sp] pid \(ProcessInfo.processInfo.processIdentifier)")
        let whole = Self.env["PILOT_SPEEDPROBE_WHOLE"] == "1"
        // As the settings process's own window: the warm set (System) is built ahead.
        let suite = try #require(UserDefaults.runStore, "PILOT_STORE is required")
        suite.set(false, forKey: SettingsProcess.switchKey)

        let engine = Engine()
        AISettings.shared.checkCLI = { _ in .signedIn(path: "/usr/bin/false") }
        Self.pump(3)
        let model = AppWindowModel()
        model.go(AppPlace(.home))
        let open = autoreleasepool { Open(model: model, engine: engine) }
        let deck = { open.deck }
        Self.pump(0.05)
        Self.ticked = deck()
        let opened = Date()
        while Date().timeIntervalSince(opened) < 60, (deck()?.order.count ?? 0) < PageDeck.warm + 1 { Self.pump(0.25) }
        Self.settle(deck, quiet: 3, limit: 60)
        deck()?.trimAfter = 3600
        print("[DEBUG-sp] footprint open, \(PageDeck.warm) built ahead: \(Self.footprint())")

        func themes(_ label: String) {
            for id in ["nord", "gruvbox", "dracula"] {
                let c = Self.cost(0.6) { Look.shared.tryOn(id: id, pack: nil) }
                print("[DEBUG-sp] look \(label) try \(id): main thread \(Self.ms(c.cpu - c.idle)) ms (idle pump \(Self.ms(c.idle))), parts \(deck()?.order.count ?? 0)")
            }
            let c = Self.cost(0.6) { Look.shared.endTrial() }
            print("[DEBUG-sp] look \(label) end-try: main thread \(Self.ms(c.cpu - c.idle)) ms (idle pump \(Self.ms(c.idle)))")
        }
        themes("few kept")
        // Kit's shares (R28): with PILOT_SPEEDPROBE_SAMPLE=<file>, `sample` reads this process while the pages build, from
        // a child never waited on until they are built, so the main thread it samples is building.
        let sampler = Self.env["PILOT_SPEEDPROBE_SAMPLE"].map { Self.spawn("/usr/bin/sample", [String(getpid()), "8", "-file", $0]) } ?? 0
        print("[DEBUG-sp] builds begin")
        for page in Self.shown where page != .ai {
            let c = Self.cost(2.5) {
                model.go(AppPlace(page))
                // A ring asked for builds the part whole (KeptPages.updateNSView); no row wears this one.
                if whole { model.ringed = "speed.probe" }
            }
            print("[DEBUG-sp] build \(whole ? "whole" : "staged") \(page.rawValue): main thread \(Self.ms(c.cpu - c.idle)) ms (idle pump \(Self.ms(c.idle))), parts \(deck()?.order.count ?? 0), footprint \(Self.footprint())")
            if whole {
                model.ringed = nil
                Self.pump(0.3)
            }
        }
        print("[DEBUG-sp] builds end")
        if sampler > 0 { var status: Int32 = 0; waitpid(sampler, &status, 0) }
        themes("many kept")
        // Speed spec T23: a return visit's picture (the kept part's own layers, PageDeck.picture) and its first live frame
        // (the first commit after the pick) against the frame it settles on, and the page left against it, so a check that
        // sees nothing reads as void.
        func picture(_ page: AppPage, _ label: String) {
            guard let d = deck() else { return }
            let before = Self.pixels(open.window)
            // As the window picks: the pick asks the deck for the picture (AppWindowModel.picking) before SwiftUI hears of it.
            model.go(AppPlace(page))
            let shown = d.pictured == page.rawValue
            let first = Self.pixels(open.window)
            var live: [UInt8] = []
            AfterCommit.observe(repeats: false) { live = Self.pixels(open.window) }
            Self.pump(1)
            let settled = Self.pixels(open.window)
            print("[DEBUG-sp] picture \(label), \(page.rawValue): \(shown ? "shown" : "refused"), unlike the frame it settles on: picture \(Self.unlike(first, settled)) %, first live frame \(Self.unlike(live, settled)) % of pixels (the page left: \(Self.unlike(before, settled)) %)")
        }
        picture(.system, "after try and leave")
        // R26: a return visit to pages still kept (the last built, not the one shown) after the try and its leave, then
        // after a resize: pictures refused. The kept parts follow a resize once the window has been quiet (T23).
        let returns: [AppPage] = [.clipboard, .snippets, .notes]
        let afterLeave = Self.counted("pictures refused") { for page in returns { model.go(AppPlace(page)); Self.pump(1) } }
        open.window.setFrame(NSRect(x: -20000, y: -20000, width: 1400, height: 900), display: false)
        Self.pump(1.5)
        let afterResize = Self.counted("pictures refused") { for page in returns { model.go(AppPlace(page)); Self.pump(1) } }
        print("[DEBUG-sp] pictures refused: \(afterLeave) of \(returns.count) after try and leave, \(afterResize) of \(returns.count) after a resize")
        picture(.system, "after a resize")
        // A look that stays changed: no picture of the look left.
        Look.shared.tryOn(id: "nord", pack: nil)
        Self.pump(1)
        picture(.clipboard, "after a look change")
        Look.shared.endTrial()
        Self.pump(1)
        // As the window does it: a theme tried on Look, then another page picked, the pick ending the try (System last
        // shown in the look the try ends in).
        model.go(AppPlace(.system))
        Self.pump(1)
        model.go(AppPlace(.look))
        Self.pump(1.5)
        Look.shared.tryOn(id: "nord", pack: nil)
        Self.pump(1)
        picture(.system, "leaving Look mid-try")
        picture(.clipboard, "after leaving Look mid-try")
        picture(.look, "back to Look after its try")
        // R9, R10: the catalogue tab's first visit (the window log's switch, build and frames lines), and a revisit's decodes.
        let first = Self.counted("pictures decoded") { model.go(AppPlace(.themeCatalogue)); Self.pump(6) }
        model.go(AppPlace(.general))
        Self.pump(1)
        let decoded = Self.counted("pictures decoded") { model.go(AppPlace(.themeCatalogue)); Self.pump(3) }
        print("[DEBUG-sp] catalogue revisit: \(decoded) pictures decoded (\(first) on the first visit)")
        autoreleasepool { open.close() }
        Self.pump(1)

        // R24, R25: a fresh open builds its warm set ahead; a pick lands while it builds, then first visits take a key or a
        // scroll 50, 150 and 350 ms after their pick.
        let second = AppWindowModel()
        second.go(AppPlace(.home))
        let again = autoreleasepool { Open(model: second, engine: engine) }
        Self.pump(0.05)
        Self.ticked = again.deck
        // Building ahead starts once the window has been quiet (PageDeck.quiet): a pick just after lands during it.
        Self.pump(PageDeck.quiet + 0.05)
        second.go(AppPlace(.workspaces))
        Self.settle({ again.deck }, quiet: 2, limit: 30)
        for (delay, pages) in [(50.0, (AppPage.binds, AppPage.menu)), (150, (.tiling, .menuBar)), (350, (.clipboard, .snippets))] {
            Self.input("key", after: delay, to: pages.0, model: second, window: again.deck?.window)
            Self.input("scroll", after: delay, to: pages.1, model: second)
        }
        autoreleasepool { again.close() }
        Self.pump(1)

        // Speed spec T33, with PILOT_PICTURES_FOLDER named (without it no page keeps a picture, so these rows and every
        // Tiling row before them read the unpictured path): a first visit shows the page's last picture at once and builds
        // the live part whole under it. Each
        // in a fresh window, picked before it builds ahead, on Tiling, pictured in an earlier window: its first frame and
        // the first frame after the swap against the frame it settles on, and the page left against it, so a check that
        // sees nothing reads as void; a key 10 ms after the pick reaches the live page; with a switch on it flipped since,
        // no picture.
        func inFresh(_ body: (AppWindowModel, Open) -> Void) {
            let fresh = AppWindowModel()
            fresh.go(AppPlace(.home))
            let window = autoreleasepool { Open(model: fresh, engine: engine) }
            Self.pump(0.2)
            body(fresh, window)
            autoreleasepool { window.close() }
            Self.pump(0.5)
        }
        let page = AppPage.tiling
        inFresh { fresh, window in
            let before = Self.pixels(window.window)
            let picked = ContinuousClock.now
            fresh.go(AppPlace(page))
            let shown = window.deck?.pictured == page.rawValue
            let first = Self.pixels(window.window)
            var live: [UInt8] = []
            var swapped: Duration?
            AfterCommit.observe(repeats: false) {
                live = Self.pixels(window.window)
                swapped = ContinuousClock.now - picked
            }
            Self.pump(1.5)
            let settled = Self.pixels(window.window)
            // Where the first frame's difference comes from: the picture against the settled page captured the same way now.
            if let folder = ProcessInfo.processInfo.environment["PILOT_PICTURES_FOLDER"], let deck = window.deck,
               let name = try? FileManager.default.contentsOfDirectory(atPath: folder).first(where: { $0.hasPrefix("\(page.rawValue).") }),
               let source = CGImageSourceCreateWithURL(URL(filePath: folder).appending(path: name) as CFURL, nil),
               let kept = CGImageSourceCreateImageAtIndex(source, 0, nil),
               let rep = deck.bitmapImageRepForCachingDisplay(in: deck.bounds) {
                deck.cacheDisplay(in: deck.bounds, to: rep)
                if let now = rep.cgImage {
                    print("[DEBUG-sp] first visit: the picture against the settled page captured now: \(Self.unlike(Self.bytes(kept), Self.bytes(now))) %")
                }
            }
            print("[DEBUG-sp] first visit: \(page.rawValue) \(shown ? "pictured" : "not pictured"), unlike the frame it settles on: first frame \(Self.unlike(first, settled)) %, after the swap \(Self.unlike(live, settled)) % (the page left: \(Self.unlike(before, settled)) %), live \(swapped.map { Self.ms($0 / .milliseconds(1)) } ?? "never") ms after the pick")
        }
        // Its switch line in the window log says whether the picture showed.
        for kind in ["key", "scroll"] {
            inFresh { fresh, window in Self.input(kind, after: 10, to: page, model: fresh, window: window.deck?.window) }
        }
        // A click 10 ms after the pick on Tiling's "Shake the mouse to dim" switch (where the 1296 × 838 window draws it):
        // it reaches the live page and flips the setting, which goes back after.
        inFresh { fresh, window in
            let was = Look.shared.defocusShake
            Self.input("click", after: 10, to: page, model: fresh, window: window.deck?.window, at: NSPoint(x: 1219, y: 838 - 525))
            print("[DEBUG-sp] click at 10 ms on Tiling's Shake the mouse to dim: \(Look.shared.defocusShake != was ? "flipped" : "not flipped"), window \(window.deck.map { "\(Int($0.bounds.width))x\(Int($0.bounds.height))" } ?? "-")")
            Look.shared.defocusShake = was
        }
        // The click's page was pictured as it flipped: pictured again as it shows now, so the next row's picture is of the
        // switch off, and a later run on the same folder reads this run's.
        func retake() {
            inFresh { fresh, _ in
                fresh.go(AppPlace(page))
                Self.pump(1)
            }
        }
        retake()
        inFresh { fresh, window in
            // A switch Tiling shows, flipped since its picture was taken, and back after.
            let was = Look.shared.defocusShake
            Look.shared.defocusShake = !was
            Self.pump(0.1)
            fresh.go(AppPlace(page))
            let shown = window.deck?.pictured == page.rawValue
            Self.pump(1)
            print("[DEBUG-sp] first visit, look.defocusShake flipped since the picture: \(page.rawValue) \(shown ? "pictured, stale" : "not pictured")")
            Look.shared.defocusShake = was
        }
        retake()

        let menu = PilotMenu()
        Self.launcher(engine, menu, "first")
        Self.launcher(engine, menu, "warm")
        _ = engine
    }

    /// R30 alone: no window, no pages.
    @Test(.enabled(if: env["PILOT_SPEEDPROBE"] == "1"))
    func focus() {
        Self.hungFocus()
    }
}
