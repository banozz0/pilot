import Darwin
import Foundation
import Synchronization

/// Pilot's own memory beside what it had just done (memory-log): one line as each part of the launch is through, at each
/// feature's first use and once each has settled, whenever the footprint or its peak moved `step` MB, and while the
/// processor was busy (`busyShare`); each line holds the processor time so far (`cpu`, in seconds). It is written
/// to `memory-log.txt` in Pilot's folder on this Mac and nothing sends it anywhere. A line holds a time, the build,
/// numbers and names from `Mark` alone: no text can reach it, so no window title, file name or typed word does.
///
/// Dev builds and the sandbox host only (`isOn`): a public release writes none. Between uses it costs one kernel read
/// every 5 s, on Diagnostics' own timer; it has no timer of its own.
public final class MemoryLog: Sendable {
    /// The one Pilot writes; nil where none is kept.
    public static let shared = isOn ? MemoryLog(file: PilotFolder.support.appending(path: "memory-log.txt")) : nil
    private static let isOn = !PilotFolder.readOnly && (PilotStore.isDevBuild || isSandboxHost)

    /// Everything a line may name.
    public enum Mark: String, Sendable {
        // The launch, in its order.
        case process, look, cursors, clipboardStore, keys, observers, tiler, widgets, shelf, engine, topBar, dock, speech
        case menuBarItems, wallpaper, stats, displays, notifications, socket, launch
        // What is opened or run.
        case launcher, emoji, stickers, files, clipboard, capture, talkMarkUp, thumbnail, captureEditor, recording, zoom, imageViewer
        case dictation, readAloud, notes, chat, selectionBox, overview, ring, carousel, themeSwitch, terminal
        case settingsOpened, settingsClosed, barPopover, notificationCard
    }

    enum Phase: String { case started, used, settled, moved, busy }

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
    /// Past this the file becomes `memory-log.old.txt`, in place of the one before.
    static let most = 1 << 20

    private struct State {
        var used: Set<Mark> = []
        var last: (mark: Mark, at: UInt64)?
        var written = Reading()
        /// The last look's uptime in nanoseconds and processor time in seconds.
        var looked: (at: UInt64, cpu: Double)?
    }

    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "dev.banozz.pilot.memory-log", qos: .utility)
    private let file: URL
    private let began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"

    init(file: URL) { self.file = file }

    /// A part of the launch is through.
    public static func started(_ mark: Mark) { shared?.note(mark, .started) }

    /// A feature was used. The first use since launch gets its line and its settled one; a later one is only what the next
    /// moved line comes after.
    public static func used(_ mark: Mark) {
        guard let shared else { return }
        let first = shared.state.withLock { s in
            s.last = (mark, clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
            return s.used.insert(mark).inserted
        }
        guard first else { return }
        shared.note(mark, .used)
        shared.settled(mark, after: settle)
    }

    /// The launch is over: what it holds once its own tasks have run, and once the speech look a minute in has.
    public static func launched() {
        for seconds in [settle, 90, 600] { shared?.settled(.launch, after: seconds) }
    }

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
        state.withLock { $0.written = now }
        let uptime = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), date = Date.now
        queue.async { [self] in
            // The heap's own count walks every zone, so it is read here and never on the main thread.
            var heap = malloc_statistics_t()
            if phase == .settled || phase == .moved { malloc_zone_statistics(nil, &heap) }
            var line = "\(date.formatted(.iso8601)) build=\(build) up=\((uptime - began) / 1_000_000_000) \(phase.rawValue)=\(mark.rawValue)"
            line += String(format: " mb=%.1f peak=%.1f graphics=%.1f compressed=%.1f cpu=%.1f",
                           now.footprint, now.peak, now.graphics, now.compressed, now.cpu)
            if heap.size_in_use > 0 { line += String(format: " heap=%.1f heapHeld=%.1f", Self.mb(heap.size_in_use), Self.mb(heap.size_allocated)) }
            if let after { line += " ago=\((uptime - min(after, uptime)) / 1_000_000_000)" }
            append(line + "\n")
        }
    }

    private func append(_ line: String) {
        let files = FileManager.default
        if let size = try? files.attributesOfItem(atPath: file.path)[.size] as? Int, size > Self.most {
            let old = file.deletingLastPathComponent().appending(path: "memory-log.old.txt")
            try? files.removeItem(at: old)
            try? files.moveItem(at: file, to: old)
        }
        if !files.fileExists(atPath: file.path) {
            try? files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            files.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(line.utf8))
    }

    private static func mb(_ bytes: some BinaryInteger) -> Double { Double(bytes) / 1_048_576 }

    private static func read() -> Reading? {
        guard let info = Diagnostics.taskMemory() else { return nil }
        return Reading(footprint: mb(info.phys_footprint), peak: mb(info.ledger_phys_footprint_peak),
                       graphics: mb(info.ledger_tag_graphics_footprint), compressed: mb(info.compressed),
                       cpu: Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e9)
    }
}
