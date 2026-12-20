import Foundation
import OSLog
import PilotCore

/// The canvas windows, each in a process of its own (spec canvas T3, ADR 0022): the main app spawns one per open canvas
/// with posix_spawn and is the only one to talk to it, over its stdin and stdout (CanvasRole). One writer per canvas: while
/// a canvas is open only its process writes its file, so the main app asks it (`Request`) to rename, save or close. No
/// process runs while no canvas is open, and none is kept spare.
@MainActor
final class CanvasProcess {
    static let shared = CanvasProcess()

    /// What the main app asks an open canvas's process to do.
    enum Request: Equatable {
        case save, close, front
        case rename(String)
        case raw([String: JSONValue])

        var object: [String: Any] {
            switch self {
            case .save: ["do": "save"]
            case .close: ["do": "close"]
            case .front: ["do": "front"]
            case .rename(let title): ["do": "rename", "title": title]
            case .raw(let words): words.mapValues(\.foundation)
            }
        }
    }

    private final class Child {
        let pid: pid_t
        let input: FileHandle
        var waiting: [Int: CheckedContinuation<[String: Any]?, Never>] = [:]
        var exit: (any DispatchSourceProtocol)?
        init(pid: pid_t, input: FileHandle) { self.pid = pid; self.input = input }
    }

    private var children: [String: Child] = [:]
    private var next = 1
    /// Told of a child's own events: New canvas and Canvases (⌘N, ⌘B in its window), its Move to Trash.
    var onEvent: (@MainActor ([String: Any]) -> Void)? = { CanvasProcess.handle($0) }

    func isOpen(_ id: String) -> Bool { children[id] != nil }
    var openIDs: [String] { Array(children.keys) }

    /// Opens a canvas's window, or fronts it when it is open already: never two writers on one canvas.
    func open(_ entry: CanvasStore.Entry) throws {
        if let child = children[entry.id] {
            send(child, Request.front.object)
            return
        }
        guard entry.problem == nil else {
            throw CanvasStore.Problem("\(entry.title) \(entry.problem!)")
        }
        let environment = ProcessInfo.processInfo.environment
        let binary = isTestRun ? environment["PILOT_CANVAS_BINARY"].map { URL(filePath: $0) } : Bundle.main.executableURL
        guard let binary else { throw CanvasStore.Problem("no canvas binary (PILOT_CANVAS_BINARY)") }
        var arguments = [binary.path(percentEncoded: false), CanvasRole.role, "--canvas", entry.id]
        // The child reads no theme of its own (its defaults are a throwaway suite): it wears the one Pilot wears.
        let look = Look.shared
        arguments += ["--style", look.style.rawValue, "--theme", look.themeID] + (look.packID.map { ["--pack", $0] } ?? [])
        // A test run's child never shows: its window is laid out offscreen (an agent's proof).
        if isTestRun { arguments.append("--offscreen") }
        var childEnvironment = environment.filter { key, _ in
            !key.hasPrefix("PILOT_SANDBOX") && !key.hasPrefix("PILOT_CANVAS_") && !key.hasPrefix("DYLD_") && !key.hasPrefix("XCTest")
                && !["PILOT_STORE_SENTINEL", "PILOT_SOCKET"].contains(key)
        }
        childEnvironment["MallocSpaceEfficient"] = "1"
        // The child reads the canvases this app reads: named outright in a test run or a store run (it honours the name
        // only there), worked out the same way otherwise.
        if isTestRun || PilotStore.folder != nil {
            childEnvironment["PILOT_CANVAS_FOLDER"] = CanvasStore.standardFolder.path(percentEncoded: false)
        }
        if PilotStore.folder != nil { childEnvironment["PILOT_STORE_SUPPORT"] = PilotFolder.support.path(percentEncoded: false) }
        let (pid, input, output) = try Self.spawn(arguments, environment: childEnvironment.map { "\($0.key)=\($0.value)" })
        let child = Child(pid: pid, input: input)
        children[entry.id] = child
        read(output, of: entry.id, child)
        watchExit(child, id: entry.id)
        canvasLog.notice("canvas: opened \(entry.id, privacy: .public) in process \(pid)")
    }

    /// Asks the open canvas's process; true once it answered ok. A canvas not open answers false at once.
    func ask(_ id: String, _ request: Request) async -> Bool {
        await answer(id, request)?["ok"] as? Bool == true
    }

    /// The open canvas's whole answer, nil when it is not open or ended before answering (at most 5 s).
    func answer(_ id: String, _ request: Request) async -> [String: Any]? {
        guard let child = children[id] else { return nil }
        let n = next
        next += 1
        var object = request.object
        object["n"] = n
        return await withCheckedContinuation { continuation in
            child.waiting[n] = continuation
            send(child, object)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                MainActor.assumeIsolated { child.waiting.removeValue(forKey: n)?.resume(returning: nil) }
            }
        }
    }

    /// Every open canvas saves and closes (Pilot's quit): SIGTERM, which each child takes as save-and-end.
    func endAll() {
        for child in children.values { kill(child.pid, SIGTERM) }
    }

    private func send(_ child: Child, _ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        try? child.input.write(contentsOf: data + Data([0x0A]))
    }

    /// The child's lines: answers to their request, the rest its events.
    private func read(_ output: FileHandle, of id: String, _ child: Child) {
        // The child's waiting map is touched on the main thread alone; the reader only hands it there.
        let owner = Unchecked(child)
        Thread.detachNewThread {
            var buffer = Data()
            while true {
                let chunk = output.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let end = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer[buffer.startIndex..<end])
                    buffer = Data(buffer[buffer.index(after: end)...])
                    guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                    let sent = Unchecked(object)
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            let object = sent.value, child = owner.value
                            if let n = object["n"] as? Int, let waiting = child.waiting.removeValue(forKey: n) {
                                waiting.resume(returning: object)
                            } else if object["event"] != nil {
                                CanvasProcess.shared.onEvent?(object)
                            }
                        }
                    }
                }
            }
        }
    }

    private func watchExit(_ child: Child, id: String) {
        let source = DispatchSource.makeProcessSource(identifier: child.pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            var status: Int32 = 0
            waitpid(child.pid, &status, 0)
            MainActor.assumeIsolated {
                for (_, waiting) in child.waiting { waiting.resume(returning: nil) }
                child.waiting = [:]
                child.exit?.cancel()
                try? child.input.close()
                if self?.children[id] === child { self?.children[id] = nil }
                canvasLog.notice("canvas: process \(child.pid) ended, status \(status)")
            }
        }
        child.exit = source
        source.resume()
    }

    /// A child's own events: ⌘N and ⌘B in its window open the launcher's New canvas and Canvases; its Move to Trash goes
    /// through the main app, after its window has closed.
    static func handle(_ event: [String: Any]) {
        switch event["event"] as? String {
        case "new": CanvasLauncher.newCanvas()
        case "canvases": CanvasLauncher.showList()
        case "trash":
            guard let id = event["id"] as? String else { return }
            Task { await CanvasLauncher.trash(id) }
        default: break
        }
    }

    /// The child: stdin and stdout its own pipes, stderr shared; every other descriptor closed and every signal at its
    /// default (the main app ignores SIGTERM, and an ignored signal survives exec), as SettingsProcess spawns its own.
    private static func spawn(_ arguments: [String], environment: [String]) throws -> (pid_t, FileHandle, FileHandle) {
        let input = Pipe(), output = Pipe()
        var pid = pid_t()
        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment.map { strdup($0) } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var attributes: posix_spawnattr_t?
        var files: posix_spawn_file_actions_t?
        posix_spawnattr_init(&attributes)
        posix_spawn_file_actions_init(&files)
        defer { posix_spawnattr_destroy(&attributes); posix_spawn_file_actions_destroy(&files) }
        var defaults = sigset_t(), none = sigset_t()
        sigfillset(&defaults)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawn_file_actions_adddup2(&files, input.fileHandleForReading.fileDescriptor, 0)
        posix_spawn_file_actions_adddup2(&files, output.fileHandleForWriting.fileDescriptor, 1)
        posix_spawn_file_actions_addinherit_np(&files, 2)
        let status = posix_spawn(&pid, arguments[0], &files, &attributes, argv, envp)
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        // A child that ended never takes the main app down with SIGPIPE on its next request.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: status) ?? .EINVAL) }
        return (pid, input.fileHandleForWriting, output.fileHandleForReading)
    }
}

extension JSONValue {
    /// As JSONSerialization takes it.
    var foundation: Any {
        switch self {
        case .string(let s): s
        case .number(let n): n
        case .bool(let b): b
        case .null: NSNull()
        case .array(let a): a.map(\.foundation)
        case .object(let o): o.mapValues(\.foundation)
        }
    }
}
