import Foundation

/// Right Control pressed and let go under Hyper with nothing else: a bind's key of its own (Sven, 2026-12-29, Talk and mark
/// up's), which no key event names, as a modifier only changes the flags. Hyper may go down or come up before or after it.
/// Pure, as DictationKeyWatch is, and as there the key is never taken: the app gets the plain Control it always got, and
/// Hyper+Ctrl with a key stays that sublayer.
public struct RightControlTap: Sendable {
    /// What a bind on it is stored as.
    public static let key = Key(keyCode: KeyCode.rightControl)
    /// Held this long it is a sublayer looked at (the hold-Hyper overlay pages by it), never a tap.
    public static let window = HoldOverlay.delay

    public enum Step: Sendable, Equatable {
        case none
        /// It is down under Hyper with nothing else: Hyper's release is no quick tap now.
        case began
        case tapped
    }

    private var downSince: TimeInterval?
    /// A key or another modifier came while it was down.
    private var used = false
    private var underHyper = false

    public init() {}

    /// Why `key` never runs: Right Control is Hyper itself.
    public static func warning(for key: Key, layerKeys: [LayerKey]) -> String? {
        key.isTapped && layerKeys.contains { $0.keyCode == key.keyCode } ? "Right Control is your Hyper key, so this never runs." : nil
    }

    public var isDown: Bool { downSince != nil }

    /// What `e` does to it. `layer` has had `e` already. `clickedWithin`: DictationKeyWatch.handle's.
    public mutating func handle(_ e: KeyEvent, layer: HyperLayer, clickedWithin: (TimeInterval) -> Bool) -> Step {
        guard e.keyCode == KeyCode.rightControl, e.kind == .flagsChanged else {
            guard downSince != nil else { return .none }
            guard layer.layerKey(keyCode: e.keyCode) != nil else { used = true; return .none }
            guard layer.isDown, !underHyper, !used else { return .none }
            underHyper = true
            return .began
        }
        guard layer.layerKey(keyCode: KeyCode.rightControl) == nil else { downSince = nil; return .none }
        if e.flags & KeyEvent.rightCtrlDeviceMask != 0 {
            let own = layer.layerKeys.reduce(KeyEvent.ctrlMask | KeyEvent.rightCtrlDeviceMask) { $0 | ($1.modifierMask ?? 0) | ($1.deviceFlag ?? 0) }
            downSince = e.time
            used = e.flags & KeyEvent.modifierMask & ~own != 0
            underHyper = layer.isDown
            return underHyper && !used ? .began : .none
        }
        guard let since = downSince else { return .none }
        downSince = nil
        let elapsed = e.time - since
        return underHyper && !used && elapsed < Self.window && !clickedWithin(elapsed) ? .tapped : .none
    }
}
