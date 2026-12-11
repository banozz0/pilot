import AppKit
import Testing
@testable import Clipboard

/// The 0.5 s poll stops while the screen is locked or asleep (card agent-bo-95422839) and looks again at once on unlock,
/// so a copy a script made meanwhile is still kept. A private pasteboard, never the real one.
@Suite("Clipboard watcher pause")
@MainActor
final class WatcherPauseTests {
    let pasteboard = NSPasteboard.makePrivate()
    let database = TemporaryDatabase()
    lazy var store = try! ClipboardStore(path: database.path)

    @Test("Paused, nothing is read; resumed, a copy made meanwhile is kept at once; stopped while paused, it stays stopped")
    func pauseAndResume() async throws {
        let watcher = ClipboardWatcher(pasteboard: pasteboard, store: store, sourceApp: { "com.apple.TextEdit" })
        watcher.start()
        defer { watcher.stop() }
        watcher.pause()
        pasteboard.copy("while locked")
        try await Task.sleep(for: .milliseconds(1200))   // two of the poll's ticks
        #expect(try store.recent().isEmpty)
        watcher.resume()
        #expect(try store.recent().map(\.text) == ["while locked"])

        watcher.pause()
        watcher.stop()
        watcher.resume()
        pasteboard.copy("after the stop")
        try await Task.sleep(for: .milliseconds(1200))
        #expect(try store.recent().map(\.text) == ["while locked"])
    }

    @Test("Copy on select's menu Copy: the next change is not kept, the one after is, and a skip past its time keeps nothing back")
    func skipsNextChange() throws {
        let watcher = ClipboardWatcher(pasteboard: pasteboard, store: store, sourceApp: { "com.google.Chrome" })
        watcher.start()
        defer { watcher.stop() }
        watcher.skipNextChange(within: 1)
        watcher.poll()
        #expect(try store.recent().isEmpty, "no change yet: the skip waits for it")
        pasteboard.copy("Edit › Copy after a drag")
        watcher.poll()
        pasteboard.copy("Sven's own Cmd+C")
        watcher.poll()
        #expect(try store.recent().map(\.text) == ["Sven's own Cmd+C"])

        watcher.skipNextChange(within: 0)
        pasteboard.copy("long after the press")
        watcher.poll()
        #expect(try store.recent().map(\.text) == ["long after the press", "Sven's own Cmd+C"])
    }
}
