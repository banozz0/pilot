import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import Pilot

/// The workspace overview's stills (spec workspace-overview T5): taken once on open, the focused workspace's first, at
/// most four calls a round, none without Screen Recording, and every one let go at close. A recording stand-in captures.
@MainActor
@Suite("Overview pictures")
struct OverviewPicturesTests {
    final class Recorder: ShelfCapturing, Sendable {
        let granted: Bool
        let refuses: Bool
        let calls = Mutex<[(ids: [Int], width: Int)]>([])
        init(granted: Bool = true, refuses: Bool = false) { self.granted = granted; self.refuses = refuses }

        func allowed() -> Bool { granted }
        func stills(_ ids: [Int], width: Int) async -> (images: [Int: ShelfStill], refused: Bool) {
            calls.withLock { $0.append((ids, width)) }
            if refuses { return ([:], true) }
            let image = CGContext(data: nil, width: width, height: width / 2, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!.makeImage()!
            return (Dictionary(uniqueKeysWithValues: ids.map { ($0, ShelfStill(image: image, corner: 0)) }), false)
        }
        @MainActor func live(_ id: Int, width: Int, frame: @escaping @MainActor (CGImage) -> Void,
                             ended: @escaping @MainActor () -> Void) async -> ShelfLiveStart { .failed }
    }

    /// Runs `take` and waits for its end.
    func take(_ pictures: OverviewPictures, first: [Int: Int], rest: [Int: Int]) async -> Int {
        await withCheckedContinuation { done in pictures.take(first: first, rest: rest) { done.resume(returning: $0) } }
    }

    @Test("the focused workspace's windows come first at their own widths, the desks' after, four calls a round at most; close lets go")
    func order() async {
        let capture = Recorder(), pictures = OverviewPictures(capture: capture)
        let first = Dictionary(uniqueKeysWithValues: (1...6).map { ($0, 1200) })
        let rest = Dictionary(uniqueKeysWithValues: (11...20).map { ($0, 64) })
        #expect(await take(pictures, first: first, rest: rest) == 16)
        let calls = capture.calls.withLock { $0 }
        let firstRound = calls.prefix { $0.width == 1200 }
        #expect(Set(firstRound.flatMap(\.ids)) == Set(1...6) && firstRound.count <= OverviewPictures.parallel)
        #expect(Set(calls.dropFirst(firstRound.count).flatMap(\.ids)) == Set(11...20))
        #expect(calls.dropFirst(firstRound.count).allSatisfy { $0.width == 64 } && calls.count - firstRound.count <= OverviewPictures.parallel)
        #expect(pictures.held == 16 && pictures.image(of: 3)?.width == 1200 && pictures.heldKB > 0)
        pictures.release()
        #expect(pictures.held == 0 && pictures.heldKB == 0 && pictures.image(of: 3) == nil)
    }

    @Test("another workspace shown is taken again at full size and the one left at a desk's; held ones are not, nor without the open's grant")
    func shown() async {
        let capture = Recorder(), pictures = OverviewPictures(capture: capture)
        _ = await take(pictures, first: [1: 1200, 2: 900], rest: [11: 64, 12: 64])
        capture.calls.withLock { $0 = [] }
        let count = await withCheckedContinuation { done in
            pictures.retake(first: [11: 1200], rest: [1: 64, 2: 64, 12: 64]) { done.resume(returning: $0) }
        }
        let calls = capture.calls.withLock { $0 }
        #expect(count == 3 && calls.first?.ids == [11] && Set(calls.flatMap(\.ids)) == [1, 2, 11])
        #expect(pictures.image(of: 11)?.width == 1200 && pictures.image(of: 1)?.width == 64 && pictures.lastStills == 4)
        pictures.release()
        #expect(await withCheckedContinuation { done in pictures.retake(first: [1: 9], rest: [:]) { done.resume(returning: $0) } } == 0)
    }

    @Test("without Screen Recording nothing is captured and the tiles draw icons; a refusal stops before the desks")
    func refusals() async {
        let denied = Recorder(granted: false), icons = OverviewPictures(capture: denied)
        #expect(await take(icons, first: [1: 100], rest: [2: 10]) == 0)
        #expect(denied.calls.withLock { $0.isEmpty } && icons.held == 0)
        let refusing = Recorder(refuses: true), stopped = OverviewPictures(capture: refusing)
        #expect(await take(stopped, first: [1: 100], rest: [2: 10]) == 0)
        #expect(stopped.held == 0 && refusing.calls.withLock { $0.map(\.width) } == [100])
    }
}

/// The strip of desks and the filter after it fit the screen (review 2026-12-21: nine desks at 1920 put the field 80 pt off).
@MainActor
@Suite("Overview layout")
struct OverviewLayoutTests {
    @Test("nine desks keep the filter field on a 1080 to 3440 pt wide screen; few desks stay centred")
    func fieldOnScreen() {
        for width in [1080.0, 1280, 1440, 1920, 3440] {
            let size = CGSize(width: width, height: width * 0.5625)
            let frames = OverviewController.deskFrames(9, room: size, in: size)
            let fieldEnd = frames.last!.maxX + OverviewController.deskGap + OverviewController.fieldWidth
            #expect(fieldEnd <= width && frames.first!.minX >= 0, "at \(width)")
            // Each label row fits the step between desks, so neighbours' names never overlap.
            #expect(OverviewController.labelRoom(frames[0]) < frames[1].midX - frames[0].midX, "at \(width)")
        }
        let wide = CGSize(width: 3440, height: 1440), two = OverviewController.deskFrames(2, room: wide, in: wide)
        #expect(abs((two.first!.minX + two.last!.maxX) / 2 - 1720) < 0.5)
    }
}
