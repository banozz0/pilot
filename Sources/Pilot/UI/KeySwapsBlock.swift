/// What Binds › Swap keys (Q406) says of itself: pairs of keys swapped at the HID level while Pilot runs, Caps Lock ↔ Control
/// and the like, written with Caps Lock's F18 as one mapping set and taken off at quit. A swap on a Hyper key is refused, and
/// one the layer keys or another tool's mapping later catch waits, its row saying why (Q407).
enum KeySwapsBlock {
    static let intro = "Swaps two keys, so that each types the other. This works on every keyboard."
    static let introInfo = "The keys are swapped while Pilot runs, and work as usual again when it quits."
}
