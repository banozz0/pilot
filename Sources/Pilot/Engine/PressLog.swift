import Foundation
import Observation
import PilotCore

/// The binds that ran: the last 50 for the dropdown's developer section, today's for Home and Binds, and how often each
/// ran for the overlay's most used (story 56). On this Mac only, never sent anywhere.
@Observable @MainActor
final class PressLog {
    private(set) var recent: [Press] = []
    /// Today's presses (card agent-bo-95422992): its count, most used and presses by hour, as Binds' inspector and
    /// `pilot status` read them; saved with the counts.
    private(set) var today = TodayPresses()
    /// Nil when the file could not be read: nothing is counted or written, so it is never wiped.
    @ObservationIgnored private(set) var counts: PressCounts?
    /// Moves when the settings process reads the counts again, which `counts` tells no view.
    private(set) var countsRead = 0
    /// The next write of the counts, a moment after the last press rather than one per keystroke.
    @ObservationIgnored private var saving: DispatchWorkItem?
    @ObservationIgnored private let todayFile: DayFile<TodayPresses>
    @ObservationIgnored private let countsFile: PressCountStore
    @ObservationIgnored private var todayWritten: Date?
    @ObservationIgnored private var countsWritten: Date?
    /// The name of the app in front, for a press's line.
    @ObservationIgnored var app: () -> String = { "?" }

    init(today: DayFile<TodayPresses> = DayFile("presses-today"), counts: PressCountStore = .standard) {
        todayFile = today
        countsFile = counts
    }

    func load() {
        do { counts = try countsFile.load() } catch {
            log.error("presses: \(self.countsFile.url.path, privacy: .public) not read, not counting: \(String(describing: error), privacy: .public)")
        }
        do { today = try todayFile.load(or: TodayPresses()) } catch {
            log.error("presses: \(self.todayFile.url.path, privacy: .public) not read: \(String(describing: error), privacy: .public)")
        }
    }

    /// A bind ran: one line, and one more press of `id` unless the key repeats. `unseen`, a press while a password field
    /// had the keyboard (HyperTap.isUnseen), leaves no line, count or name behind: it may be part of the password if
    /// macOS lost Hyper's release.
    func ran(_ key: Key, id: String, label: String, autorepeat: Bool, unseen: Bool) {
        guard !unseen else { return }
        note(key, action: label)
        if !autorepeat { count(id) }
    }

    /// One more press of `id`; the counts are written 2 s after the last one, and at quit.
    func count(_ id: String) {
        today.count(id, at: .now)
        counts?.count(id)
        saving?.cancel()
        let save = DispatchWorkItem { [weak self] in self?.save() }
        saving = save
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: save)
    }

    /// A key with no bind, pressed with Hyper. It does nothing, so it logs only at debug level.
    func unbound(_ key: Key, unseen: Bool) {
        if !unseen { note(key, action: nil) }
    }

    private func note(_ key: Key, action: String?) {
        let press = Press(time: .now, key: key, action: action, app: app())
        recent.insert(press, at: 0)
        if recent.count > 50 { recent.removeLast() }
        if action == nil { log.debug("\(LinkToken.redact(press.line), privacy: .public)") } else { log.notice("\(LinkToken.redact(press.line), privacy: .public)") }
    }

    /// At quit: the counts go now if a write waits (Engine.quit then waits for them, LateSave.finish).
    func saveIfWaiting() {
        guard let saving else { return }
        saving.cancel()
        save()
    }

    private func save() {
        saving = nil
        LateSave.run { [today, counts, todayFile, countsFile] in
            do { try todayFile.save(today) } catch { log.error("presses: today not written: \(String(describing: error), privacy: .public)") }
            guard let counts else { return }
            do { try countsFile.save(counts) } catch { log.error("presses: not written: \(String(describing: error), privacy: .public)") }
        }
    }

    /// The settings process's: today's presses and the counts as the main app last wrote them, each read only once its file
    /// moved, as it asks every few seconds.
    func readTodayAgain() {
        let counted = Self.written(countsFile.url)
        if counted != countsWritten {
            countsWritten = counted
            if let read = try? countsFile.load(), read != counts { counts = read; countsRead += 1 }
        }
        let written = Self.written(todayFile.url)
        guard written != todayWritten else { return }
        todayWritten = written
        if let read = try? todayFile.load(or: TodayPresses()), read != today { today = read }
    }

    private static func written(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    #if DEBUG
    /// The renders' sample presses, newest first.
    func seed(_ list: [(Key, String)]) { recent = list.map { Press(time: .now, key: $0.0, action: $0.1, app: "Finder") } }
    /// The renders' day of presses, in place of the one saved on this Mac.
    func seed(today presses: TodayPresses) { today = presses }
    /// The renders' counts of all time.
    func seed(counts all: [String: Int]) { counts = PressCounts(counts: all); countsRead += 1 }
    #endif
}
