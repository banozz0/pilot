import Darwin
import Foundation
import OSLog
import Synchronization

private let checksLog = Logger(subsystem: "dev.banozz.pilot", category: "checks")

/// Pilot's checks inside the app (setup-overhaul T40; they ship in every copy, Sven Q24): a main thread that stops
/// answering and a memory footprint that spikes, each kept with its time for `pilot status --part problems` and logged.
/// No crash SDK (Q315): nothing here stops the app or ends it. The one other thread it reads is the main thread's stack,
/// once a stall, at `stallSeconds` (speed spec T1): stopped for the few microseconds its return addresses are copied,
/// named once it runs again, and only logged.
///
/// The main run loop's steps go to two observers that only swap one atomic stamp: the first of every callout when it
/// wakes or takes a source, the last of every callout before it sleeps, so layout, drawing and the Core Animation commit
/// (beforeWaiting callouts too) count as busy. A busy gap of `hangSeconds` or more between two steps is logged when it
/// ends; one of `stallSeconds` is a stall, kept once it ends. A utility-queue timer, never the main thread, looks once a
/// second, and again when a busy gap would reach `stallSeconds`: it logs that stall's stack while it is still going (so
/// one that ends in a force quit is in the log), and every `tickSeconds` it logs a stall still going and reads the
/// footprint. Times are uptime, which stops while the Mac sleeps, so a closed lid is never a stall.
public final class Diagnostics: Sendable {
    public static let shared = Diagnostics()

    /// What a check found, with when it began.
    public struct Finding: Sendable, Equatable {
        public enum Kind: String, Sendable {
            case stall, memory

            /// What `amount` counts, as `pilot status` names it.
            public var unit: String { self == .stall ? "seconds" : "megabytes" }
        }

        public let kind: Kind
        public let time: Date
        /// A stall's length in seconds; a spike's highest footprint in MB while it lasted.
        public var amount: Double

        public init(kind: Kind, time: Date, amount: Double) {
            self.kind = kind
            self.time = time
            self.amount = amount
        }

        public var title: String {
            switch kind {
            case .stall: "Pilot stopped answering for \(String(format: "%.1f", amount)) s"
            case .memory: "Pilot's memory reached \(SystemStats.memorySize(UInt64(amount * 1_048_576)))"
            }
        }

        public var detail: String {
            switch kind {
            case .stall: "Pilot was busy, so your keys, its menus and its windows had to wait"
            case .memory: "Pilot notes it here when it uses more than \(SystemStats.memorySize(UInt64(Diagnostics.memoryLimitMB) << 20))"
            }
        }
    }

    /// Two seconds: well past Apple's 250 ms hang line, and the length a person notices keys gone dead.
    public static let stallSeconds = 2.0
    /// A busy gap this long is logged, never kept (speed spec T1: the hangs under a stall that slow a click).
    public static let hangSeconds = 0.1
    /// How often the watcher looks while the main thread waits or a stall's stack is logged: a busy gap is seen within
    /// this, then looked at again as it reaches `stallSeconds`.
    static let lookSeconds = 1.0
    /// The most return addresses a stall's stack keeps.
    static let stackFrames = 48
    /// Sven's line (2026-11-28, Q39): about three times one reading of Pilot's footprint in use (212 MB, 2026-11-28).
    public static let memoryLimitMB = 600.0
    /// A spike ends once the footprint is back under this share of the line (450 MB), so one spike is one finding.
    static let rearmShare = 0.75
    /// The most findings kept; older ones drop.
    static let kept = 20
    /// The background check's period: a stall still going is logged and the footprint read this often.
    static let tickSeconds = 5
    /// The order of the observer that stamps the start of a wait: the last of every beforeWaiting callout. Pilot's own
    /// late observers (AfterCommit) sit below it, since of two at one order the one added later runs later.
    public static let waitOrder = CFIndex.max

    /// The main run loop's last step, in uptime nanoseconds, with the low bit set while it waits for work. Only the main
    /// thread writes it, so a step never takes a lock; it starts waiting.
    private let beat = Atomic<UInt64>(1)
    /// The main thread's Mach port, 0 until the main run loop's first turn after `start`.
    private let mainThread = Atomic<UInt32>(0)

    private struct State {
        /// The beat a stall still going was logged at, so the timer logs it once.
        var loggedStallAt: UInt64 = 0
        /// The beat a stall's stack was logged at, so the watcher logs one stack a stall.
        var stackedAt: UInt64 = 0
        /// When the timer next reads the footprint, in uptime nanoseconds.
        var tickDue: UInt64 = 0
        /// The time of the spike over the line and not yet back under its re-arm share; its finding is matched on it, so
        /// one evicted by newer findings is never mistaken for an older spike.
        var openSpike: Date?
        var findings: [Finding] = []
        var started = false
    }

    private let state = Mutex(State())
    private let footprint: @Sendable () -> Double?

    /// `footprint` reads this process's footprint in MB; the tests hand in their own.
    public init(footprint: @escaping @Sendable () -> Double? = Diagnostics.footprintMB) {
        self.footprint = footprint
    }

    /// The findings this run, oldest first.
    public var findings: [Finding] { state.withLock { $0.findings } }

    /// Starts both checks once; later calls do nothing. Safe from any thread.
    public func start() {
        let first = state.withLock { s in
            defer { s.started = true }
            return !s.started
        }
        guard first else { return }
        // Observers run in increasing order within a stage: busy first, the wait last (the CA commit is order 2000000).
        func observe(_ activities: CFRunLoopActivity, order: CFIndex, waiting: Bool) {
            let observer = CFRunLoopObserverCreateWithHandler(nil, activities.rawValue, true, order) { [self] _, _ in
                step(waiting: waiting, nanos: Self.uptime())
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
        observe([.beforeSources, .afterWaiting], order: .min, waiting: false)
        observe(.beforeWaiting, order: Self.waitOrder, waiting: true)
        // The main thread's port, taken on it at its next turn; until then the watcher reads no stack.
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { [self] in mainThread.store(mach_thread_self(), ordering: .releasing) }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        state.withLock { $0.tickDue = Self.uptime() + Self.nanos(Double(Self.tickSeconds)) }
        // One shot at a time, set again from its own handler: at the next look or tick, whichever comes first.
        timer.setEventHandler { [self] in
            let now = Self.uptime()
            let look = watch(nanos: now, main: mainThread.load(ordering: .acquiring))
            let (ticks, due) = state.withLock { s in
                let ticks = now >= s.tickDue
                if ticks { s.tickDue = now + Self.nanos(Double(Self.tickSeconds)) }
                return (ticks, s.tickDue)
            }
            if ticks {
                tick(nanos: now)
                MemoryLog.looking?.look()
                MemoryLog.shared?.closeStep()
            }
            let next = min(look, due)
            // A stall's own line stays sharp; an idle look may come a quarter second late, so the kernel batches its wakeup.
            let sharp = look < now + Self.nanos(Self.lookSeconds)
            timer.schedule(deadline: .now() + .nanoseconds(Int(next > now ? next - now : 0)), leeway: .milliseconds(sharp ? 50 : 250))
        }
        timer.schedule(deadline: .now() + .seconds(Int(Self.lookSeconds)), leeway: .milliseconds(250))
        timer.resume()
        // All three live as long as the process: the observers in the main run loop, the timer by this retain.
        _ = Unmanaged.passRetained(timer)
    }

    /// A step of the main run loop at `nanos`: `waiting` when it is about to sleep for work. On the main thread, so it only
    /// swaps the beat; a hang it ends is logged, a stall kept and logged.
    func step(waiting: Bool, nanos: UInt64, date: @autoclosure () -> Date = .now) {
        let last = beat.exchange(nanos & ~1 | (waiting ? 1 : 0), ordering: .acquiringAndReleasing)
        guard let seconds = Self.busy(last, at: nanos) else { return }
        SpeedCounts.busy.add(nanos - last, ordering: .relaxed)
        guard seconds >= Self.hangSeconds else { return }
        guard seconds >= Self.stallSeconds else {
            checksLog.notice("stall: main thread did not answer for \(Int(seconds * 1000)) ms")
            return
        }
        let finding = Finding(kind: .stall, time: date().addingTimeInterval(-seconds), amount: seconds)
        state.withLock { Self.keep(finding, in: &$0) }
        checksLog.error("stall: main thread did not answer for \(seconds, format: .fixed(precision: 1)) s")
    }

    /// The watcher at `nanos`: a busy gap that has reached `stallSeconds` has the main thread's stack logged, once.
    /// Returns when to look again.
    func watch(nanos: UInt64, main: mach_port_t) -> UInt64 {
        let last = beat.load(ordering: .acquiring), again = nanos + Self.nanos(Self.lookSeconds)
        guard Self.busy(last, at: nanos) != nil else { return again }
        let line = last + Self.nanos(Self.stallSeconds)
        guard nanos >= line else { return line }
        guard state.withLock({ s in defer { s.stackedAt = last }; return s.stackedAt != last }) else { return again }
        let seconds = Double(nanos - last) / 1e9
        let frames = main == 0 ? [] : Self.names(Self.stack(of: main))
        // One line a few frames, under what one log line keeps.
        let lines = stride(from: 0, to: max(frames.count, 1), by: 8).map { frames[$0..<min($0 + 8, frames.count)].joined(separator: " | ") }
        for (n, text) in lines.enumerated() {
            checksLog.fault("stall: main thread has not answered for \(seconds, format: .fixed(precision: 1)) s; stack \(n + 1)/\(lines.count): \(text, privacy: .public)")
        }
        return again
    }

    /// The background check at `nanos`: logs a stall still going, once, and reads the footprint.
    func tick(nanos: UInt64, date: @autoclosure () -> Date = .now) {
        let last = beat.load(ordering: .acquiring)
        if let going = Self.stalled(last, at: nanos), state.withLock({ s in defer { s.loggedStallAt = last }; return s.loggedStallAt != last }) {
            checksLog.fault("stall: main thread has not answered for \(going, format: .fixed(precision: 1)) s and counting")
        }
        guard let mb = footprint() else { return }
        let spike: Finding? = state.withLock { s in
            if let open = s.openSpike {
                if mb < Self.memoryLimitMB * Self.rearmShare { s.openSpike = nil }
                else if let at = s.findings.lastIndex(where: { $0.kind == .memory && $0.time == open }) { s.findings[at].amount = max(s.findings[at].amount, mb) }
                return nil
            }
            guard mb >= Self.memoryLimitMB else { return nil }
            let finding = Finding(kind: .memory, time: date(), amount: mb)
            Self.keep(finding, in: &s)
            s.openSpike = finding.time
            return finding
        }
        if let spike { checksLog.error("memory: footprint reached \(spike.amount, format: .fixed(precision: 0)) MB") }
    }

    /// The seconds the main run loop has been busy since `beat` at `nanos`, once that reaches the line; nil while it waits.
    private static func stalled(_ beat: UInt64, at nanos: UInt64) -> Double? {
        busy(beat, at: nanos).flatMap { $0 >= stallSeconds ? $0 : nil }
    }

    /// The seconds the main run loop has been busy since `beat` at `nanos`; nil while it waits.
    private static func busy(_ beat: UInt64, at nanos: UInt64) -> Double? {
        guard beat & 1 == 0, nanos > beat else { return nil }
        return Double(nanos - beat) / 1e9
    }

    private static func nanos(_ seconds: Double) -> UInt64 { UInt64(seconds * 1e9) }

    /// The return addresses on `thread`'s stack, innermost first, by its frame pointers. The thread is stopped only while
    /// they are copied: nothing here takes a lock or allocates then (it may hold malloc's), and reads go through the
    /// kernel, so a broken frame ends the walk instead of the app.
    static func stack(of thread: mach_port_t) -> [UInt] {
        #if arch(arm64)
        let frames = UnsafeMutableBufferPointer<UInt>.allocate(capacity: stackFrames)
        defer { frames.deallocate() }
        // Pointer authentication's bits: a code address on macOS fits in 47.
        let address: UInt = 0x0000_7FFF_FFFF_FFFF
        var count = 0
        guard thread_suspend(thread) == KERN_SUCCESS else { return [] }
        var state = arm_thread_state64_t()
        var words = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let read = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(words)) { thread_get_state(thread, ARM_THREAD_STATE64, $0, &words) }
        }
        if read == KERN_SUCCESS {
            frames[0] = UInt(state.__pc) & address
            frames[1] = UInt(state.__lr) & address
            count = 2
            var frame = UInt(state.__fp), pair: (next: UInt, back: UInt) = (0, 0), size: vm_size_t = 0
            while count < stackFrames, frame != 0, frame & 7 == 0 {
                let copied = withUnsafeMutablePointer(to: &pair) {
                    vm_read_overwrite(mach_task_self_, vm_address_t(frame), vm_size_t(MemoryLayout<(UInt, UInt)>.size),
                                      vm_address_t(UInt(bitPattern: $0)), &size)
                }
                guard copied == KERN_SUCCESS, pair.back & address != 0 else { break }
                frames[count] = pair.back & address
                count += 1
                // An async function's record carries a flag in its top bits (Swift concurrency's frame records).
                let next = pair.next & address
                guard next > frame else { break }
                frame = next
            }
        }
        thread_resume(thread)
        // A function that saved its return address has it in the first frame too.
        var found = Array(frames[0..<count])
        if found.count > 2, found[1] == found[2] { found.remove(at: 1) }
        return found
        #else
        return []
        #endif
    }

    /// Each address as `<image>+0x<offset> <symbol>`: the image's file name only, never its folder; the offset is from the
    /// image's start, for `atos` on a stripped build.
    static func names(_ addresses: [UInt]) -> [String] {
        addresses.enumerated().map { n, address in
            // A return address is the instruction after the call: one back lands in it.
            let inside = n == 0 ? address : address - 1
            var info = Dl_info()
            guard let pointer = UnsafeRawPointer(bitPattern: inside), dladdr(pointer, &info) != 0, let base = info.dli_fbase else {
                return String(format: "0x%lx", address)
            }
            let image = info.dli_fname.map { String(cString: $0) }.map { ($0 as NSString).lastPathComponent } ?? "?"
            let symbol = info.dli_sname.map { String(String(cString: $0).prefix(120)) } ?? ""
            return String(format: "%@+0x%lx %@", image, inside - UInt(bitPattern: base), symbol)
        }
    }

    private static func keep(_ finding: Finding, in s: inout State) {
        s.findings.append(finding)
        if s.findings.count > kept { s.findings.removeFirst(s.findings.count - kept) }
    }

    /// Uptime that stops while the Mac sleeps.
    private static func uptime() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    /// This process's footprint in MB, as Activity Monitor's Memory column counts it; nil when the kernel does not say.
    public static func footprintMB() -> Double? { taskMemory().map { Double($0.phys_footprint) / 1_048_576 } }

    /// What the kernel counts of this process's memory; nil when it does not say. `TASK_VM_INFO_PURGEABLE` also walks the
    /// purgeable pages, which the plain flavour leaves at zero.
    static func taskMemory(_ flavour: Int32 = TASK_VM_INFO) -> task_vm_info_data_t? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(flavour), $0, &count) }
        }
        return result == KERN_SUCCESS ? info : nil
    }
}

/// What the speed bench counts (speed spec T1, `Scripts/speed-bench`): totals in this process since it started, by name,
/// each read as a difference around one Get, press or open, so two that overlap never reset each other's. Names and
/// numbers only, never a path, title or value.
public enum SpeedCounts {
    private static let totals = Mutex<[String: Int]>([:])
    /// The main run loop's busy time, in nanoseconds, from Diagnostics' steps (once its checks started).
    static let busy = Atomic<UInt64>(0)

    public static func add(_ name: String, _ count: Int = 1) { totals.withLock { $0[name, default: 0] += count } }

    /// Every total now, with the main thread's busy milliseconds as "main busy ms".
    public static func now() -> [String: Int] {
        totals.withLock { $0 }.merging(["main busy ms": Int(busy.load(ordering: .relaxed) / 1_000_000)]) { $1 }
    }

    /// What grew since `before`, as "<name> <n>, …" in name order; "none" when nothing did.
    public static func since(_ before: [String: Int]) -> String {
        let grown = now().compactMap { name, total in total > before[name, default: 0] ? "\(name) \(total - before[name, default: 0])" : nil }
        return grown.isEmpty ? "none" : grown.sorted().joined(separator: ", ")
    }

    /// A test host's answer to the speed bench: once a `<socket>.counts` file asks, every total as one JSON object at
    /// `<socket>.counts.json`, and the ask removed. Called from the host's hold loop.
    public static func answer(socket: String) {
        let ask = socket + ".counts"
        guard FileManager.default.fileExists(atPath: ask) else { return }
        if let data = try? JSONSerialization.data(withJSONObject: now(), options: [.sortedKeys]) { try? data.write(to: URL(filePath: ask + ".json"), options: .atomic) }
        try? FileManager.default.removeItem(atPath: ask)
    }
}
