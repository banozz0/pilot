/// One `sorted` for every list in the modules that import PilotCore. Swift writes its whole sort out again for each kind of
/// element and each comparison (676 KB of the main program on 2026-12-24); these two stand in front of Swift's own, by name,
/// and sort the positions instead, so that code is there once. The comparisons are the same ones in the same order, so ties
/// stay put too. The signatures are Swift's to the word: one that differs leaves both in play and slows the type checker down.
///
/// `sort`, in place, stays Swift's: a short list sorts there without taking memory, which a scrolling capture counts on
/// (ScrollStitch sorts tens of thousands of them a frame). Rows sort about five times faster this way in a release, plain
/// numbers about half as fast: `numbers.Swift::sorted()` asks for Swift's own, as a bar's 38,000 cells do (BarTone).
public enum SharedSort {
    @inline(never) public static func order(_ count: Int, by before: (Int, Int) throws -> Bool) rethrows -> [Int] {
        var order = Array(0..<count)
        try order.sort(by: before)
        return order
    }
}

extension Sequence {
    @inlinable public func sorted(by areInIncreasingOrder: (Element, Element) throws -> Bool) rethrows -> [Element] {
        let all = Array(self)
        guard all.count > 1 else { return all }
        return try SharedSort.order(all.count) { try areInIncreasingOrder(all[$0], all[$1]) }.map { all[$0] }
    }
}

extension Sequence where Element: Comparable {
    @inlinable public func sorted() -> [Element] { sorted(by: <) }
}
