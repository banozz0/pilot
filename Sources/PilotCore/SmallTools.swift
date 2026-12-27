import Foundation

/// One of the small tools Pilot is complete without (spec extras-page): it stands on its own, many people never turn it on,
/// and off it runs nothing. The page and `pilot list extras` call them Extras; the code says small tool, as `extras` already
/// names the launcher's extra rows and the downloads a removed feature left.
public enum SmallTool: String, CaseIterable, Identifiable, Sendable {
    case shakeToDim = "shake-to-dim", cursorEffects = "cursor-effects", rings, dictation
    case readAloud = "read-aloud", canvas, terminalDrop = "terminal-drop", diskImages = "disk-images"
    case keepAwake = "keep-awake", zoomBox = "zoom-box", keyboardLock = "keyboard-lock", desktopWidgets = "desktop-widgets"
    case webApps = "web-apps", folderDesigns = "folder-designs", bitwarden, lazygit

    public var id: String { rawValue }
    nonisolated(unsafe) public static var protoZoom = false
    public static var proto: [SmallTool] { [.readAloud, .canvas, .desktopWidgets, .webApps, .terminalDrop, .lazygit] + (protoZoom ? [.zoomBox] : []) + [.diskImages] }

    /// How it is turned off. `setting`: a tool that listens has a setting of its own already, and nothing else is kept.
    /// `hidden`: a tool that runs only when opened has nothing to stop, so its switch says whether Pilot offers it
    /// (`tools.hidden`), and what it left running stops (SmallToolEffects). Dictation is both: its key goes, and so do its
    /// menu row and its actions.
    public enum Switch: Sendable { case setting, hidden, both }

    public var kind: Switch {
        switch self {
        case .shakeToDim, .cursorEffects, .diskImages, .zoomBox: .setting
        case .rings, .readAloud, .canvas, .terminalDrop, .keepAwake, .keyboardLock, .desktopWidgets, .webApps, .folderDesigns,
             .bitwarden, .lazygit: .hidden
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
        case .keepAwake: "Keep awake"
        case .zoomBox: "Zoom box"
        case .keyboardLock: "Keyboard lock"
        case .desktopWidgets: "Desktop widgets"
        case .webApps: "Web apps"
        case .folderDesigns: "Folder designs"
        case .bitwarden: "Bitwarden"
        case .lazygit: "lazygit"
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
        case .keepAwake: "cup.and.saucer"
        case .zoomBox: "plus.magnifyingglass"
        case .keyboardLock: "keyboard"
        case .desktopWidgets: "square.grid.2x2"
        case .webApps: "globe"
        case .folderDesigns: "folder"
        case .bitwarden: "key"
        case .lazygit: "arrow.triangle.branch"
        }
    }

    /// What it does, in one short sentence: its card, the head line of its page and `pilot list extras` all show this one,
    /// so it fits a card 240 pt wide.
    public var what: String {
        switch self {
        case .shakeToDim: "Dims the windows you're not using."
        case .cursorEffects: "Adds a trail or a ring to your cursor."
        case .rings: "Hold a key, then flick to an action."
        case .dictation: "Types what you say into any app."
        case .readAloud: "Reads the text you select out loud."
        case .canvas: "Opens a whiteboard to sketch on."
        case .terminalDrop: "Drops a terminal over your work."
        case .diskImages: "Installs apps from disk images."
        case .keepAwake: "Stops your Mac going to sleep."
        case .zoomBox: "Zooms in on the box you drag."
        case .keyboardLock: "Locks the keys while you clean them."
        case .desktopWidgets: "Puts live widgets on your desktop."
        case .webApps: "Turns websites into Mac apps."
        case .folderDesigns: "Gives your folders their own icons."
        case .bitwarden: "Fills in logins from Bitwarden."
        case .lazygit: "Opens a repo of yours in lazygit."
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
        case .keepAwake: "Runs while it stops sleep"
        case .zoomBox: "Listens to mouse drags"
        case .keyboardLock: "Runs while the keys are locked"
        case .desktopWidgets: "Runs the widgets you place"
        case .webApps: "Updates web apps you made"
        case .folderDesigns: "Follows your theme's colours"
        case .bitwarden: "Runs when you use it"
        case .lazygit: "Runs when you open it"
        }
    }

    /// The same line while it is off.
    public static let offCost = "Nothing runs"

    /// Whether its name takes "are".
    public var isPlural: Bool { [.cursorEffects, .rings, .diskImages, .desktopWidgets, .webApps, .folderDesigns].contains(self) }

    /// The setting its switch flips, nil where the switch is Pilot's own list or several settings.
    public var switchKey: String? {
        switch self {
        case .shakeToDim: "look.defocusShake"
        case .diskImages: "dmgInstall.on"
        default: nil
        }
    }

    /// Every setting its switch moves, none for a tool that is only hidden.
    public var switchKeys: [String] {
        switch self {
        case .cursorEffects: ["look.cursorTrail", "look.cursorRing", "look.cursorRipple", "look.cursorSpotlight"]
        case .dictation: ["dictation.tapKey"]
        case .zoomBox: [ZoomBoxKey.modifierKey]
        default: switchKey.map { [$0] } ?? []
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
        case .keepAwake: .keepAwake
        case .zoomBox: .zoomBox
        case .keyboardLock: .cleaning
        case .desktopWidgets: .widgets
        case .webApps: .webApps
        case .folderDesigns: .folders
        case .bitwarden: .bitwarden
        case .lazygit: .lazygit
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
        case .keepAwake: ["keepAwake.times"]
        case .zoomBox: [ZoomBoxKey.modifierKey, ZoomBoxKey.skipKey]
        case .desktopWidgets: ["widgets.snapToGrid"]
        case .webApps: ["webApps.windowTop"]
        case .bitwarden: ["passwords.length", "passwords.symbols", "passwords.clearAfter"]
        case .lazygit: ["folders.repos"]
        case .readAloud, .canvas, .terminalDrop, .keyboardLock, .folderDesigns: []
        }
    }

    /// Whether it owns the action: while the tool is hidden its actions say it is off, whatever pressed them.
    public func owns(action id: String) -> Bool {
        switch self {
        case .rings: id.hasPrefix(Rings.openPrefix)
        case .folderDesigns: id == Self.dressFolders
        default: actions.contains(id)
        }
    }

    /// Dress selected folders, a row made over Finder's selection rather than a registered action. Reset folder icons is not
    /// the tool's: it takes a design back whether the tool is on or off.
    public static let dressFolders = "folders.dress"

    /// Its registered actions by id; Rings' are made one per ring, so they go by prefix (`owns`).
    public var actions: [String] {
        switch self {
        case .shakeToDim: [Defocus.actionID]
        case .cursorEffects: ["cursor.spotlight"]
        case .rings: []
        case .dictation: ["dictation.toggle", "dictation.hold", "dictation.asSpoken", "dictation.pasteLast"]
        case .readAloud: ["speech.readAloud"]
        case .canvas: ["canvas.new", "canvas.list"]
        case .terminalDrop: ["terminal.drop"]
        case .keepAwake: ["system.keepAwake", "system.idleLock"]
        case .keyboardLock: ["system.lockKeyboard"]
        case .webApps: ["apps.webApp"]
        case .bitwarden: ["apps.bitwardenFill", "apps.bitwardenSearch", "apps.generatePassword", "apps.bitwardenGenerator",
                          "apps.bitwardenLock", "apps.bitwardenForget"]
        case .lazygit: ["apps.lazygit"]
        case .diskImages, .zoomBox, .desktopWidgets, .folderDesigns: []
        }
    }

    /// Whether every action it has is one a Mac adds or gives a key first (Abilities.optional): on means one of them is.
    public var needsAdding: Bool { !actions.isEmpty && actions.allSatisfy { Abilities.optional[$0] != nil } }

    /// Whether a key on the action means the tool is wanted: not for Dictation's two on the last take, which start nothing.
    public func starts(with id: String) -> Bool { owns(action: id) && id != "dictation.asSpoken" && id != "dictation.pasteLast" }
    /// The ones that start it.
    public var starters: [String] { actions.filter(starts(with:)) }

    /// The tool in `hidden` that owns an action.
    public static func hiding(_ id: String, hidden: Set<SmallTool>) -> SmallTool? {
        let tool = owners[id] ?? allCases.first { $0.actions.isEmpty && $0.owns(action: id) }
        return tool.flatMap { $0.hides && hidden.contains($0) ? $0 : nil }
    }
    /// Which tool each registered action is, looked up for every action at each launcher open.
    private static let owners = Dictionary(allCases.flatMap { tool in tool.actions.map { ($0, tool) } }) { first, _ in first }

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
