// Pilot (live bug 2026-11-16): a window whose app will not let it shrink to its tile ran under its neighbour (Vesktop,
// 940 x 500 at the least, in a 430-point column of Centred main on a 1920-point screen). AX names no minimum size, so the
// tiler learns it from its own writes: the size an app takes back when asked for less. layoutTiles then gives that
// window its least size and the tiles beside it give way (TileFit), without touching the tree's weights, so the preset's
// shares come back once it goes.
import AppKit
import Synchronization

/// The windows `WindowMinimums` holds a size or a pending one for, readable from the AX threads: their every write is
/// news, a write of any other one only when the app took more than it was asked.
private let watched = Mutex<Set<UInt32>>([])

/// The least size each window's app lets it be, as the tiler's frame writes found it, on the main actor where layout
/// reads it. An app's AX thread reports each tiled write's outcome (`report`); a larger size counts only once a second
/// write finds the same, so an app that resizes late is not taken for one that refuses.
@MainActor
enum WindowMinimums {
    private static var known: [UInt32: CGSize] = [:]
    /// A size taken back once, waiting for the next write to bear it out.
    private static var seen: [UInt32: CGSize] = [:]
    /// The size each window was last asked for to check its least (`wantsCheck`), so a least is checked once per tile.
    private static var checked: [UInt32: CGSize] = [:]

    static func least(_ windowId: UInt32) -> CGSize? { known[windowId] }

    /// No window is known to refuse a size: layout keeps its weights as they are.
    static var isEmpty: Bool { known.isEmpty }

    static func forget(_ windowId: UInt32) {
        known[windowId] = nil
        seen[windowId] = nil
        checked[windowId] = nil
        watched.withLock { _ = $0.remove(windowId) }
    }

    /// Pilot (tile-gap, Sven 2026-12-02): a least is learned once and layout never asks below it again, so one that
    /// stopped being true (ego lite's 600 points, when Sven could drag it shorter) held its tile over its neighbour for
    /// the window's life. Whether `windowId`, given more than `size` by its least, is to be asked for `size` in place
    /// (MacApp.checkLeast), marked as asked: once per size, so a least that holds is not asked again until its tile changes.
    static func claimCheck(_ windowId: UInt32, at size: CGSize) -> Bool {
        if let last = checked[windowId], abs(last.width - size.width) <= 1, abs(last.height - size.height) <= 1 { return false }
        checked[windowId] = size
        return true
    }

    /// From an app's AX thread: a least's check asked for `asked` and the window took `took`; nil, the window glided or
    /// did not answer, so the next layout asks again.
    nonisolated static func reportCheck(_ windowId: UInt32, asked: CGSize, took: CGSize?) {
        relayoutIf {
            guard let took else {
                checked[windowId] = nil
                return false
            }
            return checkHeard(windowId, asked: asked, took: took)
        }
    }

    /// Runs `body` on the main actor and layout again when it says so.
    private nonisolated static func relayoutIf(_ body: @escaping @MainActor @Sendable () -> Bool) {
        Task.startUnstructured { @MainActor in
            if body() { scheduleCancellableCompleteRefreshSession(.pilotCall("window minimum")) }
        }
    }

    /// A least's check heard: whether layout should run again, the least being less than it was.
    @discardableResult
    static func checkHeard(_ windowId: UInt32, asked: CGSize, took: CGSize) -> Bool {
        if learn(windowId, asked: asked, took: took) { return true }
        tilerLog.notice("least of window \(windowId, privacy: .public) holds: asked \(asked.debugDescription, privacy: .public), took \(took.debugDescription, privacy: .public)")
        return false
    }

    /// From an app's AX thread: window `windowId` was asked for `asked` and took `took`. Most writes take what they ask
    /// and are no news, so only a refusal or a watched window's write goes to the main actor.
    nonisolated static func report(_ windowId: UInt32, asked: CGSize, took: CGSize) {
        guard took.width > asked.width + 1 || took.height > asked.height + 1 || watched.withLock({ $0.contains(windowId) }) else { return }
        relayoutIf { learn(windowId, asked: asked, took: took) }
    }

    /// Updates what is known of `windowId` from one write, each side apart; whether layout should run again: a larger
    /// size seen the first time (to bear it out) or borne out (to make room for it), or a least seen to be less.
    @discardableResult
    static func learn(_ windowId: UInt32, asked: CGSize, took: CGSize) -> Bool {
        let before = known[windowId]
        var least = before ?? .zero, pending = seen[windowId] ?? .zero, again = false
        func side(_ asked: CGFloat, _ took: CGFloat, _ least: inout CGFloat, _ pending: inout CGFloat) {
            if least > 0, took < least - 1 {
                // It is smaller than its least, so its least is no more than that: no app shows a size below its own
                // (tile-gap). Its tile shrinks back to what it takes.
                least = took
                pending = 0
                again = true
                return
            }
            guard took > asked + 1 else {
                // It took what it was asked, or less: its least is no more than that.
                least = min(least, took)
                pending = 0
                return
            }
            guard took > least + 1 else { return } // known already
            if abs(pending - took) <= 1 {
                least = took
                pending = 0
            } else {
                pending = took
            }
            again = true
        }
        side(asked.width, took.width, &least.width, &pending.width)
        side(asked.height, took.height, &least.height, &pending.height)
        known[windowId] = least == .zero ? nil : least
        seen[windowId] = pending == .zero ? nil : pending
        if known[windowId] != before {
            tilerLog.notice("least of window \(windowId, privacy: .public): \((known[windowId] ?? .zero).debugDescription, privacy: .public) (was \((before ?? .zero).debugDescription, privacy: .public)), asked \(asked.debugDescription, privacy: .public), took \(took.debugDescription, privacy: .public)")
        }
        let watching = known[windowId] != nil || seen[windowId] != nil
        watched.withLock { if watching { $0.insert(windowId) } else { $0.remove(windowId) } }
        return again
    }
}

extension CGSize {
    /// At least `other` on each side, within a point: a least's check refused (MacApp.checkLeast).
    func covers(_ other: CGSize) -> Bool { width >= other.width - 1 && height >= other.height - 1 }
}
