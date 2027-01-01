import AppKit
import os

/// The clipboard module's log, beside the app's own clipboard category.
let clipLog = Logger(subsystem: "dev.banozz.pilot", category: "clipboard")

/// Polls the pasteboard's change count every 0.5 s and stores each new copy that capture keeps.
/// The contents are read only after the count changes, and never when the user has set Pilot's pasteboard
/// access to Always Deny, so macOS's pasteboard-privacy prompt fires for real copies only.
@MainActor
public final class ClipboardWatcher {
    private let pasteboard: NSPasteboard
    private let store: ClipboardStore
    /// Settings › Clipboard replaces it when the never-record list or Save images changes.
    public var capture: ClipboardCapture
    /// After each copy stored: the app has ClipboardOCR read any new image (card agent-bo-95423070).
    public var onStore: (() -> Void)?
    /// After a copied secret left the history, its timer run out (P65) or its app marking it late: an open panel lists the rest.
    public var onExpire: (() -> Void)?
    /// After a prune that failed, no other try before this: a broken database is not retried and logged twice a second.
    private var expiryRetry: Date?
    /// How long that wait is.
    static let expiryBackoff: TimeInterval = 60
    private let sourceApp: @MainActor () -> String?
    private var timer: Timer?
    /// The pasteboard poll is scheduled (the starts report, off-until-onboarding T4).
    public var isPolling: Bool { timer != nil }
    private var changeCount = 0
    /// The copy stored last, while it is still on the pasteboard: when, and when its marks were read again last.
    private var kept: (id: Int64, at: Date, looked: Date)?
    /// How soon after a copy the same text copied again, now marked concealed, is its app marking it late.
    static let copiedAgain: TimeInterval = 5
    private var paused = false
    /// How often the change count is read: a copy lands within this and its tolerance, while the main run loop is free.
    static let interval: TimeInterval = 0.5
    /// How late a poll may come, so macOS fires it with other wake-ups rather than waking the Mac twice a second on its own.
    static let tolerance: TimeInterval = 0.2

    public init(pasteboard: NSPasteboard = .general, store: ClipboardStore, capture: ClipboardCapture = ClipboardCapture(),
                sourceApp: @escaping @MainActor () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }) {
        self.pasteboard = pasteboard
        self.store = store
        self.capture = capture
        self.sourceApp = sourceApp
    }

    /// Starts from what is on the pasteboard now, without recording it.
    public func start() {
        stop()
        kept = nil
        changeCount = pasteboard.changeCount
        schedule()
    }

    /// A secret whose time has come is deleted, with every other one due. The store keeps the soonest deadline in memory
    /// (every write that times a row lowers it), so a poll reads SQLite only once it passes.
    private func expire(now: Date = Date()) {
        guard let due = store.soonestExpiry, due <= now, expiryRetry.map({ $0 <= now }) ?? true else { return }
        do {
            try store.prune(now: now)
            expiryRetry = nil
            clipLog.info("clipboard secret expired")
            onExpire?()
        } catch {
            expiryRetry = now.addingTimeInterval(Self.expiryBackoff)
            clipLog.error("clipboard expiry failed, next try in \(Int(Self.expiryBackoff))s: \(String(describing: error), privacy: .public)")
        }
    }

    public func stop() {
        // No poll follows to finish a wipe; the start's own stop, with no timer yet, leaves it to the first poll.
        if timer != nil || paused { store.wipeLog() }
        timer?.invalidate()
        timer = nil
        paused = false
    }

    /// The screen locked or its displays slept (card agent-bo-95422839): no polling until `resume`.
    public func pause() {
        guard let timer else { return }
        timer.invalidate()
        self.timer = nil
        paused = true
    }

    /// Looks at once, so a copy made while locked is kept, then polls again. A watcher stopped meanwhile stays stopped.
    public func resume() {
        guard paused else { return }
        paused = false
        poll()
        schedule()
    }

    private func schedule() {
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = Self.tolerance
        // Common modes: a default-mode timer stops while a menu is open (Pilot's dropdown, any app's menu-bar
        // menu) or a modal panel runs, and copies made meanwhile merge into the last one.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func poll(now: Date = Date()) {
        store.wipeLog(now: now)
        expire(now: now)
        let change = pasteboard.changeCount
        guard change != changeCount else { return lookAgain(now) }
        changeCount = change
        dropIfCopiedAgainConcealed(now)
        kept = nil
        // The app it was made in, should he have left it since.
        let app = PasteBack.look(at: pasteboard, from: sourceApp(), neverRecorded: capture.ignoredApps)
        guard pasteboard.accessBehavior != .alwaysDeny, let item = capture.capture(pasteboard, sourceApp: app) else { return }
        do {
            let id = try store.add(item)
            kept = (id, now, now)
            clipLog.info("clipboard stored \(item.kind.rawValue, privacy: .public) id=\(id, privacy: .public)")
            onStore?()
        } catch {
            clipLog.error("clipboard store failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// An app may mark its copy secret a moment after making it, and a mark added that way leaves the change count as it
    /// was. So the stored copy's type names, never its contents, are read again on the polls that run anyway: on the next
    /// one, then each time the copy is half as old again as at the last look (about 0.5, 1, 1.5, 2.5 and 4 s, some twenty in an hour).
    private func lookAgain(_ now: Date) {
        guard let kept, now.timeIntervalSince(kept.at) >= kept.looked.timeIntervalSince(kept.at) * 1.5 else { return }
        self.kept?.looked = now
        if !Set(pasteboard.types ?? []).isDisjoint(with: capture.skipped) { drop(kept.id) }
    }

    /// The other way to mark late: the same text copied again with the mark, a change of its own. Only its app's concealed
    /// mark counts, since Pilot's own pastes are marked transient. This reads the text, so not where macOS would ask him first.
    private func dropIfCopiedAgainConcealed(_ now: Date) {
        guard let kept, now.timeIntervalSince(kept.at) < Self.copiedAgain,
              pasteboard.types?.contains(ClipboardCapture.concealed) == true,
              pasteboard.accessBehavior != .ask, pasteboard.accessBehavior != .alwaysDeny,
              let text = pasteboard.string(forType: .string), (try? store.clips([kept.id]))?.first?.text == text else { return }
        drop(kept.id)
    }

    private func drop(_ id: Int64) {
        kept = nil
        do {
            guard try store.erase(id) else { return }
            clipLog.info("clipboard copy marked secret late, dropped id=\(id, privacy: .public)")
            onExpire?()
        } catch {
            clipLog.error("clipboard late secret not dropped: \(String(describing: error), privacy: .public)")
        }
    }
}
