/// What Binds › Swap keys (Q406) says of itself: pairs of keys swapped at the HID level while Pilot runs, Caps Lock ↔ Control
/// and the like, written with Caps Lock's F18 as one mapping set and taken off at quit. A swap on a Hyper key is refused, and
/// one the layer keys or another tool's mapping later catch waits, its row saying why (Q407).
enum KeySwapsBlock {
    static let intro = "Swap two keys so each types the other, on every keyboard."
    static let introInfo = "Swaps apply while Pilot runs and go away when it quits."
}
