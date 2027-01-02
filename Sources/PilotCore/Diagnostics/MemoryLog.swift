import Darwin
import Foundation
import Synchronization

/// Pilot's own memory beside what it had just done (memory-log): one line as each part of the launch is through, at each
/// feature's first use and once each has settled, whenever the footprint or its peak moved `step` MB, and while the
/// processor was busy (`busyShare`); each line holds the processor time so far (`cpu`, in seconds). It is written
/// to `memory-log.txt` in Pilot's folder on this Mac and nothing sends it anywhere. A line holds a time, the build,
/// numbers and names from `Mark` alone: no text can reach it, so no window title, file name or typed word does.
/// A settled, a moved and an hourly line also split the memory by what macOS has it down as (`kinds`), and an hourly one says how
/// often each feature was used since the last (`uses`) and what the heap grew by with it (`grew`, see `Growth`): numbers by
/// `Mark`, never what was opened, typed or copied, nor which app came forward.
///
/// Dev builds and the sandbox host keep one always. A release keeps one only where the file already is, as a dev build
/// left it: it never makes the file, looks for it at launch and when a line is due, and with no file runs nothing. Only
/// where one is always kept does Diagnostics' timer also look every 5 s, for the moved and busy lines.
public final class MemoryLog: Sendable {
    /// The one Pilot writes; nil where none is kept.
    static let shared = PilotFolder.readOnly ? nil : kept(at: PilotFolder.support.appending(path: "memory-log.txt"), always: always)
    /// The one that looks between uses too (`look`); nil in a release.
    static let looking = always ? shared : nil
    private static let always = PilotStore.isDevBuild || isSandboxHost

    /// The log at `file`, or nil where there is none to go on with and none is to be made.
    static func kept(at file: URL, always: Bool) -> MemoryLog? {
        always || FileManager.default.fileExists(atPath: file.path) ? MemoryLog(file: file, makes: always) : nil
    }

    /// Everything a line may name.
    public enum Mark: String, Sendable {
        // The launch, in its order.
        case process, look, cursors, clipboardStore, keys, observers, tiler, widgets, shelf, engine, topBar, dock, speech
        case menuBarItems, wallpaper, stats, displays, notifications, socket, launch
        // What is opened or run.
        case launcher, emoji, stickers, files, clipboard, capture, talkMarkUp, thumbnail, captureEditor, recording, zoom, imageViewer
        case dictation, readAloud, notes, chat, selectionBox, overview, ring, carousel, themeSwitch, terminal
        case settingsOpened, settingsClosed, barPopover, notificationCard
        // Only counted (`counted`).
        case appSwitch
    }

    enum Phase: String { case started, used, settled, moved, busy, hourly }

    /// This process's memory, in MB, as the kernel counts it: `peak` is the highest footprint since it started, `graphics`
    /// what of the footprint the GPU's buffers and textures hold. `cpu` is its processor time so far, in seconds.
    struct Reading: Sendable {
        var footprint = 0.0, peak = 0.0, graphics = 0.0, compressed = 0.0, cpu = 0.0
    }

    /// How far the footprint or its peak goes from the last line before a line of its own.
    static let step = 10.0
    /// The share of one core between two looks that gets a line of its own.
    static let busyShare = 0.3
    /// How long after a use its settled reading is taken: a capture's buffers are still held at 2.5 s.
    static let settle = 10.0
    /// The most the file holds, in bytes: a line past it drops the older half first.
    static let most = 2 << 20

    /// What the heap grew by, in MB, and with what. A use opens a step, closed `settle` seconds after its last use: what came
    /// in between is that feature's. Others used before it closes join it, and the whole step is theirs together
    /// (`capture+thumbnail`), since nothing tells their parts apart; over three are `mixed`. What came with no step open is `none`.
    struct Growth {
        private var heap: Double?
        private var open: (marks: Set<Mark>, until: UInt64)?
        private var grew: [String: Double] = [:]

        /// Whether `mark` joined the open step; else the caller reads the heap and opens one.
        mutating func joins(_ mark: Mark, at now: UInt64) -> Bool {
            guard open != nil else { return false }
            open?.marks.insert(mark)
            open?.until = now + UInt64(MemoryLog.settle * 1e9)
            return true
        }

        mutating func opens(_ mark: Mark, at now: UInt64, heap: Double) {
            guard !joins(mark, at: now) else { return }
            add(heap, to: "none")
            open = ([mark], now + UInt64(MemoryLog.settle * 1e9))
        }

        func isDue(at now: UInt64) -> Bool { open.map { now >= $0.until } ?? false }

        mutating func closes(heap: Double) {
            guard let marks = open?.marks else { return }
            add(heap, to: marks.count > 3 ? "mixed" : marks.map(\.rawValue).sorted().joined(separator: "+"))
            open = nil
        }

        /// The hour's sums, largest first, and from zero again. A step still open goes into the next hour's.
        mutating func hour(heap: Double) -> [(name: String, mb: Double)] {
            if open == nil { add(heap, to: "none") }
            defer { grew = [:] }
            return grew.filter { abs($0.value) >= 0.05 }.sorted { (abs($1.value), $0.key) < (abs($0.value), $1.key) }.map { ($0.key, $0.value) }
        }

        mutating func starts(heap now: Double) { heap = heap ?? now }

        /// The first reading is only where the sums start.
        private mutating func add(_ now: Double, to name: String) {
            if let heap { grew[name, default: 0] += now - heap }
            heap = now
        }
    }

    private struct State {
        var used: Set<Mark> = []
        /// How often each was used since the last hourly line.
        var uses: [Mark: Int] = [:]
        var growth = Growth()
        var last: (mark: Mark, at: UInt64)?
        var written = Reading()
        /// The last look's uptime in nanoseconds and processor time in seconds.
        var looked: (at: UInt64, cpu: Double)?
    }

    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "dev.banozz.pilot.memory-log", qos: .utility)
    private let file: URL
    /// Whether it makes its file when there is none.
    private let makes: Bool
    private let most: Int
    private let began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"

    init(file: URL, makes: Bool, most: Int = MemoryLog.most) { self.file = file; self.makes = makes; self.most = most }

    /// A part of the launch is through.
    public static func started(_ mark: Mark) { shared?.note(mark, .started) }

    /// A feature was used. The first use since launch gets its line and its settled one; a later one is only counted for the
    /// hourly line, and what the next moved line comes after.
    public static func used(_ mark: Mark) {
        guard let shared else { return }
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let (first, joined) = shared.state.withLock { s in
            s.last = (mark, now)
            s.uses[mark, default: 0] += 1
            return (s.used.insert(mark).inserted, s.growth.joins(mark, at: now))
        }
        // Read off the main thread, at once: what the use allocates is to come after it, so it never waits in `queue` behind a
        // line being written (about 40 ms).
        if !joined {
            DispatchQueue.global(qos: .userInteractive).async {
                guard shared.isKept else { return }
                let heap = heap()
                shared.state.withLock { $0.growth.opens(mark, at: now, heap: heap) }
            }
        }
        guard first else { return }
        shared.note(mark, .used)
        shared.settled(mark, after: settle)
    }

    /// Something that happens too often for a line or a step: only counted for the hourly line.
    public static func counted(_ mark: Mark) { shared?.state.withLock { $0.uses[mark, default: 0] += 1 } }

    /// Diagnostics' tick in every build, off the main thread: closes a step that is due, so none needs a timer of its own.
    func closeStep() {
        guard state.withLock({ $0.growth.isDue(at: clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) }) else { return }
        queue.async { [self] in
            let heap = Self.heap()
            state.withLock { s in
                // A use since the look keeps it open.
                if s.growth.isDue(at: clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) { s.growth.closes(heap: heap) }
            }
        }
    }

    /// The launch is over: what it holds once its own tasks have run, and once the speech look a minute in has; from then
    /// on a line an hour.
    public static func launched() {
        guard let shared else { return }
        for seconds in [settle, 90, 600] { shared.settled(.launch, after: seconds) }
        shared.hourly()
    }

    /// A line an hour from now, and so on while the log is kept.
    private func hourly() {
        queue.asyncAfter(deadline: .now() + 3600) { [self] in
            guard isKept else { return }
            note(state.withLock { $0.last?.mark } ?? .launch, .hourly)
            hourly()
        }
    }

    private var isKept: Bool { makes || FileManager.default.fileExists(atPath: file.path) }

    /// Diagnostics' tick, off the main thread: a line when the memory moved since the last one, or the processor was busy
    /// since the last look.
    func look() {
        guard let now = Self.read() else { return }
        let at = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let (moved, busy, last) = state.withLock { s in
            defer { s.looked = (at, now.cpu) }
            return (abs(now.footprint - s.written.footprint) >= Self.step || now.peak - s.written.peak >= Self.step,
                    s.looked.map { now.cpu - $0.cpu >= Self.busyShare * Double(at - $0.at) / 1e9 } ?? false, s.last)
        }
        if moved || busy { write(last?.mark ?? .launch, moved ? .moved : .busy, now, after: last?.at) }
    }

    private func settled(_ mark: Mark, after seconds: Double) {
        queue.asyncAfter(deadline: .now() + seconds) { [self] in note(mark, .settled) }
    }

    private func note(_ mark: Mark, _ phase: Phase) {
        if let now = Self.read() { write(mark, phase, now) }
    }

    /// `after`: when the use a moved line names was, in uptime nanoseconds.
    private func write(_ mark: Mark, _ phase: Phase, _ now: Reading, after: UInt64? = nil) {
        let uptime = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), date = Date.now
        let uses = state.withLock { s -> [Mark: Int] in
            s.written = now
            guard phase == .hourly else { return [:] }
            defer { s.uses = [:] }
            return s.uses
        }
        queue.async { [self] in
            guard isKept else { return }
            var line = "\(date.formatted(.iso8601)) build=\(build) up=\((uptime - began) / 1_000_000_000) \(phase.rawValue)=\(mark.rawValue)"
            line += String(format: " mb=%.1f peak=%.1f graphics=%.1f compressed=%.1f cpu=%.1f",
                           now.footprint, now.peak, now.graphics, now.compressed, now.cpu)
            // The heap's own count walks every zone, and the kinds every region (40 ms), so both are read here and never
            // on the main thread.
            if phase == .settled || phase == .moved || phase == .hourly {
                var heap = malloc_statistics_t()
                malloc_zone_statistics(nil, &heap)
                // Decoded pictures macOS keeps and may take back at any moment: in the heap and the kinds, never in the footprint.
                let spare = Diagnostics.taskMemory(TASK_VM_INFO_PURGEABLE)?.purgeable_volatile_pmap ?? 0
                line += String(format: " heap=%.1f heapHeld=%.1f spare=%.1f", Self.mb(heap.size_in_use), Self.mb(heap.size_allocated),
                               Self.mb(spare)) + Self.kinds()
            }
            if !uses.isEmpty {
                let counts = uses.sorted { ($1.value, $0.key.rawValue) < ($0.value, $1.key.rawValue) }
                line += " uses=" + counts.map { "\($0.key.rawValue):\($0.value)" }.joined(separator: ",")
            }
            if phase == .hourly {
                let heap = Self.heap(), grew = state.withLock { $0.growth.hour(heap: heap) }
                if !grew.isEmpty { line += " grew=" + grew.map { String(format: "%@:%+.1f", $0.name, $0.mb) }.joined(separator: ",") }
            } else if phase == .settled, mark == .launch {
                // What the launch built is no growth: the sums start at its first settled line.
                let heap = Self.heap()
                state.withLock { $0.growth.starts(heap: heap) }
            }
            if let after { line += " ago=\((uptime - min(after, uptime)) / 1_000_000_000)" }
            append(line + "\n")
        }
    }

    func append(_ line: String) {
        let files = FileManager.default
        if makes, !files.fileExists(atPath: file.path) {
            try? files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            files.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forUpdating: file) else { return }
        defer { try? handle.close() }
        let line = Data(line.utf8)
        if let end = try? handle.seekToEnd(), end + UInt64(line.count) > most {
            // The newer half, from its first whole line, written over the file's start.
            try? handle.seek(toOffset: end - UInt64(min(Int(end), most / 2)))
            guard let newer = try? handle.readToEnd(), let cut = newer.firstIndex(of: UInt8(ascii: "\n")) else { return }
            try? handle.truncate(atOffset: 0)
            try? handle.write(contentsOf: newer[(cut + 1)...])
        }
        try? handle.write(contentsOf: line)
    }

    /// What this process has written to, in MB, by macOS's own number for what a region is for (`VM_MEMORY_*`: 2 is small
    /// blocks, 51 layers, 52 pictures, 0 nothing said), with how many regions hold it, then the largest that say nothing.
    static func kinds() -> String {
        var sums: [UInt32: (mb: Double, regions: Int)] = [:], unsaid: [(mb: Double, size: Double)] = []
        var address: mach_vm_address_t = 0, depth: natural_t = 0
        while true {
            var size: mach_vm_size_t = 0, info = vm_region_submap_info_64()
            var count = mach_msg_type_number_t(MemoryLayout<vm_region_submap_info_64>.size / MemoryLayout<integer_t>.size)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    mach_vm_region_recurse(mach_task_self_, &address, &size, &depth, $0, &count)
                }
            }
            guard result == KERN_SUCCESS else { break }
            if info.is_submap != 0 { depth += 1; continue }
            address += size
            let pages = UInt64(info.pages_dirtied) + UInt64(info.pages_swapped_out)
            guard pages > 0 else { continue }
            let held = mb(pages * UInt64(getpagesize()))
            sums[info.user_tag, default: (0, 0)].mb += held
            sums[info.user_tag]?.regions += 1
            if info.user_tag == 0 { unsaid.append((held, mb(size))) }
        }
        let all = sums.filter { $0.value.mb >= 0.3 }.sorted { $0.value.mb > $1.value.mb }
            .map { String(format: "%u:%.1f/%d", $0.key, $0.value.mb, $0.value.regions) }
        let most = unsaid.sorted { $0.mb > $1.mb }.prefix(8).map { String(format: "%.2fof%.2f", $0.mb, $0.size) }
        return " kinds=\(all.joined(separator: ",")) unsaid=\(most.joined(separator: ","))"
    }

    /// The heap in use, in MB, without the zone macOS keeps its decoded pictures in, which come and go by themselves.
    static func heap() -> Double {
        var all = malloc_statistics_t(), pictures = malloc_statistics_t()
        malloc_zone_statistics(nil, &all)
        malloc_zone_statistics(malloc_default_purgeable_zone(), &pictures)
        return mb(all.size_in_use) - mb(pictures.size_in_use)
    }

    private static func mb(_ bytes: some BinaryInteger) -> Double { Double(bytes) / 1_048_576 }

    private static func read() -> Reading? {
        guard let info = Diagnostics.taskMemory() else { return nil }
        return Reading(footprint: mb(info.phys_footprint), peak: mb(info.ledger_phys_footprint_peak),
                       graphics: mb(info.ledger_tag_graphics_footprint), compressed: mb(info.compressed),
                       cpu: Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e9)
    }
}
