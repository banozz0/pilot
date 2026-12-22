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
}
