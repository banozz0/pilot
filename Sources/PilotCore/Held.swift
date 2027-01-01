/// A large value kept behind one reference. A struct with many parts is copied and let go part by part, in code Swift writes
/// again for every type that holds it; behind this it is one part everywhere, and a copy is one count. It stays a value: a
/// change makes a new one and no other holder sees it. For values made once and held in many places, never one a hot loop changes.
@propertyWrapper
public struct Held<Value> {
    private final class Box {
        let value: Value
        init(_ value: Value) { self.value = value }
    }
    private var box: Box

    public init(wrappedValue: Value) { box = Box(wrappedValue) }
    public var wrappedValue: Value {
        get { box.value }
        set { box = Box(newValue) }
    }
}

extension Held: Equatable where Value: Equatable {
    public static func == (a: Held, b: Held) -> Bool { a.box === b.box || a.box.value == b.box.value }
}

/// Checked by hand: the box never changes once made.
extension Held: @unchecked Sendable where Value: Sendable {}
