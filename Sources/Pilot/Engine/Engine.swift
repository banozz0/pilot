import AppKit
import Clipboard
import Observation
import OSLog
import PilotCore
import PilotTiler
import Synchronization

let log = Logger(subsystem: "dev.banozz.pilot", category: "engine")

/// User settings the engine reads, in UserDefaults; the binds live in the bind store (Binds).
@Observable @MainActor
final class PilotSettings {
    private let defaults: UserDefaults
    /// The login item Launch at login drives; a fake in the tests.
    private let loginItem: LoginItem
    /// The settings process's: an overlay pick goes to the main app as `pilot add|remove overlay-picks` (MainApp.route);
    /// the mode it turns to is a setting, which the forwarder sends.
    @ObservationIgnored var mainApp = MainApp.route

    init(defaults: UserDefaults = .pilot(), loginItem: LoginItem = .shared) {
        self.defaults = defaults
        self.loginItem = loginItem
        // "layerKeys" since more than one key can be Hyper (Sven 2026-10-12); before it, one key under "layerKey".
        let layers = LayerKey.parse(defaults.stringArray(forKey: "layerKeys") ?? defaults.string(forKey: "layerKey").map { [$0] } ?? [])
            ?? [.capsLock]
        layerKeys = layers
        layerKeyChosen = defaults.object(forKey: Self.layerKeyChosenKey) as? Bool ?? true
        // Every feature switch is off until set (ADR 0020); an install from before has its values written (DefaultsSnapshot).
        quickTapEscape = defaults.object(forKey: "quickTapEscape") as? Bool ?? false
        hyperInFields = defaults.object(forKey: Self.hyperInFieldsKey) as? Bool ?? false
        keySwaps = KeySwap.parse(defaults.stringArray(forKey: Self.keySwapsKey) ?? [])
        dictationKey = defaults.string(forKey: Self.dictationKeyKey).flatMap(DictationKey.init(rawValue:)) ?? .off
        dictationKeyMode = defaults.string(forKey: Self.dictationKeyModeKey).flatMap(DictationKeyMode.init(rawValue:)) ?? .toggle
        overlayMode = defaults.string(forKey: "overlayMode").flatMap(OverlayPage.Mode.init(rawValue:)) ?? .every
        overlayPicks = Set(defaults.stringArray(forKey: "overlayPicks") ?? [])
        overlayDelay = HoldOverlay.clamped(delay: defaults.object(forKey: "overlay.delay") as? Double ?? HoldOverlay.delay)
        overlayEnabled = defaults.object(forKey: "overlay.enabled") as? Bool ?? false
        let drag = defaults.string(forKey: "windows.dragModifier").flatMap(DragModifier.init(rawValue:)) ?? .off
        dragModifier = drag
        // A saved Hyper reads as a free key at once; the main app saves it and says so once (settleZoomKey).
        zoomModifier = ZoomBoxKey.modifier(stored: defaults.string(forKey: ZoomBoxKey.modifierKey), drag: drag, layerKeys: layers)
        zoomSkip = ZoomBoxKey.skip(defaults.stringArray(forKey: ZoomBoxKey.skipKey))
        stepBackApps = StepBackApps.apps(defaults.stringArray(forKey: StepBackApps.key))
        // Sven, 2026-11-18, a tester's first run: windows tiled while onboarding was still open.
        tiling = defaults.object(forKey: Self.tilingKey) as? Bool ?? false
        // System (the feature trim, 2026-11-19): off for a new install. Once, an install that ran before the switch existed
        // (onboarding left its key) starts on; saved at once, so it never asks again.
        let more = defaults.object(forKey: Self.morePagesKey) as? Bool ?? (defaults.object(forKey: OnboardingWindow.unfinishedKey) != nil)
        defaults.set(more, forKey: Self.morePagesKey)
        morePages = more
        swipeWorkspaces = defaults.bool(forKey: "windows.swipeWorkspaces")
        // Off unless switched on, for every install, new or from before it (Sven, 2026-11-20, after combined-5: only the
        // focused window gets the border). Only the switch saves it, so a saved value is the user's own and stays.
        focusFollowsMouse = defaults.object(forKey: Self.focusFollowsMouseKey) as? Bool ?? false
        brightnessKeys = defaults.object(forKey: "displays.brightnessKeys") as? Bool ?? false
        oneVolume = defaults.object(forKey: Self.oneVolumeKey) as? Bool ?? true
        translatePair = TranslatePair(defaults: defaults)
        // Notes written in Application Support before Pilot's own folder moved to Documents (task N1) stay where they are.
        notesReopenMinutes = (defaults.object(forKey: Self.notesReopenKey) as? Int).map(NotesReopen.clamped) ?? NotesReopen.standard
        notesPinned = defaults.bool(forKey: Self.notesPinnedKey)
        notesTiled = defaults.bool(forKey: Self.notesTiledKey)
        notesWindow = defaults.bool(forKey: Self.notesWindowKey)
        notesLook = defaults.string(forKey: Self.notesLookKey).flatMap(NotesLook.init(rawValue:)) ?? .theme
        notesSolidColour = defaults.string(forKey: Self.notesSolidColourKey).flatMap(ColourChoice.init(rawValue:)) ?? .theme
        notesFolder = NotesFolder.kept(saved: defaults.string(forKey: "notes.folder"))
        if notesFolder != nil { defaults.set(notesFolder, forKey: "notes.folder") }
        if defaults.isApp { Self.live = self }
    }

    /// Stored, not computed over UserDefaults: Observation tracks only stored properties, and on 2026-10-05 a computed one
    /// left the pages' onChange silent, so a new key waited for the next launch (card agent-bo-95422775).
    /// Each alone is Hyper, Caps Lock first, never empty.
    private(set) var layerKeys: [LayerKey]
    /// The engine re-arms the tap and Pilot's key mapping (Caps Lock's F18, the swaps) here, so a layer-key change takes
    /// effect at once.
    @ObservationIgnored var onLayerKeyChange: () -> Void = {}
    /// The engine hands the running tap the new quick-tap rule here; the Caps Lock remap does not change with it.
    @ObservationIgnored var onQuickTapChange: () -> Void = {}

    /// The one way the layer keys change: saved, logged old to new with its source, and applied by the engine. None
    /// left is refused, so Hyper always has a key.
    func setLayerKeys(_ keys: [LayerKey], from source: LayerKeySource) {
        let old = layerKeys
        guard let keys = LayerKey.ordered(keys) else { return }
        // Keeping Caps Lock is a choice too.
        layerKeyChosen = true
        guard keys != old else { return }
        layerKeys = keys
        defaults.set(keys.map(\.rawValue), forKey: "layerKeys")
        log.notice("\(LayerKey.changeLine(old, keys, source), privacy: .public)")
        onLayerKeyChange()
    }
    /// Whether the user ever chose the Hyper key; while not, Binds asks for one (HyperKeyAsk). Only a new install's first
    /// launch saves false (DefaultsSnapshot), so a store without the key, every install from before it, reads chosen. A setting
    /// of its own, as keeping Caps Lock changes no layer key and the settings process sends what changed.
    var layerKeyChosen: Bool {
        didSet { defaults.set(layerKeyChosen, forKey: Self.layerKeyChosenKey) }
    }
    static let layerKeyChosenKey = "layerKey.chosen"
    /// Quick notes' folder, picked on the Notes or Pilot page (card agent-bo-95423042, task N1); nil is Pilot's own
    /// (NotesFolder.pilotDefault).
    var notesFolder: String? {
        didSet { defaults.set(notesFolder, forKey: "notes.folder") }
    }
    /// How long after the notes panel hides its key opens it back on the note left, in minutes; 0 is always Scratch
    /// (NotesReopen, Sven 2026-11-12).
    var notesReopenMinutes: Int {
        didSet { defaults.set(notesReopenMinutes, forKey: Self.notesReopenKey) }
    }
    static let notesReopenKey = "notes.reopenMinutes"
    /// The notes panel pinned on screen (NotesPanel.pinned, Sven 2026-11-12).
    var notesPinned: Bool {
        didSet { defaults.set(notesPinned, forKey: Self.notesPinnedKey) }
    }
    static let notesPinnedKey = "notes.pinned"
    /// The notes panel tiled as the right quarter of its screen, beside the tiled windows (NotesPanel.tiled, Sven
    /// 2026-12-10); off floats it.
    var notesTiled: Bool {
        didSet { defaults.set(notesTiled, forKey: Self.notesTiledKey) }
    }
    static let notesTiledKey = "notes.tiled"
    /// The notes panel a tile Pilot's tiler lays out among the windows (NotesPanel.windowed, Sven build 3737).
    var notesWindow: Bool {
        didSet { defaults.set(notesWindow, forKey: Self.notesWindowKey) }
    }
    static let notesWindowKey = "notes.window"
    /// The notes panel's look (Sven, 2026-12-10): the theme's (its glass while Look's Glass is on), or a solid fill.
    var notesLook: NotesLook {
        didSet { defaults.set(notesLook.rawValue, forKey: Self.notesLookKey) }
    }
    static let notesLookKey = "notes.look"
    /// The solid look's fill: the theme's panel colour, or one picked.
    var notesSolidColour: ColourChoice {
        didSet { defaults.set(notesSolidColour.rawValue, forKey: Self.notesSolidColourKey) }
    }
    static let notesSolidColourKey = "notes.solidColour"
    /// Translate's two languages, picked on Setup's Keyboard part and read by the menu on each translation (card
    /// agent-bo-95423002).
    var translatePair: TranslatePair {
        didSet { translatePair.save(to: defaults) }
    }
    /// Update lists casks that update themselves too (off unless Sven turns it on in the Update branch).
    var updateSelfUpdatingCasks: Bool {
        get { defaults.bool(forKey: "update.selfUpdatingCasks") }
        set { defaults.set(newValue, forKey: "update.selfUpdatingCasks") }
    }
    /// Binds › Swap keys (Q406): pairs of keys swapped at the HID level while Pilot runs. Stored like layerKeys, so a
    /// change reaches the mapping at once.
    var keySwaps: [KeySwap] {
        didSet {
            guard keySwaps != oldValue else { return }
            defaults.set(keySwaps.map(\.word), forKey: Self.keySwapsKey)
            onKeySwapsChange()
        }
    }
    @ObservationIgnored var onKeySwapsChange: () -> Void = {}
    static let keySwapsKey = "binds.keySwaps"
    /// Off until set (ADR 0020): a tap of the layer key is Escape, as Karabiner's rule did. Stored like layerKey, so a change
    /// reaches the running tap at once (card agent-bo-95422776).
    var quickTapEscape: Bool {
        didSet {
            defaults.set(quickTapEscape, forKey: "quickTapEscape")
            onQuickTapChange()
        }
    }
    /// Settings › Clipboard: Hyper itself and every bind without it are taken on in password fields (SecureHotKeys.isFull). Off until set.
    var hyperInFields: Bool {
        didSet {
            guard hyperInFields != oldValue else { return }
            defaults.set(hyperInFields, forKey: Self.hyperInFieldsKey)
            onHyperInFieldsChange()
        }
    }
    static let hyperInFieldsKey = "hyper.passwordFields"
    /// The engine puts the key mapping and its shortcuts in place, or takes them away, here.
    @ObservationIgnored var onHyperInFieldsChange: () -> Void = {}
    /// Voice › Dictation key (Q224): off until picked; a tap of it, or its hold, runs dictation. Stored like quickTapEscape,
    /// so a change reaches the running tap at once.
    var dictationKey: DictationKey {
        didSet {
            defaults.set(dictationKey.rawValue, forKey: Self.dictationKeyKey)
            onDictationKeyChange()
        }
    }
    var dictationKeyMode: DictationKeyMode {
        didSet {
            defaults.set(dictationKeyMode.rawValue, forKey: Self.dictationKeyModeKey)
            onDictationKeyChange()
        }
    }
    /// The engine hands the running tap the new dictation key here.
    @ObservationIgnored var onDictationKeyChange: () -> Void = {}
    static let dictationKeyKey = "dictation.tapKey", dictationKeyModeKey = "dictation.tapMode"
    /// What the hold-Hyper overlay lists (story 56); every bind until changed. The overlay reads it on each hold; stored so
    /// Settings › General shows the mode in use (card agent-bo-95422776).
    var overlayMode: OverlayPage.Mode {
        didSet { defaults.set(overlayMode.rawValue, forKey: "overlayMode") }
    }
    /// How long Hyper is held before the overlay shows (Sven, 2026-10-19): a tenth a step in HoldOverlay.delayRange, read
    /// at each press; the engine hands the tap the quick tap's window that follows from it.
    var overlayDelay: TimeInterval {
        didSet {
            if overlayDelay != HoldOverlay.clamped(delay: overlayDelay) { overlayDelay = HoldOverlay.clamped(delay: overlayDelay) }
            defaults.set(overlayDelay, forKey: "overlay.delay")
            onOverlayDelayChange()
        }
    }
    @ObservationIgnored var onOverlayDelayChange: () -> Void = {}
    /// Off until set (ADR 0020; the switch is Sven's, 2026-10-30, Q587): off, holding Hyper never shows the overlay; read at each press.
    /// The quick tap's window still follows overlayDelay, so a tap is Escape as before.
    var overlayEnabled: Bool {
        didSet { defaults.set(overlayEnabled, forKey: "overlay.enabled") }
    }
    /// The key held to move (left drag) or resize (right drag) the window under the mouse (card agent-bo-95422930).
    /// Never the zoom box's key: a pick of it is put back (`pilot set` refuses it first, Settings+Tiling).
    var dragModifier: DragModifier {
        didSet {
            if ZoomBoxKey.clash(dragModifier, zoom: false, other: zoomModifier) != nil { dragModifier = oldValue; return }
            defaults.set(dragModifier.rawValue, forKey: "windows.dragModifier")
            onDragModifierChange()
        }
    }
    /// The engine hands the running mouse tap the new modifiers here, the drag's and the zoom box's.
    @ObservationIgnored var onDragModifierChange: () -> Void = {}
    /// The zoom box's key (spec zoom-box): held with a left drag, it zooms the box drawn. Off until set (ADR 0020), and
    /// never the drag key: a pick of it is put back, as the drag key's of this one is.
    var zoomModifier: DragModifier {
        didSet {
            if ZoomBoxKey.clash(zoomModifier, zoom: true, other: dragModifier) != nil { zoomModifier = oldValue; return }
            defaults.set(zoomModifier.rawValue, forKey: ZoomBoxKey.modifierKey)
            onDragModifierChange()
        }
    }
    /// The apps where the zoom key and a drag reach the app, by bundle id (Sven, Q681): empty until changed.
    var zoomSkip: [String] {
        didSet {
            let kept = ZoomBoxKey.skip(zoomSkip)
            if kept != zoomSkip { zoomSkip = kept }
            defaults.set(kept, forKey: ZoomBoxKey.skipKey)
        }
    }
    /// Binds › Remote desktops: the apps Pilot steps back in, by bundle id. A change reaches the running tap at once.
    var stepBackApps: [String] {
        didSet {
            let kept = StepBackApps.apps(stepBackApps)
            if kept != stepBackApps { stepBackApps = kept }
            defaults.set(kept, forKey: StepBackApps.key)
            onStepBackAppsChange()
        }
    }
    @ObservationIgnored var onStepBackAppsChange: () -> Void = {}
    /// A zoom key saved as Hyper, from before it left the choices (Sven, 2026-12-23): the key it reads as is saved, and
    /// the tip naming it comes back, once; nil for any other. The main app's launch alone calls it.
    func settleZoomKey() -> String? {
        guard defaults.string(forKey: ZoomBoxKey.modifierKey) == DragModifier.hyper.rawValue else { return nil }
        defaults.set(zoomModifier.rawValue, forKey: ZoomBoxKey.modifierKey)
        return ZoomBoxKey.moved(to: zoomModifier)
    }
    /// A pick of the drag key (`zoom` false) or the zoom box's from `pilot set` or onboarding: the other's key is refused
    /// with the line naming it, as the page's pick is put back (the didSets).
    func pick(_ key: DragModifier, zoom: Bool) throws(ControlError) {
        if let refusal = ZoomBoxKey.clash(key, zoom: zoom, other: zoom ? dragModifier : zoomModifier) {
            throw ControlError(.badValue, refusal)
        }
        if zoom { zoomModifier = key } else { dragModifier = key }
    }
    /// Why Hyper+drag shows no selection pill (it moves windows); nil while the pill's tap may run.
    var pillBlocked: String? { SelectionPill.blocked(drag: dragModifier) }
    /// General's More pages switch: System in the sidebar (AppPage.isMorePage); MorePages reads it.
    var morePages: Bool {
        didSet { defaults.set(morePages, forKey: Self.morePagesKey) }
    }
    static let morePagesKey = "general.morePages"
    /// The app's own settings, on its own defaults; never a test's, so a test's switch shows nowhere else.
    static weak var live: PilotSettings?
    /// Off until switched on: a three-finger sideways swipe moves between workspaces (card agent-bo-95422973).
    var swipeWorkspaces: Bool {
        didSet {
            defaults.set(swipeWorkspaces, forKey: "windows.swipeWorkspaces")
            onSwipeWorkspacesChange()
        }
    }
    /// The engine starts or stops the gesture tap here.
    @ObservationIgnored var onSwipeWorkspacesChange: () -> Void = {}
    /// Tiling's Focus follows mouse (FocusFollowsMouseController): the window the pointer rests on takes focus.
    var focusFollowsMouse: Bool {
        didSet {
            defaults.set(focusFollowsMouse, forKey: Self.focusFollowsMouseKey)
            onFocusFollowsMouseChange()
        }
    }
    static let focusFollowsMouseKey = "tiling.focusFollowsMouse"
    /// The engine starts or stops its mouse tap here.
    @ObservationIgnored var onFocusFollowsMouseChange: () -> Void = {}

    /// Windows › Tiling's Tiling switch: on, Pilot's tiler lays windows out (layouts, workspaces, every tiler move); off, it
    /// never starts and no window is tiled, moved or resized by it. Off for a new install, on for one from before it.
    var tiling: Bool {
        didSet {
            guard tiling != oldValue else { return }
            defaults.set(tiling, forKey: Self.tilingKey)
            onTilingChange()
        }
    }
    static let tilingKey = "tiling.on"
    /// The engine starts or stops the tiler here.
    @ObservationIgnored var onTilingChange: () -> Void = {}

    /// The keyboard's own brightness keys change the focused window's screen through Pilot (Setup › Displays, card
    /// agent-bo-95423314); on at first. Off, macOS gets them as before.
    var brightnessKeys: Bool {
        didSet {
            defaults.set(brightnessKeys, forKey: "displays.brightnessKeys")
            ScreenBrightness.keysOn.store(brightnessKeys, ordering: .relaxed)
            if brightnessKeys, Engine.shared?.settings === self { ScreenBrightness.start() }
        }
    }
    /// The volume stays where it is when the output changes (OneVolume). On for every install (Sven, 2026-12-12).
    var oneVolume: Bool {
        didSet {
            defaults.set(oneVolume, forKey: Self.oneVolumeKey)
            if Engine.shared?.settings === self { OneVolume.shared.set(oneVolume) }
        }
    }
    static let oneVolumeKey = "sound.oneVolume"
    /// Off until set (ADR 0020): onboarding's Set up offers it (story 40; ClipBook's open at login, card agent-bo-95422770).
    /// A change applies at once, from Settings › General or onboarding.
    static let launchAtLoginDefault = false
    var launchAtLogin: Bool {
        // Kept in the defaults alone, so the rows that show it are told by hand.
        get {
            access(keyPath: \.launchAtLogin)
            return defaults.object(forKey: "launchAtLogin") as? Bool ?? Self.launchAtLoginDefault
        }
        set {
            withMutation(keyPath: \.launchAtLogin) { defaults.set(newValue, forKey: "launchAtLogin") }
            loginItem.apply(newValue)
        }
    }
    /// At launch: the login item matches the setting.
    func applyLaunchAtLogin() { loginItem.apply(launchAtLogin) }
    /// The actions "My own pick" lists, switched on in Binds › Overlay or the Binds editor. One set for every preset: a
    /// pick is an action, which shows with the key the active preset gives it. Stored, so Binds › Overlay's switches follow.
    var overlayPicks: Set<String> {
        didSet { defaults.set(overlayPicks.sorted(), forKey: "overlayPicks") }
    }
    /// Binds › Overlay's switch: the overlay turns to My own pick, from `shown` (what it shows now) with `action` in or out.
    func showInOverlay(_ action: String, _ on: Bool, shown: Set<String>) {
        mainApp?(on ? "add" : "remove", on ? ["overlay-picks", "--action", action] : ["overlay-picks", action])
        pick(OverlayPage.picks(switching: action, on: on, shown: shown))
    }
    /// The overlay lists `picks` alone (My own pick).
    func pickOverlay(_ picks: Set<String>) {
        if let mainApp {
            mainApp("remove", ["overlay-picks", "all"])
            for action in picks.sorted() { mainApp("add", ["overlay-picks", "--action", action]) }
        }
        pick(picks)
    }
    /// The Binds editor's In the overlay: the picks alone, whatever the overlay shows now (the verbs would turn it to My
    /// own pick). What changed is sent, not the picks whole, as the verbs change the main app's too.
    func editPicks(_ picks: Set<String>) {
        let changed = Dictionary(uniqueKeysWithValues: picks.symmetricDifference(overlayPicks).map { ($0, picks.contains($0)) })
        if let mainValue, !changed.isEmpty, let data = try? JSONEncoder().encode(changed) { mainValue(Self.picksKey, data) }
        overlayPicks = picks
    }
    @ObservationIgnored var mainValue = MainApp.changeRoute
    static let picksKey = "overlayPicks"
    /// The main app's: what the settings process changed in the picks (editPicks).
    func adoptPicks(_ data: Data) throws {
        let changed = try JSONDecoder().decode([String: Bool].self, from: data)
        overlayPicks = overlayPicks.filter { changed[$0] != false }.union(changed.filter(\.value).keys)
    }
    private func pick(_ picks: Set<String>) {
        overlayPicks = picks
        overlayMode = .pick
    }
}

struct Press: Identifiable, Sendable {
    let id = UUID()
    let time: Date
    let key: Key
    let action: String?
    let app: String
    var line: String { "\(key.label) → \(action ?? "unbound") in \(app)" }
}

/// Composition root: gate, tap, observers, secure input, the registry. One instance, owned by the app.
@Observable @MainActor
final class Engine {
    /// The one instance, so the app delegate can stop the tap and undo the Caps Lock remap at quit.
    /// Set at its init alone; a test sets its own back, since each suite's engine takes the place.
    static weak var shared: Engine?

    let settings = PilotSettings()
    let gate = AccessibilityGate()
    let observers = EngineObservers()
    let secureInput = SecureInputMonitor()
    let pilotSwitch: PilotSwitch
    let pilotBlock: PilotBlockStore
    /// Each workspace's Monitor pick (N7).
    let workspaceMonitors: WorkspaceMonitorStore
    let workspaceList: WorkspaceList
    let rescue: WindowRescue
    let layouts: WorkspaceLayouts
    let presets: WorkspacePresets
    let topBar: TopBarController
    /// Pilot's dock (spec pilot-dock): off by default.
    let dock: DockController
    /// The Window shelf on Stage workspaces (ADR 0015), its first place under the top bar's room and the outer gap.
    @ObservationIgnored private(set) lazy var shelf = WindowShelf(tiler: observers.tiler, tiling: { [tilingSwitch] in tilingSwitch.isOn },
                                                                  top: { [pilotBlock] name in
        let block = pilotBlock.block
        return CGFloat((block.topBar.first { $0.monitor == name }?.height ?? 0) + (block.gapsOn ? block.gaps.outer : 0))
    })
    /// The workspace overview (spec workspace-overview): made on its first press, nothing on screen until then.
    @ObservationIgnored private(set) lazy var overview = OverviewController(
        tiler: observers.tiler, names: { [presets] in presets.contents.name(for: $0) }, layout: { [layouts] in layouts.layout($0) },
        focusedWindow: { [observers] in observers.focusedWindowID.map(Int.init) })
    /// What the bar items draw from, for the macOS menu bar and the top bar alike (card agent-bo-95422911).
    let barSources: BarSources
    /// The dropdown's Tiling switch, kept here because the dropdown is made anew each time it opens.
    let tilingSwitch: TilingSwitch
    /// The Hyper key's switch (card agent-bo-95422986), on at every launch.
    let hyperSwitch: SessionSwitch
    /// The dropdown's Dictation switch, kept here so off then on brings back the key it had.
    @ObservationIgnored private(set) lazy var dictationSwitch = DictationKeySwitch(settings: settings)
    private(set) var registry = ActionRegistry()
    let binds = Binds()
    private let tap: HyperTap
    /// Hyper and the launcher while a password field has the keyboard and the tap is blind.
    let secureHotKeys: SecureHotKeys
    let hyperInFields: HyperInFields
    private let stepBack: StepBack
    /// Pilot steps back now, an app on its list in front: the menu bar icon says so.
    private(set) var isSteppedBack = false
    /// Lock keyboard for cleaning (Part 04): the tap takes every key until Esc held 3 s, Unlock or 2 minutes.
    let keyboardLock: KeyboardLockController
    /// Alt+drag (card agent-bo-95422930), armed with the binds while its modifier is not Off.
    private(set) var mouseTap: MouseDragTap
    /// Swipe between workspaces (card agent-bo-95422973), armed with the binds while it is on.
    private(set) var swipe = SwipeWorkspaces()
    @ObservationIgnored private(set) lazy var focusFollowsMouse = FocusFollowsMouseController(tiler: observers.tiler) { [observers] in observers.focusedWindowID }
    /// Hyper+scroll steps through workspaces (Omarchy ideas T2), armed with the binds, on only while Hyper is down.
    private let hyperScroll: HyperScroll
    /// A mouse's extra buttons as binds (Q184): Binds › Mouse's Learn, and the taps a mouse bind needs.
    let mouseButtons: MouseButtons
    /// Dictation's and Read aloud's models kept ready while either is used (extras-page T1).
    @ObservationIgnored private(set) lazy var speech = SpeechUpkeep(
        isOff: { SmallToolSettings.shared.hidden.contains($0.extra) },
        hasKey: { [settings, binds] tool in (tool == .dictation && settings.dictationKey != .off) || !binds.keyed.isDisjoint(with: tool.extra.starters) })
    /// The Ring menu (P74): the rings, and the one open while its trigger is held.
    let rings = RingController(store: RingStore())

    /// Bitwarden's unlock: no key reaches Pilot while Sven types his master password into bw (card agent-bo-95422814).
    func pauseKeyboard() { tap.pause(); hyperInFields.follow(); secureHotKeys.sync(); log.notice("tap paused") }
    func resumeKeyboard() { tap.resume(); hyperInFields.follow(); secureHotKeys.sync(); log.notice("tap resumed") }
    private let overlay = HyperOverlay()
    /// The actions holding Hyper shows now on any sublayer (Binds › Overlay's switches).
    func overlayShown() -> Set<String> {
        OverlayPage.shown(store: binds.store, actions: bindActions, mode: settings.overlayMode, presses: pressLog.counts?.counts ?? [:],
                          picks: settings.overlayPicks)
    }
    private let windowBorder = WindowBorderController()
    private let dropZone = DropZone()
    private let gapHandles = GapHandles()
    /// The binds that ran: the last ones, today's and how often each.
    let pressLog = PressLog()
    var today: TodayPresses { pressLog.today }
    var presses: [Press] { pressLog.recent }

    private(set) var hyperHeld = false
    /// Held actions by the key that ran them, ended when it comes up.
    @ObservationIgnored private var held: [Key: @MainActor () -> Void] = [:]
    private(set) var lastError: String?
    var mappingWritten: [KeyMappingEntry] { hyperInFields.written }
    var foreignMapping: [KeyMappingEntry] { hyperInFields.foreign }

    init() {
        tap = HyperTap(layer: HyperLayer(layerKeys: settings.layerKeys, quickTapEscape: settings.quickTapEscape))
        secureHotKeys = SecureHotKeys(tap: tap, registrar: CarbonHotKeys())
        hyperInFields = HyperInFields(tap: tap, hotKeys: secureHotKeys)
        stepBack = StepBack(tap: tap)
        keyboardLock = KeyboardLockController(tap: tap)
        mouseTap = MouseDragTap(modifier: { [settings] in settings.dragModifier }, layer: tap, tiler: observers.tiler)
        hyperScroll = HyperScroll(layer: tap)
        mouseButtons = MouseButtons(tap: tap)
        pilotSwitch = PilotSwitch()
        pilotBlock = PilotBlockStore(tiler: observers.tiler)
        workspaceMonitors = WorkspaceMonitorStore(tiler: observers.tiler, block: pilotBlock)
        workspaceList = WorkspaceList(tiler: observers.tiler, block: pilotBlock, monitors: workspaceMonitors)
        rescue = WindowRescue(tiler: observers.tiler)
        layouts = WorkspaceLayouts(observers: observers)
        presets = WorkspacePresets(observers: observers)
        presets.onSave = { [layouts] workspace, preset, auto in layouts.set(workspace, layouts.layout(workspace).saving(preset, auto: auto)) }
        presets.layoutRow = { [layouts] in layouts.layout($0) }
        tilingSwitch = TilingSwitch(observers.tiler, settings: settings)
        hyperSwitch = SessionSwitch { [tap, secureHotKeys, hyperInFields] on in
            // The settings process's tab bar cap and Home tile: Hyper is the main app's, which keeps it in no store.
            if PilotFolder.readOnly { return SettingsMirror.shared.hyperPressed(on) }
            tap.setHyper(on); hyperInFields.follow(); secureHotKeys.sync(); log.notice("Hyper key \(on ? "on" : "off", privacy: .public)")
        }
        barSources = BarSources(readings: BarReadings(sound: SetupSound(audio: CoreAudioSystem())), observers: observers, sampler: .shared,
                                keepAwake: .shared, timer: .shared, pilotTitle: { Engine.shared?.menuBarTitle ?? "–" },
                                pilotAlert: { Engine.shared?.gate.isTrusted == false }, dropdown: { Engine.shared?.dropdown ?? PilotDropdown.none })
        topBar = TopBarController(writeBars: { [pilotBlock] in try await pilotBlock.writeTopBar($0) },
                                  screens: { [strips = UserDefaults.pilot()] in TopBarScreens.measure(strips) }, panels: TopBarWindows(sources: barSources, store: .shared))
        // Items placed in both leave the macOS menu bar while the top bar is on (card agent-bo-95422910).
        BarItemsStore.shared.isTopBarOn = { [topBar] in topBar.isOn }
        topBar.switched = { BarItemsStore.shared.topBarSwitched($0) }
        let dockWindow = DockWindow()
        dock = DockController(writeRoom: { [pilotBlock] in try await pilotBlock.writeDock($0) }, panels: dockWindow)
        dockWindow.draw(dock, observers: observers, sources: barSources)
        // Each monitor shows the dock of the workspace on it (DockSettings.byWorkspace), as the tiler says which that is.
        observers.tiler.onFocused = { [dock] in dock.land(on: $0) }
        observers.tiler.onVisible = { [dock] in dock.see($0) }
        // Deleting a workspace closes its number (Sven's Q233): what is tied to a number follows it.
        workspaceList.follow(presets: presets, layouts: layouts, wallpaper: .shared, dock: dock)
        workspaceList.closeGaps()
        ExtensionBar.shared.shows = { BarItemsStore.shared.shows(extension: $0, in: $1) }
        registerActions()
        wireRings()
        _ = DriveModule.catalogue   // read now, never on the first press of a catalogue bind inside the tap
        binds.onChange = { [unowned self] in
            // Hold after is in rings.json, and times every held button; a ring's own key shows it at once.
            if binds.store.opensRings { rings.store.loadOnce() }
            armMouseButtons()
            secureHotKeys.sync()
        }
        binds.onKeyed = { SmallToolSettings.shared.keyed($0) }
        secureHotKeys.isFull = { [settings] in settings.hyperInFields }
        hyperInFields.isOn = { [settings] in settings.hyperInFields }
        hyperInFields.layerKeys = { [settings] in settings.layerKeys }
        hyperInFields.swaps = { [settings] in settings.keySwaps }
        hyperInFields.isSecure = { [secureInput] in secureInput.isActive }
        hyperInFields.onWrite = { [unowned self] wrote in
            if !wrote { lastError = Self.mappingFailed } else if lastError == Self.mappingFailed { lastError = nil }
        }
        secureHotKeys.binds = { [binds] in binds.store.binds.filter { binds.table.runs($0.key) } }
        let myBinds = MyBinds.preset(registry: registry.defaults)
        AbilitySettings.shared.seed(existingUser: Binds.ranBefore)
        AbilitySettings.shared.leaveExtras()
        // A new install starts with no mouse binds at all (Sven, Q251): every button stays the app's own until bound.
        binds.load(presets: PilotDefault.tables(myBinds: myBinds), actions: Array(registry.actions.keys))
        // rings.json from before version 4, or none: Mouse 4's hold opens This window, once (Q194); a new install binds no
        // mouse button. Once a store, by its mark, so no later launch reads the file for it.
        if !Install.isNew, !PilotFolder.readOnly, rings.store.settledVersion < Rings.version {
            rings.store.loadOnce()
            if rings.store.lastError == nil, binds.lastError == nil {
                if rings.store.upgraded { binds.addRingHold() }
                rings.store.settledVersion = Rings.version
            }
        }
        for id in Set(PilotDefault.binds.keys).union(PilotDefault.easy.keys).union(PilotDefault.complex.keys).union(MyBinds.extras.keys) where action(id) == nil {
            log.error("binds: a preset names \(LinkToken.redact(id), privacy: .public), which no action has")
        }
        // Pilot owns every Hyper key (card agent-bo-95422751): a key with a bind runs it, whatever the preset. App binds
        // (story 143) stay in binds.json but are not acted on while per-app binds are parked (parked/per-app-binds).
        // Asked inside the tap callback, on the tap thread: the copy of the store Binds keeps, never the store itself.
        tap.isBound = { @Sendable [table = binds.table] key in table.runs(key) }
        binds.table.set(keyBinds: pilotSwitch.isOn)
        // A new layer key takes effect at once, from whichever page changed it.
        settings.onLayerKeyChange = { [unowned self] in settingsChanged() }
        settings.onKeySwapsChange = { [unowned self] in if tap.isRunning { applyLayerKey() } }
        settings.onQuickTapChange = { [unowned self] in tap.update(layerKeys: settings.layerKeys, quickTapEscape: settings.quickTapEscape) }
        settings.onHyperInFieldsChange = { [hyperInFields, secureHotKeys] in hyperInFields.follow(); secureHotKeys.sync() }
        stepBack.apps = { [settings] in settings.stepBackApps }
        settings.onStepBackAppsChange = { [unowned self] in if tap.isRunning { stepBack.follow() } }
        tap.onStepBack = hopping { [unowned self] in
            isSteppedBack = tap.isSteppedBack
            hyperInFields.follow()
            secureHotKeys.sync()
            log.notice("\(self.isSteppedBack ? "stepped back: every key goes to the app in front" : "stepped in again", privacy: .public)")
        }
        settings.onDragModifierChange = { [unowned self] in
            armPointerTaps()
            // The zoom box switched off (Extras): a box being drawn or a zoom still up goes with its key.
            if settings.zoomModifier == .off { ZoomBox.shared.cancel(); ZoomBox.shared.zoomOut() }
        }
        let followDictationKey = { [unowned self] in tap.update(dictationKey: settings.dictationKey, mode: settings.dictationKeyMode) }
        followDictationKey()
        settings.onDictationKeyChange = { [unowned self] in
            followDictationKey()
            if settings.dictationKey != .off { SmallToolSettings.shared.offer(.dictation) }
        }
        settings.onOverlayDelayChange = { [unowned self] in tap.update(quickTapWindow: HoldOverlay.quickTapWindow(delay: settings.overlayDelay)) }
        settings.onOverlayDelayChange()
        settings.onSwipeWorkspacesChange = { [unowned self] in armPointerTaps() }
        settings.onFocusFollowsMouseChange = { [unowned self] in armFocusFollowsMouse() }
        // Tiling's switch, from its page, the dropdown or `pilot set tiling.on`: on starts the tiler, off stops it and puts
        // every parked window back on screen.
        settings.onTilingChange = { [unowned self] in
            tilingSwitch.follow(settings.tiling)
            armFocusFollowsMouse()
            wslog.notice("tiling \(self.settings.tiling ? "on" : "off", privacy: .public)")
            guard !settings.tiling else { return startTiler() }
            observers.tiler.stopEngine()
            // A shown Window shelf goes: it refreshes on the tiler's events, and a stopped tiler sends none.
            if started { shelf.stop(); shelf.start() }
        }
        observers.tiler.isWanted = { [settings] in settings.tiling }
        let stepWorkspace = { [unowned self] (fire: WorkspaceSwipe.Fire) in _ = action(fire == .next ? "workspaces.next" : "workspaces.previous")?.run() }
        swipe.onSwipe = stepWorkspace
        hyperScroll.onStep = stepWorkspace
        // Spec scrolling-layout T12: Hyper + a sideways scroll is Hyper+← → a step at a time, so a strip moves a column.
        hyperScroll.onSideways = { [unowned self] fire in _ = action(fire == .next ? "windows.focusRight" : "windows.focusLeft")?.run() }
        pressLog.app = { [observers] in observers.focusedApp?.localizedName ?? NSWorkspace.shared.frontmostApplication?.localizedName ?? "?" }
        pressLog.load()
        overlay.rows = { [unowned self] page in
            OverlayPage.rows(store: binds.store, actions: bindActions, sublayer: page, mode: settings.overlayMode,
                             presses: pressLog.counts?.counts ?? [:], picks: settings.overlayPicks)
        }
        overlay.delay = { [unowned self] in settings.overlayDelay }
        overlay.enabled = { [unowned self] in settings.overlayEnabled }
        // The tap's hooks run inside its callback, on the tap thread: each one here goes on to the main queue (hopping),
        // or reads only what is safe off the main thread.
        tap.onModifiers = hopping { [unowned self] held in overlay.modifiers(held) }
        tap.onKey = hopping { [unowned self] in overlay.key() }
        tap.onTyped = { @Sendable [keywords = SnippetLibrary.shared.keywords] in keywords.typed($0, $1()) }
        // The drag tap's press tap goes on for Hyper on its own thread at once, never a main turn late.
        nonisolated(unsafe) let layerChanged = hopping { [unowned self] (down: Bool) in
            // The page Shift or Ctrl already held names, read once as the layer goes down.
            overlay.layer(down: down, held: tap.sublayer(flags: CGEventSource.flagsState(.hidSystemState).rawValue))
            hyperHeld = down
            hyperScroll.hyper(down)
            SelectionTools.shared.hyper(down)
            secureHotKeys.follow()
            if !down { hyperInFields.follow() }
            log.debug("Hyper \(down ? "on" : "off", privacy: .public)")
        }
        tap.onLayerChange = { @Sendable [gate = mouseTap.gate] down in
            gate.hyper(down)
            layerChanged(down)
        }
        tap.onRun = { @Sendable [unowned self] key, autorepeat in
            // The key-down's time, read inside the callback while the event is still the tap's.
            let pressedAt = autorepeat ? nil : HyperTap.keyDownTime, unseen = tap.isUnseen
            onMain { [unowned self] in run(key, autorepeat: autorepeat, pressedAt: pressedAt, unseen: unseen) }
        }
        tap.onRelease = hopping { [unowned self] key in held.removeValue(forKey: key)?() }
        // The same actions the dictation binds run (Q224).
        tap.onDictationKey = hopping { [unowned self] decision in
            switch decision {
            case .toggle: action(DictationModule.toggleID)?.run()
            case .hold(let down): action(DictationModule.holdID)?.hold?(down)
            case .none, .arm: break
            }
        }
        tap.clickedWithin = HyperTap.hidClickedWithin
        tap.onEscape = hopping { TilerDrag.escape() }
        // Esc cancels Pilot's own take as its pill's ✕ does, the words kept for Undo.
        let dictation = PilotDictation.shared
        handKeys = { [weak tap] in tap?.handKeys() }
        tap.onSwitcherLetGo = hopping { switcherLetGo() }
        tap.onMinimiseKey = hopping { focusedMayMinimise() }
        dictation.last.world.touches = { [weak tap] in tap?.touchesNow() }
        dictation.onLive = { [unowned self] live in
            tap.cancelsDictationOnEscape = live
            if live { speech.used(.dictation) }
        }
        tap.onDictationEscape = hopping { dictation.cancel() }
        // Return ends a scrolling capture and keeps what it caught, Esc throws it away, whichever app is in front; after
        // the tap's callback, as ending hides its panels.
        ScrollCapture.onWatching = { [weak tap] capture in
            tap?.endScrollCapture = capture.map { capture in hopping { capture.end() } }
            tap?.cancelScrollCapture = capture.map { capture in hopping { capture.cancel() } }
        }
        // Esc zooms out of a zoom box, whichever app is in front; in a password field through a registered Escape.
        ZoomBox.onZoomed = { [weak tap, secureHotKeys] end in
            tap?.endZoom = end.map(hopping)
            secureHotKeys.zoomEscape = end
        }
        // Space freezes a live zoom box into a still to draw on, whichever app is in front.
        ZoomBox.onLive = { [weak tap] freeze in tap?.freezeZoom = freeze.map(hopping) }
        // Esc cancels a recording's count down, whichever app is in front.
        Recorder.shared.onCounting = { [weak tap] cancel in tap?.cancelCountdown = cancel.map { cancel in hopping { MainActor.assumeIsolated { cancel() } } } }
        // Esc cancels Talk and mark up, what was said and drawn kept for Undo.
        TalkMarkup.shared.onLive = { [weak tap] cancel in tap?.cancelTalk = cancel.map { cancel in hopping { MainActor.assumeIsolated { cancel() } } } }
        tap.onUnbound = { @Sendable [unowned self] key, autorepeat in
            guard !autorepeat else { return }
            let unseen = tap.isUnseen
            onMain { [unowned self] in pressLog.unbound(key, unseen: unseen) }
        }
        tap.onPaste = hopping { ClipboardHistory.shared.pasted() }
        FinderCut.on.store(FileSearchSettings.shared.finderCut, ordering: .relaxed)
        tap.takeKey = FinderCut.take
        ScreenBrightness.keysOn.store(settings.brightnessKeys, ordering: .relaxed)
        tap.onBrightness = ScreenBrightness.key
        // Off the tap callback: the IOHIDSystem round trip is no work for the hot path.
        tap.onToggleCapsLock = hopping {
            if let on = CapsLockRemap.toggleCapsLockState() { log.notice("Shift+Caps Lock: Caps Lock \(on ? "on" : "off", privacy: .public)") }
            else { log.error("Shift+Caps Lock: could not reach IOHIDSystem") }
        }
        tap.isLayerKeyDown = HyperTap.hidKeyState
        tap.modifiersNow = HyperTap.sessionModifiers
        Post.before = { [secureHotKeys] in secureHotKeys.stepAside(for: $0) }
        tap.onOtherControl = hopping { [unowned self] in secureHotKeys.follow() }
        tap.onFieldModifiers = hopping { [unowned self] in secureHotKeys.modifiersChanged() }
        tap.onFieldTap = hopping { [unowned self] from, to in secureHotKeys.quickTapped(from: from, to: to) }
        secureHotKeys.sinceLastKey = HyperTap.hidSinceLastKey
        secureHotKeys.onEarly = { [unowned self] in secureInput.look() }
        keyboardLock.secureInput = { [unowned self] in secureInput.isActiveNow() }
        secureInput.onChange = { [unowned self] on in
            if on, tap.controlIsHyper == nil { tap.mayHaveLostRelease() }
            if on { keyboardLock.secureInputCameOn() }
            tap.setSecureInput(on)
            secureHotKeys.secureInputChanged()
            hyperInFields.follow()
        }
        // A modifier going down still reaches the tap in a password field: the shortcuts are in place before the key after it.
        tap.onSecureInput = hopping { [unowned self] in secureInput.look() }
        tap.onTapDisabled = hopping { [unowned self] reason in
            // Keys went past the tap meanwhile, so the overlay may have missed its closing key.
            overlay.key()
            log.error("tap disabled by macOS (\(reason, privacy: .public)), re-enabled")
            // A tap of a process macOS stopped trusting times out on every event: the grant is read again.
            if reason == "timeout" { gate.check() }
        }
        gate.onGranted = { [unowned self] in started ? accessibilityBack() : start() }
        gate.onRevoked = { [unowned self] in accessibilityLost() }
        pilotSwitch.onBinds = { [unowned self] on in
            binds.table.set(keyBinds: on)
            bindSwitchesChanged()
        }
        followObservers()
        Self.shared = self
    }

    /// Called from didFinishLaunching, never from init: init runs inside SwiftUI's first graph update, where a new
    /// hosting view (a HUD tip) aborts the app. Trusted: everything starts. Not trusted: onboarding asks, and the
    /// grant starts it.
    func launch() {
        secureInput.onTip = { [unowned self] text in
            guard !hyperWorksInFields else { return }
            log.notice("secure input: \(text, privacy: .public)")
            HUD.tip(text, seconds: 5)
        }
        secureInput.offersPassword = { [unowned self] in isListed(HomeProblems.passwordAction) }
        tap.setSecureInput(secureInput.isActive)
        settings.applyLaunchAtLogin()
        if let tip = settings.settleZoomKey() {
            log.notice("zoom box: \(tip, privacy: .public)")
            HUD.tip(tip, seconds: 6)
        }
        // Clipboard off: its history opens only to drop what is due, then closes; on, the engine's start opens it.
        if !SessionSwitch.clipboard.isOn { ClipboardHistory.shared.pruneWhileOff() }
        SnippetLibrary.shared.start()
        // Made now so a script can read it before its first link (LinkToken).
        if (try? LinkToken.standard.value()) == nil { log.error("link token: could not write \(LinkToken.standard.url.path, privacy: .public)") }
        // A launch probe never starts the engine, whatever the launching terminal is trusted for (off-until-onboarding T4).
        if LaunchProbe.isOn { LaunchProbe.skipped("engine (Accessibility)") } else if gate.isTrusted { start() } else { gate.startPolling() }
        // Reminders need no Accessibility either; one missed while Pilot was off shows now.
        ReminderScheduler.shared.start()
        // The bar needs no Accessibility: it comes back at launch if it was left on.
        topBar.start()
        MemoryLog.started(.topBar)
        dock.start()
        MemoryLog.started(.dock)
        // Before anything pastes: "my clipboard" in a take means a copy he made while Pilot ran.
        PasteBack.begin(on: .general) { ClipboardHistory.shared.settings.capture.ignoredApps }
        // Sound a take turned down before Pilot and its helper both died; nothing otherwise.
        PilotDictation.shared.soundBack()
        // The speech models of the tools in use, compiled for a new pilot-dictate a minute in, so the first dictation after
        // an update has its own, and again every 10 minutes: a full disk makes macOS take a compile at any time, and Pilot
        // runs for days (a take waited 187 s for one gone 80 minutes earlier, 2026-12-23). A look reads a stamp and counts
        // files, off the main thread; with no tool in use there is none.
        speech.start()
        MemoryLog.started(.speech)
        // Then, whoever dictates or not, the takes a quit left while the model loaded, written down into Recent takes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [speech] in
            Task {
                await speech.look()
                PilotDictation.shared.collectKept(audio: true)
            }
        }
    }

    /// Once, when Accessibility is granted: the window observers start with what reads them (wantsObservers), the
    /// clipboard as its switch says.
    private func start() {
        guard !started, !LaunchProbe.isOn else { return }
        started = true
        // The key tap before everything else (lean audit: about 0.14 s sooner): a key pressed while the rest starts waits
        // in the tap for its bind rather than reaching the front app. The tap's callback runs on this main run loop, so
        // no bind runs before start() returns; the pointer taps wait for the observers and the desktop they act on.
        let keysArmed = armKeys()
        MemoryLog.started(.keys)
        gate.watchForRevoke()
        observers.onFocusedWindow = { [windowBorder] in
            windowBorder.update($0)
            DefocusController.shared.update($0)
        }
        observers.drag.border = { [windowBorder] in windowBorder.lend($0, revoke: $1) }
        observers.drag.giveBack = { [windowBorder] in windowBorder.giveBack() }
        windowBorder.start()
        DefocusController.shared.start()
        TilerDropZone.show = { [dropZone] in dropZone.update($0, below: $1) }
        mouseTap.outline = { [dropZone] in dropZone.update($0, below: nil) }
        mouseTap.openFiles = { FileActionsMenu.open($0, at: $1) }
        // Hyper + right-click on a file opens its file ring unless Extras › Rings says List (spec better-rings, Q2).
        FileActionsMenu.ring = { [rings] urls in rings.store.rings.rightClick == .ring && rings.showFiles(urls) }
        mouseTap.widgets = .init(over: { WidgetDesk.shared.over($0) }, grab: { WidgetDesk.shared.grab(at: $0, resize: $1) }, drag: { WidgetDesk.shared.drag(to: $0) },
                                 drop: { WidgetDesk.shared.drop() }, menu: { WidgetDesk.shared.openMenu(at: $0) },
                                 cancel: { WidgetDesk.shared.cancelGrab() })
        WidgetDesk.shared.shownChanged = { [mouseTap] in mouseTap.widgetsShown = $0 }
        mouseTap.zoom = .init(modifier: { [settings] in settings.zoomModifier }, skip: { [settings] in settings.zoomSkip },
                              begin: { ZoomBox.shared.begin($0) }, drag: { ZoomBox.shared.drag($0) }, end: { ZoomBox.shared.end($0) },
                              cancel: { ZoomBox.shared.cancel() }, covers: { ZoomBox.shared.covers($0) })
        TilerGaps.show = { [gapHandles] in gapHandles.update($0) }
        syncObservers()
        MemoryLog.started(.observers)
        startTiler()
        armFocusFollowsMouse()
        MemoryLog.started(.tiler)
        // The desktop's widgets (ADR 0016): nothing is armed while none is placed.
        WidgetDesk.shared.askTrust = { id in
            // Read first: the page may be open on an older read that does not know this widget.
            WidgetsPageModel.shared.reload()
            WidgetsPageModel.shared.asking = id
            AppWindowController.shared.open(AppPlace(.widgets))
        }
        // Remove from Home (its right-click) and a desktop widget's menu: the Widgets page acts and says so.
        WidgetDesk.shared.removePlacement = { WidgetsPageModel.shared.remove(id: $0) }
        WidgetDesk.shared.placementMenu = { id in let menu = WidgetsPageModel.shared.menu(for: id); return (WidgetFolder.sections(id) + menu.sections, menu.checked) }
        // Edit widget from its right-click: the Widgets page opens on that placement's sheet.
        WidgetDesk.shared.editPlacement = { id in
            WidgetsPageModel.shared.reload()
            WidgetsPageModel.shared.editing = id
            AppWindowController.shared.open(AppPlace(.widgets))
        }
        WidgetDesk.shared.start(tiler: observers.tiler)
        MemoryLog.started(.widgets)
        shelf.start()
        presets.start()
        MemoryLog.started(.shelf)
        // Desktop › Wallpapers per workspace (Q333): a switch puts a workspace's own image, or the screen's own again, on its screen.
        observers.tiler.onWorkspaceShown = { [tiler = observers.tiler] workspace, previous, display in
            WallpaperSwitch.workspaceShown(workspace, after: previous, display: display)
            // An unpinned tiled note goes and comes with the workspace it was tiled on.
            if let monitor = tiler.perMonitor.first(where: { $0.workspace == workspace })?.monitorName {
                NotesPanel.shared.workspaceShown(workspace, on: monitor)
            }
        }
        WallpaperSettings.shared.shownWorkspace = { [tiler = observers.tiler] display in tiler.perMonitor.first { $0.displayUUID == display }?.workspace }
        pilotBlock.carryYabaiFloats()
        ClipboardHistory.shared.start(recording: SessionSwitch.clipboard.isOn)
        MemoryLog.started(.clipboardStore)
        log.notice("engine started, layer keys \(self.settings.layerKeys.rawValues, privacy: .public)")
        if keysArmed { armPointerTaps() }
        MemoryLog.started(.engine)
        // A grant after the launch's lines: Accessibility's starters say what they did now.
        if Starts.launched { Starts.log(self, accessibilityOnly: true) }
    }
    private(set) var started = false

    /// The tap and the layer key, only while Key binds (the on/off switch) or the launcher is on.
    private func armBinds() {
        if armKeys() { armPointerTaps() }
    }

    /// A bind's key went down (tap.onRun), on the main thread after the tap's callback: its action runs, with
    /// `HyperTap.pressedAt` set to the key-down's time meanwhile. A bind runs while Key binds is on; with it off, only the
    /// launcher's does (Open question 4 of spec pilot-ui-redesign, BindTable.runs), and the Launcher switch decides
    /// whether it opens. `unseen`: pressed in a password field (HyperTap.isUnseen), so nothing here names the key.
    private func run(_ key: Key, autorepeat: Bool, pressedAt: TimeInterval?, unseen: Bool) {
        guard binds.table.runs(key), let id = binds.store.action(for: key), let action = self.action(id) else { return }
        if autorepeat && !action.repeats { return }
        // A small tool switched off (spec extras-page): its key says so and offers Turn on.
        if let tool = SmallToolSettings.shared.hiding(id) {
            if !autorepeat { HUD.offTip(tool, unseen: unseen) }
            return
        }
        // The Launcher switch off (spec pilot-ui-redesign T4): its key opens nothing and a tip offers Turn on; the
        // menus other actions open still do.
        if id == Dropdown.launcherAction, !SessionSwitch.launcher.isOn {
            if !autorepeat {
                HUD.tip("The launcher is off", seconds: 8, action: HUD.TipAction(title: "Turn on") { SessionSwitch.launcher.set(true) })
            }
            return
        }
        pressLog.ran(key, id: id, label: action.label, autorepeat: autorepeat, unseen: unseen)
        if action.module != .dictation { tap.touched() }
        HyperTap.pressedAt = pressedAt
        defer { HyperTap.pressedAt = nil }
        // The press names itself to what it opens (RunCaller): "terminal → … opened via Mouse 3".
        RunCaller.with(unseen ? "a shortcut" : key.label) {
            if let hold = action.hold {
                held[key] = { hold(false) }
                hold(true)
            } else {
                action.run()
            }
        }
    }

    /// The key tap runs while Key binds or the launcher is on (Open question 4, independent switches).
    var wantsTap: Bool { pilotSwitch.isOn || SessionSwitch.launcher.isOn }
    /// The pointer taps and mouse binds run with Key binds alone.
    var pointersArmed: Bool { tap.isRunning && pilotSwitch.isOn }

    /// Key binds or the launcher switched (spec pilot-ui-redesign T4): both off is today's off, Caps Lock itself again.
    func bindSwitchesChanged() {
        guard wantsTap else { return disarmBinds() }
        if tap.isRunning { armPointerTaps(); secureHotKeys.sync() } else { armBinds() }
    }

    /// The key tap and the layer key; false when they were left as they are (not started, already on, or switched off).
    private func armKeys() -> Bool {
        guard started, gate.isTrusted, !tap.isRunning else { return false }
        guard wantsTap else { log.notice("binds not armed: Key binds and the launcher are off"); return false }
        applyLayerKey()
        do { try tap.start(); log.notice("tap installed") } catch { lastError = "Could not install the keyboard tap."; log.error("tap creation failed") }
        // The 1 s secure-input check runs with the tap alone: it tells the tap a password field has the keyboard.
        secureInput.refresh()
        secureInput.start()
        tap.setSecureInput(secureInput.isActive)
        secureHotKeys.sync()
        hyperInFields.follow()
        stepBack.start()
        return true
    }

    /// The mouse tap runs while the binds are armed, on all the time with a drag modifier or the zoom box's key picked and
    /// else only while Hyper is held (Hyper + right-click on a file, story 199); the swipe's while it is on; Defocus's shake tap, the
    /// Hyper+scroll tap and the selection pill's with the binds.
    /// Key binds off keeps the key tap for the launcher alone: these stay off then.
    private func armPointerTaps() {
        let binding = pointersArmed
        mouseTap.dragging = settings.dragModifier != .off || settings.zoomModifier != .off
        if binding { mouseTap.start() } else { mouseTap.stop() }
        hyperScroll.arm(binding)
        // Hyper+drag moves windows while Hyper is the drag key, so the pill's tap stays off then.
        SelectionTools.shared.arm(binding && settings.pillBlocked == nil, layer: tap)
        swipe.update(on: binding && settings.swipeWorkspaces)
        DefocusController.shared.arm(binding)
        armMouseButtons()
    }

    /// Focus follows mouse's tap runs with its switch while Tiling is on, binds or not: the tiler focuses.
    private func armFocusFollowsMouse() {
        focusFollowsMouse.arm(started && gate.isTrusted && settings.tiling && settings.focusFollowsMouse)
    }

    /// Accessibility taken away while the engine runs: a key or pointer tap of a process macOS no longer trusts holds each
    /// event until its timeout and has what it passes on refused ("Sender is prohibited from synthesizing events"), which
    /// froze every key and click on Sven's Mac until Pilot quit (2026-12-04). Every tap goes now and Caps Lock is itself
    /// again; the grant coming back arms them (accessibilityBack).
    private func accessibilityLost() {
        guard started else { return }
        log.error("Accessibility lost: every key and pointer tap is off until it is granted again")
        disarmBinds()
        armFocusFollowsMouse()
    }

    private func accessibilityBack() {
        log.notice("Accessibility granted again: taps armed")
        bindSwitchesChanged()
        armFocusFollowsMouse()
    }

    private func armMouseButtons() {
        mouseButtons.arm(running: pointersArmed, binds: binds.store.mouseBinds)
    }

    /// The switch's off, and quit: no tap, Caps Lock is Caps Lock again (or whatever Karabiner makes it) and swapped
    /// keys are themselves.
    private func disarmBinds() {
        // Sent as Control, the Hyper key is itself again before the tap and its shortcuts go.
        if tap.controlIsHyper != nil { hyperInFields.unmap() }
        tap.stop()
        stepBack.stop()
        secureHotKeys.sync()
        secureInput.stop()
        armPointerTaps()
        hyperInFields.unmap()
    }

    /// Pilot's tiler with Pilot's settings: at launch, and Home's and the dropdown's Restart. Windows a crash left off
    /// screen come back first, once no other tiler runs (card agent-bo-95422999, AC5). Only while Tiling's switch is on
    /// (TilerService.isWanted), and once Accessibility started the engine; a sandbox's stand-in starts without it.
    func startTiler() {
        guard started || !observers.tiler.engine.movesRealWindows else { return }
        Task { [tiler = observers.tiler, pilotBlock, rescue] in
            await tiler.startEngine({ tiler.tilerSettings(pilotBlock.block) }, beforeStart: { rescue.bringBackQuietly() })
        }
    }

    /// The window observers run only while something reads them (off-until-onboarding T4, Sven W156 Q437): Tiling (focus
    /// follows mouse, the tiler's writes), the window border and Defocus (each read of the focused window), Pilot's dock
    /// (its front app) and a shown Focused app item (its app and title). Window binds ask Accessibility themselves.
    var wantsObservers: Bool {
        settings.tiling || Look.shared.windowBorder || DefocusController.shared.on || dock.isOn
            || [BarPlace.topBar, .menuBar].contains { BarItemsStore.shared.shows(.focusedApp, in: $0) }
    }

    /// Starts or stops the window observers as wantsObservers says, from now on: once Accessibility started the engine,
    /// or with a sandbox host's stand-in (EngineObservers.isStandIn).
    private func followObservers() {
        withObservationTracking { _ = wantsObservers } onChange: { [weak self] in
            Task { @MainActor in self?.followObservers() }
        }
        syncObservers()
    }

    func syncObservers() {
        guard started || observers.isStandIn else { return }
        if wantsObservers { observers.start() } else { observers.stop() }
    }

    /// Home's and the dropdown's Needs you: the tiler counts as missing only while tiling is meant to be on.
    var tilerFine: Bool { !settings.tiling || observers.tiler.isAnswering }

    func quit() {
        // Every window the engine parked goes back on screen.
        shelf.stop()
        observers.tiler.stopEngine()
        disarmBinds()
        pressLog.saveIfWaiting()
        LateSave.finish()
    }

    /// The tap is installed: Hyper and every bind work. The settings process arms none: it shows the main app's.
    var bindsArmed: Bool { mainArmed ?? tap.isRunning }
    /// The main app's key engine, in the settings process (`status --part engine`); nil in the main app.
    var mainArmed: Bool?

    /// The settings process's: the presses as the main app last wrote them (it writes 2 s after a press), so Home and
    /// Binds' Used today count its presses.
    func readTodayAgain() {
        guard PilotFolder.readOnly else { return }
        pressLog.readTodayAgain()
    }

    /// The `n` actions run most of all time, most first, ties by name (TodayPresses.top's order); from the counts the
    /// overlay's most used reads, empty when their file could not be read.
    func topPresses(_ n: Int) -> [(action: String, count: Int)] {
        (pressLog.counts?.counts ?? [:]).sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(n).map { ($0.key, $0.value) }
    }

    /// Home's Needs you, as Home and the dropdown list it.
    var homeProblems: [HomeProblems.Problem] {
        homeProblems(secureInput: secureInput.holder)
    }

    /// As above with `secureInput` as its holder: the dropdown keeps the one it opened with, as taking the keyboard from
    /// the password field may turn secure input off while its Make a password is reached for.
    func homeProblems(secureInput holder: SecureInputHolder?) -> [HomeProblems.Problem] {
        HomeProblems.list(accessibilityGranted: gate.isTrusted, secureInput: holder, tilerRunning: tilerFine,
                          lastError: lastError, password: isListed(HomeProblems.passwordAction), hyperWorks: hyperWorksInFields)
    }

    /// Hyper is taken on while a password field has the keyboard (SecureHotKeys): its switch is on, and a Hyper key can be
    /// (HyperAsControl).
    var hyperWorksInFields: Bool { hyperInFields.control != nil }
    /// A password field has the keyboard and Hyper is not taken on there: none of its binds runs from it until it lets go.
    var hyperWaits: Bool { secureInput.isActive && !hyperWorksInFields }

    #if DEBUG
    /// The renders' sample presses, newest first.
    func seedPresses(_ list: [(Key, String)]) {
        pressLog.seed(list)
    }

    /// The renders' day of presses, in place of the one saved on this Mac.
    func seedToday(_ presses: TodayPresses) { pressLog.seed(today: presses) }
    func seedCounts(_ counts: [String: Int]) { pressLog.seed(counts: counts) }
    #endif

    /// Settings changed: re-arm the tap and Pilot's key mapping.
    func settingsChanged() {
        tap.update(layerKeys: settings.layerKeys, quickTapEscape: settings.quickTapEscape)
        secureHotKeys.sync()
        if tap.isRunning { applyLayerKey() }
    }

    private static let mappingFailed = "Pilot could not set up your Hyper key."

    /// The layer keys' conflict tip, and Pilot's one mapping set written: Caps Lock to F18 (a modifier layer key needs
    /// none) and the swaps. Never fights another tool's mapping.
    private func applyLayerKey() {
        let keys = settings.layerKeys
        let mapping = hyperInFields.current(), own = hyperInFields.own
        if let mapping, RemapConflict.exists(layerKeys: keys, userKeyMapping: mapping, own: own) {
            let text = RemapConflict.tip(for: keys)
            log.notice("conflict: \(text, privacy: .public)")
            HUD.tip(text)
        }
        // Written over a fresh read when this one failed.
        hyperInFields.write(over: mapping)
        for swap in settings.keySwaps {
            if let problem = swap.problem(layerKeys: keys, foreign: foreignMapping) { log.notice("swap \(swap.word, privacy: .public) not applied: \(problem, privacy: .public)") }
        }
    }

    private func registerActions() {
        // The engine's own actions. Other modules register theirs the same way: id, label, default key, tier.
        // The cheat sheet is the menu's Learn → Keybindings, every bind, Return runs one (story 27).
        try? registry.register(Action(id: "engine.sheet", label: "Keybindings", module: .engine, defaultKey: Key("c")) {
            PilotMenu.shared.toggle(branch: .keybindings)
        })
        try? registry.register(Action(id: "engine.openWindow", label: "Open Pilot", module: .engine) {
            AppWindowController.shared.open()
        })
        TopBarController.register(into: &registry, bar: topBar)
        // Unbound by default. Off, only a plain-combo bind of it still fires, so turning Hyper back on never needs Hyper.
        try? registry.register(Action(id: "engine.hyper", label: "Hyper key on or off", module: .engine) { [unowned self] in
            hyperSwitch.toggle()
        })
        // General's and Home's buttons, so the pilot command reaches them (CLI W2): unbound.
        try? registry.register(Action(id: "engine.restartTiler", label: "Restart Pilot's tiler", module: .engine) { [unowned self] in
            startTiler()
        })
        try? registry.register(Action(id: "engine.grantAccessibility", label: "Allow \(AccessPage.current.name)", module: .engine,
                                    keywords: (["grant"] + AccessPage.current.otherNames).joined(separator: " ")) { [unowned self] in
            gate.request()
        })
        KeyboardLockController.register(into: &registry, lock: keyboardLock)
        try? registry.register(Action(id: "system.openFullDiskAccess", label: "Open Full Disk Access settings", module: .system) {
            SystemModule.openFullDiskAccess()
        })
        // The dropdown's Tiling switch, one action a side so a run never flips it blind.
        for on in [true, false] {
            try? registry.register(Action(id: on ? "engine.tilingOn" : "engine.tilingOff", label: on ? "Turn tiling on" : "Turn tiling off",
                                          module: .engine) { [unowned self] in
                settings.tiling = on
            })
        }
        try? registry.register(Action(id: "engine.support", label: "Support Pilot", module: .engine) {
            NSWorkspace.shared.openShowing(GeneralPage.supportURL)
        })
        // Send feedback (card agent-bo-95423195): unbound; the menu finds both by "feedback".
        for kind in Feedback.Kind.allCases {
            try? registry.register(Action(id: kind.actionID, label: kind.label, module: .engine, keywords: "feedback") { [unowned self] in
                SendFeedback.open(kind, layerKeys: settings.layerKeys)
            })
        }
        WindowsModule.register(into: &registry, observers: observers)
        WorkspacesModule.register(into: &registry, tiler: observers.tiler, block: pilotBlock, layouts: layouts) { [unowned self] in overview.toggle() }
        WindowRescue.register(into: &registry, rescue: rescue)
        WorkspacePresets.register(into: &registry, presets: presets)
        AppsModule.register(into: &registry)
        CapturesModule.register(into: &registry)
        DriveModule.register(into: &registry)
        ScriptsModule.register(into: &registry)
        ExtensionsModule.register(into: &registry)
        SystemModule.register(into: &registry)
        DictationModule.register(into: &registry)
        DockActions.register(into: &registry, dock: dock)
        NotesPanel.register(into: &registry)
        QuickAIActions.register(into: &registry)
        ReadAloud.register(into: &registry)
        SelectionTools.register(into: &registry)
        AIChatPanel.register(into: &registry)
        CanvasLauncher.register(into: &registry)
        TerminalDrop.register(into: &registry)
        CursorEffects.register(into: &registry)
    }

    /// Posts a layer key plus one key into the HID stream, as a keyboard would, and lets the tap handle it.
    /// Only the trusted app can post; a terminal without Accessibility has its events dropped silently. Needs the link
    /// token (LinkToken): a press can fire a bind that runs a command, or post a key into the app in front.
    func testPress(_ url: URL) {
        let value = url.queryValue
        guard LinkToken.standard.matches(value("token")) else { return Self.refuseLink("press", value("key") ?? "") }
        // nil is layer=chord: cmd+ctrl+alt posted with the key, as the Keychron knob sends it, and no layer key;
        // layer=plain posts the key with only its modifiers, a plain combo (story 51).
        let word = value("layer") ?? ""
        let plain = word == "plain"
        let layer: LayerKey? = word == "chord" || plain ? nil : LayerKey(pressWord: word) ?? .capsLock
        let tapOnly = value("tap") == "1"
        guard ensureFrontmost(value("app")) else { return }
        let (modifiers, sublayer) = Self.sublayer(value)
        let shift = sublayer & KeyEvent.shiftMask != 0
        guard tapOnly || KeyNames.code(for: value("key") ?? "") != nil else { log.error("press: unknown key"); return }
        let key = KeyNames.code(for: value("key") ?? "") ?? 0
        func layerKey(down: Bool) {
            guard let layer else { return }
            if let side = layer.side {
                Post.events([KeyEvent(kind: .flagsChanged, keyCode: layer.keyCode, flags: down ? KeyEvent.flags(for: side) : 0)], own: false, pause: 15_000)
            } else {
                // tap=1&shift=1 is Shift+Caps Lock.
                Post.events([KeyEvent(kind: down ? .keyDown : .keyUp, keyCode: layer.keyCode, flags: shift && tapOnly ? KeyEvent.shiftMask : 0)],
                            own: false, pause: 15_000)
            }
        }
        let label = Key(keyCode: key, modifiers: modifiers, hyper: !plain).label
        log.notice("press: posting \(layer?.rawValue ?? (plain ? "plain" : "chord"), privacy: .public) + \(tapOnly ? "tap" : label, privacy: .public)")
        layerKey(down: true)
        if !tapOnly {
            // Pressed and released as a keyboard does (KeyEvent.keystroke), so a chord or a modifier never stays held.
            let held: Modifiers = layer == nil && !plain ? modifiers.union([.ctrl, .alt, .cmd]) : modifiers
            Post.events(KeyEvent.keystroke(key, modifiers: held), own: false, pause: 15_000)
        }
        usleep(30_000)
        layerKey(down: false)
    }

    /// Activates the app the URL names and waits for it to be frontmost. False (and a log line) when another
    /// app holds focus: a test never lands on the wrong window.
    private func ensureFrontmost(_ name: String?) -> Bool {
        guard let name else { return true }
        guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name || $0.bundleIdentifier == name }) else {
            log.error("press: \(name, privacy: .public) is not running, skipped"); return false
        }
        app.activateShowing()
        for _ in 0..<20 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { return true }
            usleep(50_000)
        }
        log.error("press: \(name, privacy: .public) did not come to the front, skipped")
        return false
    }

    /// pilot://run?action=windows.close[&app=Finder] runs one action by id, bypassing the tap. Picker actions work
    /// unbound: action=apps.open:com.apple.Notes, action=apps.web:https://chatgpt.com or a drive route,
    /// action=drive.menu:com.apple.finder:File > New Finder Window (URL-encoded). A command, a keystroke, a non-web URL, a
    /// terminal (LinkToken.opensTerminal), Wi-Fi, Bluetooth, shut down, restart, sleep, log out or a lock (ControlGate.Ask.cutting), or a
    /// theme by name or Undo theme (ThemeSearch) also needs the link token (LinkToken), so a link on a web page cannot run one.
    func runAction(_ url: URL) {
        let value = url.queryValue
        guard let id = value("action"), let action = action(id) else { log.error("run: unknown action"); return }
        guard LinkToken.standard.allows(id, token: value("token")) else { return Self.refuseLink("run", id) }
        guard ensureFrontmost(value("app")) else { return }
        log.notice("run: \(LinkToken.redact(id), privacy: .public)")
        RunCaller.with("link") { action.run() }
    }

    private static func refuseLink(_ verb: String, _ id: String) {
        log.error("\(verb, privacy: .public): refused \(LinkToken.redact(id), privacy: .public): needs &token= from \(LinkToken.standard.url.path, privacy: .public)")
    }

    /// A URL's shift, ctrl, alt and cmd: =1 either side, the sublayer held with the layer key (story 50); =left or
    /// =right one side, for a plain combo (story 51). With the event flags a press posts, device bits included.
    private static func sublayer(_ value: (String) -> String?) -> (modifiers: Modifiers, flags: UInt64) {
        let modifiers = [(Modifiers.leftShift, Modifiers.rightShift, "shift"), (.leftCtrl, .rightCtrl, "ctrl"),
                         (.leftAlt, .rightAlt, "alt"), (.leftCmd, .rightCmd, "cmd")].reduce(into: Modifiers()) { held, m in
            switch value(m.2) {
            case "1": held.formUnion([m.0, m.1])
            case "left": held.formUnion(m.0)
            case "right": held.formUnion(m.1)
            default: break
            }
        }
        return (modifiers, KeyEvent.flags(for: modifiers))
    }

    /// The Binds editor's Record: the next Hyper key, or plain combo, comes to `done` instead of running; nil stops
    /// listening. `onlyHyper` leaves every other key to run or type as usual (Rings' Record key).
    func recordKey(onlyHyper: Bool = false, _ done: ((Key) -> Void)?) {
        // The settings process has no tap: the main app's records, over the link (settings-process T2, `record-key`).
        if PilotFolder.readOnly { return RemoteRecord.record(onlyHyper: onlyHyper, done) }
        tap.captureNext = done.map(hopping)
        tap.captureOnlyHyper = done != nil && onlyHyper
    }

    /// The Binds board while its window is in front: every Hyper key comes to `pick`, a bound one running too (T48);
    /// nil stops.
    func pickKeys(_ pick: ((Key) -> Void)?) { tap.picking = pick.map(hopping) }

    /// pilot://bind?action=windows.close&key=x[&shift=1][&ctrl=1][&alt=1][&cmd=1] binds an action under Hyper, or with
    /// &plain=1 as a plain combo (alt=left, alt=right or alt=1 for either side, the same for the others), refused with a log line when
    /// another holds the key; &unbind=1 leaves it with no key, &reset=1 puts its default back, action=all&reset=1 resets
    /// every bind; pilot://bind?preset=pilot (or myBinds, or a preset's id) switches the preset. The Binds screen's changes, without hands.
    /// Binding a command, a keystroke, a non-web URL, a terminal, Wi-Fi, Bluetooth, shut down, restart, sleep, log out or a lock
    /// (ControlGate.Ask.cutting), or a theme by name or Undo theme (ThemeSearch) to a key also needs the link token (LinkToken).
    func bind(_ url: URL) {
        let value = url.queryValue
        if let name = value("preset") {
            guard let preset = binds.store.preset(id: name) else { return log.error("bind: unknown preset \(name, privacy: .public)") }
            return binds.use(preset)
        }
        guard let id = value("action") else { return log.error("bind: no action") }
        do {
            if value("reset") == "1" { return id == "all" ? binds.resetAll() : try binds.reset(id) }
            guard action(id) != nil else { return log.error("bind: unknown action \(LinkToken.redact(id), privacy: .public)") }
            if value("unbind") == "1" { return clearKey(id) }
            guard LinkToken.standard.allows(id, token: value("token")) else { return Self.refuseLink("bind", id) }
            guard let code = KeyNames.code(for: value("key") ?? "") else { return log.error("bind: unknown key") }
            let key = Key(keyCode: code, modifiers: Self.sublayer(value).modifiers, hyper: value("plain") != "1")
            guard key.hyper || !key.modifiers.isDisjoint(with: [.ctrl, .alt, .cmd]) else {
                return log.error("bind: a plain combo needs cmd, ctrl or alt")
            }
            guard key.canBePressed else { return log.error("bind: Right Control is a key with Hyper alone") }
            try binds.set(id, to: key)
        } catch {
            // Binds logged the refusal.
        }
    }

    /// Takes the key a page shows off `id`: its × on a bound key (Abilities, an extension's command). Its other keys stay.
    func clearShownKey(_ id: String) {
        if let key = binds.store.trigger(for: id) { binds.remove(key, of: id) }
    }

    /// Leaves `id` with no key, as pilot://bind's &unbind=1.
    func clearKey(_ id: String) {
        do { try binds.set(id, to: nil) } catch {
            // Binds logged the refusal.
        }
    }

    /// Every action the Binds screen and the menu list (BindsPage.actions), less go and move for a removed workspace and
    /// the optional abilities not added (Abilities.isListed).
    var bindActions: [BindsPage.ActionInfo] { allBindActions.filter { isListed($0.id) } }

    /// Every action, the optional abilities not added included: Launcher › Abilities' More abilities offers those.
    var allBindActions: [BindsPage.ActionInfo] {
        let kept = observers.tiler.workspaces
        // The rings as they are, none registered: rings.json is read once something lists or opens one (extras-page T3).
        let rings = RingsModule.actions(rings).map(Self.info)
        // An AI command saved since launch lists too (launcher-best T10).
        return BindsPage.actions(registered: registry.sorted.map(Self.info) + rings + AICommands.infos(), store: binds.store) { action($0).map(Self.info) }
            .filter { !Workspaces.isRemoved(action: $0.id, kept: kept) }
    }

    /// The optional actions not added yet whose app or command is here: the bind editor's search lists them after the
    /// listed matches, and saving one binds it, which lists it (Abilities.isListed: a bound one always is).
    var addableBindActions: [BindsPage.ActionInfo] {
        Abilities.addableActions(actions: allBindActions, listed: isListed, has: AbilitySettings.shared.has, hidden: SmallToolSettings.shared.hidden)
    }

    func isListed(_ id: String) -> Bool {
        let abilities = AbilitySettings.shared
        return Abilities.isListed(id, bound: binds.store.trigger(for: id) != nil, added: abilities.added, has: abilities.has,
                                  hidden: SmallToolSettings.shared.hiding(id) != nil)
    }

    /// The bind editor's actions: the Binds screen's, and `id` when the menu's Cmd+K Set Hyper bind picked an action that
    /// is not bound yet (a script, a config), so the editor names it (Moody f0FISQ2s1B4).
    func bindActions(including id: String?) -> [BindsPage.ActionInfo] { bindActions(including: id.map { [$0] } ?? []) }

    /// The Binds screen's actions and each of `ids` they lack: Binds › Mouse's binds, a route the AI picked among them.
    func bindActions(including ids: [String]) -> [BindsPage.ActionInfo] {
        let actions = bindActions
        let listed = Set(actions.map(\.id))
        return actions + Set(ids).subtracting(listed).sorted().compactMap { action($0).map(Self.info) }
    }

    private static func info(_ a: Action) -> BindsPage.ActionInfo { .init(id: a.id, label: a.label, module: a.module.rawValue, keywords: a.keywords) }

    /// A registered action, or one the Binds screen made from the app or URL picker or a drive route, built once: its label asks
    /// LaunchServices, too slow for every press inside the tap.
    /// An imported bind not turned on yet (story 58) keeps its name and does nothing, from the tap, the menu or pilot://run.
    func action(_ id: String) -> Action? {
        guard let action = lookup(id) else { return nil }
        // A small tool switched off: whatever asks (the launcher, a ring, a link, the tap) shows that it is off. A held
        // action has no `run`, so it is built whole.
        if let tool = SmallToolSettings.shared.hiding(id) { return action.with { HUD.offTip(tool) } }
        if YourSetup.isOff(id) { return action.with { HUD.tip(YourSetup.offTip) } }
        return binds.store.isDisabled(id) ? switchedOff(action) : action
    }

    /// A page's press that runs an action (Abilities' Try, an extension command's button): here, or in the settings
    /// process Pilot's (`page-press run`), since this one arms nothing and runs none of Pilot's.
    /// Pilot's refusal, for the page to show by the press; nil once it ran.
    func runFromPage(_ id: String) async -> String? {
        if PilotFolder.readOnly {
            do { try await MainApp.press("page-press", ["run", id]); return nil } catch { return error.localizedDescription }
        }
        action(id)?.run()
        return nil
    }

    /// A registered action or a ring's opener: what an extension or a widget's button may run. Never one made from the app,
    /// link or route its id names.
    func registered(_ id: String) -> Action? { registry.actions[id] ?? RingsModule.dynamic(id, rings: rings) }

    private func switchedOff(_ action: Action) -> Action {
        let id = action.id
        return action.with { log.notice("binds: \(LinkToken.redact(id), privacy: .public) is switched off; turn it on in Export and import") }
    }

    private func lookup(_ id: String) -> Action? {
        // A quicklink is built each time, never kept: an answer's id holds the words searched (card agent-bo-95423030).
        if let link = QuicklinksModule.dynamic(id) { return link }
        // So is a script run the root answered: its id holds the values typed (card agent-bo-95423048).
        if ScriptCommand.arguments(inAction: id) != nil { return ScriptsModule.dynamic(id) }
        // And an extension command's keyword answer: its id holds the text typed.
        if Extension.input(inAction: id) != nil { return ExtensionsModule.dynamic(id) }
        // A ring (P74): built each time from the rings as they are, so one made or renamed after launch shows.
        if let ring = RingsModule.dynamic(id, rings: rings) { return ring }
        // A dock set's Show dock, by its id, so one made after launch binds too.
        if let set = DockActions.dynamic(id, dock: dock) { return set }
        // And an AI command (launcher-best T10), so an edited prompt is read fresh and a removed one stops resolving.
        if let command = AICommands.dynamic(id) { return command }
        if let action = registry.actions[id] ?? dynamicActions[id] { return action }
        // A settings row's pane or window place (SettingsSearch, Q131).
        if let setting = SettingsActions.dynamic(id) { return setting }
        // A theme by name, or Undo theme (ThemeMenu, spec launcher-themes-send-to T1).
        if let theme = ThemeMenu.dynamic(id) { return theme }
        // Dress or reset the folders selected in Finder (P43).
        if let folders = FolderDesigns.dynamic(id) { return folders }
        // Named as the drive catalogue names it, "Ghostty: New window", where it holds the id.
        let action = (AppsModule.dynamic(id) ?? SystemModule.dynamic(id) ?? DriveModule.dynamic(id)
                      ?? ScriptsModule.dynamic(id) ?? ExtensionsModule.dynamic(id)).map { a in
            DriveModule.catalogue.label(for: id).map { Action(id: id, label: $0, module: a.module, run: a.run) } ?? a
        }
        dynamicActions[id] = action
        return action
    }
    @ObservationIgnored private var dynamicActions: [String: Action] = [:]

    /// Deletes a ring and every bind that opens it, its key and each button's hold (P74), so none is left opening another.
    /// The Pilot ring, which follows the menu, is never deleted.
    func deleteRing(_ id: String) {
        guard let ring = rings.store.rings.ring(id: id), !ring.menu else { return }
        rings.store.change { $0.rings.removeAll { $0.id == id } }
        binds.remove(ring.openID)
        for b in binds.store.mouseBinds where b.bind.action == ring.openID { binds.setMouse(b.trigger, to: nil) }
        log.notice("rings: \(LinkToken.redact(id), privacy: .public) deleted with what opened it")
    }

    /// The ring's hooks into the taps (P74): its scroll and Esc while open, the hold-bound buttons' Hold after and a media
    /// key's quick press sent on to Now Playing, and what its wedges show and run.
    private func wireRings() {
        rings.scroll = { [hyperScroll] in hyperScroll.ring($0) }
        rings.escape = { [tap] esc, close in tap.endRing = esc.map(hopping); tap.closeRing = close.map(hopping) }
        rings.run = { [unowned self] id, pointer in
            guard let action = action(id) else { return log.notice("rings: \(LinkToken.redact(id), privacy: .public) is no action") }
            pressLog.count(id)
            // A window wedge acts on the window under the pointer (Q415), focused first; with the tiler off, on the one in front.
            guard id.hasPrefix("windows."), observers.tiler.isRunning else { return action.run() }
            Task { [unowned self] in
                await focusWindow(under: pointer)
                action.run()
            }
        }
        rings.runFiles = { id, urls, pointer in FileToolRun.run(id, on: urls, at: pointer) }
        rings.label = { [unowned self] in action($0)?.label }
        rings.keys = { [unowned self] in binds.store.trigger(for: $0)?.label }
        rings.roleApps = AppsModule.roleApps
        rings.menu = { [unowned self] in RingMenuSource(engine: self).wedges }
        let audio = CoreAudioSystem()
        rings.states = { [unowned self] in
            var on = SystemModule.switchStates()
            on["media.mute"] = audio.defaultDevice(.output).flatMap { audio.muted($0, .output) }
            on["engine.topBar"] = topBar.isOn
            on["captures.screenRecording"] = Recorder.shared.isActive
            return on
        }
        // A hold-bound media key's quick press, to macOS's own Now Playing as Pilot's media actions post it.
        tap.onReplay = hopping { Post.media(keyType: Int32($0.keyCode - MouseKeys.media(0).keyCode)) }
        rings.store.onChange = { [unowned self] in
            tap.holdAfter = Double(rings.store.rings.holdAfter) / 1000
            tap.fileDragKey = rings.store.rings.fileDragKey
        }
        // The drag key during a file drag (spec better-rings T4); on Hyper the tap has marked the press used already. Until
        // rings.json is read the tap hands over either key, and the file says here whether it is the one.
        tap.onDragKey = { [weak rings] key in
            MainActor.assumeIsolated { if let rings, rings.store.rings.fileDragKey == key { _ = rings.dragKeyPressed() } }
        }
    }

    /// Focuses the window under `pointer` (screen points, bottom-left origin) through the tiler and waits, briefly, until it
    /// is the frontmost app's focused window, which is what a window action reads. Nothing under the pointer, or that
    /// window already in front: nothing to do.
    private func focusWindow(under pointer: CGPoint) async {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let point = CGPoint(x: pointer.x, y: top - pointer.y)   // the window server's top-left space
        guard let target = observers.windows().first(where: { $0.frame.contains(point) }).map({ Int($0.id) }) else { return }
        let tiler = observers.tiler
        func inFront() async -> Bool { (try? await tiler.frontWindow(tiler.runner))?.id == target }
        if await inFront() { return }
        await tiler.perform("rings.focusWindow") { try await $0.run(.focusWindow(id: target)) }
        for _ in 0..<15 {
            if await inFront() { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
        log.notice("rings: the window under the pointer was not in front in time; the wedge acts on the one that is")
    }

    /// The menu-bar icon's number; the observers dump prints it too, so a live check reads what the icon shows. The
    /// timer draws its own item since card agent-bo-95422911.
    var menuBarTitle: String {
        MenuBarTitle.text(isOn: pilotSwitch.isOn, workspace: observers.tiler.focused, secureInput: hyperWaits, steppedBack: isSteppedBack)
    }

    func printObservers() {
        let s = observers.snapshot() + "\nmenu bar: \(menuBarTitle)\n" + topBar.line + "\n" + dock.line + "\n" + BarItemsStore.shared.line
        log.notice("observers:\n\(s, privacy: .public)")
        print(s)
    }
}
