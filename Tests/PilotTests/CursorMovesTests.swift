import CoreGraphics
import Testing
@testable import Pilot

/// The pointer's moves wait for a frame off the main thread (W14): it is woken once, not once a move, and none is lost.
@Suite("Cursor moves")
struct CursorMovesTests {
    private func move(_ x: CGFloat) -> CursorMoves.Move { .init(place: CGPoint(x: x, y: 0), pid: 0, time: x) }

    @Test("A run of moves wakes the main thread once; after it rests, the next move wakes it again")
    func toldOnce() {
        let moves = CursorMoves()
        #expect((0..<100).filter { moves.add(move(CGFloat($0))) }.count == 1)
        #expect(!moves.rest())      // moves wait: the display link runs on
        #expect(moves.take().map(\.place.x) == (0..<100).map(CGFloat.init))
        #expect(!moves.add(move(100)))      // still looking, frame by frame
        #expect(moves.take().count == 1 && moves.rest())
        #expect(moves.add(move(101)))
    }

    @Test("With the Ring on, each move taken is followed by a wake for the next")
    func ringTellsEach() {
        let moves = CursorMoves()
        moves.tellEach(true)
        for x in 0..<5 { #expect(moves.add(move(CGFloat(x)))); #expect(moves.take().count == 1) }
        moves.tellEach(false)
        _ = moves.add(move(5)); _ = moves.take()
        #expect(!moves.add(move(6)))
    }

    @Test("A press handled late takes its turn among the moves: the pointer stays where the last move left it")
    func latePress() {
        var state = CursorEffectState()
        (state.trail, state.ring, state.ripple) = (.comet, true, true)
        state.take([1, 2, 3, 4].map(move), press: .init(point: CGPoint(x: 2.5, y: 0), right: false, time: 2.5), at: 9) { $0.place }
        #expect(state.samples.map(\.point.x) == [1, 2, 2.5, 3, 4] && state.pointer.x == 4)
        #expect(state.ripples.map(\.point.x) == [2.5] && state.ripples.map(\.time) == [9] && state.squeeze == 9)
    }

    @Test("A press handled after the moves that followed it leaves the pointer and the trail alone: only its ripple shows")
    func pressAfterItsMoves() {
        var state = CursorEffectState()
        (state.trail, state.ring, state.ripple) = (.comet, true, true)
        state.take([1, 2, 3, 4].map(move), at: 8) { $0.place }
        state.take([], press: .init(point: CGPoint(x: 2.5, y: 0), right: false, time: 2.5), at: 9) { $0.place }
        #expect(state.samples.map(\.point.x) == [1, 2, 3, 4] && state.pointer.x == 4 && state.lastMove == 4)
        #expect(state.ripples.map(\.point.x) == [2.5] && state.squeeze == 9)
    }
}
