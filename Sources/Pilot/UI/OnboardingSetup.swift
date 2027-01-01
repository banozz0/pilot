import AppKit
import Foundation
import Observation
import PilotCore

/// One change Set up makes (Onboarding 1.1, T54, variant C): the feature switches, the seven helpers, the Notes key, two
/// downloads and two Pilot settings. Set up offers only `offered`; the rest stay so an earlier run's record keeps its
/// rows and Undo.
enum SetupItem: String, CaseIterable, Codable, Hashable {
    // The feature switches (off-until-onboarding T5), in Windows, Desktop, Tools and Look: each one setting.
    case tiling, focusFollowsMouse, windowBorder, defocus, dragToMove, swipeWorkspaces, shelfPictures
    case topBar, dock, notifications, brightnessKeys
    case launcher, clipboard, imageText, bookmarks, browserHistory, snippets, dmgInstall
    case cursorHalo, wallpaperRotation
    case homebrew, mole, mas, ffmpeg, webp, npm, cargo
    case notesKey, dictation, voices, launchAtLogin, command

    /// What Set up offers (Sven's critique, 2026-11-18: the main things only): the feature switches (off-until-onboarding
    /// T5), the Notes key and launch at login. The helpers live on Pilot's Command-line tools, the dictation
    /// model and voices on Dictation and Read aloud, the pilot command on General, each with its own button. Pick by hand
    /// offers the helpers too, by the feature each serves (SetupFeature). No theme: not until resetting one to the
    /// defaults is sure (Sven, 2026-11-19).
    /// Dimming, the cursor's halo and disk images are small tools with switches of their own (spec extras-page), which
    /// Try it opens; the cases stay for an earlier run's record and Undo.
    static let offered: [SetupItem] = SetupGroup.features.flatMap(\.items).filter { ![.defocus, .cursorHalo, .dmgInstall].contains($0) }
        + [.notesKey, .launchAtLogin]

    /// Turn on the recommended (off-until-onboarding, Open question 3): today's new-install set, every row still unticked
    /// until pressed, and the launcher, which Try it's Hyper+Space opens (Sven, 2026-12-15; it was Keys' own tick).
    static let recommended: [SetupItem] = [.launcher, .clipboard, .launchAtLogin]

    /// What ticking it ticks too, as the run needs it first: a Homebrew formula needs Homebrew; focus follows mouse and
    /// the shelf's pictures act only while the tiler runs (Starts' wanted for both reads tiling.on).
    var needs: [SetupItem] {
        if self == .focusFollowsMouse || self == .shelfPictures { return [.tiling] }
        return formula != nil ? [.homebrew] : []
    }

    var group: SetupGroup {
        switch self {
        case .tiling, .focusFollowsMouse, .windowBorder, .defocus, .dragToMove, .swipeWorkspaces, .shelfPictures: .windows
        case .topBar, .dock, .notifications, .brightnessKeys: .desktop
        case .launcher, .clipboard, .imageText, .bookmarks, .browserHistory, .snippets, .dmgInstall: .tools
        case .cursorHalo, .wallpaperRotation: .look
        case .homebrew, .mole, .mas, .ffmpeg, .webp, .npm, .cargo: .helpers
        case .notesKey: .keys
        case .dictation, .voices: .downloads
        case .launchAtLogin, .command: .pilot
        }
    }

    /// A feature row's switch: its setting as `pilot get` names it, the value Set up writes, and the off value Undo puts
    /// back. It counts as on this Mac whenever it reads anything but off.
    @MainActor var setting: (key: String, on: JSONValue, off: JSONValue)? {
        let yes = JSONValue.bool(true), no = JSONValue.bool(false)
        return switch self {
        case .tiling: (PilotSettings.tilingKey, yes, no)
        case .focusFollowsMouse: (PilotSettings.focusFollowsMouseKey, yes, no)
        case .windowBorder: ("look.windowBorder", yes, no)
        case .defocus: ("look.defocusPreset", .string(FocusPreset.soft.rawValue), .string(FocusPreset.off.rawValue))
        case .dragToMove: ("windows.dragModifier", .string(DragModifier.alt.rawValue), .string(DragModifier.off.rawValue))
        case .swipeWorkspaces: ("windows.swipeWorkspaces", yes, no)
        case .shelfPictures: (ShelfPictures.key, .string(ShelfPictureMode.stills.rawValue), .string(ShelfPictureMode.off.rawValue))
        case .topBar: ("topBar.on", yes, no)
        case .dock: ("dock.on", yes, no)
        case .notifications: (NotificationSettings.enabledKey, yes, no)
        case .brightnessKeys: ("displays.brightnessKeys", yes, no)
        case .launcher: ("launcher.on", yes, no)
        case .clipboard: ("clipboard.recording", yes, no)
        case .imageText: ("files.imageText", yes, no)
        case .bookmarks: ("menu.bookmarks", yes, no)
        case .browserHistory: ("menu.browserHistory", yes, no)
        case .snippets: (SnippetLibrary.onKey, yes, no)
        // The switch alone: the mode stays at its default, Once downloaded (Sven, Q6).
        case .dmgInstall: (DMGInstallSwitch.onKey, yes, no)
        case .cursorHalo: ("look.cursorRing", yes, no)
        case .wallpaperRotation: ("wallpaper.interval", .string("60"), .string("0"))
        default: nil
        }
    }

    /// Pilot › Command-line tools' helper it is; nil for ffmpeg, webp and the rest.
    var helper: Helper? {
        switch self {
        case .homebrew: .homebrew
        case .mole: .mole
        case .mas: .mas
        case .npm: .npm
        case .cargo: .cargo
        default: nil
        }
    }

    /// The Homebrew formula it installs as; nil for Homebrew and what is not a formula.
    var formula: String? {
        switch self {
        case .ffmpeg: ConvertTool.ffmpeg.formula
        case .webp: ConvertTool.cwebp.formula
        default: helper?.package?.name
        }
    }

    /// The command that is there once it installed.
    var command: String? {
        switch self {
        case .ffmpeg: ConvertTool.ffmpeg.rawValue
        case .webp: ConvertTool.cwebp.rawValue
        default: helper?.command
        }
    }

    /// Its name on the run's line.
    var short: String {
        if let helper { return helper.name }
        return switch self {
        case .tiling: "tiling"
        case .focusFollowsMouse: "focus follows mouse"
        case .windowBorder: "window border"
        case .defocus: "dim other windows"
        case .dragToMove: "Option-drag"
        case .swipeWorkspaces: "swipe workspaces"
        case .shelfPictures: "window pictures"
        case .topBar: "top bar"
        case .dock: "dock"
        case .notifications: "notification cards"
        case .brightnessKeys: "brightness keys"
        case .launcher: "launcher"
        case .clipboard: "clipboard history"
        case .imageText: "image text"
        case .bookmarks: "bookmarks"
        case .browserHistory: "browser history"
        case .snippets: "snippets"
        case .dmgInstall: SmallTool.diskImages.name
        case .cursorHalo: "cursor halo"
        case .wallpaperRotation: "wallpaper rotation"
        case .ffmpeg: "ffmpeg"
        case .webp: "webp"
        case .notesKey: "Notes → Pilot Notes"
        case .dictation: "dictation model"
        case .voices: "voices"
        case .launchAtLogin: "launch at login"
        case .command: "the pilot command"
        default: rawValue
        }
    }

    /// Its row's title in Pick by hand.
    var title: String {
        switch self {
        case .tiling: "Tiling"
        case .focusFollowsMouse: "Focus follows mouse"
        case .windowBorder: "Window border"
        case .defocus: "Dim other windows"
        case .dragToMove: "Option-drag moves windows"
        case .swipeWorkspaces: "Swipe between workspaces"
        case .shelfPictures: "Window shelf pictures"
        case .topBar: "Top bar"
        case .dock: "Dock"
        case .notifications: "Notifications as cards"
        case .brightnessKeys: "Brightness keys follow the window"
        case .launcher: "Launcher on Hyper+Space"
        case .clipboard: "Clipboard history"
        case .imageText: "Find images by their words"
        case .bookmarks: "Bookmarks in the launcher"
        case .browserHistory: "Browser history in the launcher"
        case .snippets: "Snippets"
        case .dmgInstall: SmallTool.diskImages.name
        case .cursorHalo: "Cursor halo"
        case .wallpaperRotation: "Change the wallpaper every hour"
        case .notesKey: "Notes key opens Pilot Notes"
        case .dictation: "Dictation: \(OnboardingSetup.speech.name)"
        case .voices: "Read aloud voices"
        case .launchAtLogin: "Launch Pilot at login"
        case .command: "The pilot command"
        default: short
        }
    }

    /// What it gives; a helper's is its feature's (Q555).
    @MainActor var detail: String {
        switch self {
        case .tiling: "Pilot arranges your windows side by side, in workspaces"
        case .focusFollowsMouse: "the window under the pointer is ready to type in, without a click · ticks Tiling too"
        case .windowBorder: "a border around the focused window"
        case .defocus: "blurs and dims every window except the one in front"
        case .dragToMove: "hold Option and drag anywhere in a window to move it"
        case .swipeWorkspaces: "swipe with three fingers to go to another workspace"
        case .shelfPictures: "shows a picture of each window on the Window shelf · asks for Screen Recording · ticks Tiling too"
        case .topBar: "Pilot's bar along the top of each screen, in place of the menu bar"
        case .dock: "Pilot's dock in place of the macOS one"
        case .notifications: "other apps' notifications as Pilot cards"
        case .brightnessKeys: "the brightness keys change the screen the front window is on"
        case .launcher: "opens the Pilot menu, where you find apps and files and run anything Pilot can do · asks for Full Disk Access"
        case .clipboard: "keeps what you copy, so you can find it and paste it again"
        case .imageText: "finds your images by the words in them, which Pilot reads on this Mac"
        case .bookmarks: "the bookmarks of your browsers in Hyper+Space · asks for Full Disk Access"
        case .browserHistory: "the pages you visited show up when you search in Hyper+Space"
        case .snippets: "type a keyword and Pilot writes the whole text"
        case .dmgInstall: "puts the app from a downloaded DMG into Applications and the DMG in the Bin, and asks first for anything else · asks for Downloads"
        case .cursorHalo: "a ring around the pointer that hides after 3 seconds without moving"
        case .wallpaperRotation: "goes through your wallpapers by itself"
        case .homebrew, .mole, .mas, .ffmpeg, .webp, .npm, .cargo: SetupFeature.allCases.first { $0.helpers.contains(self) }?.detail ?? ""
        case .notesKey: "the Notes key opens Pilot's quick notes instead of an app"
        case .dictation: "\(OnboardingSetup.speech.size) · \(OnboardingSetup.speech.note)"
        case .voices: "natural English voices from Kokoro, US and UK, that run on this Mac · \(KokoroModel.size)"
        case .launchAtLogin: "Pilot is there again after a restart"
        case .command: "lets a terminal or an AI agent read and change Pilot, with a link at ~/.local/bin/pilot"
        }
    }

    /// The key it sets.
    var role: AppRole? { self == .notesKey ? .notes : nil }
}

/// Set up's groups, in the run's order: the four feature lists first (off-until-onboarding T5), shown before Helpers.
enum SetupGroup: CaseIterable, Hashable {
    case windows, desktop, tools, look, helpers, keys, downloads, pilot

    /// The feature switches' lists, every row unticked.
    static let features: [SetupGroup] = [.windows, .desktop, .tools, .look]

    /// In SetupItem's order, which is the run's: npm and cargo last, as they bring Node and Rust and take the longest
    /// (T54's call).
    var items: [SetupItem] { SetupItem.allCases.filter { $0.group == self } }
    /// Its items Set up offers (SetupItem.offered); a group with none is not shown before a run.
    var offered: [SetupItem] { items.filter(SetupItem.offered.contains) }

    var title: String {
        switch self {
        case .windows: "Windows"
        case .desktop: "Desktop"
        case .tools: "Tools"
        case .look: "Look"
        case .helpers: "Helpers"
        case .keys: "Keys"
        case .downloads: "Downloads"
        case .pilot: "Pilot"
        }
    }

    var symbol: String {
        switch self {
        case .windows: "rectangle.split.3x1"
        case .desktop: "menubar.dock.rectangle"
        case .tools: "wrench.and.screwdriver"
        case .look: "paintpalette"
        case .helpers: "shippingbox"
        case .keys: "command"
        case .downloads: "arrow.down.circle"
        case .pilot: "power"
        }
    }
}

/// Pick by hand's feature rows (Sven, 2026-11-19): each feature with the helpers it needs. Ticking a row ticks them, and
/// Homebrew under a formula (SetupItem.needs); Turn on the recommended offers none of them.
enum SetupFeature: CaseIterable, Hashable {
    case update, clean, convert, appStore, npm, cargo

    var helpers: [SetupItem] {
        switch self {
        case .update: [.homebrew]
        case .clean: [.mole]
        case .convert: [.ffmpeg, .webp]
        case .appStore: [.mas]
        case .npm: [.npm]
        case .cargo: [.cargo]
        }
    }

    /// "Convert → ffmpeg and webp".
    var title: String {
        let feature = switch self {
        case .update: "Update"
        case .clean: "Clean"
        case .convert: "Convert"
        case .appStore: "App Store apps"
        case .npm: "npm packages"
        case .cargo: "Rust crates"
        }
        return "\(feature) → " + helpers.map(\.short).joined(separator: " and ")
    }

    /// What it gives (Q555): its helper's own words (Pilot › Command-line tools'), Convert's for ffmpeg and webp.
    var detail: String {
        self == .convert ? "Convert: to MP3, GIF and WebP" : helpers.first?.helper?.unlocks ?? ""
    }
}

/// Everything Set up touches on the Mac, one seam: the app's real objects, or a sandbox's recorder.
@MainActor
protocol SetupSystem: AnyObject {
    var picks: AppRolePicks { get }
    /// Whether a helper's command is on this Mac.
    func installed(_ item: SetupItem) -> Bool
    /// A download's state: ready when it is on this Mac.
    func download(_ item: SetupItem) -> SpeechModel.State
    /// The dictation model picked now, by raw value; nil when none is.
    var speechPick: String? { get }
    /// Whether any dictation model is on this Mac: then Set up downloads none.
    var hasSpeechModel: Bool { get }
    func startDownloads(dictation: Bool, voices: Bool)
    /// Deletes a download Set up made; the dictation pick goes back to `pick`.
    func removeDownload(_ item: SetupItem, pick: String?)
    var launchesAtLogin: Bool { get }
    /// Sets launch at login; why it did not take, else nil.
    func launchAtLogin(_ on: Bool) -> String?
    var commandLinked: Bool { get }
    /// Links or unlinks `~/.local/bin/pilot`; why it did not take, else nil.
    func linkCommand(_ on: Bool) -> String?
    /// The status file the helpers' run writes, and what it holds now.
    var statusPath: String { get }
    func readStatus() -> String?
    /// Writes `script` to a file and runs it in a visible terminal window; nil when it could not be written.
    func runScript(_ script: String, title: String) -> String?
    /// A command in a visible terminal window (an undo's `brew uninstall`).
    func runInTerminal(_ command: String, title: String, onSuccess: String)
    /// A feature switch's value as `pilot get` reads it; nil when Pilot has no such setting.
    func setting(_ key: String) -> JSONValue?
    /// Writes it as `pilot set` does, on the store its page binds to, once the store took it; why it did not, else nil.
    func set(_ key: String, _ value: JSONValue) async -> String?
}

/// Pilot's real objects, the same ones Settings changes.
@MainActor
final class LiveSetupSystem: SetupSystem {
    var picks: AppRolePicks { .shared }

    func installed(_ item: SetupItem) -> Bool {
        if let helper = item.helper { return helper.path() != nil }
        return item.command.flatMap { Homebrew.cli($0) } != nil
    }

    func download(_ item: SetupItem) -> SpeechModel.State {
        item == .voices ? KokoroModel.shared.state : SpeechModels.shared.model(OnboardingSetup.speech).state
    }

    var speechPick: String? { SpeechModels.shared.pick?.rawValue }
    var hasSpeechModel: Bool { SpeechModels.shared.active != nil }

    func startDownloads(dictation: Bool, voices: Bool) {
        ExtrasDownloads.shared.start(speech: dictation ? OnboardingSetup.speech : nil, voices: voices)
    }

    func removeDownload(_ item: SetupItem, pick: String?) {
        if item == .voices { return KokoroModel.shared.remove() }
        SpeechModels.shared.remove(OnboardingSetup.speech)
        SpeechModels.shared.pick = pick.flatMap(SpeechChoice.init)
    }

    var launchesAtLogin: Bool { LoginItem.shared.status == .enabled }

    func launchAtLogin(_ on: Bool) -> String? {
        guard let engine = Engine.shared else { return "Pilot's engine is not running" }
        engine.settings.launchAtLogin = on
        return LoginItem.shared.problem
    }

    var commandLinked: Bool { CommandLineLink.shared.state == .linked }

    func linkCommand(_ on: Bool) -> String? {
        let link = CommandLineLink.shared
        if on { link.makeLink() } else { link.removeLink() }
        if link.state == .noCommand { return "this copy of Pilot comes without the pilot command" }
        return (link.state == .linked) == on ? nil : link.problem ?? "~/.local/bin/pilot belongs to something other than Pilot"
    }

    var statusPath: String {
        PilotFolder.support.appending(path: "setup-run.txt").path(percentEncoded: false)
    }

    /// At most `SetupScript.statusLimit` bytes: the file is the user's to write, so a huge one is never read whole.
    func readStatus() -> String? {
        guard let handle = FileHandle(forReadingAtPath: statusPath) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: Self.statusLimit)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Seven helpers write a few lines each; 64 KB is far past any real run.
    static let statusLimit = 64 * 1024

    func runScript(_ script: String, title: String) -> String? {
        if PilotFolder.refuses(URL(filePath: statusPath), "Set up's helpers") { return PilotFolder.mainAppsOnly }
        let file = FileManager.default.temporaryDirectory.appending(path: "pilot-setup-\(UUID().uuidString).zsh")
        do {
            // A last run's file would read as this one's until the script empties it.
            try? FileManager.default.removeItem(atPath: statusPath)
            try FileManager.default.createDirectory(at: URL(filePath: statusPath).deletingLastPathComponent(), withIntermediateDirectories: true)
            try script.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            return "the run's script was not written: \(error.localizedDescription)"
        }
        VisibleTerminal.run("/bin/zsh \(VisibleRun.quoted(file.path(percentEncoded: false)))", title: title, onSuccess: VisibleRun.waitForReturn)
        return nil
    }

    func runInTerminal(_ command: String, title: String, onSuccess: String) {
        VisibleTerminal.run(command, title: title, onSuccess: onSuccess)
    }

    /// The settings the pilot command reaches (SettingsSchema.live): the pages' own stores, so a page shows the change.
    func setting(_ key: String) -> JSONValue? { try? SettingsSchema.live.get(key) }

    func set(_ key: String, _ value: JSONValue) async -> String? {
        do { _ = try await SettingsSchema.live.setting(key).apply(value); return nil } catch { return error.message }
    }
}

/// Set up (Onboarding 1.1, T54; build note `specs/onboarding-variants.build.md`): Turn on the recommended or Pick by hand, then
/// one run that shows each change and undoes any of it. Every change records its before-state as it runs, and the ledger
/// is saved, so Undo puts back exactly what was there: a change that was already in place is never part of a run, so an
/// undo never removes what this Mac had before. The run carries on after the window closes; the helpers run in one
/// visible Terminal window (SetupScript), whose status file is read once a second only while something is running.
@Observable @MainActor
final class OnboardingSetup {
    static let shared = OnboardingSetup(system: LiveSetupSystem())

    /// The dictation model Set up downloads: the one Sven uses (his prefs, `dictation.model` = whisperTurbo).
    nonisolated static let speech = SpeechChoice.whisperTurbo

    enum Phase: Equatable { case fork, pick, run }

    /// One change as it stands.
    enum State: Codable, Equatable {
        case waiting, running(String), done
        case failed(String)
        case undoing, undone
        case undoFailed(String)

        /// The state in words, on the run's line.
        var words: String {
            switch self {
            case .waiting: "waiting"
            case .running(let what): what
            case .done: "done"
            case .failed(let why): "failed: \(why)"
            case .undoing: "undoing"
            case .undone: "undone"
            case .undoFailed(let why): "undo failed: \(why)"
            }
        }

        /// The state without its words or share: what is saved changes only with it.
        var kind: String {
            switch self {
            case .waiting: "waiting"
            case .running: "running"
            case .done: "done"
            case .failed: "failed"
            case .undoing: "undoing"
            case .undone: "undone"
            case .undoFailed: "undoFailed"
            }
        }

        /// Whether it ended: done, failed or undone.
        var settled: Bool {
            switch self {
            case .waiting, .running, .undoing: false
            default: true
            }
        }
    }

    struct Change: Codable, Equatable {
        var state: State
        /// What was there before: the key's pick, the kind's app, the dictation pick; nil for nothing or Automatic.
        var before: String?
    }

    var phase = Phase.fork
    /// What is on this Mac already, read when Set up shows: never part of a run.
    private(set) var onMac: Set<SetupItem> = []
    /// Pick by hand's ticks: nothing at first.
    private(set) var picked: Set<SetupItem> = []
    /// The run: each change made, in the plan's order, saved.
    private(set) var ledger: [SetupItem: Change] = [:]
    /// Why the run could not start, said under it.
    private(set) var problem: String?

    @ObservationIgnored let system: SetupSystem
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var timer: Timer?
    /// When a state last changed; see `refresh`.
    @ObservationIgnored private var heard = Date()
    static let quietLimit: TimeInterval = 30 * 60
    /// The quiet limit's marks (reviewer, T54): not final. `refresh` at launch and as the run's list shows looks again,
    /// so a helper that installed once its password was typed shows done, with its Undo.
    static let quietReason = "no news for 30 minutes. Pilot looks again when you open this list, or you can install it from \(AppPlace(.helpers).path)"
    static let stillReason = "still on this Mac. The Terminal window says why"
    /// The marks as `ledgerKey` saves them: a code, so a reworded line never loses one.
    private static let quietCode = "quiet", stillCode = "still"
    static let ledgerKey = "setup.ledger"
    /// Set by Run setup again, cleared by a run's start: the fork shows at the next launch, the record kept (Q848).
    static let againKey = "setup.again"

    init(system: SetupSystem, defaults: UserDefaults = .pilot()) {
        self.system = system
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.ledgerKey), let saved = Self.savedLedger(data) {
            ledger = saved
            phase = saved.isEmpty || defaults.bool(forKey: Self.againKey) ? .fork : .run
        }
        refresh()
        if isLive { watch() }
    }

    // MARK: Keys (pilot-ui-redesign T12)

    /// Keys' pick: one of the three presets onboarding offers, or nil to keep the active one (Classic or your own).
    var keys: Onboarding.Keys?

    /// Keys' two ticks under the presets (off-until-onboarding T5): the overlay and a tap of Hyper as Escape. The launcher
    /// is Set up's (`SetupItem.launcher`).
    enum KeyTick: String, CaseIterable {
        case overlay, quickTapEscape

        var key: String {
            switch self {
            case .overlay: "overlay.enabled"
            case .quickTapEscape: "quickTapEscape"
            }
        }

        var title: String {
            switch self {
            case .overlay: "Show your keys while Hyper is held"
            case .quickTapEscape: "A tap of Hyper is Escape"
            }
        }
    }

    /// Keys' ticks: each starts as its setting is now, so onboarding moves no default; Continue writes those changed.
    var keyTicks: Set<KeyTick> = []

    /// Onboarding opens: the pick starts on the active preset, each tick on its setting.
    func loadKeys(_ store: BindStore) {
        keys = Onboarding.Keys.pick(active: store.preset.id)
        keyTicks = Set(KeyTick.allCases.filter { system.setting($0.key) == .bool(true) })
    }

    /// Keys' Continue: the pick becomes the active preset, before Set up and Try it, so Try it shows its keys. No pick,
    /// or the one already active, changes no preset.
    func useKeys(_ binds: Binds) {
        guard let keys, binds.store.preset.id != keys.rawValue, let preset = binds.store.preset(id: keys.rawValue) else { return }
        binds.use(preset)
        log.notice("setup: keys \(keys.rawValue, privacy: .public)")
    }

    /// Keys' Continue, past the preset: Key binds on, Scratch's empty set too, since the key tap runs only while Key binds
    /// or the launcher is on (Engine.wantsTap) and Try it's hold needs it; then each tick that changed. Done once the
    /// stores took them.
    @discardableResult func turnOnKeys() -> Task<Void, Never> {
        let writes = [("switch.on", true)] + KeyTick.allCases.map { ($0.key, keyTicks.contains($0)) }
        return Task {
            for (key, on) in writes where system.setting(key) != .bool(on) {
                if let why = await system.set(key, .bool(on)) { log.error("setup: \(key, privacy: .public) not set: \(why, privacy: .public)") }
            }
        }
    }

    // MARK: Before the run

    func load() {
        onMac = Set(SetupItem.allCases.filter(isOnMac))
        picked.subtract(onMac)
    }

    /// The saved ledger, JSONEncoder's flat list of item and change, with an item Pilot no longer has (the .txt and .md
    /// file kinds, 2026-11-19) left out rather than losing the record and every other Undo with it; nil when it does not read.
    static func savedLedger(_ data: Data) -> [SetupItem: Change]? {
        guard let flat = try? JSONSerialization.jsonObject(with: data) as? [Any], flat.count.isMultiple(of: 2) else { return nil }
        var ledger: [SetupItem: Change] = [:]
        for i in stride(from: 0, to: flat.count, by: 2) {
            guard let name = flat[i] as? String, let value = try? JSONSerialization.data(withJSONObject: flat[i + 1]),
                  let change = try? JSONDecoder().decode(Change.self, from: value) else { return nil }
            if let item = SetupItem(rawValue: name) { ledger[item] = Change(state: marked(change.state), before: change.before) }
        }
        return ledger
    }

    /// A saved state with a mark's code as its line. Until 2027-01-02 the line itself was saved, in two wordings; each is
    /// known by its start, as the quiet one ends in a page's name.
    private static func marked(_ state: State) -> State {
        switch state {
        case .failed(let why) where why == quietCode || why.hasPrefix("nothing heard for 30 minutes") || why.hasPrefix("no news for 30 minutes"):
            .failed(quietReason)
        case .undoFailed(let why) where why == stillCode || why.hasPrefix("still on this Mac"): .undoFailed(stillReason)
        default: state
        }
    }

    /// A state as it is saved: a mark's line as its code.
    private static func coded(_ state: State) -> State {
        switch state {
        case .failed(quietReason): .failed(quietCode)
        case .undoFailed(stillReason): .undoFailed(stillCode)
        default: state
        }
    }

    /// Settings › General's Run setup again (Sven, Q847, Q848): a run in progress resumes; otherwise the fork shows again,
    /// read afresh, offering only what is not set up. Nothing is undone, and the record of what is still in place is
    /// kept with its before-states, so its Undo stays; so are the quiet marks, which a later look may still settle.
    func again() {
        refresh()
        guard !isLive else { phase = .run; return }
        ledger = ledger.filter { ($0.value.state == .done && isOnMac($0.key)) || $0.value.state == .failed(Self.quietReason)
            || $0.value.state == .undoFailed(Self.stillReason) }
        picked = []
        defaults.set(true, forKey: Self.againKey)
        save()
        phase = .fork
        log.notice("setup: run again")
    }

    /// Still open to Set up: not on this Mac and not held by the record.
    private func open(_ item: SetupItem) -> Bool { !onMac.contains(item) && ledger[item] == nil }

    private func isOnMac(_ item: SetupItem) -> Bool {
        if let switched = item.setting { return system.setting(switched.key).map { $0 != switched.off } ?? false }
        return switch item {
        case .homebrew, .mole, .mas, .ffmpeg, .webp, .npm, .cargo: system.installed(item)
        case .notesKey: item.role.map { system.picks.picks[$0] == AppRolePicks.pilot } ?? false
        // A download already under way counts as on this Mac (reviewer, T54): Set up never starts it twice.
        case .dictation: system.hasSpeechModel || Self.underWay(system.download(item))
        case .voices: system.download(item) == .ready || Self.underWay(system.download(item))
        case .launchAtLogin: system.launchesAtLogin
        case .command: system.commandLinked
        default: false
        }
    }

    private static func underWay(_ state: SpeechModel.State) -> Bool {
        switch state {
        case .downloading, .preparing: true
        default: false
        }
    }

    /// Turn on the recommended's changes: all but what is on this Mac or still held by the record (a quiet mark Run setup
    /// again kept, which a later look settles; `start` never runs one twice).
    var recommended: [SetupItem] { SetupItem.recommended.filter(open) }

    /// The grants Try it's Allow the rest asks (off-until-onboarding T5): only those a turned-on feature needs, in
    /// Permissions' order. System Events asks at its first use (its own row says so); Bluetooth stays with System.
    func grantsNeeded(mouseBinds: Bool) -> [Onboarding.Row] {
        var rows: Set<Onboarding.Row> = mouseBinds ? [.inputMonitoring] : []
        // The launcher's file search lists nothing without Full Disk Access, so a launcher turned on asks for it here, at
        // its own step (Sven, 2026-12-05, once Pilot's file window went); only the switch is read, never the grant.
        if isOnMac(.bookmarks) || isOnMac(.launcher) { rows.insert(.fullDiskAccess) }
        if isOnMac(.dictation) { rows.insert(.microphone) }
        if isOnMac(.shelfPictures) { rows.insert(.screenRecording) }
        // The top bar's Wi-Fi name, and its clock's events and reminders.
        if isOnMac(.topBar) { rows.formUnion([.location, .calendars, .reminders]) }
        return Onboarding.Row.allCases.filter(rows.contains)
    }

    /// Ticking an item ticks what it needs (`needs`: a formula, Homebrew), and unticking Homebrew unticks them while it is
    /// missing.
    func set(_ item: SetupItem, _ on: Bool) {
        guard open(item) else { return }
        if on { picked.insert(item) } else { picked.remove(item) }
        if on { picked.formUnion(item.needs.filter { !onMac.contains($0) }) }
        guard !onMac.contains(.homebrew) else { return }
        if !on && item == .homebrew { picked.subtract(SetupGroup.helpers.items) }
    }

    /// A feature row's switch: ticks or unticks each of its helpers still to install, with what they need.
    func set(_ feature: SetupFeature, _ on: Bool) {
        for item in feature.helpers { set(item, on) }
    }

    /// A feature row's line: what it gives, and that it ticks Homebrew too while Homebrew is not on this Mac.
    func detail(_ feature: SetupFeature) -> String {
        feature.helpers.contains { $0.needs.contains { !onMac.contains($0) } } ? feature.detail + " · ticks Homebrew too" : feature.detail
    }

    /// A feature row ticks once every helper it still needs is ticked.
    func picked(_ feature: SetupFeature) -> Bool {
        let missing = feature.helpers.filter(open)
        return !missing.isEmpty && missing.allSatisfy(picked.contains)
    }

    /// What a Pick by hand row says in place of its switch.
    enum Held: Equatable { case onMac, ran(String) }

    /// An item's: on this Mac, or its state in the last run's record; nil while it can be ticked.
    func held(_ item: SetupItem) -> Held? {
        if onMac.contains(item) { return .onMac }
        return ledger[item].map { .ran($0.state.words) }
    }

    /// A feature row's: on this Mac when all its helpers are, else its helpers' state in the record, the first unsettled
    /// one first; nil while one can still be ticked.
    func held(_ feature: SetupFeature) -> Held? {
        if feature.helpers.allSatisfy(onMac.contains) { return .onMac }
        guard !feature.helpers.contains(where: open) else { return nil }
        let states = feature.helpers.compactMap { ledger[$0]?.state }
        return (states.first { !$0.settled } ?? states.first).map { .ran($0.words) }
    }

    // MARK: The run

    /// Starts `items` in the plan's order: the feature switches, keys, Pilot's settings and file kinds at once, then the
    /// downloads, then the helpers' Terminal run. Each records what was there before it changes it; a feature switch
    /// runs only while it reads off, so its Undo writes off again.
    func start(_ items: [SetupItem]) {
        let run = SetupItem.allCases.filter { items.contains($0) && open($0) }
        problem = nil
        phase = .run
        defaults.set(false, forKey: Self.againKey)
        guard !run.isEmpty else { return }
        for item in run { ledger[item] = Change(state: .waiting) }
        log.notice("setup: \(run.map(\.rawValue).joined(separator: ", "), privacy: .public)")

        for item in run {
            switch item {
            case .notesKey:
                guard let role = item.role else { continue }
                ledger[item]?.before = system.picks.picks[role]
                system.picks.set(role, AppRolePicks.pilot)
                ledger[item]?.state = .done
            case .launchAtLogin:
                ledger[item]?.state = system.launchAtLogin(true).map(State.failed) ?? .done
            case .command:
                ledger[item]?.state = system.linkCommand(true).map(State.failed) ?? .done
            default:
                guard let on = item.setting?.on else { continue }
                ledger[item]?.state = .running("turning on")
                write(item, on) { $0.map(State.failed) ?? .done }
            }
        }
        let dictation = run.contains(.dictation), voices = run.contains(.voices)
        if dictation { ledger[.dictation]?.before = system.speechPick }
        if dictation || voices { system.startDownloads(dictation: dictation, voices: voices) }

        let helpers = run.filter { $0.group == .helpers }
        if !helpers.isEmpty {
            let script = SetupScript.script(helpers.compactMap(step), status: system.statusPath)
            heard = Date()
            if let failure = system.runScript(script, title: "Set up Pilot's helpers") {
                for item in helpers { ledger[item]?.state = .failed(failure) }
            }
        }
        save()
        refresh()
        watch()
    }

    /// A helper's step: its install, the command that proves it, and Install's record of a formula.
    private func step(_ item: SetupItem) -> SetupScript.Step? {
        guard let check = item.command else { return nil }
        if item == .homebrew { return SetupScript.Step(id: item.rawValue, command: Helper.homebrew.install, check: check, label: "Homebrew's installer") }
        guard let formula = item.formula, let package = Package(.formula, formula) else { return nil }
        return SetupScript.Step(id: item.rawValue, command: package.install, check: check, hook: InstallModule.hook("installed", key: package.key))
    }

    /// A feature switch written, which a store may take a moment over (the dock, the top bar): its state once it settles,
    /// from the store's refusal or nil, then saved.
    private func write(_ item: SetupItem, _ value: JSONValue, settled: @escaping (String?) -> State) {
        guard let key = item.setting?.key else { return }
        Task {
            ledger[item]?.state = settled(await system.set(key, value))
            save()
        }
    }

    /// Whether anything still runs: a helper or download not settled, or a helper's undo in Terminal.
    var isLive: Bool { ledger.values.contains { !$0.state.settled } }

    /// Once a second while something runs; stops itself once nothing does.
    private func watch() {
        guard timer == nil, isLive else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Reads the helpers' status file once, each download's state, and whether an undone helper is gone. Saves when a
    /// state changes kind (a download's percentage alone is not saved). Nothing heard for `quietLimit` ends what still
    /// runs, so the poll never outlives a Terminal window that was killed or an undo that was cancelled.
    func refresh() {
        let before = ledger
        let helpers = ledger.keys.filter { $0.group == .helpers }
        let quiet = State.failed(Self.quietReason)
        let pending = helpers.filter { ledger[$0]?.state == .waiting || ledger[$0]?.state == quiet || isRunning($0) }
        if !pending.isEmpty, let text = system.readStatus() {
            let read = SetupScript.read(text, ids: helpers.map(\.rawValue))
            for item in pending {
                switch read.outcomes[item.rawValue] {
                // Only a final reading replaces a quiet mark (reviewer, T54): "installing" would leave it live with no poll.
                case .installing?: if ledger[item]?.state != quiet { ledger[item]?.state = .running("installing") }
                case .done?: ledger[item]?.state = .done
                case .failed(let why)?: ledger[item]?.state = .failed(Self.retry(why))
                case nil: if read.finished { ledger[item]?.state = .failed(Self.retry("the run ended before it")) }
                }
            }
        }
        for item in [SetupItem.dictation, .voices] where ledger[item].map({ (!$0.state.settled && $0.state != .undoing) || $0.state == quiet }) == true {
            let now = system.download(item)
            if ledger[item]?.state == quiet {
                switch now {
                case .ready: ledger[item]?.state = .done
                case .failed(let why): ledger[item]?.state = .failed(why)
                default: break
                }
                continue
            }
            ledger[item]?.state = switch now {
            case .absent: .waiting
            case .downloading(let share): .running("downloading \(Int(share * 100))%")
            case .preparing: .running("preparing")
            case .ready: .done
            case .failed(let why): .failed(why)
            }
        }
        let still = State.undoFailed(Self.stillReason)
        for item in helpers where (ledger[item]?.state == .undoing || ledger[item]?.state == still) && !system.installed(item) {
            ledger[item]?.state = .undone
        }
        if ledger != before { heard = Date() }
        if isLive, Date().timeIntervalSince(heard) > Self.quietLimit {
            for (item, change) in ledger where !change.state.settled { ledger[item]?.state = change.state == .undoing ? still : quiet }
        }
        if ledger.mapValues(\.state.kind) != before.mapValues(\.state.kind) { save() }
        if !isLive { timer?.invalidate(); timer = nil }
    }

    /// A helper's failure line names where to try again: onboarding never reruns one (reviewer, T54).
    private static func retry(_ why: String) -> String { "\(why). You can install it from \(AppPlace(.helpers).path)" }

    private func isRunning(_ item: SetupItem) -> Bool { if case .running? = ledger[item]?.state { true } else { false } }

    private func save() {
        let coded = ledger.mapValues { Change(state: Self.coded($0.state), before: $0.before) }
        if let data = try? JSONEncoder().encode(coded) { defaults.set(data, forKey: Self.ledgerKey) }
    }

    // MARK: Undo

    /// The changes Undo can put back: done, in the plan's order; no helper while the Terminal run still installs one.
    func undoable(_ group: SetupGroup) -> [SetupItem] {
        let busy = group == .helpers && group.items.contains { ledger[$0].map { !$0.state.settled } ?? false }
        return busy ? [] : group.items.filter { ledger[$0]?.state == .done }
    }

    /// What Undo asks first: removing Homebrew removes everything installed through it.
    static let homebrewWarning = "If you remove Homebrew, every app and tool that you installed with it goes too, not only Pilot's helpers."

    /// Puts each back: a helper is removed in Terminal (Homebrew by its own uninstaller, which takes the rest with it), a
    /// key goes back to its pick or Automatic, a file kind to its app, a download is deleted, launch at login goes off,
    /// the pilot command is unlinked, a feature switch is written off. Only what this run changed; the caller asks first for Homebrew (`homebrewWarning`).
    func undo(_ items: [SetupItem]) {
        let items = items.filter { undoable($0.group).contains($0) }
        guard !items.isEmpty else { return }
        log.notice("setup: undo \(items.map(\.rawValue).joined(separator: ", "), privacy: .public)")
        let helpers = items.filter { $0.group == .helpers }
        if !helpers.isEmpty {
            let formulas = helpers.compactMap(\.formula).compactMap { Package(.formula, $0) }
            if helpers.contains(.homebrew) {
                system.runInTerminal(Self.homebrewUninstall, title: "Remove Homebrew", onSuccess: VisibleRun.waitForReturn)
            } else {
                let hooks = formulas.map { InstallModule.hook("removed", key: $0.key) }
                system.runInTerminal("brew uninstall \(formulas.map(\.name).joined(separator: " "))", title: "Remove Pilot's helpers",
                                     onSuccess: (hooks + [VisibleRun.waitForReturn]).joined(separator: "; "))
            }
            // Homebrew's uninstaller takes every formula with it.
            let going = helpers.contains(.homebrew) ? undoable(.helpers) : helpers
            for item in going { ledger[item]?.state = .undoing }
        }
        for item in items {
            switch item {
            case .notesKey:
                guard let role = item.role else { continue }
                system.picks.set(role, ledger[item]?.before)
                ledger[item]?.state = .undone
            case .dictation, .voices:
                system.removeDownload(item, pick: ledger[item]?.before)
                ledger[item]?.state = .undone
            case .launchAtLogin:
                ledger[item]?.state = system.launchAtLogin(false).map(State.undoFailed) ?? .undone
            case .command:
                ledger[item]?.state = system.linkCommand(false).map(State.undoFailed) ?? .undone
            default:
                guard let off = item.setting?.off else { continue }
                ledger[item]?.state = .undoing
                write(item, off) { $0.map(State.undoFailed) ?? .undone }
            }
        }
        heard = Date()
        save()
        watch()
    }

    /// Homebrew's own uninstaller, which asks before it removes anything.
    static let homebrewUninstall = #"/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/uninstall.sh)""#

    // MARK: What the screens say

    /// The run's title: "Setting up · 8 of 13" while it runs, then what came of it.
    var title: String {
        let total = ledger.count, failed = ledger.values.count { if case .failed = $0.state { true } else { false } }
        if total == 0 { return "Nothing to set up" }
        if isLive { return "Setting up · \(ledger.values.count { $0.state.settled }) of \(total)" }
        return failed == 0 ? "Set up · \(total) of \(total) done" : "Set up · \(total - failed) done, \(failed) failed"
    }

    /// A group's line: each item with its state, done ones ticked ("Homebrew ✓ · Mole ✓ · webp installing · npm").
    func line(_ group: SetupGroup) -> String {
        group.items.compactMap { item in
            guard let state = ledger[item]?.state else { return nil }
            return switch state {
            case .done: "\(item.short) ✓"
            case .waiting: item.short
            default: "\(item.short) \(state.words)"
            }
        }
        .joined(separator: " · ")
    }

    /// A group's settled and done counts, for its bar and count; nil when the run has none of it.
    func share(_ group: SetupGroup) -> (settled: Int, done: Int, total: Int)? {
        let mine = group.items.compactMap { ledger[$0] }
        return mine.isEmpty ? nil : (mine.count { $0.state.settled }, mine.count { $0.state == .done }, mine.count)
    }

    /// Fork's count: "3 changes", or what of them is on this Mac already.
    var forkCount: String {
        let n = recommended.count
        let base = "\(n) change\(n == 1 ? "" : "s")"
        let there = onMac.count(where: SetupItem.recommended.contains)
        return there == 0 ? base : "\(base) · \(there) already on this Mac"
    }

    /// Whether the helpers' run needs the Mac's login, because Homebrew is in it.
    var asksForMacLogin: Bool { recommended.contains(.homebrew) }

    #if DEBUG
    /// A render's state in place of a run: what is on its Mac, what is ticked, the ledger.
    func seed(onMac: Set<SetupItem>, picked: Set<SetupItem> = [], ledger: [SetupItem: Change] = [:], phase: Phase) {
        self.onMac = onMac
        self.picked = picked
        self.ledger = ledger
        self.phase = phase
    }
    #endif
}
