import Observation
import PilotCore
import SwiftUI
import Synchronization

/// What each island tells the others of its own row. Each island's window draws its own side alone (W14, 2026-12-22: three
/// islands on two screens drew the whole bar six times over, 48 MB and five sixths of what every app switch and reading
/// cost), but what goes for room is one plan over all three sides, so each needs the others' widths.
@Observable @MainActor
final class BarShares {
    static let shared = BarShares()

    /// One side's items' widths in order, the least each takes, and the overflow item's (the right side's).
    struct Share: Equatable, Sendable {
        var widths: [CGFloat] = [], least: [CGFloat] = [], more: CGFloat = 0
    }
    struct Key: Hashable, Sendable { let screen: String, side: TopBarSide }

    /// One side's share, observed alone: a width that changes wakes the islands beside it, not every bar's.
    @Observable @MainActor final class Side { fileprivate(set) var share: Share? }
    @ObservationIgnored private var sides: [Key: Side] = [:]
    /// The last told, compared where the row is laid out: an unchanged row tells nothing.
    @ObservationIgnored private nonisolated let told = Mutex<[Key: Share]>([:])

    /// A row measured its own side. The others hear of it after its layout pass, which may not change what a view draws.
    nonisolated func tell(_ share: Share, of key: Key) {
        guard told.withLock({ last in
            defer { last[key] = share }
            return last[key] != share
        }) else { return }
        later { self.side(key).share = share }
    }

    /// Made as it is first read too, so a row hears of a side that has not told yet.
    private func side(_ key: Key) -> Side {
        if let side = sides[key] { return side }
        let side = Side()
        sides[key] = side
        return side
    }

    /// The other sides' shares on `key`'s screen.
    func others(than key: Key) -> [TopBarSide: Share] {
        Dictionary(uniqueKeysWithValues: TopBarSide.allCases.filter { $0 != key.side }.compactMap { other in
            side(Key(screen: key.screen, side: other)).share.map { (other, $0) }
        })
    }
}

/// An island's window's part of the bar: the one side it draws, and where it reads the rest.
struct BarOwnSide {
    let side: TopBarSide
    let screen: String
    let shares: BarShares
    let frames: BarFrames
    let drag: BarDrag

    var key: BarShares.Key { .init(screen: screen, side: side) }
}

/// Hands TopBarRow the other islands' widths as they change, drawing nothing: only this and the row follow them, not
/// every item.
struct BarOthers: View {
    let own: BarOwnSide
    var body: some View {
        Color.clear.frame(width: 0, height: 0).layoutValue(key: TopBarRow.Others.self, value: own.shares.others(than: own.key))
    }
}

/// The piece dragged from another island, drawn over this one while it crosses it and until it has settled (spec
/// drag-reorder: it shows in whichever window it crosses). `inset` is the row's own left edge in BarFrames' space.
struct BarGuest<Slot: View>: View {
    let own: BarOwnSide
    let inset: CGFloat
    @ViewBuilder let slot: (TopBarSide, Int) -> Slot

    var body: some View {
        if let piece = own.drag.crossing, piece.screen == own.screen, piece.side != own.side,
           let rest = own.frames.frames[.init(screen: own.screen, side: piece.side, index: piece.slot)], rest.width > 0 {
            slot(piece.side, piece.slot).frame(width: rest.width, height: rest.height)
                .offset(x: rest.minX - inset + own.drag.offset(side: piece.side, index: piece.slot, on: own.screen), y: rest.minY)
                .allowsHitTesting(false)
        }
    }
}
