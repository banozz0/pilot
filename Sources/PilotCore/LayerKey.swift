import Foundation

/// The physical key that is Hyper. Caps Lock reaches the tap as F18 (remapped at the HID level). A modifier that is a
/// layer key is Hyper by itself and loses its own role while held, so its other side keeps it and at most one side is
/// on (P68): left Command picked, Cmd+C, Cmd+V and Cmd+Tab need right Command.
public enum LayerKey: RawRepresentable, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case capsLock, leftControl, rightControl, leftOption, rightOption, leftCommand, rightCommand
    /// A key pressed at Choose your Hyper (GitHub #3), by its key code: one of `pressable`, made by `init(keyCode:)` or a stored word.
    case custom(Int64)

    /// The seven every picker lists; a custom key joins a list only once it is picked.
    public static let allCases: [LayerKey] = [.capsLock, .leftControl, .rightControl, .leftOption, .rightOption, .leftCommand, .rightCommand]

    public var id: String { rawValue }

    /// Compared by number: a RawRepresentable's own `==` builds and compares two words, and the tap compares layer keys on
    /// every press of one.
    public static func == (a: LayerKey, b: LayerKey) -> Bool { a.number == b.number }

    /// A custom key's code, the seven below zero: Caps Lock is never the F18 key, whose code it sends.
    private var number: Int64 {
        switch self {
        case .capsLock: -1
        case .leftControl: -2
        case .rightControl: -3
        case .leftOption: -4
        case .rightOption: -5
        case .leftCommand: -6
        case .rightCommand: -7
        case .custom(let code): code
        }
    }

    /// The stored word: a listed key's name as ever, a custom key's "key<code>", KeyNames' spelling for a key by its code.
    public var rawValue: String {
        switch self {
        case .capsLock: "capsLock"
        case .leftControl: "leftControl"
        case .rightControl: "rightControl"
        case .leftOption: "leftOption"
        case .rightOption: "rightOption"
        case .leftCommand: "leftCommand"
        case .rightCommand: "rightCommand"
        case .custom(let code): "key\(code)"
        }
    }

    public init?(rawValue: String) {
        if let listed = Self.allCases.first(where: { $0.rawValue == rawValue }) { self = listed; return }
        guard rawValue.hasPrefix("key"), let code = Int64(rawValue.dropFirst(3)), let key = LayerKey(keyCode: code) else { return nil }
        self = key
    }

    /// The layer key a pressed key can be: a listed modifier as itself, else one of `pressable`; nil for any other. F18 is
    /// the F18 key: Caps Lock sends it only while Caps Lock is a layer key, and then the tap takes it.
    public init?(keyCode: Int64) {
        if let side = Self.allCases.first(where: { $0.side != nil && $0.keyCode == keyCode }) { self = side }
        else if Self.pressable[keyCode] != nil { self = .custom(keyCode) }
        else { return nil }
    }

    /// The keys Choose your Hyper takes besides the seven, by key code (HIToolbox Events.h), each with its name, its sign on a
    /// key cap and its HID usage. The whole list: F1 to F20; the keypad's digits, operators, Clear and Enter; Insert
    /// (Help), Home, End, Page Up, Page Down and Menu; right Shift. None is needed to type or to get about: letters,
    /// digits, punctuation, Return, Space, Tab, Escape, both Deletes, the arrows, left Shift and Fn (macOS owns its
    /// press) are refused, and so is any key not here (the media keys).
    static let pressable: [Int64: (name: String, symbol: String, usage: Int)] = {
        var keys: [Int64: (name: String, symbol: String, usage: Int)] = [
            60: ("Right Shift", "⇧", 0xE5), 110: ("Menu", "Menu", 0x65), 114: ("Insert", "Ins", 0x49), 115: ("Home", "Home", 0x4A),
            116: ("Page Up", "PgUp", 0x4B), 119: ("End", "End", 0x4D), 121: ("Page Down", "PgDn", 0x4E),
        ]
        for (i, code) in KeyCode.functionKeys.enumerated() { keys[code] = ("F\(i + 1)", "F\(i + 1)", KeyCode.functionUsage(i + 1)) }
        // The keypad in its usages' order, from 0x53.
        for (i, key) in [(71, "Clear"), (75, "/"), (67, "*"), (78, "-"), (69, "+"), (76, "Enter"), (83, "1"), (84, "2"), (85, "3"),
                         (86, "4"), (87, "5"), (88, "6"), (89, "7"), (91, "8"), (92, "9"), (82, "0"), (65, ".")].enumerated() {
            keys[Int64(key.0)] = ("Keypad \(key.1)", "Num \(key.1)", 0x53 + i)
        }
        keys[81] = ("Keypad =", "Num =", 0x67)
        return keys
    }()

    /// What `pilot set layerKey` takes besides the seven, for its help and its refusals.
    public static let customWords = "a key by its code as key<code> (key105 is F13, key80 F19: F1 to F20, the keypad, Insert, Home, End, Page Up, Page Down, Menu, right Shift)"

    /// The key's own sign on a key cap (design round 4): Caps Lock's ⇪, Control's ⌃, Option's ⌥, Command's ⌘.
    public var symbol: String {
        switch self {
        case .capsLock: "⇪"
        case .leftControl, .rightControl: "⌃"
        case .leftOption, .rightOption: "⌥"
        case .leftCommand, .rightCommand: "⌘"
        case .custom(let code): Self.pressable[code]?.symbol ?? rawValue
        }
    }

    /// The same sign as an SF Symbol, for the dropdown's Hyper switch (card agent-bo-95422986).
    public var systemImage: String {
        switch self {
        case .capsLock: "capslock"
        case .leftControl, .rightControl: "control"
        case .leftOption, .rightOption: "option"
        case .leftCommand, .rightCommand: "command"
        case .custom: side == nil ? "keyboard" : "shift"
        }
    }

    public var label: String {
        switch self {
        case .capsLock: "Caps Lock"
        case .leftControl: "Left Control"
        case .rightControl: "Right Control"
        case .leftOption: "Left Option"
        case .rightOption: "Right Option"
        case .leftCommand: "Left Command"
        case .rightCommand: "Right Command"
        case .custom(let code): Self.pressable[code]?.name ?? rawValue
        }
    }

    /// The virtual key code the tap sees for this key.
    public var keyCode: Int64 {
        switch self {
        case .capsLock: KeyCode.f18
        case .leftControl: KeyCode.leftControl
        case .rightControl: KeyCode.rightControl
        case .leftOption: KeyCode.leftOption
        case .rightOption: KeyCode.rightOption
        case .leftCommand: KeyCode.leftCommand
        case .rightCommand: KeyCode.rightCommand
        case .custom(let code): code
        }
    }

    /// The modifier side the key is; nil for Caps Lock and a custom key but right Shift.
    public var side: Modifiers? {
        switch self {
        case .capsLock: nil
        case .leftControl: .leftCtrl
        case .rightControl: .rightCtrl
        case .leftOption: .leftAlt
        case .rightOption: .rightAlt
        case .leftCommand: .leftCmd
        case .rightCommand: .rightCmd
        case .custom(let code): code == KeyCode.rightShift ? .rightShift : nil
        }
    }

    /// Modifier keys arrive as flagsChanged; the device-specific flag (NX_DEVICELCTLKEYMASK and so on) says whether the
    /// key is down. With the key code it tells left from right: a flagsChanged carries the key that changed, the bit
    /// whether that side is down now.
    public var deviceFlag: UInt64? { side.flatMap(KeyEvent.bits(of:))?.device }

    /// The modifier the key sets (CGEventFlags maskControl, maskAlternate, maskCommand, maskShift); nil for a key that is none.
    public var modifierMask: UInt64? { side.flatMap(KeyEvent.bits(of:))?.mask }

    /// What the key no longer does as Hyper, one plain line for the picker (P68): the rule for every modifier is that
    /// the picked side is Hyper alone and the other side stays itself.
    public var note: String {
        switch self {
        case .capsLock: "Caps Lock is Hyper while Pilot runs and goes back to Caps Lock when it quits."
        case .leftControl: "Left Control is Hyper by itself; Control shortcuts need right Control, which a MacBook keyboard lacks."
        case .rightControl: "Right Control is Hyper by itself; left Control stays normal."
        case .leftOption: "Left Option is Hyper by itself; right Option still types accents and Option shortcuts."
        case .rightOption: "Right Option is Hyper by itself; left Option stays normal."
        case .leftCommand: "Left Command is Hyper by itself; Cmd+C, Cmd+V and Cmd+Tab then need right Command."
        case .rightCommand: "Right Command is Hyper by itself; left Command stays normal, so Cmd+C still copies."
        case .custom(KeyCode.rightShift): "Right Shift is Hyper by itself; capitals need left Shift."
        case .custom: "\(label) is Hyper by itself and does nothing else while Pilot runs."
        }
    }

    public var needsCapsLockRemap: Bool { self == .capsLock }

    /// Hyper goes on while a password field has the keyboard (SecureHotKeys): not with a modifier. macOS tells no sides
    /// of a shortcut apart, so right Command's Hyper+V would take left ⌘V, and under Option or Shift a key types.
    public var worksInPasswordFields: Bool { side == nil }

    /// The other side of the same modifier, when it can be a layer key too. At most one of a pair is on, so the other
    /// stays that modifier and the note's promise holds.
    public var twin: LayerKey? {
        switch self {
        case .leftControl: .rightControl
        case .rightControl: .leftControl
        case .leftOption: .rightOption
        case .rightOption: .leftOption
        case .leftCommand: .rightCommand
        case .rightCommand: .leftCommand
        case .capsLock, .custom: nil
        }
    }

    /// Whether `keys` holds both sides of one modifier.
    public static func hasTwins(_ keys: [LayerKey]) -> Bool { keys.contains { $0.twin.map(keys.contains) ?? false } }

    /// Whether General's switch for `key` is greyed: the last key on stays on, and a key whose twin is on cannot join
    /// it. A store holding both twins (old or hand-edited) greys neither, so either can be turned off.
    public static func isLocked(_ key: LayerKey, in keys: [LayerKey]) -> Bool {
        keys == [key] || !keys.contains(key) && key.twin.map(keys.contains) == true
    }

    /// Why `key` cannot join `keys`, in one line; nil when it can (Choose your Hyper, where a switch would be greyed).
    public static func refusal(adding key: LayerKey, to keys: [LayerKey]) -> String? {
        if keys.contains(key) { return "\(key.label) is Hyper already." }
        guard let twin = key.twin, keys.contains(twin) else { return nil }
        return "\(twin.label) is on: turn it off first, so one side stays itself."
    }

    /// What a picker lists while `keys` are on: the seven, then each custom key, so it can be turned off.
    public static func listed(with keys: [LayerKey]) -> [LayerKey] { ordered(allCases + keys) ?? allCases }

    /// The key a pilot://press `layer=` word names (pressWord).
    public init?(pressWord: String) {
        guard let key = Self.allCases.first(where: { $0.pressWord == pressWord }) ?? LayerKey(rawValue: pressWord) else { return nil }
        self = key
    }

    /// pilot://press's `layer=` word for the key (PilotApp's application(_:open:)).
    public var pressWord: String {
        switch self {
        case .capsLock: "capslock"
        case .leftControl: "lctl"
        case .rightControl: "rctl"
        case .leftOption: "lopt"
        case .rightOption: "ropt"
        case .leftCommand: "lcmd"
        case .rightCommand: "rcmd"
        case .custom: rawValue
        }
    }

    /// The key's HID usage (page 7), the number UserKeyMapping entries use.
    public var hidUsage: Int {
        switch self {
        case .capsLock: 0x7_0000_0039
        case .leftControl: 0x7_0000_00E0
        case .rightControl: 0x7_0000_00E4
        case .leftOption: 0x7_0000_00E2
        case .rightOption: 0x7_0000_00E6
        case .leftCommand: 0x7_0000_00E3
        case .rightCommand: 0x7_0000_00E7
        case .custom(let code): 0x7_0000_0000 + (Self.pressable[code]?.usage ?? 0)
        }
    }

    /// F18's HID usage: what Caps Lock becomes while Pilot runs.
    public static let f18Usage = 0x7_0000_006D
}

public enum KeyCode {
    public static let f18: Int64 = 79
    public static let leftControl: Int64 = 59, rightControl: Int64 = 62
    public static let leftOption: Int64 = 58, rightOption: Int64 = 61
    public static let leftCommand: Int64 = 55, rightCommand: Int64 = 54
    public static let rightShift: Int64 = 60
    /// Caps Lock itself, as it arrives while Pilot does not remap it to F18.
    public static let capsLock: Int64 = 57
    public static let escape: Int64 = 53
    /// Return and the keypad's Enter: a scrolling capture ends on either.
    public static let returnKey: Int64 = 36
    public static let keypadEnter: Int64 = 76
    public static let k: Int64 = 40
    public static let tab: Int64 = 48
    public static let v: Int64 = 9
    public static let c: Int64 = 8
    public static let x: Int64 = 7
    /// Delete (backspace) and the left arrow: a snippet erases its keyword and puts the caret at {cursor}.
    public static let delete: Int64 = 51
    public static let leftArrow: Int64 = 123
    public static let rightArrow: Int64 = 124
    public static let forwardDelete: Int64 = 117
    public static let downArrow: Int64 = 125
    public static let upArrow: Int64 = 126
    public static let space: Int64 = 49
    /// F1 to F20, in order.
    public static let functionKeys: [Int64] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
    /// F`n`'s HID usage on page 7: F1 to F12 in one run, F13 on in another.
    static func functionUsage(_ n: Int) -> Int { n <= 12 ? 0x3A + n - 1 : 0x68 + n - 13 }
}

/// Choose your Hyper: the key events heard while it listens, until one names a layer key. Pure; the page feeds it.
public struct LayerKeyPress: Sendable {
    public enum Heard: Equatable, Sendable {
        /// Nothing yet: a modifier still down, a release.
        case waiting
        case picked(LayerKey)
        /// Not this key, and why, in one line; it goes on listening.
        case refused(String)
        /// Cmd with a key: Cmd+Q and Cmd+W still do their job, and it stops listening.
        case shortcut
        case cancelled
    }

    /// The modifier keys gone down since none was held: one alone is picked as it comes up, so a board's ⌃⌥⇧⌘ key, four
    /// modifiers in a row, is never taken for its first.
    private var held: Set<Int64> = []
    /// Shift was in the chord held now, so its release does not change the line.
    private var shiftInChord = false

    public init() {}

    public mutating func hear(_ e: KeyEvent) -> Heard {
        // The same modifiers with a key (a board's macro) or without one: Pilot hears them as Hyper already (story 93).
        if e.kind != .keyUp, e.isChord {
            held = []
            shiftInChord = shiftInChord || e.shift
            return .refused(shiftInChord ? Self.fullChord : Self.chord)
        }
        if e.flags & KeyEvent.modifierMask == 0 { shiftInChord = false }
        switch e.kind {
        case .keyUp: return .waiting
        case .keyDown:
            held = []
            if e.keyCode == KeyCode.escape { return .cancelled }
            if e.flags & KeyEvent.cmdMask != 0 { return .shortcut }
            return Self.pick(e.keyCode)
        case .flagsChanged:
            if e.keyCode == KeyCode.capsLock { held = []; return .picked(.capsLock) }
            guard e.flags & KeyEvent.modifierMask == 0 else { held.insert(e.keyCode); return .waiting }
            defer { held = [] }
            return held == [e.keyCode] ? Self.pick(e.keyCode) : .waiting
        }
    }

    static let chord = "That key sends ⌃⌥⌘, which is Hyper already: nothing to set."
    static let fullChord = "That key sends ⌃⌥⇧⌘, which runs your Hyper+Shift binds already. For Hyper alone, make it send F19 or ⌃⌥⌘."

    private static func pick(_ code: Int64) -> Heard {
        if let key = LayerKey(keyCode: code) { return .picked(key) }
        let name = switch code {
        case 56: "Left Shift"
        case 63: "Fn"
        default: KeyNames.names[code] ?? "That key"
        }
        return .refused("\(name) stays itself: you need it to type or to use the Mac. Try F13 to F20 or a keypad key.")
    }
}

/// Where a layer-key change came from, for its log line (card agent-bo-95422775). No pilot:// route sets the key.
public enum LayerKeySource: String, Sendable { case settings, onboarding }

extension LayerKey {
    /// Turning Caps Lock off as a layer key asks first: it loses Escape on a tap and Hyper moves (card agent-bo-95422775).
    /// Adding a key never asks.
    public static func asksFirst(from old: [LayerKey], to new: [LayerKey]) -> Bool { old.contains(.capsLock) && !new.contains(.capsLock) }

    public static func changeLine(_ old: [LayerKey], _ new: [LayerKey], _ source: LayerKeySource) -> String {
        "layer keys \(old.rawValues) -> \(new.rawValues) (\(source.rawValue))"
    }

    /// `keys` in the one order Pilot shows them, Caps Lock first and custom keys last, each once; nil when none is left (Sven 2026-10-12: more
    /// than one layer key, each alone Hyper).
    public static func ordered(_ keys: some Sequence<LayerKey>) -> [LayerKey]? {
        let set = Set(keys)
        return set.isEmpty ? nil : allCases.filter(set.contains) + set.subtracting(allCases).sorted { $0.keyCode < $1.keyCode }
    }

    /// The stored words as keys: unknown words dropped, nil when none is left.
    public static func parse(_ words: [String]) -> [LayerKey]? { ordered(words.compactMap(LayerKey.init(rawValue:))) }
}

/// The layer keys in use, Caps Lock first: each alone is Hyper. A key cap shows one sign, the first's; text names them all.
extension [LayerKey] {
    public var primary: LayerKey { first ?? .capsLock }
    /// "Caps Lock or right Command".
    public var label: String {
        spokenList(enumerated().map { $0.offset == 0 || $0.element.side == nil ? $0.element.label
                       : $0.element.label.prefix(1).lowercased() + $0.element.label.dropFirst() },
                   joiner: "or")
    }
    public var symbol: String { primary.symbol }
    public var rawValues: String { map(\.rawValue).joined(separator: ",") }
}
