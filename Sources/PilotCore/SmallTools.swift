import Foundation

/// One of the small tools Pilot is complete without (spec extras-page): it stands on its own, many people never turn it on,
/// and off it runs nothing. The page and `pilot list extras` call them Extras; the code says small tool, as `extras` already
/// names the launcher's extra rows and the downloads a removed feature left.
public enum SmallTool: String, CaseIterable, Identifiable, Sendable {
    case shakeToDim = "shake-to-dim", cursorEffects = "cursor-effects", rings, dictation
    case readAloud = "read-aloud", canvas, terminalDrop = "terminal-drop", diskImages = "disk-images"

    public var id: String { rawValue }

    /// How it is turned off. `setting`: a tool that listens has a setting of its own already, and nothing else is kept.
    /// `hidden`: a tool that runs only when opened has nothing to stop, so its switch says whether Pilot offers it
    /// (`tools.hidden`). Dictation is both: its key goes, and so do its menu row and its actions.
    public enum Switch: Sendable { case setting, hidden, both }

    public var kind: Switch {
        switch self {
        case .shakeToDim, .cursorEffects, .diskImages: .setting
        case .rings, .readAloud, .canvas, .terminalDrop: .hidden
        case .dictation: .both
        }
    }

    /// Whether `tools.hidden` may name it.
    public var hides: Bool { kind != .setting }

    public var name: String {
        switch self {
        case .shakeToDim: "Shake to dim"
        case .cursorEffects: "Cursor effects"
        case .rings: "Rings"
        case .dictation: "Dictation"
        case .readAloud: "Read aloud"
        case .canvas: "Canvas"
        case .terminalDrop: "Terminal drop"
        case .diskImages: "Disk images"
        }
    }

    public var symbol: String {
        switch self {
        case .shakeToDim: "circle.lefthalf.filled"
        case .cursorEffects: "cursorarrow.motionlines"
        case .rings: "circle.circle"
        case .dictation: "waveform"
        case .readAloud: "speaker.wave.2"
        case .canvas: "scribble.variable"
        case .terminalDrop: "terminal"
        case .diskImages: "externaldrive"
        }
    }

    /// What it does, in one sentence.
    public var what: String {
        switch self {
        case .shakeToDim: "Shake the mouse to dim every window except the one you're using. Shake again to bring them back."
        case .cursorEffects: "Adds a trail, a halo, a click ripple or a spotlight to your cursor."
        case .rings: "Hold a key or a mouse button to open a ring of actions around the pointer, then flick toward one."
        case .dictation: "Press a key and speak. Pilot types what you say, on your Mac."
        case .readAloud: "Reads the text you selected out loud."
        case .canvas: "A whiteboard for sketches and diagrams, kept as files on your Mac."
        case .terminalDrop: "Drops a terminal down from the top of the screen, and hides it again."
        case .diskImages: "Installs the app inside a disk image you downloaded, then clears the image away."
        }
    }

    /// What it costs while it is on: fixed words, checked once per tool (spec extras-page T13), never a live number.
    public var cost: String {
        switch self {
        case .shakeToDim: "Listens to mouse moves"
        case .cursorEffects: "Draws while the mouse moves"
        case .rings: "Runs while a ring is open"
        case .dictation: "Runs while you speak"
        case .readAloud: "Runs while it reads"
        case .canvas: "Runs while a canvas is open"
        case .terminalDrop: "Runs once you open it"
        case .diskImages: "Watches for new disk images"
        }
    }

    /// The same line while it is off.
    public static let offCost = "Nothing runs"

    /// Whether its name takes "are".
    public var isPlural: Bool { [.cursorEffects, .rings, .diskImages].contains(self) }

    /// The setting its switch flips, nil where the switch is Pilot's own list or several settings.
    public var switchKey: String? {
        switch self {
        case .shakeToDim: "look.defocusShake"
        case .diskImages: "dmgInstall.on"
        default: nil
        }
    }

    /// Where its card opens: its own page in Extras, or Voice's part.
    public var place: AppSection {
        switch self {
        case .shakeToDim: .focusedDim
        case .cursorEffects: .cursorEffects
        case .rings: .rings
        case .dictation: .voiceDictation
        case .readAloud: .readAloud
        case .canvas: .canvas
        case .terminalDrop: .terminalDrop
        case .diskImages: .dmgInstall
        }
    }

    /// The settings its switch and its place hold, as `pilot get` names them. Dictation's and Read aloud's others are on Voice.
    public var settings: [String] {
        switch self {
        case .shakeToDim: ["look.defocusShake", "look.defocusShakeSwings", "look.defocusShakeWithin", "look.defocusPreset", "look.defocusStrength", "look.defocusDim"]
        case .cursorEffects: ["look.cursorTrail", "look.cursorRing", "look.cursorRipple", "look.cursorSpotlight", "look.cursorEffectColour"]
        case .rings: ["rings.holdAfter", "rings.flickRuns", "rings.hideNames", "rings.fileDragKey", "files.rightClick"]
        case .dictation: ["dictation.tapKey", "dictation.tapMode"]
        case .diskImages: ["dmgInstall.on", "dmgInstall.when"]
        case .readAloud, .canvas, .terminalDrop: []
        }
    }

    /// Whether it owns the action: while the tool is hidden its actions say it is off, whatever pressed them.
    public func owns(action id: String) -> Bool {
        switch self {
        case .rings: id.hasPrefix(Rings.openPrefix)
        default: actions.contains(id)
        }
    }

    /// Its actions by id; Rings' are made one per ring, so they go by prefix (`owns`).
    public var actions: [String] {
        switch self {
        case .shakeToDim: [Defocus.actionID]
        case .cursorEffects: ["cursor.spotlight"]
        case .rings: []
        case .dictation: ["dictation.toggle", "dictation.hold", "dictation.asSpoken", "dictation.pasteLast"]
        case .readAloud: ["speech.readAloud"]
        case .canvas: ["canvas.new", "canvas.list"]
        case .terminalDrop: ["terminal.drop"]
        case .diskImages: []
        }
    }

    /// Whether a key on the action means the tool is wanted: not for Dictation's two on the last take, which start nothing.
    public func starts(with id: String) -> Bool { owns(action: id) && id != "dictation.asSpoken" && id != "dictation.pasteLast" }
    /// The ones that start it.
    public var starters: [String] { actions.filter(starts(with:)) }

    /// The tool in `hidden` that owns an action.
    public static func hiding(_ id: String, hidden: Set<SmallTool>) -> SmallTool? {
        hidden.first { $0.hides && $0.owns(action: id) }
    }

    /// The launcher's branch it opens, off the root and the search while it is hidden.
    public var branch: MenuBranch? { self == .canvas ? .canvases : nil }
    /// Its row among the root's extra ones (MenuRoot.extras).
    public var rootRow: String? {
        switch self {
        case .canvas: "canvases"
        case .dictation: "dictation"
        default: nil
        }
    }
}

extension MenuRoot {
    /// The root as the launcher offers it, less the rows of the tools in `hidden`; Your menu keeps listing them.
    public func offered(hiding hidden: Set<SmallTool>) -> MenuRoot {
        var root = self
        root.extras.subtract(hidden.compactMap(\.rootRow))
        return root
    }
}
