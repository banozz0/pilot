import CoreGraphics
import Observation
import PilotCore

/// The workspace overview's window pictures (spec workspace-overview T5; ADR 0012): stills taken when it opens, never at
/// rest. The open is a capture press, so Screen Recording is read then, never asked: without it the tiles draw the app's
/// icon and the window's title. The focused workspace's windows come first, each at the pixels its spread tile takes;
/// then every other desk's, at the pixels a desk draws them. At most `parallel` captures run at once. Close lets every
/// picture go. Its own holders over the shelf's capture protocol, never ShelfPictures.shared, whose follow drops any
/// window the shelf does not picture and sizes to the shelf's cards.
@Observable @MainActor
final class OverviewPictures {
    /// Pictures are wanted and Screen Recording is not granted: the tiles draw icons.
    private(set) var lacksPermission = false
    /// macOS refused a capture although the grant reads as given: a fresh grant applies once Pilot reopens.
    private(set) var needsReopen = false
    @ObservationIgnored private var pictures: [Int: ShelfPicture] = [:]
    @ObservationIgnored private let capture: any ShelfCapturing
    @ObservationIgnored private var job: Task<Void, Never>?
    /// The last open's measure (`pilot overview`'s lastOpen): how many stills came and how long the last took.
    @ObservationIgnored private(set) var lastStills = 0
    @ObservationIgnored private(set) var lastStillsMs: Int?

    static let parallel = 4

    init(capture: any ShelfCapturing = SCShelfCapture()) { self.capture = capture }

    /// Window `id`'s picture, nil while it has none; a view reading it redraws when that window's picture comes.
    func image(of id: Int) -> CGImage? { holder(id).image }

    /// Window `id`'s corner radius as a share of its width (ShelfStill.corner), 0 while it has no picture.
    func corner(of id: Int) -> CGFloat { holder(id).corner }

    private func holder(_ id: Int) -> ShelfPicture {
        if let held = pictures[id] { return held }
        let held = ShelfPicture()
        pictures[id] = held
        return held
    }

    /// The overview opened: `first` (the focused workspace's windows by pixels wide) are taken, then `rest`. `done` once
    /// the last arrived, with how many came.
    func take(first: [Int: Int], rest: [Int: Int], done: @escaping @MainActor (Int) -> Void = { _ in }) {
        job?.cancel()
        let ids = Array(first.keys) + Array(rest.keys)
        guard !ids.isEmpty else { return done(0) }
        guard capture.allowed() else {
            lacksPermission = true
            return done(0)
        }
        lacksPermission = false
        let t0 = ContinuousClock.now
        job = Task { [weak self, capture] in
            var count = 0
            for round in [first, rest] where !round.isEmpty {
                // Up to `parallel` calls at once, each a share of the round's windows grouped by width.
                let batches = Self.batches(round, into: Self.parallel)
                let results = await withTaskGroup(of: (images: [Int: ShelfStill], refused: Bool).self) { group in
                    for batch in batches { group.addTask { await capture.stills(batch.ids, width: batch.width) } }
                    var all: [(images: [Int: ShelfStill], refused: Bool)] = []
                    for await got in group { all.append(got) }
                    return all
                }
                guard let self, !Task.isCancelled else { return }
                for got in results {
                    if got.refused { needsReopen = true }
                    for (id, still) in got.images {
                        let held = holder(id)
                        held.image = still.image
                        held.corner = still.corner
                        count += 1
                    }
                }
                if needsReopen { break }
            }
            guard let self, !Task.isCancelled else { return }
            lastStills = count
            lastStillsMs = Int((ContinuousClock.now - t0) / .milliseconds(1))
            done(count)
        }
    }

    /// `wanted` (window id: pixels wide) in at most `count` calls: grouped by width, then each group split evenly.
    nonisolated static func batches(_ wanted: [Int: Int], into count: Int) -> [(ids: [Int], width: Int)] {
        let byWidth = Dictionary(grouping: wanted.keys.sorted(), by: { wanted[$0] ?? 1 })
        let per = max(1, Int((Double(wanted.count) / Double(max(count, 1))).rounded(.up)))
        return byWidth.keys.sorted().flatMap { width in
            stride(from: 0, to: byWidth[width]!.count, by: per).map { start in
                (Array(byWidth[width]![start..<min(start + per, byWidth[width]!.count)]), width)
            }
        }
    }

    /// The overview closed: no capture goes on and every picture goes.
    func release() {
        job?.cancel()
        job = nil
        pictures.values.forEach { $0.image = nil }
        pictures = [:]
    }

    #if DEBUG
    /// The renders' stills, as if taken.
    func seed(_ stills: [Int: ShelfStill]) {
        for (id, still) in stills {
            holder(id).image = still.image
            holder(id).corner = still.corner
        }
    }
    #endif

    /// What the pictures hold now, in KB (pixels × 4).
    var heldKB: Int { pictures.values.compactMap(\.image).reduce(0) { $0 + $1.width * $1.height * 4 } / 1024 }
    var held: Int { pictures.values.count { $0.image != nil } }
}
