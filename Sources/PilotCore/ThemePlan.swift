import Foundation

/// Local authority, supplied explicitly by composition, separate from portable manifests.
public struct ThemeBinding: Codable, Equatable, Sendable {
    public let root, config, generated: String
    public init(root: String, config: String, generated: String) { self.root = root; self.config = config; self.generated = generated }
}

/// Future codecs implement lossless selected-key / membership edits here, rather than owning a parent object/array.
public enum ThemeSelector: Codable, Equatable, Sendable {
    case file
    case jsonValue(path: [String])
    case jsonMembership(path: [String], element: String, removeEmptyContainer: Bool)
    case block(begin: String, end: String, prefix: Int)
    /// A marked block right after one exact line, for a format that cannot take it at the end. Owns the newline before it.
    case blockAfter(anchor: String, begin: String, end: String)

    public func overlaps(_ other: ThemeSelector) -> Bool {
        if case .file = self { return true }; if case .file = other { return true }
        switch (self, other) {
        case (.jsonValue(let a), .jsonValue(let b)): return a.starts(with: b) || b.starts(with: a)
        case (.jsonMembership(let a, let x, _), .jsonMembership(let b, let y, _)): return a == b && x == y || a != b && (a.starts(with: b) || b.starts(with: a))
        case (.jsonValue(let a), .jsonMembership(let b, _, _)), (.jsonMembership(let b, _, _), .jsonValue(let a)): return a.starts(with: b) || b.starts(with: a)
        default: return true
        }
    }
}

public struct ThemeMutation: Codable, Equatable, Sendable {
    public var target: ThemeSnapshot
    public let selector: ThemeSelector
    public let before, after: Data?
    public let replacement: Data?
    public let release: Bool?
    public let bindingID: String?
    public init(target: ThemeSnapshot, selector: ThemeSelector, before: Data?, after: Data?, replacement: Data?, release: Bool? = nil, bindingID: String? = nil) {
        self.target = target; self.selector = selector; self.before = before; self.after = after; self.replacement = replacement; self.release = release
        self.bindingID = bindingID
    }
}

/// Immutable input observations, retained in-process under an opaque ID; never accepted back from a caller as authority.
public struct ThemePlan: Sendable {
    public let id: String
    public let packID: String?
    public let revision: String?
    public let binding: ThemeBinding
    public let zed: ThemeBinding?
    public let zedOptOut: Bool
    public let obsidian: [ThemeBinding]
    public let obsidianOptOut: Bool
    public var observations: [ThemeSnapshot]
    public let style: String
    public let ledger: ThemeSnapshot
    public let protectedLegacy: ThemeSnapshot?
    public var mutations: [ThemeMutation]
    public let selection: ThemePack?
    public let warnings: [String]
    public let wallpaperState: ThemeWallpaperState?
    public let wallpapers: [ThemeWallpaperMutation]
    /// How many images the collection holds when it lists a folder rather than its files (My folder); nil when it lists the images themselves.
    public let wallpaperImages: Int?
    /// Wallpaper the person changed since the theme set it: their choice stays, and only Pilot's claim on it goes.
    public let keptWallpapers: [ThemeWallpaperTarget]
    /// Wallpaper claims carried as they are: a shipped pack whose pictures are not here leaves those screens alone, and
    /// Restore still puts each original back. No mutation, so nothing words them as a change.
    public let heldWallpapers: [ThemeWallpaperClaim]
    /// Claims as this plan read them where the ledger says otherwise: the file moved, its link points elsewhere, or its
    /// region was changed outside Pilot. A theme applies to every file (Sven, 2026-11-17), so the commit records these
    /// first and then writes over them like any other.
    public let takenFiles: [ThemeClaim]
    /// The regions among them changed outside Pilot, as they read now: each is copied to the backups folder before the write.
    public let backups: [ThemeClaim]
    /// The ledger's wallpaper claims moved onto the screens they name now (ThemeCoordinator.rekeyed), when that changed
    /// any: the commit records them first, as takenFiles.
    public let rekeyedWallpapers: [ThemeWallpaperClaim]?
    /// Pilot's own parts the person changed since the theme: Restore leaves them, Apply gives them this theme with the
    /// person's choice as what Restore puts back.
    public let keptLook: [String]
    public let reloads: [ThemeReloadIntent]
    /// Ghostex's interface settings as read for this plan; nil when it is closed, absent or not bound.
    public let ghostexState: [String: String]?
    public let ghostex: [ThemeSettingMutation]
    /// What Pilot owns in Ghostex once this plan is committed.
    public let ghostexClaims: [ThemeSettingClaim]
    /// Claims in the settings of an app that is not installed now, carried as they are: nothing there is read or written
    /// until it is back, or Restore puts the person's own settings back.
    public let heldClaims: [ThemeClaim]
    public let apps: [ThemeAppBinding]
    /// The pack's files as its load found them (ThemePackStore.Loaded.stamps): a press checks them in place of loading the
    /// pack again (speed spec T5). Empty for Restore.
    public let packStamps: [String: ThemeFileStamp]
    public init(id: String, packID: String?, revision: String?, binding: ThemeBinding, style: String, ledger: ThemeSnapshot,
                protectedLegacy: ThemeSnapshot?, zed: ThemeBinding? = nil, zedOptOut: Bool = false, observations: [ThemeSnapshot] = [], obsidian: [ThemeBinding] = [], obsidianOptOut: Bool = false, mutations: [ThemeMutation], selection: ThemePack?, warnings: [String], wallpaperState: ThemeWallpaperState? = nil, wallpapers: [ThemeWallpaperMutation] = [], wallpaperImages: Int? = nil, keptWallpapers: [ThemeWallpaperTarget] = [], heldWallpapers: [ThemeWallpaperClaim] = [], takenFiles: [ThemeClaim] = [], backups: [ThemeClaim] = [], rekeyedWallpapers: [ThemeWallpaperClaim]? = nil, keptLook: [String] = [], reloads: [ThemeReloadIntent] = [], ghostexState: [String: String]? = nil, ghostex: [ThemeSettingMutation] = [], ghostexClaims: [ThemeSettingClaim] = [], heldClaims: [ThemeClaim] = [], apps: [ThemeAppBinding] = [], packStamps: [String: ThemeFileStamp] = [:]) {
        self.id = id; self.packID = packID; self.revision = revision; self.binding = binding; self.style = style
        self.zed = zed; self.zedOptOut = zedOptOut; self.observations = observations
        self.obsidian = obsidian; self.obsidianOptOut = obsidianOptOut
        self.ledger = ledger; self.protectedLegacy = protectedLegacy; self.mutations = mutations; self.selection = selection; self.warnings = warnings
        self.wallpaperState = wallpaperState; self.wallpapers = wallpapers; self.wallpaperImages = wallpaperImages; self.keptWallpapers = keptWallpapers; self.heldWallpapers = heldWallpapers; self.takenFiles = takenFiles; self.backups = backups; self.rekeyedWallpapers = rekeyedWallpapers; self.keptLook = keptLook
        self.reloads = reloads
        self.ghostexState = ghostexState; self.ghostex = ghostex; self.ghostexClaims = ghostexClaims; self.heldClaims = heldClaims; self.apps = apps; self.packStamps = packStamps
    }
}

/// A file's identity without reading it: device, inode, size and its change times, links followed. An in-place edit moves
/// the times, a replacement the inode, a file added or removed its folder's; a path that is not there stamps as zero, so one
/// that appears differs.
public struct ThemeFileStamp: Equatable, Sendable {
    let device: Int32, inode: UInt64, size: Int64, modified: Int, changed: Int
    public static func of(_ path: String) -> ThemeFileStamp {
        var info = stat()
        guard stat(path, &info) == 0 else { return ThemeFileStamp(device: 0, inode: 0, size: -1, modified: 0, changed: 0) }
        func nanoseconds(_ time: timespec) -> Int { time.tv_sec * 1_000_000_000 + time.tv_nsec }
        return ThemeFileStamp(device: info.st_dev, inode: info.st_ino, size: info.st_size, modified: nanoseconds(info.st_mtimespec), changed: nanoseconds(info.st_ctimespec))
    }
    /// Whether every stamped file and folder is as it was: a pack its load stamped (ThemePackStore.Loaded), unchanged since.
    public static func unchanged(_ stamps: [String: ThemeFileStamp]) -> Bool {
        !stamps.isEmpty && stamps.allSatisfy { of($0.key) == $0.value }
    }
}

/// Explicit local display/workspace observations. Portable packs never provide these bindings or preferences.
public struct ThemeWallpaperState: Codable, Equatable, Sendable {
    public struct Display: Codable, Equatable, Sendable {
        public let id: String
        public let workspace: String?
        public let portrait: Bool
        public let image: String?
        public let pinned: Bool
        /// The display's vendor:model:serial (LiveDisplay.identity), which outlasts `id`, macOS's UUID: a restart may
        /// hand a display a new UUID (Sven's ultrawide, 2026-11-16). Nil when it has no EDID.
        public let identity: String?
        public init(id: String, workspace: String?, portrait: Bool, image: String?, pinned: Bool, identity: String? = nil) {
            self.id = id; self.workspace = workspace; self.portrait = portrait; self.image = image; self.pinned = pinned; self.identity = identity
        }
    }
    public let sources: [String]
    public let displays: [Display]
    /// Existing order/shuffle/timer/fit/screen/workspace settings, observed for freshness, never replaced by a pack.
    public let preferences: [String: JSONValue]
    public init(sources: [String], displays: [Display], preferences: [String: JSONValue]) {
        self.sources = sources; self.displays = displays; self.preferences = preferences
    }
    public func value(_ target: ThemeWallpaperTarget) throws -> ThemeWallpaperValue {
        switch target {
        case .sources: return .sources(sources)
        case .display(let id):
            guard let display = displays.first(where: { $0.id == id }), !display.pinned else { throw ThemeFailure("wallpaper display unavailable or personally overridden") }
            return .image(display.image)
        }
    }
    public func validate() throws {
        guard Set(displays.map(\.id)).count == displays.count, displays.allSatisfy({ !$0.id.isEmpty }),
              sources.allSatisfy({ $0.hasPrefix("/") }), displays.allSatisfy({ $0.image == nil || $0.image!.hasPrefix("/") }) else { throw ThemeFailure("invalid locally bound wallpaper state") }
    }
}

public enum ThemeWallpaperTarget: Codable, Equatable, Sendable { case sources, display(String) }
public enum ThemeWallpaperValue: Codable, Equatable, Sendable { case sources([String]), image(String?) }
public struct ThemeWallpaperMutation: Codable, Equatable, Sendable {
    public let target: ThemeWallpaperTarget
    public let before, after: ThemeWallpaperValue
    public let release: Bool
    public init(target: ThemeWallpaperTarget, before: ThemeWallpaperValue, after: ThemeWallpaperValue, release: Bool = false) {
        self.target = target; self.before = before; self.after = after; self.release = release
    }
}

/// The apps a theme follows besides Ghostty, Zed and Obsidian. Paths and folder names are taken from each app's own
/// documentation; none of these apps has been run against this code, so what each one does with the file is unverified.
public enum ThemeAppKind: String, Codable, CaseIterable, Sendable {
    case vscode, cursor, windsurf, vscodium, kitty, alacritty, wezterm, iterm2, warp, btop, lazygit, neovim, fish, vesktop, claude
    public static let schemeName = "Pilot Theme"
    public var name: String {
        switch self {
        case .vscode: "VS Code"; case .cursor: "Cursor"; case .windsurf: "Windsurf"; case .vscodium: "VSCodium"
        case .kitty: "Kitty"; case .alacritty: "Alacritty"; case .wezterm: "WezTerm"; case .iterm2: "iTerm2"; case .warp: "Warp"; case .btop: "btop"
        case .lazygit: "lazygit"; case .neovim: "Neovim"; case .fish: "fish"; case .vesktop: "Vesktop"; case .claude: "Claude Code"
        }
    }
    /// What on this Mac says the app is installed.
    public var sign: ThemeInstalls.Sign {
        switch self {
        case .vscode: .init("Visual Studio Code.app", "com.microsoft.VSCode"); case .cursor: .init("Cursor.app", "com.todesktop.230313mzl4w4u92")
        case .windsurf: .init("Windsurf.app", "com.exafunction.windsurf"); case .vscodium: .init("VSCodium.app", "com.vscodium")
        case .kitty: .init("kitty.app", "net.kovidgoyal.kitty", "kitty"); case .alacritty: .init("Alacritty.app", "org.alacritty", "alacritty")
        case .wezterm: .init("WezTerm.app", "com.github.wez.wezterm", "wezterm"); case .iterm2: .init("iTerm.app", "com.googlecode.iterm2")
        case .warp: .init("Warp.app", "dev.warp.Warp-Stable"); case .vesktop: .init("vesktop.app", "dev.vencord.vesktop")
        case .btop: .init(command: "btop"); case .lazygit: .init(command: "lazygit"); case .neovim: .init(command: "nvim")
        case .fish: .init(command: "fish"); case .claude: .init(command: "claude")
        }
    }
    /// Where the popup lists it (Sven 2027-01-01).
    public enum Group: String, Codable, CaseIterable, Sendable { case terminals = "Terminals", editors = "Editors", others = "Others" }
    public var group: Group {
        switch self {
        case .kitty, .alacritty, .wezterm, .iterm2, .warp, .fish: .terminals
        case .vscode, .cursor, .windsurf, .vscodium, .neovim: .editors
        case .btop, .lazygit, .vesktop, .claude: .others
        }
    }
    /// What the app does with the theme, when a person has to do something for it to show.
    public var followUp: String? {
        switch self {
        case .kitty: "Reload Kitty's config (Ctrl+Cmd+,) to see it."
        case .wezterm: "WezTerm: add config.color_scheme = '\(Self.schemeName)' to your wezterm.lua."
        case .iterm2: "iTerm2: pick the profile named \(Self.schemeName) in its Profiles settings."
        case .claude: "Claude Code: type /theme in it once and pick \(Self.schemeName). After that it follows each theme right away."
        case .warp: "Warp: pick \(Self.schemeName) once in its Settings, under Appearance, Themes. After that it follows each theme right away."
        case .lazygit: "lazygit shows the theme the next time it starts. If it is open, quit it (q) and start it again."
        // Pilot never reaches into a running nvim: nothing outside it can reload its colours safely.
        case .neovim: "Neovim shows the theme the next time it starts. If it is already open, run :colorscheme pilot."
        case .fish: "fish shows the theme in each new shell. If one is already open, run exec fish."
        // Vesktop reads its settings once at start, and follows its themes folder live after that (Vencord's source).
        case .vesktop: "Vesktop: quit it (Cmd+Q) and open it again once to turn the theme on. After that it follows each theme right away."
        default: nil
        }
    }
}

/// What is installed on this Mac: app bundles in its Applications folders, or anywhere else macOS knows them (`known`, by
/// bundle id), and commands in the folders a person's shell looks in.
public struct ThemeInstalls {
    /// Zed's Preview and Nightly read the same settings folder.
    public static let zed = Sign("Zed.app", "dev.zed.Zed", "zed", also: ["Zed Preview.app": "dev.zed.Zed-Preview", "Zed Nightly.app": "dev.zed.Zed-Nightly"])
    public static let obsidian = Sign("Obsidian.app", "md.obsidian")
    public static let ghostty = Sign("Ghostty.app", "com.mitchellh.ghostty", "ghostty")
    public struct Sign: Sendable {
        /// Each bundle's name with its id.
        let bundles: [String: String]
        let command: String?
        public init(_ bundle: String, _ id: String, _ command: String? = nil, also: [String: String] = [:]) {
            bundles = also.merging([bundle: id]) { $1 }; self.command = command
        }
        public init(command: String) { bundles = [:]; self.command = command }
    }
    let applications, commands: [String]
    let known: (String) -> Bool
    public init(applications: [String], commands: [String], known: @escaping (String) -> Bool = { _ in false }) {
        self.applications = applications; self.commands = commands; self.known = known
    }

    /// `elsewhere`: also anywhere outside those folders, which asks macOS.
    public func has(_ sign: Sign, elsewhere: Bool) -> Bool {
        let files = FileManager.default
        return sign.bundles.keys.contains { name in applications.contains { files.fileExists(atPath: $0 + "/" + name) } }
            || sign.command.map { name in commands.contains { files.isExecutableFile(atPath: $0 + "/" + name) } } == true
            || elsewhere && sign.bundles.values.contains(where: known)
    }

    /// Pilot runs with launchd's short PATH, so a command is looked for in the folders Install looks in too
    /// (InstallCheck.folders), MacPorts', nix's and bob's (Neovim), and in the bin of each hidden folder in the home
    /// (~/.nix-profile and a tool's own). No shell is started for it.
    public static func commandFolders(home: String, path: String?) -> [String] {
        let hidden = ((try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []).filter { $0.hasPrefix(".") }.sorted().map { "\(home)/\($0)/bin" }
        // Every Node nvm holds: InstallCheck takes one, and its default may be a name (lts/*).
        let nvm = home + "/.nvm/versions/node", nodes = ((try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? []).sorted().map { "\(nvm)/\($0)/bin" }
        return (path ?? "/usr/bin:/bin").split(separator: ":").map(String.init) + InstallCheck.folders(home: home) + nodes
            + ["/opt/local/bin", "/run/current-system/sw/bin", "/etc/profiles/per-user/\(NSUserName())/bin"]
            + ["bin", "go/bin", "Library/Application Support/bob/nvim-bin", ".local/share/bob/nvim-bin", "Library/pnpm", "Library/pnpm/bin", ".local/state/nix/profile/bin"].map { home + "/" + $0 } + hidden
    }
}

public struct ThemeAppBinding: Codable, Equatable, Sendable {
    public let kind: ThemeAppKind
    public let root: String
    public let config, generated: String?
    public init(kind: ThemeAppKind, root: String, config: String?, generated: String?) { self.kind = kind; self.root = root; self.config = config; self.generated = generated }
    public var paths: [String] { [generated, config].compactMap { $0 } }
}

/// Ghostex's window and sidebar colour, set through its own settings. Never its terminal colours (Sven, Q20, Q21).
public enum GhostexInterface {
    /// The window and sidebar settings Ghostex's custom colour square saves; a Ghostex without all of them counts as not there.
    public static let required = ["sidebarTheme", "darkThemePreset", "lightThemePreset", "customSidebarTitlebarBackgroundTintColor", "customSidebarTitlebarLightBackgroundTintColor"]
    /// Those and the chat's own Light or Dark (Sven, 2180: a light theme left the chat dark, light text on a light tint),
    /// which an older Ghostex without it simply skips.
    /// Colourfulness, sidebar and work area: Ghostex's numbers, read and written as their text.
    public static let numbers = ["themeSidebarContrast", "themeWorkAreaContrast"]
    public static let keys = required + ["sessionChatTheme"] + numbers
    /// Colourfulness at Full, Ghostex's -24 points: the window shows the picked colour itself, as Ghostex's own theme
    /// presets, since removed, set it. At Sven's Subtle (+4) a custom dark colour only nudges the neutral grey by its hue, so a dark pack
    /// looked like Ghostex's default (Sven on 2189, Lagoon).
    public static let full = "-24"

    /// How Ghostex's Settings › Interface names each one.
    public static let names = ["sidebarTheme": "Appearance", "darkThemePreset": "Dark mode colour", "lightThemePreset": "Light mode colour",
                               "customSidebarTitlebarBackgroundTintColor": "Custom dark tint", "customSidebarTitlebarLightBackgroundTintColor": "Custom light tint", "sessionChatTheme": "Chat theme",
                               "themeSidebarContrast": "Sidebar colourfulness", "themeWorkAreaContrast": "Work area colourfulness"]

    /// The colour Ghostex is tinted with: the pack's ground with Ghostex's work-area step taken out, as Ghostex's own theme
    /// presets, since removed, picked theirs. At Full Ghostex paints the sidebar the tint itself, and the work area, the
    /// chat and a terminal set to Theme the tint moved toward white, 1 % on a dark chrome and 25 % on a light one
    /// (`session_chat_background_for_chrome`), so they land on the ground. The pack's panel colour, tinted before, drew
    /// Ghostex lighter than every other app (Sven on 2363, Jade). A ground too deep for the step (pure black) gets the
    /// nearest Ghostex can draw, and one Ghostex resets (`reset`) the nearest blue it keeps.
    public static func tint(_ pack: ThemePack) throws -> String {
        guard let ground = pack.palette["background"] else { throw ThemeFailure("pack has no background colour") }
        let step: Float = pack.dark ? 0.01 : 0.25
        var channels = Contrast.rgb(Contrast.hex(ground)).map { channel in
            let target = Int(channel)
            return Double((0...255).last { workArea($0, step) == target } ?? (0...255).min { abs(workArea($0, step) - target) < abs(workArea($1, step) - target) }!)
        }
        if reset.contains(Contrast.hex(channels)) {
            let blue = channels[2]
            channels[2] = (0...255).map(Double.init).filter { !reset.contains(Contrast.hex([channels[0], channels[1], $0])) }.min { abs($0 - blue) < abs($1 - blue) }!
        }
        return String(format: "#%06X", Contrast.hex(channels))
    }

    /// The window colours Ghostex's removed theme presets wrote (its settings catalogue's `REMOVED_PRESET_DARK_TINTS` and
    /// `REMOVED_PRESET_LIGHT_TINTS`, 14.0.0, and #FCF3DA its phones add). A custom colour that is one of them reads as "still
    /// on that preset": every read of its settings puts that side back to Ghostex's default, colourfulness too, so the
    /// theme's own never shows and no retry sets it (Sven's Gruvbox, Nord and Tokyo Night, 2026-11-29 to 2026-12-22).
    static let reset = resetDark.union(resetLight).union([0xFCF3DA])
    private static let resetDark: Set<UInt32> = [
        0x002934, 0x121D20, 0x141C21, 0x161414, 0x171820, 0x171A23, 0x171B23, 0x181921, 0x181924, 0x181A22, 0x181A23, 0x191A22,
        0x1A1A1A, 0x1A1A22, 0x1A1B22, 0x1C1C2C, 0x1D1D26, 0x202234, 0x222538, 0x222639, 0x262626, 0x262834, 0x2B3339, 0x2C323E, 0x2E3244,
    ]
    private static let resetLight: Set<UInt32> = [
        0xD7D8DF, 0xE6E4D6, 0xEAECF2, 0xEEE6A6, 0xEFECDE, 0xF8F3E5, 0xFAECB4, 0xFDFAEB, 0xFFFAE4,
    ]
    /// Whether Ghostex resets this look's colour while its preset is Custom.
    public static func resets(_ key: String, _ colour: String) -> Bool {
        switch key {
        case "customSidebarTitlebarBackgroundTintColor": resetDark.contains(Contrast.hex(colour))
        case "customSidebarTitlebarLightBackgroundTintColor": resetLight.contains(Contrast.hex(colour))
        default: false
        }
    }

    /// The order the settings go in, and its reverse to put them back. Colourfulness first: it also sets how deep a custom
    /// colour is (Ghostex's guide), so it goes before the tint it would change. A preset leaves Custom before its tint is
    /// set and becomes Custom after, so Custom never meets the colour that was under another preset, which may be one
    /// Ghostex resets.
    public static func ordered(_ changes: [ThemeSettingMutation]) -> [(offset: Int, element: ThemeSettingMutation)] {
        func rank(_ change: ThemeSettingMutation) -> Int {
            if numbers.contains(change.key) { return 0 }
            if change.key.hasSuffix("TintColor") { return 2 }
            return change.key.hasSuffix("ThemePreset") && change.after == "custom" ? 3 : 1
        }
        return changes.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
    }

    /// One channel of Ghostex's work area for a tint channel: its step toward white in Float, rounded half up.
    static func workArea(_ channel: Int, _ step: Float) -> Int {
        let value = Float(channel)
        return Int((value + (255 - value) * step + 0.5).rounded(.down))
    }

    /// What Pilot sets in Ghostex for this pack: a custom colour at Full, never a removed preset's own (`reset`).
    public static func values(_ pack: ThemePack) throws -> [String: String] {
        let colour = try tint(pack)
        return ["sidebarTheme": pack.dark ? "dark-2" : "plain-light", "darkThemePreset": "custom", "lightThemePreset": "custom",
                "customSidebarTitlebarBackgroundTintColor": colour, "customSidebarTitlebarLightBackgroundTintColor": colour, "sessionChatTheme": pack.dark ? "dark" : "light",
                "themeSidebarContrast": full, "themeWorkAreaContrast": full]
    }

    /// A number setting's value as its text: whole numbers without a fraction, so a read matches what was written.
    public static func text(_ number: Double) -> String {
        number.rounded() == number && abs(number) < 1e9 ? String(Int(number)) : String(number)
    }

    /// Only these keys, with values that are safe as one command-line argument (Pilot passes them after `--`, so a
    /// negative number stays a value). A damaged ledger or journal adds no authority.
    public static func valid(key: String, values: [String]) -> Bool {
        keys.contains(key) && values.allSatisfy { value in
            !value.isEmpty && value.count <= 64 && (!value.hasPrefix("-") || (numbers.contains(key) && Double(value) != nil))
                && value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
        }
    }
}

public struct ThemeSettingClaim: Codable, Equatable, Sendable {
    public let key, original, last: String
    /// Values Pilot sent and never saw saved, so the setting may hold one: Pilot's own until a read finds it elsewhere.
    public let sent: [String]?
    public init(key: String, original: String, last: String, sent: [String]? = nil) { self.key = key; self.original = original; self.last = last; self.sent = sent?.isEmpty == true ? nil : sent }
    /// Whether this value is Pilot's own and not a person's later one.
    public func owns(_ value: String?) -> Bool { value == last || sentHolds(value) }
    public func sentHolds(_ value: String?) -> Bool { value.map { sent?.contains($0) == true } ?? false }
    /// Whether `sent` waits for the read that settles it. A tint is a colour only Pilot works out, so it is never dropped.
    public var unsettled: Bool { sent != nil && !key.hasSuffix("TintColor") }
    /// This claim once Ghostex has had its time and holds `value`: what it does not hold was never saved. nil once nothing
    /// of Pilot's is there.
    public func settled(_ value: String) -> ThemeSettingClaim? {
        guard unsettled else { return self }
        let held = sent?.filter { $0 == value } ?? []
        return original == last && (held.isEmpty || value == last) ? nil : .init(key: key, original: original, last: last, sent: held)
    }
}
public struct ThemeSettingMutation: Codable, Equatable, Sendable {
    public let key, before, after: String
    public init(key: String, before: String, after: String) { self.key = key; self.before = before; self.after = after }
}

public enum ThemeRegions {
    /// What a JSON file is once its last key has gone, comments aside from none: a file Pilot made goes with it.
    public static func emptyObject(_ bytes: Data?) -> Bool {
        bytes.map { String(decoding: $0, as: UTF8.self).filter { !$0.isWhitespace } == "{}" } ?? false
    }

    /// Container absence is distinct from an empty array; later unrelated members may keep a new container alive.
    public static func preservesContainer(_ selector: ThemeSelector, in actual: Data?, of expected: Data?) -> Bool {
        do {
        guard case .jsonMembership(let path, _, _) = selector else { return true }
        let a = try ThemeJSONC(actual ?? Data("{}".utf8)).node(path)
        let e = try ThemeJSONC(expected ?? Data("{}".utf8)).node(path)
        if e != nil { return a != nil }
        if case .array(_, let members) = a { return !members.isEmpty }
        if case nil = a { return true }; return false
        } catch { return false }
    }

    public static func range(_ selector: ThemeSelector, in bytes: Data?) throws -> Range<Int>? {
        if case .jsonMembership(let path, let element, _) = selector { return try bytes.flatMap { try ThemeJSONC($0).membership(path, element: element)?.span } }
        if case .jsonValue(let path) = selector { return try bytes.flatMap { try ThemeJSONC($0).node(path)?.span } }
        if case .blockAfter(_, let begin, let end) = selector { return try range(.block(begin: begin, end: end, prefix: 1), in: bytes) }
        guard case .block(let begin, let end, let prefix) = selector else { return bytes.map { 0..<$0.count } }
        guard let bytes else { return nil }
        guard let text = String(data: bytes, encoding: .utf8) else { throw ThemeFailure("config is not UTF-8") }
        // Byte offsets retain BOM, CRLF, blank lines and the absence of a final newline.
        let data = Array(bytes), starts = [0] + data.indices.filter { data[$0] == 10 }.map { $0 + 1 }
        var bs: [Int] = [], es: [Int] = []
        for start in starts where start < data.count {
            var finish = start
            while finish < data.count && data[finish] != 10 { finish += 1 }
            let line = String(decoding: data[start..<finish], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if line == begin { bs.append(start) }
            if line == end { es.append(finish > start && data[finish - 1] == 13 ? finish - 1 : finish) }
        }
        if bs.isEmpty && es.isEmpty {
            guard !text.contains(begin), !text.contains(end) else { throw ThemeFailure("broken theme markers") }
            return nil
        }
        guard bs.count == 1, es.count == 1, bs[0] < es[0],
              text.components(separatedBy: begin).count == 2, text.components(separatedBy: end).count == 2 else { throw ThemeFailure("broken or duplicate theme markers") }
        guard prefix >= 0, prefix <= 2, bs[0] >= prefix,
              prefix == 0 || data[(bs[0] - prefix)..<bs[0]].allSatisfy({ $0 == 10 || $0 == 13 }) else { throw ThemeFailure("owned marker separator changed") }
        return (bs[0] - prefix)..<es[0]
    }

    public static func owned(_ selector: ThemeSelector, in bytes: Data?) throws -> Data? {
        guard let bytes, let range = try range(selector, in: bytes) else { return nil }
        return bytes.subdata(in: range)
    }

    /// Two owned regions that say the same thing: equal bytes, or for a JSON value the same parsed value, so an editor
    /// that reformats its settings on save leaves Pilot's colours Pilot's.
    public static func sameMeaning(_ selector: ThemeSelector, _ a: Data?, _ b: Data?) -> Bool {
        if a == b { return true }
        switch selector {
        case .jsonValue, .jsonMembership:
            guard let a, let b,
                  let x = try? JSONSerialization.jsonObject(with: a, options: [.json5Allowed, .fragmentsAllowed]) as? NSObject,
                  let y = try? JSONSerialization.jsonObject(with: b, options: [.json5Allowed, .fragmentsAllowed]) as? NSObject else { return false }
            return x.isEqual(y)
        default: return false
        }
    }

    public static func replacing(_ selector: ThemeSelector, in bytes: Data?, with owned: Data?, insertedPrefix: Data = Data()) throws -> Data? {
        if case .file = selector { return owned }
        if case .jsonValue(let path) = selector {
            return try ThemeJSONC(bytes ?? Data("{}".utf8)).replacing(path, with: owned)
        }
        if case .jsonMembership(let path, let element, let removeEmpty) = selector {
            return try ThemeJSONC(bytes ?? Data("{}".utf8)).replacingMembership(path, element: element, with: owned, removeEmptyContainer: removeEmpty)
        }
        var file = bytes ?? Data()
        if let range = try range(selector, in: bytes) { file.replaceSubrange(range, with: owned ?? Data()) }
        else if case .blockAfter(let anchor, _, _) = selector, let owned {
            let text = String(decoding: file, as: UTF8.self)
            var offset = 0, hits: [Int] = []
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                if line.trimmingCharacters(in: .whitespaces) == anchor { hits.append(offset + line.utf8.count) }
                offset += line.utf8.count + 1
            }
            guard hits.count < 2 else { throw ThemeFailure("expected line \(anchor) is there more than once") }
            guard let found = hits.first else { throw ThemeFailure("expected line is missing") }
            file.insert(contentsOf: owned, at: found)
        }
        else if let owned { file.append(insertedPrefix); file.append(owned) }
        guard try self.owned(selector, in: file) == owned else { throw ThemeFailure("replacement does not preserve owned region") }
        return file
    }
}
