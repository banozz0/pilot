import CoreGraphics
import Observation
import PilotCore

/// The workspace overview's window pictures (spec workspace-overview T5; ADR 0012): stills taken when it opens, never at
/// rest. The open is a capture press, so Screen Recording is read then, never asked: without it the tiles draw the app's
/// icon and the window's title. The focused workspace's windows come first, each at the pixels its spread tile takes;
/// then every other desk's, at the pixels a desk draws them. Another workspace shown in it has its windows taken again at
/// the spread's pixels and the one left at a desk's, so no more is held than on the open. At most `parallel` captures
/// run at once. Close lets every picture go. Its own holders over the shelf's capture protocol, never
/// ShelfPictures.shared, whose follow drops any window the shelf does not picture and sizes to the shelf's cards.
@Observable @MainActor
final class OverviewPictures {
    @ObservationIgnored private var pictures: [Int: ShelfPicture] = [:]
    @ObservationIgnored private let capture: any ShelfCapturing
    @ObservationIgnored private var job: Task<Void, Never>?
    /// The width each held picture was asked at.
    @ObservationIgnored private var widths: [Int: Int] = [:]
    /// The grant as the open read it, off once macOS refuses: the overview reads it at no other time.
    @ObservationIgnored private var granted = false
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
        (lastStills, lastStillsMs) = (0, nil)
        // Without Screen Recording the tiles draw icons.
        granted = !(first.isEmpty && rest.isEmpty) && capture.allowed()
        guard granted else { return done(0) }
        let t0 = ContinuousClock.now
        run([first, rest]) { [weak self] count in
            self?.lastStills = count
            self?.lastStillsMs = Int((ContinuousClock.now - t0) / .milliseconds(1))
            done(count)
        }
    }

    /// Another workspace shows: `first` and `rest` as `take` has them now, each picture not held at its width taken, once
    /// `delay` has passed with no other asked for.
    func retake(first: [Int: Int], rest: [Int: Int], after delay: Duration = .zero, done: @escaping @MainActor (Int) -> Void = { _ in }) {
        guard granted else { return done(0) }
        run([first, rest].map { $0.filter { widths[$0.key] != $0.value } }, after: delay, done: done)
    }

    /// Takes each round in turn, once the calls of the job it replaces have ended, so `parallel` holds.
    private func run(_ rounds: [[Int: Int]], after delay: Duration = .zero, done: @escaping @MainActor (Int) -> Void) {
        let before = job
        before?.cancel()
        job = Task { [weak self, capture] in
            await before?.value
            if delay > .zero { try? await Task.sleep(for: delay) }
            var count = 0, refused = false
            for round in rounds where !round.isEmpty && !refused && !Task.isCancelled {
                // Up to `parallel` calls at once, each a share of the round's windows; each still shows as its call ends.
                await withTaskGroup(of: (images: [Int: ShelfStill], refused: Bool).self) { group in
                    for batch in Self.batches(round, into: Self.parallel) {
                        group.addTask { await capture.stills(batch.ids, width: batch.width) }
                    }
                    for await got in group {
                        // macOS refused although the grant reads as given: a fresh grant applies once Pilot reopens.
                        if got.refused { refused = true }
                        guard let self, !Task.isCancelled else { continue }
                        for (id, still) in got.images {
                            let held = self.holder(id)
                            held.image = still.image
                            held.corner = still.corner
                            self.widths[id] = round[id]
                            count += 1
                        }
                    }
                }
            }
            guard let self, !Task.isCancelled else { return }
            if refused { granted = false }
            done(count)
        }
    }

    /// `wanted` (window id: pixels wide) in at most `count` calls: ordered by width and cut evenly, each call at its
    /// widest window's width.
    nonisolated static func batches(_ wanted: [Int: Int], into count: Int) -> [(ids: [Int], width: Int)] {
        let ids = wanted.keys.sorted { (wanted[$0]!, $0) < (wanted[$1]!, $1) }
        let per = max(1, Int((Double(ids.count) / Double(max(count, 1))).rounded(.up)))
        return stride(from: 0, to: ids.count, by: per).map { start in
            let slice = Array(ids[start..<min(start + per, ids.count)])
            return (slice, wanted[slice.last!]!)
        }
    }

    /// The overview closed: no capture goes on and every picture goes.
    func release() {
        job?.cancel()
        job = nil
        pictures.values.forEach { $0.image = nil }
        pictures = [:]
        widths = [:]
        granted = false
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
