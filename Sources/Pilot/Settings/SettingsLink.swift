import Foundation
import os
import OSLog
import PilotCore

/// The link's log (`category == "link"`): each pushed event and each answer a page's change got, one line each.
let linkLog = Logger(subsystem: "dev.banozz.pilot", category: "link")

/// The settings process's line to the main app (settings-process T2): pilot.sock at the path its parent passed as
/// PILOT_SOCKET, the same JSON lines the pilot command speaks (ADR 0013). A request is one connection, answered and
/// closed; the watch is one connection held open for as long as the process runs. The socket I/O runs off the main actor.
final class SettingsLink: Sendable {
    let path: String

    init?(path: String? = ProcessInfo.processInfo.environment["PILOT_SOCKET"]) {
        guard let path, !path.isEmpty else { return nil }
        self.path = path
    }

    /// One request's answer; a socket that cannot be reached answers not-ready.
    func send(_ request: ControlRequest) async -> ControlAnswer {
        await Task.detached { [path] in Self.exchange(path, request) }.value
    }

    /// One watch held open; `stop` closes it, which the main app reads as the watcher gone.
    final class Watching: Sendable {
        private let fd = OSAllocatedUnfairLock(initialState: Int32(-1))
        fileprivate func opened(_ socket: Int32) { fd.withLock { $0 = socket } }
        func stop() { fd.withLock { if $0 >= 0 { shutdown($0, SHUT_RDWR) } } }
    }

    /// Holds a `watch` open on a thread of its own, handing each event to `event` on the main actor; `ended` when the main
    /// app closes it, or `stop` does.
    @discardableResult
    func watch(_ kinds: [String], event: @escaping @Sendable @MainActor (JSONValue) -> Void,
               ended: @escaping @Sendable @MainActor () -> Void) -> Watching {
        let path = path, watching = Watching()
        let thread = Thread {
            guard let fd = Self.connect(path) else {
                linkLog.error("link: no watch, \(path, privacy: .public) does not answer")
                Task { @MainActor in ended() }
                return
            }
            watching.opened(fd)
            defer { close(fd) }
            // The writing side stays open: closing it is how a watcher says it is done.
            guard Self.write(fd, ControlRequest(id: .string("watch"), verb: "watch", args: kinds)) else { return }
            Self.lines(fd) { line in
                guard let answer = try? JSONDecoder().decode(ControlAnswer.self, from: line), answer.ok, let result = answer.result else { return }
                Task { @MainActor in event(result) }
            }
            Task { @MainActor in ended() }
        }
        thread.name = "dev.banozz.pilot.link.watch"
        thread.start()
        return watching
    }

    /// One request answered, blocking: the launch's seed (SettingsSeed) runs before any task can. `wait`: the longest any
    /// one read of the answer waits, so a main app that never answers ends it (the seed's; a verb that waits for Sven, as
    /// `mouse-learn next` does, has none).
    static func exchange(_ path: String, _ request: ControlRequest, wait: TimeInterval? = nil) -> ControlAnswer {
        guard let fd = connect(path) else { return .failure(request.id, ControlError(.notReady, "the main app does not answer on \(path)")) }
        defer { close(fd) }
        if let wait {
            var limit = timeval(tv_sec: Int(wait), tv_usec: Int32((wait - wait.rounded(.down)) * 1_000_000))
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        }
        guard write(fd, request) else { return .failure(request.id, ControlError(.notReady, "the main app closed the link")) }
        shutdown(fd, SHUT_WR)
        var answer: ControlAnswer?
        lines(fd) { line in
            guard answer == nil, let decoded = try? JSONDecoder().decode(ControlAnswer.self, from: line) else { return }
            answer = decoded
        }
        return answer ?? .failure(request.id, ControlError(.notReady, "the main app closed the link or did not answer in time"))
    }

    private static func connect(_ path: String) -> Int32? {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { close(fd); return nil }
        return fd
    }

    private static func write(_ fd: Int32, _ request: ControlRequest) -> Bool {
        guard var line = try? JSONEncoder().encode(request) else { return false }
        line.append(0x0A)
        return line.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(fd, bytes.baseAddress! + offset, bytes.count - offset)
                if written > 0 { offset += written } else if errno != EINTR { return false }
            }
            return true
        }
    }

    /// Every line until the other side closes.
    private static func lines(_ fd: Int32, _ each: (Data) -> Void) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            while let newline = buffer.firstIndex(of: 0x0A) {
                each(Data(buffer[buffer.startIndex..<newline]))
                buffer.removeSubrange(...newline)
            }
            let count = read(fd, &chunk, chunk.count)
            if count > 0 { buffer.append(contentsOf: chunk[..<count]); continue }
            if count < 0, errno == EINTR { continue }
            return
        }
    }
}
