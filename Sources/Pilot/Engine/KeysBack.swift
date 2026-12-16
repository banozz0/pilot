import Foundation
import OSLog
import PilotCore

private let backLog = Logger(subsystem: "dev.banozz.pilot", category: "keys")

/// Who gives the Hyper keys back should this app end with them sent as Control (HyperInFields): none is sent before
/// `isReady`. A test's is a stand-in.
@MainActor
protocol KeyReturning: AnyObject {
    var isReady: Bool { get }
    /// Starts it unless it runs. `changed` hears true once it watches, and false when it could not start or ended by itself.
    func start(_ changed: @escaping @MainActor (_ isReady: Bool) -> Void)
    /// Every key is itself again, so it goes.
    func end()
}

/// The same binary again in a role of its own (`--role=keys-back`), only while a password field has a Hyper key sent as
/// Control: no daemon, nothing at launch, nothing idle. It waits for the app that started it to end, a crash and Force Quit
/// included, and puts back what that app's note names. The settings process was the one to do it, and often was not there:
/// any store written ends the idle one (safety review, 2026-12-16).
@MainActor
final class KeysBack: KeyReturning {
    nonisolated static let role = "--role=keys-back"
    private let note: URL
    private let settle: TimeInterval
    /// The process, and the write end of its stdin: nothing is written there, and its close lets the process go.
    private var child: (process: Process, input: FileHandle)?
    private(set) var isReady = false

    /// `settle`: how long after the end it waits first, for a key test beside a running Pilot.
    init(note: URL, settle: TimeInterval = 0) {
        self.note = note
        self.settle = settle
    }

    func start(_ changed: @escaping @MainActor (Bool) -> Void) {
        guard child == nil else { return }
        let process = Process(), input = Pipe(), output = Pipe()
        // A test run's binary is xctest's: no watcher, so no key of the Mac it runs on is ever changed.
        process.executableURL = isTestRun ? nil : Bundle.main.executableURL
        process.arguments = [Self.role, String(getpid()), note.path(percentEncoded: false), String(settle)]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // Held by any other child of this app, it would outlive the app and the close.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        let id = ObjectIdentifier(process)
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let isReady = handle.availableData.starts(with: Data("ready".utf8))
            handle.readabilityHandler = nil
            guard isReady else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, self.isChild(id) else { return }
                self.isReady = true
                changed(true)
            } }
        }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, self.isChild(id) else { return }
                backLog.error("keys-back: ended by itself")
                self.end()
                changed(false)
            } }
        }
        child = (process, input.fileHandleForWriting)
        do {
            guard process.executableURL != nil else { throw CocoaError(.fileNoSuchFile) }
            try process.run()
        } catch {
            backLog.error("keys-back: not started, \(error.localizedDescription, privacy: .public)")
            end()
            DispatchQueue.main.async { MainActor.assumeIsolated { changed(false) } }
        }
    }

    private func isChild(_ id: ObjectIdentifier) -> Bool { child.map { ObjectIdentifier($0.process) == id } == true }

    func end() {
        try? child?.input.close()
        child = nil
        isReady = false
    }

    // MARK: in the process

    /// First of all in `main`: in this role the process never gets to AppKit, a store or a window.
    nonisolated static func runIfAsked(_ words: [String] = Array(CommandLine.arguments.dropFirst())) {
        guard words.first == role else { return }
        guard words.count == 4, let app = pid_t(words[1]), let settle = TimeInterval(words[3]) else { exit(2) }
        let note = URL(filePath: words[2])
        // A log out or `killall` ends the app first, then this.
        for name in [SIGTERM, SIGINT, SIGHUP, SIGPIPE] { signal(name, SIG_IGN) }
        let ended = DispatchSource.makeProcessSource(identifier: app, eventMask: .exit, queue: .main)
        ended.setEventHandler { putBack(app, note, settle) }
        ended.resume()
        let input = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
        input.setEventHandler {
            // Let go with every key itself. A note still there: the app is ending, and `ended` follows.
            if CapsLockRemap.sentAsControl(note, by: app).isEmpty { exit(0) }
            input.cancel()
        }
        input.resume()
        // It ended before the watch began.
        if getppid() != app { putBack(app, note, settle) }
        FileHandle.standardOutput.write(Data("ready\n".utf8))
        withExtendedLifetime((ended, input)) { dispatchMain() }
    }

    private nonisolated static func putBack(_ app: pid_t, _ note: URL, _ settle: TimeInterval) -> Never {
        let isBack = CapsLockRemap.putBack(from: app, note: note, settle: settle)
        backLog.notice("keys-back: the app ended, keys \(isBack ? "themselves" : "NOT put back", privacy: .public)")
        exit(isBack ? 0 : 1)
    }
}
