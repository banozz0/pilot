import Foundation

/// How Hyper comes while a password field has the keyboard (SecureHotKeys): as one Control key, whichever keys are Hyper,
/// as macOS tells the tap of modifiers alone there. The other Control stays itself.
public struct HyperAsControl: Hashable, Sendable {
    /// The Control Hyper comes as: right Control; left Control when that is itself a Hyper key, so right Control is the
    /// one left to the user.
    public let side: LayerKey
    /// The Hyper keys that work there, in their own order: each is sent as `side`, or is it already.
    public let keys: [LayerKey]

    /// Nil when none of `layerKeys` can work there: both Controls are Hyper, so no Control would be left to the user, or
    /// another tool's mapping (`foreign`) has them all. It never changes: a key it remaps, and one it makes of another
    /// key, as macOS maps a press once and that other key would go on typing under Hyper.
    public init?(layerKeys: [LayerKey], foreign: [KeyMappingEntry] = []) {
        let keys = layerKeys.filter { key in
            !RemapConflict.isForeign(key, in: foreign, own: [])
                && (key == .capsLock || !foreign.contains { $0.dst == key.hidUsage && $0.src != key.hidUsage })
        }
        guard !keys.isEmpty, !(keys.contains(.leftControl) && keys.contains(.rightControl)) else { return nil }
        side = keys.contains(.leftControl) ? .leftControl : .rightControl
        self.keys = keys
    }

    /// The keys Pilot's mapping sends as `side`: all but `side` itself, which needs no mapping.
    public var mapped: [LayerKey] { keys.filter { $0 != side } }
    public var entries: [KeyMappingEntry] { mapped.map { KeyMappingEntry(src: $0.hidUsage, dst: side.hidUsage) } }

    /// The Hyper key `side` is read as: macOS does not say which was pressed. Caps Lock, always first, only when alone, as
    /// Shift with it flips the real Caps Lock.
    public var key: LayerKey { keys.contains(side) ? side : keys[keys.count - 1] }

    /// `e`, as macOS sends it, is Hyper's Control going down or up.
    public func isIt(_ e: KeyEvent) -> Bool { e.kind == .flagsChanged && e.keyCode == side.keyCode }
    public func isDown(_ e: KeyEvent) -> Bool { e.flags & device != 0 }

    /// Hyper's Control is held in `flags`; the other Control alone is not it, where macOS names the side.
    public func isHeld(in flags: UInt64) -> Bool {
        flags & KeyEvent.ctrlMask != 0 && (flags & KeyEvent.ctrlDeviceMask == 0 || flags & device != 0)
    }

    /// The other Control is held alone in `flags`.
    public func isOtherHeld(in flags: UInt64) -> Bool { flags & (KeyEvent.ctrlMask | device) == KeyEvent.ctrlMask }

    /// `flags` less Hyper's Control; the other Control stays where macOS names the side.
    public func without(_ flags: UInt64) -> UInt64 {
        let rest = flags & ~device
        return rest & KeyEvent.ctrlDeviceMask == 0 ? rest & ~KeyEvent.ctrlMask : rest
    }

    /// The event that `side` going down or up is read as: `key`'s own, as the tap gets it anywhere else.
    public func asHyper(_ e: KeyEvent, flags: UInt64) -> KeyEvent {
        let down = isDown(e)
        var e = e
        e.keyCode = key.keyCode
        e.flags = flags
        if let mask = key.modifierMask, let bit = key.deviceFlag { e.flags = down ? flags | mask | bit : flags & ~bit } else { e.kind = down ? .keyDown : .keyUp }
        return e
    }

    private var device: UInt64 { side.deviceFlag ?? 0 }
}
