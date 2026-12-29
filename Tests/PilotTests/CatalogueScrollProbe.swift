// Catalogue scroll probe (Sven on build 3995, 2026-12-21: "scrolling Themes › Catalogue still feels laggy"): Look ›
// Catalogue in a hidden window, scrolled from top to bottom once paced by the main screen's display link as a fling is
// (frames, missed, the longest gap and each over 50 ms), then in 40 pt steps each committed at once (the main thread's
// milliseconds a step: a count of work, where frames swing with the Mac's load). The catalogue is this clone's own
// `catalogue/` (CatalogueSource, a debug build's seam), so nothing is fetched. The first visit, then a revisit; the first
// visit's time to drawn is the window log's own line. Env-gated: PILOT_SCROLLPROBE=1, PILOT_STORE=<folder>;
// PILOT_SCROLLPROBE_SPEED=<pt/s> (3000); PILOT_SCROLLPROBE_REST=<s> after the index reads (3; 0.3 scrolls as the desks
// are still drawn, as Sven did); PILOT_SCROLLPROBE_SAMPLE=<file> for `sample` of this process through the first
// visit's steps. Scripts/speed-bench R32 runs it. Needs the display on: asleep, no display link fires.
import AppKit
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

extension MemPagesProbe {
    /// The catalogue this clone carries.
    static let catalogueFolder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "catalogue", directoryHint: .isDirectory)

    /// The biggest scroll view shown in `view`: the page's own, never a kept page's hidden one.
    static func scrollView(in view: NSView?) -> NSScrollView? {
        guard let view, !view.isHidden else { return nil }
        var best = view as? NSScrollView
        for sub in view.subviews {
            if let found = scrollView(in: sub), (found.documentView?.frame.height ?? 0) > (best?.documentView?.frame.height ?? 0) { best = found }
        }
        return best
    }

    /// `seconds` of the run loop with the main actor let go between slices, so the page's tasks run and its pictures land
    /// (`pump` alone runs inside the test's own main-queue job, where no main-actor task runs until the test returns: the
    /// speed probe's catalogue never reads its index), the deck ticked as `pump` does. Each slice is a nested run, so a
    /// run-loop stop at a window open ends a slice, never the runner's own loop, which would exit the process (vault
    /// Memory/Mac/swiftpm-test-traps).
    static func wait(_ seconds: TimeInterval) async {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            autoreleasepool { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.004)) }
            if Date().timeIntervalSince(lastTick) >= 1 / 240 { lastTick = Date(); tick() }
            await Task.yield()
        } while Date() < end
    }
    static var lastTick = Date.distantPast

    /// One scroll from the top to the foot at `speed` points a second, a step each refresh of the main screen.
    static func scroll(_ scroll: NSScrollView, speed: CGFloat, label: String) async {
        guard let screen = NSScreen.screens.first, let document = scroll.documentView else { return print("[catalogue-scroll] \(label): no screen or no grid") }
        let clip = scroll.contentView
        clip.scroll(to: .zero)
        scroll.reflectScrolledClipView(clip)
        await wait(1)
        let ticks = Ticks(speed: speed, clip: clip, scroll: scroll)
        let hz = max(screen.maximumFramesPerSecond, 1)
        let link = screen.displayLink(target: ticks, selector: #selector(Ticks.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: Float(hz), maximum: Float(hz), preferred: Float(hz))
        let start = Date()
        link.add(to: .main, forMode: .common)
        while !ticks.done, Date().timeIntervalSince(start) < 30 { await wait(0.004) }
        link.invalidate()
        let refresh = 1 / Double(hz)
        let gaps = zip(ticks.stamps.dropFirst(), ticks.stamps).map { $0 - $1 }
        let missed = gaps.filter { $0 > refresh * 1.5 }.reduce(0) { $0 + max(Int(($1 / refresh).rounded()) - 1, 1) }
        let whole = (ticks.stamps.last ?? 0) - (ticks.stamps.first ?? 0)
        let over50 = gaps.filter { $0 > 0.05 }.map { ms($0 * 1000) }
        print("[catalogue-scroll] \(label): \(Int(document.frame.height)) pt at \(Int(speed)) pt/s, \(hz) Hz, \(ticks.stamps.count) frames in \(Int(whole * 1000)) ms "
              + "(\(Int(Double(ticks.stamps.count - 1) / max(whole, 0.001))) fps), \(missed) missed, longest gap \(ms((gaps.max() ?? 0) * 1000)) ms, "
              + "over 50 ms: \(over50.count) [\(over50.joined(separator: " "))]")
    }

    /// The main thread's milliseconds for each 40 pt step from the top to the foot, each step's frame committed at once
    /// (`CATransaction.flush` runs the window's display cycle): the median and the most.
    static func steps(_ scroll: NSScrollView, label: String) {
        let clip = scroll.contentView, foot = max((clip.documentView?.frame.height ?? 0) - clip.bounds.height, 0)
        var costs: [Double] = []
        for y in stride(from: 40, through: foot, by: 40) {
            let start = mainCPU()
            clip.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
            CATransaction.flush()
            costs.append(mainCPU() - start)
        }
        clip.scroll(to: .zero)
        scroll.reflectScrolledClipView(clip)
        CATransaction.flush()
        let sorted = costs.sorted()
        guard !sorted.isEmpty else { return print("[catalogue-scroll] \(label): nothing to scroll") }
        print("[catalogue-scroll] \(label): \(costs.count) steps of 40 pt, main thread a step: median \(ms(sorted[sorted.count / 2])) ms, "
              + "most \(ms(sorted.last ?? 0)) ms, all \(ms(costs.reduce(0, +))) ms")
    }

    @Test(.enabled(if: env["PILOT_SCROLLPROBE"] == "1"))
    func catalogueScroll() async throws {
        ProcessInfo.processInfo.disableAutomaticTermination("scroll probe")
        ProcessInfo.processInfo.disableSuddenTermination()
        let keepAlive = Timer(timeInterval: 3600, repeats: true) { _ in }
        RunLoop.main.add(keepAlive, forMode: .common)
        defer { keepAlive.invalidate() }
        DisplayFaces.directory = LookThemeTests.fonts
        print("[catalogue-scroll] pid \(ProcessInfo.processInfo.processIdentifier)")
        let suite = try #require(UserDefaults.runStore, "PILOT_STORE is required")
        suite.set(false, forKey: SettingsProcess.switchKey)
        CatalogueSource.defaults.set(Self.catalogueFolder.path(percentEncoded: false), forKey: CatalogueSource.key)
        let engine = Engine()
        await Self.wait(2)
        let model = AppWindowModel()
        model.go(AppPlace(.look))
        let open = autoreleasepool { Open(model: model, engine: engine) }
        await Self.wait(0.05)
        Self.ticked = open.deck
        // The warm set built ahead first, so the deck's own turns stay out of the catalogue's frames.
        var parts = -1, still = Date(), began = Date()
        while Date().timeIntervalSince(began) < 60, Date().timeIntervalSince(still) < 2 {
            await Self.wait(0.25)
            if let n = open.deck?.order.count, n != parts { parts = n; still = Date() }
        }
        let speed = CGFloat(Double(Self.env["PILOT_SCROLLPROBE_SPEED"] ?? "") ?? 3000)
        let rest = Double(Self.env["PILOT_SCROLLPROBE_REST"] ?? "") ?? 3
        for visit in ["first visit", "revisit"] {
            model.go(AppPlace(.themeCatalogue))
            let until = Date().addingTimeInterval(20)
            while ThemeCatalogueModel.shared.themes.isEmpty, Date() < until { await Self.wait(0.1) }
            await Self.wait(rest)
            guard let scroll = Self.scrollView(in: open.window.contentView) else { return print("[catalogue-scroll] no scroll view") }
            let counts = SpeedCounts.now()
            await Self.scroll(scroll, speed: speed, label: "\(visit), \(ThemeCatalogueModel.shared.themes.count) themes")
            let sampler = visit == "first visit" ? Self.env["PILOT_SCROLLPROBE_SAMPLE"].map { Self.spawn("/usr/bin/sample", [String(getpid()), "2", "-file", $0]) } ?? 0 : 0
            if sampler > 0 { await Self.wait(1) }
            Self.steps(scroll, label: "\(visit), steps")
            if sampler > 0 { var status: Int32 = 0; waitpid(sampler, &status, 0) }
            print("[catalogue-scroll] \(visit): \(SpeedCounts.since(counts)) over the scroll and steps, footprint \(Self.footprint())")
            model.go(AppPlace(.general))
            await Self.wait(1.5)
        }
        autoreleasepool { open.close() }
        await Self.wait(0.5)
    }
}

/// The scroll's steps, one a refresh, and when each refresh came.
@MainActor private final class Ticks: NSObject {
    var stamps: [CFTimeInterval] = []
    var y: CGFloat = 0, last: CFTimeInterval?
    let speed: CGFloat, clip: NSClipView, scroll: NSScrollView
    var foot: CGFloat { max((clip.documentView?.frame.height ?? 0) - clip.bounds.height, 0) }
    var done = false
    init(speed: CGFloat, clip: NSClipView, scroll: NSScrollView) { self.speed = speed; self.clip = clip; self.scroll = scroll }
    @objc func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        stamps.append(now)
        // Where a fling at `speed` would be now: a late frame jumps further, as the trackpad's does.
        if let last { y = min(y + speed * CGFloat(now - last), foot) }
        last = now
        clip.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(clip)
        if y >= foot { done = true }
    }
}
