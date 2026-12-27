import Darwin
import PilotCore

/// What Pilot and everything it runs use, counted as Activity Monitor counts each process: the settings window's process
/// apart, as it ends with the window.
struct OwnUse: Equatable {
    struct Part: Equatable {
        /// The footprints' sum as the row shows it, "148 MB": Activity Monitor's Memory column.
        var memory: String
        /// Percent of one processor core, to a tenth: Activity Monitor's % CPU column. Nil until two readings are in.
        var cpu: Double?

        init(_ now: Reading, since last: Reading?, before: Part?) {
            memory = SystemStats.memorySize(now.memory)
            // Until the second reading, the share shown last stays.
            cpu = last.map(now.cpu(since:)) ?? before?.cpu
        }
    }
    var pilot: Part
    /// Nil where the pages show in Pilot's own process.
    var window: Part?

    init(_ now: Reading, since last: Reading?, window: pid_t?, before: OwnUse?) {
        pilot = Part(now.of { $0 != window }, since: last?.of { $0 != window }, before: before?.pilot)
        self.window = window.map { pid in Part(now.of { $0 == pid }, since: last?.of { $0 == pid }, before: before?.window) }
    }

    /// One look at every process of Pilot's, by pid.
    struct Reading: Sendable {
        /// Each process's footprint in bytes and its processor time so far, in mach ticks.
        var processes: [pid_t: (memory: UInt64, ticks: UInt64)]
        /// When, in mach ticks, which stand still while the Mac sleeps as processor time does.
        var at: UInt64

        var memory: UInt64 { processes.values.reduce(0) { $0 + $1.memory } }

        /// This look at only the processes `kept` takes.
        func of(_ kept: (pid_t) -> Bool) -> Reading { Reading(processes: processes.filter { kept($0.key) }, at: at) }

        /// The share of one core used since `start`. A process that began since counts whole; one that ended is left out.
        func cpu(since start: Reading) -> Double {
            guard at > start.at else { return 0 }
            let used = processes.reduce(UInt64(0)) { sum, process in
                let before = start.processes[process.key]?.ticks ?? 0, now = process.value.ticks
                return sum + (now >= before ? now - before : now)
            }
            return (Double(used) / Double(at - start.at) * 1000).rounded() / 10
        }

        /// Read now, off the main thread: under 2 ms for 500 processes on an M4. `app` is the main app.
        static func now(app: pid_t) -> Reading {
            var processes: [pid_t: (memory: UInt64, ticks: UInt64)] = [:]
            for pid in pids(of: app) {
                var info = rusage_info_v0()
                let ok = withUnsafeMutablePointer(to: &info) {
                    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V0, $0) }
                }
                if ok == 0 { processes[pid] = (info.ri_phys_footprint, info.ri_user_time + info.ri_system_time) }
            }
            return Reading(processes: processes, at: mach_absolute_time())
        }

        /// `app`, what it started and what those started, and macOS's own services working for it (a web view's processes
        /// are launchd's children, so macOS is asked whom they answer to). Only your own processes are listed, so the
        /// chain ends at Terminal drop's `login`, which is root's: the shell and all it runs are left out.
        static func pids(of app: pid_t) -> Set<pid_t> {
            var listed = [pid_t](repeating: 0, count: 4096)
            let bytes = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &listed, Int32(listed.count * MemoryLayout<pid_t>.size))
            var children: [pid_t: [pid_t]] = [:]
            for pid in listed.prefix(Int(max(bytes, 0)) / MemoryLayout<pid_t>.size) where pid > 0 {
                var info = proc_bsdinfo()
                let size = Int32(MemoryLayout<proc_bsdinfo>.size)
                guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { continue }
                let parent = pid_t(info.pbi_ppid)
                let owner = parent == 1 && responsible?(pid) == app && isMacOS(pid) ? app : parent
                children[owner, default: []].append(pid)
            }
            var found: Set<pid_t> = [app], next = [app]
            while let pid = next.popLast() {
                for child in children[pid] ?? [] where found.insert(child).inserted { next.append(child) }
            }
            return found
        }

        private static func isMacOS(_ pid: pid_t) -> Bool {
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            return proc_pidpath(pid, &path, UInt32(path.count)) > 0 && String(cString: path).hasPrefix("/System/")
        }

        /// The process macOS holds responsible for another, as Activity Monitor's tree has it; no public call says it. Nil
        /// if a macOS drops it: then only what Pilot started counts.
        private static let responsible: (@convention(c) (pid_t) -> pid_t)? =
            dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
                .map { unsafeBitCast($0, to: (@convention(c) (pid_t) -> pid_t).self) }
    }
}
