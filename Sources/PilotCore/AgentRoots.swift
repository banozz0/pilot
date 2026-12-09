import Darwin
import Synchronization

/// The processes Pilot runs for an AI chat turn (1.4.7, the remembered calendar Allow, Sven W208 Q543): the chat agent's
/// CLI, or the `pilot` an API key's loop runs, each in the set from its launch to its exit. A `pilot` request whose
/// process is one of them or descends from one came from the chat's agent, which PILOT_AGENT alone cannot show: any
/// program can set it. The makers' (/extension, /widget) agents are never roots.
public enum AgentRoots {
    private static let roots = Mutex<Set<pid_t>>([])

    static func add(_ pid: pid_t) { _ = roots.withLock { $0.insert(pid) } }
    static func remove(_ pid: pid_t) { _ = roots.withLock { $0.remove(pid) } }

    /// Whether `pid` is a running root or descends from one, its parents read from the kernel; a process whose parent
    /// does not read is no one's.
    public static func covers(_ pid: pid_t) -> Bool { descends(pid, from: roots.withLock { $0 }) }

    /// Whether `pid` is one of `roots` or descends from one.
    public static func descends(_ pid: pid_t, from now: Set<pid_t>) -> Bool {
        guard !now.isEmpty else { return false }
        var pid = pid
        for _ in 0..<32 {
            if now.contains(pid) { return true }
            guard pid > 1, let parent = parent(of: pid), parent != pid else { return false }
            pid = parent
        }
        return false
    }

    static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }
}
