import AppKit
import Darwin
import PilotCore
import SwiftUI

/// Dev builds' bench (speed spec T30): in an offscreen settings process of a dev build, `PILOT_PAGE_BENCH=<out.json>` walks
/// the pages of `PILOT_BENCH_PLAN` (`binds,upkeep,general,…`) `PILOT_BENCH_ROUNDS` times and writes each visit's times.
/// `PILOT_BENCH_SAMPLE=1` samples the main thread a thousand times a second during the visits, its stacks beside the times.
/// `PILOT_BENCH_SIZE=<width>x<height>` is the window's size, else the one it first opens with.
/// `PILOT_KEPT=<n>` keeps n pages, `PILOT_DRAWN=0` shows the SwiftUI Binds; one build shows all.
/// `PILOT_BENCH_FILM=<folder>` keeps a picture of the window after each redraw of a visit, named by its time in the visit.
/// `PILOT_BENCH_CHECK=1` tries the drawn page's keys, mouse, search and VoiceOver.
@MainActor
enum PageBench {
    nonisolated private static let env = ProcessInfo.processInfo.environment
    nonisolated static let out: String? = PilotStore.isDevBuild ? env["PILOT_PAGE_BENCH"] : nil
    nonisolated static var isOn: Bool { out != nil }
    /// How many pages stay built (PageDeck.cap).
    nonisolated static let kept: Int? = PilotStore.isDevBuild || isTestRun ? env["PILOT_KEPT"].flatMap(Int.init) : nil
    /// `PILOT_BENCH_BUILD`: `whole` builds a page in its first frame, `two` its first frame and then the rest in one go.
    nonisolated static let build: String? = isOn ? env["PILOT_BENCH_BUILD"] : nil
    nonisolated static let size: NSSize? = {
        let sides = isOn ? (env["PILOT_BENCH_SIZE"] ?? "").split(separator: "x").compactMap { Double($0) } : []
        return sides.count == 2 ? NSSize(width: sides[0], height: sides[1]) : nil
    }()

    struct Visit: Codable {
        var page: String, first: Bool, drawn = 0.0, whole: Double? = nil
        /// All the window shows of the page is on its way to the screen; `whole` counts what is below the fold too.
        var filled: Double? = nil
        /// The host made, put in the window, and each pass's main-thread time, in ms.
        var make = 0.0, add = 0.0, passes: [Double] = []
        var footprint = 0.0, peak = 0.0
        var parts: [String: Double] = [:]
    }
    private static var visits: [Visit] = []
    private static var now: Visit?
    private static var began = ContinuousClock.now
    private static var sampler: MainSampler?

    static func ms(_ d: Duration) -> Double { d / .milliseconds(1) }
    static func showed(_ key: String, first: Bool) { if now?.page == key { now?.first = first } }
    static func drawn() { if now != nil, now!.drawn == 0 { now!.drawn = ms(.now - began) } }
    static func pass(_ d: Duration) { now?.passes.append(ms(d)); redrew = true }
    static func made(_ d: Duration) { now?.make = ms(d) }
    static func added(_ d: Duration) { now?.add = ms(d) }
    static func filled() {
        guard now != nil, now!.filled == nil else { return }
        AfterCommit.observe(repeats: false) { if now != nil, now!.filled == nil { now!.filled = ms(.now - began) } }
    }
    static func whole() { if now != nil, now!.whole == nil { now!.whole = ms(.now - began) } }
    /// A drawn page's last blocks are on their way to the screen.
    static func drew() { now?.whole = ms(.now - began) }
    /// Time spent in a named part of a page's own code.
    static func part<T>(_ name: String, _ work: () throws -> T) rethrows -> T {
        guard isOn, now != nil else { return try work() }
        let start = ContinuousClock.now
        defer { now?.parts[name, default: 0] += ms(.now - start) }
        return try work()
    }

    private static var redrew = false
    /// After each run loop turn that redrew the page: its picture, the clock held while it is taken.
    private static func film(_ folder: String) {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 3_000_000) { _, _ in
            MainActor.assumeIsolated {
                guard redrew, let visit = now, let view = AppWindowController.shared.window?.contentView else { return }
                redrew = false
                let start = ContinuousClock.now
                let name = String(format: "%02d-%@-%06.1f.png", visits.count, visit.page, ms(start - began))
                if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder + "/" + name))
                }
                began += .now - start
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    /// A page or a page's tab, by name.
    private static func place(_ name: String) -> AppPlace? { AppPage(rawValue: name).map { AppPlace($0) } ?? AppSection(rawValue: name).map { AppPlace($0) } }

    static func run() {
        guard let out else { return }
        if let folder = env["PILOT_BENCH_FILM"] { film(folder) }
        let plan = (env["PILOT_BENCH_PLAN"] ?? "binds,upkeep").split(separator: ",").map(String.init)
        let rounds = env["PILOT_BENCH_ROUNDS"].flatMap(Int.init) ?? 6
        let rest = env["PILOT_BENCH_REST"].flatMap(Int.init) ?? 1200
        if env["PILOT_BENCH_SAMPLE"] == "1" { sampler = MainSampler() }
        Task {
            try? await Task.sleep(for: .seconds(4))
            for round in 0..<rounds {
                for name in plan {
                    guard let page = place(name) else { continue }
                    let model = AppWindowController.shared.model
                    now = Visit(page: name, first: true)
                    sampler?.label = round == 0 ? nil : name
                    began = .now
                    model.go(page)
                    try? await Task.sleep(for: .milliseconds(rest))
                    sampler?.label = nil
                    now?.footprint = Double(ProcessCost.now().footprint) / 1_048_576
                    if let now { visits.append(now) }
                    now = nil
                }
            }
            let tail = env["PILOT_BENCH_STAY"].flatMap(Double.init) ?? 0
            let report = Report(drawn: DrawnBinds.isOn, kept: PageDeck.cap, visits: visits, idle: Double(ProcessCost.now().footprint) / 1_048_576)
            try? JSONEncoder().encode(report).write(to: URL(filePath: out))
            sampler?.write(to: out + ".stacks")
            if let shot = env["PILOT_BENCH_SHOT"] { await shoot(shot) }
            if env["PILOT_BENCH_CHECK"] == "1" {
                let found = await DrawnBinds.check()
                try? JSONEncoder().encode(found).write(to: URL(filePath: out + ".check"))
            }
            try? await Task.sleep(for: .seconds(tail))
            exit(0)
        }
    }
    struct Report: Codable { let drawn: Bool, kept: Int, visits: [Visit], idle: Double }

    /// The window's own drawing of each page of the plan as a picture (no screen is read).
    private static func shoot(_ folder: String) async {
        let controller = AppWindowController.shared
        for name in Set((env["PILOT_BENCH_PLAN"] ?? "binds").split(separator: ",").map(String.init)) {
            guard let page = place(name) else { continue }
            controller.model.go(page)
            try? await Task.sleep(for: .seconds(2))
            guard let view = controller.window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: "\(folder)/\(name).png"))
        }
    }
}

/// The main thread's stack a thousand times a second while a visit runs: its frame pointers walked while it is held.
private final class MainSampler: @unchecked Sendable {
    nonisolated(unsafe) var label: String?
    private var stacks: [(String, [UInt])] = []
    private let main = mach_thread_self()
    private let lock = NSLock()

    init() {
        stacks.reserveCapacity(200_000)
        let thread = Thread { [self] in loop() }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func loop() {
        let depth = 400
        let pcs = UnsafeMutablePointer<UInt>.allocate(capacity: depth)
        while true {
            usleep(1000)
            guard let label else { continue }
            var count = 0
            guard thread_suspend(main) == KERN_SUCCESS else { continue }
            var state = arm_thread_state64_t()
            var size = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<UInt32>.size)
            let ok = withUnsafeMutablePointer(to: &state) {
                $0.withMemoryRebound(to: natural_t.self, capacity: Int(size)) { thread_get_state(main, ARM_THREAD_STATE64, $0, &size) }
            }
            if ok == KERN_SUCCESS {
                // Nothing here may allocate: the held thread can own malloc's lock.
                let strip: UInt = 0x0000_007F_FFFF_FFFF
                pcs[0] = UInt(state.__pc) & strip
                pcs[1] = UInt(state.__lr) & strip
                count = 2
                var fp = UInt(state.__fp) & strip
                while fp != 0, fp & 7 == 0, count < depth {
                    let frame = UnsafePointer<UInt>(bitPattern: fp)!
                    let next = frame[0] & strip, back = frame[1] & strip
                    if back == 0 { break }
                    pcs[count] = back; count += 1
                    if next <= fp { break }
                    fp = next
                }
            }
            thread_resume(main)
            if count > 0 { lock.withLock { stacks.append((label, Array(UnsafeBufferPointer(start: pcs, count: count)))) } }
        }
    }

    func write(to path: String) {
        label = nil
        var names: [UInt: String] = [:]
        func name(_ pc: UInt) -> String {
            if let known = names[pc] { return known }
            var info = Dl_info()
            var text = String(pc, radix: 16)
            if dladdr(UnsafeRawPointer(bitPattern: pc), &info) != 0 {
                let image = info.dli_fname.map { String(cString: $0) }?.split(separator: "/").last.map(String.init) ?? "?"
                if image == "Pilot" { text = "Pilot`" + String(pc - UInt(bitPattern: info.dli_fbase), radix: 16) }
                else { text = image + "`" + (info.dli_sname.map { String(cString: $0) } ?? "?") }
            }
            names[pc] = text
            return text
        }
        let lines = lock.withLock { stacks.map { label, pcs in label + "\t" + pcs.map(name).joined(separator: ";") } }
        try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}
