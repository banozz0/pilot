import Foundation

/// One page of Pilot's app window (story 40; layout rework C3, Sven 2026-10-10, design Wa6fPGPUhV2VcmJ4vGXZQ5): the window
/// is where every setting lives, each on the page of the thing it changes. Each sits in an AppArea
/// (2026-10-11).
/// Sven 2026-10-10 ("the sidebar maybe needs to be better split"): Snippets left Clipboard for a page of its own, Files is
/// new (the file converter, and File search from Menu), and the tools you use all day sit in a Tools group. Stats left
/// Activity for a page of its own after it (Sven 2026-10-10: "set Stats as its own page under Activity").
/// Voice holds Dictation and Read aloud, so both sit with the tools (2026-10-16).
/// Page map (Sven, 2026-10-17, Q207-Q211): Ask is AI. The menu's page is Launcher, in an
/// area of its own (P37, Sven 2026-10-18, Q284, Q285); still `menu` in links. Update & Clean left the top of Activity ›
/// Reports for a Mac page of its own (Sven 2026-10-20: "update and clean should be in the Pilot app under Mac"). Fonts left
/// Install for a page of its own (Sven, 2026-11-01: "for fonts i think its better to have its own page") and went again: Pilot no longer
/// sets other apps' fonts (Sven, 2026-11-23) nor its own (Sven, 2026-11-24); Install's search installs them. The Developer
/// pages, Configs and Repos, left Pilot (Sven, 2026-11-22, Q351).
/// The pages split (Sven, 2026-11-15) made Workspaces and Tiling one page with tabs across its top; on build 19 he kept the
/// split but not the top tabs ("instead of top rail keep the sidebar", Q291), so they are two pages again, listed in the
/// Windows area's sidebar. Reports came onto Update & Clean's front under the Update and Clean block
/// (Sven, 2026-11-16).
public enum AppPage: String, CaseIterable, Sendable {
    case home, binds, menu, workspaces, tiling, menuBar, dock, look, system, upkeep, clipboard, captures, snippets, notes, files, ai, voice,
         install, openWith, general, extensions, extras, keepAwake, canvas

    /// The area the page sits in (window directions, Sven 2026-10-11).
    public var area: AppArea { AppArea.allCases.first { $0.pages.contains(self) } ?? .home }

    public var title: String {
        switch self {
        case .home: "Home"
        case .binds: "Binds"
        case .menu: "Launcher"
        case .workspaces: "Workspaces"
        case .tiling: "Tiling"
        case .menuBar: "Menu bar"
        case .dock: "Dock"
        case .look: "Look"
        case .system: "System"
        case .upkeep: "Update & Clean"
        case .clipboard: "Clipboard"
        case .captures: "Captures"
        case .snippets: "Snippets"
        case .notes: "Notes"
        case .files: "Files"
        case .install: "Install"
        case .openWith: "Open with"
        case .general: "Pilot"
        case .ai: "AI"
        case .voice: "Voice"
        case .extensions: "Extensions"
        case .extras: "Extras"
        case .keepAwake: "Keep awake"
        case .canvas: "Canvas"
        }
    }

    /// The page's SF Symbol.
    public var symbol: String {
        switch self {
        case .home: "house"
        case .binds: "command"
        case .menu: "text.magnifyingglass"
        case .workspaces: "square.grid.2x2"
        case .tiling: "rectangle.split.3x1"
        case .menuBar: "menubar.rectangle"
        case .dock: "dock.rectangle"
        case .look: "paintpalette"
        case .system: "slider.horizontal.3"
        case .upkeep: "arrow.triangle.2.circlepath"
        case .clipboard: "doc.on.clipboard"
        case .captures: "camera.viewfinder"
        case .snippets: "text.quote"
        case .notes: "note.text"
        case .files: "doc.on.doc"
        case .install: "shippingbox"
        case .openWith: "arrow.up.forward.app"
        case .general: "gearshape"
        case .ai: "sparkles"
        case .voice: "waveform"
        case .extensions: "puzzlepiece.extension"
        case .extras: "switch.2"
        case .keepAwake: "cup.and.saucer"
        case .canvas: "scribble.variable"
        }
    }

    /// System (the feature trim, Sven 2026-11-19: hide): off the sidebar and Ctrl+Tab
    /// unless General's More pages switch is on; a link, the window's search and `pilot open` still reach it.
    public var isMorePage: Bool { self == .system }

    /// The parts a page holds as tabs or places on it (Binds' conflicts open as a sheet, not a tab).
    public var sections: [AppSection] { AppSection.allCases.filter { $0.page == self } }

    /// Pages whose own content is their first tab, before their parts, or whose parts are places on it (General, Look):
    /// every page but those that are only their parts. Look opens on its top, its Wallpaper a place on it.
    public var hasOwnContent: Bool { !Self.onlyParts.contains(self) }

    /// The pages that are their parts, opening on the first: Install on Catalogue.
    static let onlyParts: Set<AppPage> = [.install]

    /// The part a page opens on: none for a page with its own content, else its first.
    public var firstSection: AppSection? { hasOwnContent ? nil : sections.first }

    /// The tabs in a page's header, at every window width (P36, Sven 2026-10-18, Q267): its own content first when it has
    /// some, then its parts; none for a single page.
    public var tabs: [(value: AppSection?, title: String)] {
        // A More tab last, whatever order the parts are declared in (simplify-pages T7).
        let tabs = sections.filter(\.isTab)
        let parts = (tabs.filter { !$0.isMore } + tabs.filter(\.isMore)).map { (value: Optional($0), title: $0.title) }
        guard !parts.isEmpty else { return [] }
        return hasOwnContent ? [(nil, ownTitle)] + parts : parts
    }

    /// The tab of a page's own content: Menu's the rows Hyper+Space shows.
    var ownTitle: String {
        switch self {
        case .binds: "Keyboard"
        case .menu: "Your menu"
        case .files: "Files"
        case .ai: "Chat"
        case .captures: "Capture"
        default: title
        }
    }

    /// The settings the page itself holds, so the search lands on it from a setting's name.
    var keywords: [String] {
        switch self {
        case .keepAwake, .canvas: []
        // Home's own since pilot-ui-redesign T6: its four switches, what needs you and Jump back in.
        case .home: ["status", "problems", "needs you", "switch", "switches", "bad day", "pilot on/off", "jump back in"]
        case .binds: ["bind", "key", "shortcut", "preset", "omarchy", "my binds", "sublayer", "reset"]
        // The front's words; Translate's and the rows to add moved with them to More (simplify-pages T15).
        case .menu: ["launcher", "menu", "hyper+space", "root", "menu rows", "pin", "order", "reorder", "show first"]
        case .snippets: ["snippet", "keyword", "text expansion", "expand", "placeholder", "template"]
        case .files: ["convert", "converter", "format", "png", "jpg", "heic", "webp", "pdf", "mp4", "mov", "mp3", "gif", "docx", "finder",
                      "right-click", "services"]
        // The front's words; the rest moved with their parts to More (simplify-pages T18).
        // The front's words; the rest moved with their controls to Tiling's More places (simplify-pages T9).
        case .tiling: ["gaps", "inner", "outer", "between windows", "screen edges", "tiler", "rescue", "border"]
        case .workspaces: ["windows", "workspace", "layout", "name", "delete workspace", "add workspace", "your widths", "own sizes", "spot", "preview"]
        case .menuBar: ["top bar", "status bar", "waybar", "hide", "autohide", "in the menu bar",
                        "bar preset", "full strip", "full bar", "floating strip", "three islands", "pills", "attached", "floating", "adjust sizes", "bar height"]
        // The front's words; the style, the menu's and window's layouts, the glass's tuning, the cursor and the wallpaper
        // folders moved with their blocks to Look's More (simplify-pages T20).
        case .look: ["theme", "wallpaper", "accent", "colours", "ghostty", "omarchy", "material", "glass", "light or dark"]
        // The front's words; the input, the keyboard layout and the mouse have their own places. Each part's keys are in its
        // card (pages round 5), so their words land here.
        // Keep awake's words are its own place's (GitHub issue 4).
        case .system: ["setup", "sound", "volume", "mute", "output", "speakers",
                       "bluetooth", "headphones", "airpods", "connect", "wi-fi", "wifi", "network", "join", "display", "resolution", "monitor",
                       "screen", "refresh rate", "sound in pilot", "wi-fi in pilot", "bluetooth in pilot", "displays in pilot", "media keys",
                       "volume up", "volume down"]
        case .upkeep: ["update", "upgrade", "outdated", "brew upgrade", "clean", "mole", "free space", "cache", "last run"]
        // The page's own words; its other blocks are places with their own.
        case .clipboard: ["clipboard", "history", "paste", "keep", "keep the last", "images", "save images", "passwords", "skip passwords",
                          "open clipboard"]
        // The front's words; the rest moved with their controls to Captures' More places (simplify-pages T13).
        case .captures: ["capture", "screenshot", "screen shot", "pictures", "after capture", "area", "full screen", "captures folder"]
        case .notes: ["notes", "quick notes", "scratch", "markdown", "notes folder", "vault", "inbox"]
        case .install: ["install", "search to install"]
        // The front's words; the role keys' moved with them to More (simplify-pages T11).
        case .openWith: ["default app", "open with", "main editor", "editor", "vs code", "browser", "defaults", "text", "markdown",
                         "all kinds"]
        // The front's words; the rest moved with their controls to Pilot's More places (simplify-pages T8).
        case .general: ["general", "hyper", "layer key", "caps lock", "launch at login", "startup", "setup again", "onboarding", "updates",
                        "check for updates", "support", "sponsor"]
        case .ai: ["ai", "ask", "chat", "quick ai", "claude", "ask claude", "ai chat"]
        case .extensions: ["extension", "preference", "password", "permission", "extensions folder"]
        // The front's words; magnification, placement, icon colours, the visualizer and Taken out moved to More (T17).
        case .dock: ["dock", "pilot dock", "dock widgets", "dock style", "dock size", "auto-hide", "pins", "widgets", "dock workspace", "dock per workspace"]
        // The front's words; the rest moved with their controls to Voice's More places (simplify-pages T12).
        case .voice: ["dictation", "dictate", "read aloud", "speech", "speak", "voice", "text to speech", "tts", "speed", "speech to text",
                      "whisper", "parakeet", "speech model", "transcribe", "microphone", "kokoro"]
        // Its tools' words are their own pages'.
        case .extras: ["extras", "extra tools", "small tools", "optional", "turn off a tool", "add a tool"]
        }
    }
}

/// The window's top level (window directions, Sven 2026-10-11, design 6D3E1T482hjVZaUkgMvvDb): Home, eight areas, and
/// Pilot at the foot. A page shows only inside its area; Cmd+1 to 9 and 0 open the areas in the tab bar's order, Cmd+E
/// Extensions, Cmd+, Pilot, as any Mac app's settings. Page names and pilot:// links stay as they were: an area is only where a page sits.
public enum AppArea: String, CaseIterable, Sendable {
    // The rail's order (the panel's is `tabOrder`, which also numbers the Cmd keys: `key`).
    // Look left Desktop for an area of its own (the pages split, Sven 2026-11-15).
    // Windows (Workspaces and Tiling, listed in its sidebar as any area's pages, Q291) sits under Keys (Sven on Q289:
    // "Workspaces and Tiling as its own page on the sidebar under Keys"). Extensions joined Launcher on build 19 and is an
    // area of its own again after AI (Sven's notes on build 19); Cmd+E opens it.
    case home, keys, windows, launcher, desktop, look, mac, tools, apps, ai, extensions, pilot

    /// Its pages in order. Voice is Dictation and Read aloud (in Tools, Sven 2026-10-16); AI (the chat and its setup) and
    /// Extensions are areas of their own, Extensions listing every installed extension under its page (Sven 2026-10-16);
    /// General alone is Pilot. Launcher (the menu's page) left Keys for an area of its own after it (P37, Sven 2026-10-18, Q285).
    public var pages: [AppPage] {
        switch self {
        case .home: [.home]
        case .keys: [.binds]
        case .windows: [.workspaces, .tiling]
        case .launcher: [.menu]
        // Pilot menu beside Menu bar: what the menu under Pilot's icon shows (Sven, 2026-11-12, Q182: Menu bar was crowded).
        // Dock beside Menu bar, its own page (round 4, Sven 2026-11-13: "maybe dock should have its own page in desktop").
        // The split (Sven, 2026-11-15: "the themes and all that go into one place and the rest into another"): Desktop keeps
        // what is on the desk and how it behaves; Look takes the theme, wallpaper, Material and cursor. Windows left it for an
        // area of its own under Keys (Q289).
        case .desktop: [.menuBar, .dock]
        case .look: [.look]
        // Majors first (simplify-pages T11): Update & Clean before System, so Mac's key opens it; Clipboard, Notes, Files,
        // Voice; Open with first in Apps, so Apps' key opens it.
        case .mac: [.upkeep, .keepAwake, .system]
        case .tools: [.clipboard, .notes, .files, .voice, .captures, .snippets] + (Self.protoCanvas ? [.canvas] : []) + [.extras]
        case .apps: [.openWith, .install]
        case .ai: [.ai]
        case .extensions: [.extensions]
        case .pilot: [.general]
        }
    }

    public var title: String {
        switch self {
        case .home: "Home"
        case .keys: "Keys"
        case .windows: "Windows"
        case .launcher: "Launcher"
        case .desktop: "Desktop"
        case .look: "Look"
        case .mac: "Mac"
        case .tools: "Tools"
        case .apps: "Apps"
        case .ai: "AI"
        case .extensions: "Extensions"
        case .pilot: "Pilot"
        }
    }

    public var symbol: String {
        switch self {
        case .home: "house"
        case .keys: "command"
        case .windows: "rectangle.split.3x1"
        case .launcher: "text.magnifyingglass"
        case .desktop: "square.grid.2x2"
        case .look: "paintpalette"
        case .mac: "slider.horizontal.3"
        case .tools: "doc.on.clipboard"
        case .apps: "shippingbox"
        case .ai: "sparkles"
        case .extensions: "puzzlepiece.extension"
        case .pilot: "gearshape"
        }
    }

    /// The key that opens it with Cmd, shown on its tab: "1" to "9" then "0" in the tab bar's order (`tabOrder`, left to
    /// right, so the keys read in order across it and follow it when it changes; Sven, 2026-12-04, Q484), "e" for
    /// Extensions (nothing in the window takes Cmd+E), "," for Pilot. The window's size moves none: an area in More
    /// keeps its key.
    public var key: Character {
        switch self {
        case .extensions: "e"
        case .pilot: ","
        default: Self.numbered[self] ?? "0"
        }
    }

    /// The numbered areas' keys: `tabOrder` without Extensions and Pilot, "1" to "9" then "0".
    private static let numbered: [AppArea: Character] = Dictionary(uniqueKeysWithValues:
        tabOrder.filter { $0 != .extensions && $0 != .pilot }.enumerated().map { ($1, Character(String(($0 + 1) % 10))) })

    /// "⌘1", "⌘E": a letter in capitals, as a menu shows it.
    public var keyHint: String { "⌘" + key.uppercased() }

    /// Its pages the window lists: System only while `more` is on.
    public func pages(more: Bool) -> [AppPage] {
        pages.filter { more || !$0.isMorePage }
    }

    /// The areas above the foot, in order; Pilot sits apart at the foot.
    public static let main: [AppArea] = allCases.filter { $0 != .pilot }

    /// The panel's order, the most used first (pilot-ui-redesign T1): its first `count` are tabs, the rest sit in More.
    nonisolated(unsafe) public static var protoCanvas = false
    nonisolated(unsafe) public static var tabOrder: [AppArea] = [.home, .keys, .windows, .launcher, .tools, .look, .desktop, .ai,
                                             .mac, .extensions, .pilot]

    /// How many of `tabOrder` the panel shows as tabs before its bar is measured, and where no window is (`pilot open
    /// --where`): what fits the narrowest window, 780 pt, with every name on one line (T3's render,
    /// 2026-11-19: eight take 596 of the bar's 634 pt with More named Extensions; nine would take 652). The bar itself
    /// follows the window's width (`tabsThatFit`; ADR 0018, 2026-11-20).
    public static let tabCount = 8

    /// How many tabs fit `room` points, names whole (ADR 0018, Sven 2026-11-20: a bigger window shows more tabs): every one
    /// when all fit, with no More; else the most that fit beside More, sized for the widest name it can take (the area
    /// opened from it names it), so opening one never moves a tab. `widths` are the shown tabs' in `tabOrder`, `more[i]`
    /// More's when it would hold areas `i...`; at least one tab.
    public static func tabsThatFit(widths: [Double], more: [Double], spacing: Double, room: Double) -> Int {
        let all = widths.reduce(0, +) + spacing * Double(max(widths.count - 1, 0))
        guard all > room else { return widths.count }
        var used = 0.0, count = 0
        for (i, width) in widths.enumerated() where i + 1 < widths.count {
            used += width + spacing
            guard used + more[i + 1] <= room else { break }
            count = i + 1
        }
        return max(count, 1)
    }

    /// The panel's tabs and More's areas: the first `count` of `tabOrder` (Home at least) are tabs, the rest More's.
    public static func tabs(count: Int = tabCount) -> (tabs: [AppArea], more: [AppArea]) {
        let split = max(count, 1)
        return (Array(tabOrder.prefix(split)), Array(tabOrder.dropFirst(split)))
    }

    /// The page after `page` among its area's listed pages, round to the first (Ctrl+Tab).
    public static func next(after page: AppPage, more: Bool = true) -> AppPage {
        let pages = page.area.pages(more: more)
        return pages[((pages.firstIndex(of: page) ?? -1) + 1) % pages.count]
    }
}

/// Direction 1's rules, both styles: a rail of the areas, and beside it the area's pages, one row each; a page's parts are
/// tabs in its own header at every width (P36, Sven 2026-10-18, Q267: the sidebar lists pages, the header holds the
/// page's parts). An area of one page takes the whole width; a window under 900 pt folds the list away and the page's
/// header carries the area's pages beside its parts. The search shows the list wherever it is asked for.
public enum RailLayout {
    /// A window under 900 pt (0 is not measured yet).
    public static func narrow(_ width: Double) -> Bool { width > 0 && width < 900 }

    /// Whether the list of the area's pages shows beside the rail in a window `width` wide (0 is not measured yet).
    public static func showsList(_ page: AppPage, width: Double, searching: Bool) -> Bool {
        searching || (!fullWidth(page.area) && !narrow(width))
    }

    /// Areas of one page take the whole width, the list's one row saying nothing, its tabs in the page's header (Sven,
    /// 2026-10-18): Home, Keys, Launcher, AI and Pilot. Extensions keeps its list, each extension's page a row in it.
    public static func fullWidth(_ area: AppArea) -> Bool { area.pages.count == 1 && area != .extensions }

    /// A measured window width kept to the widths these rules tell apart, so only crossing a line redraws a frame.
    public static func bucket(_ width: Double) -> Double {
        narrow(width) ? 800 : width < 1100 ? 1000 : 1440
    }

    /// The list's width: 236 pt, 212 in a window under 1100.
    public static func listWidth(_ window: Double) -> Double { window > 0 && window < 1100 ? 212 : 236 }

    /// Beside a page's tabs while they fit: the key that steps to the next (P36).
    public static let partsHint = "⌘⇧] next"
}

/// A part of a page: a tab across its top, or a place on its body a link scrolls to.
public enum AppSection: String, CaseIterable, Sendable {
    case plainCombos, conflicts
    /// Menu's parts (C3): every ability Pilot has (story 155), the rows' aliases and the quicklinks.
    case abilities, aliases, quicklinks
    /// Files' place on its front: what the menu's file search leaves out.
    case fileSearch, opensWith
    /// Update & Clean's place on its front: Reports, every Update and Clean run, under the Update and Clean block (story 153;
    /// Sven, 2026-11-16: "reports for update and clean should be under clean and upgrade").
    case reports
    case catalogue
    /// A place on Install's More: the command-line tools other features run.
    case helpers
    /// A place on Install's More: apps left out of Pilot's lists, and Finder's where it can (Pilot 1.0.2, Sven Q713).
    case hiddenApps
    /// General's places a link scrolls to.
    case permissions, about
    /// The extension catalogue's part of the one Extensions list (2026-10-10; Q601): `tab=catalogue` names it on
    /// the Extensions page, which picks its first row.
    case extensionCatalogue
    /// Binds' third tab: what the hold-Hyper overlay shows, a switch per bind (story 56, 2026-10-10).
    case overlay
    /// Binds' tab for a mouse's extra buttons (Q184).
    case mouse
    /// Binds' tab: every action under its group with its key and Change, then Not bound with Bind (Sven, 2026-11-27: the
    /// List button's list, promoted to a tab).
    case allActions
    /// Binds' tab: pairs of keys swapped while Pilot runs, Caps Lock ↔ Control and the like (Q406).
    case keySwaps
    /// Binds' tab: the apps Pilot steps back in, as every key is for the computer they show (StepBackApps).
    case stepBack
    /// Binds' tab: export binds as a pack and import one.
    case exportImport
    /// AI's tab: providers, models, keys and when a chat starts over.
    case aiSetup
    /// Captures' tab: screen recording's own settings and keys.
    case recording
    /// Captures' tab: every capture and recording, and Combine images (P73); `tab=history` already means Stats.
    case captureHistory
    /// Look's Wallpaper block on its front (Previous, Next, Change on its own), which a link and the desktop's Hyper +
    /// right-click › Wallpaper settings… scroll to.
    case wallpaper
    /// Look's Catalogue (public-repo-catalogue T22, Sven's variant C): every theme pack in Pilot's catalogue as a gallery
    /// of desks, each acting from its own tile (Get, Update, Apply, Remove).
    case themeCatalogue
    /// Look's places. Look has no More: the window's layout went with the panel (pilot-ui-redesign T2 and T3) and the style
    /// in the feature trim (2026-11-19), its last two blocks. The Hyper+Space menu's layout
    /// and how apps show are places on Launcher's More since Sven's notes on build 19; the glass's transparency and blur (under Glass, pages round 5), the cursor,
    /// and the folders and order the wallpaper cycles through are places on the front (pages round 4, Sven's Q99).
    case appsShowAs, glassTuning, cursor, wallpaperCycle
    /// Launcher's More: Hyper+Space's look, Hub or Column (`launcher.look`, launcher-familiar).
    case launcherLook
    /// Clipboard's place: Hyper in a password field. Before `status`, so a search for secure input lists the switch first.
    case passwordFields
    /// Pilot's places on its front beside `permissions` and `about` (pages round 4, Sven's Q106): the Hyper keys and their
    /// options, what runs, and Pilot's folder, command and Uninstall.
    case hyperKey, status, data
    /// Menu bar's place: other apps' notifications as Pilot's cards, and hiding macOS's own banner (spec notifications),
    /// beside the bell's item.
    case notifications
    /// Menu bar's Items tab (pages-fill, 2026-11-25, M3): every group's switches and styles, the clock and the bell; the
    /// page's own tab keeps the switch, the strip and tray, the bar's layout, background and screens.
    case menuBarItems
    /// Tiling's places on its front: the always-float apps and the focused window (Sven, 2026-11-11, after 2276), and the
    /// always-float window titles and the mouse and motion, back from More (pages round 4, Sven's Q98); Tiling has no More.
    case floatApps, floatTitles, motion, focusedWindow
    /// Tiling's place on its front, back from its More (pages-fill, Sven 2026-11-25): the focused window's exact border.
    case focusedBorder
    /// Extras' tools with a page of their own (spec extras-page), each opened from its card, a row in the sidebar or a link:
    /// Shake to dim (`focusedDim`, on Tiling until 2026-12-24), Cursor effects (Look › Cursor's), Rings (Launcher's tab), Canvas,
    /// Terminal drop and Disk images (Install's block). Dictation and Read aloud stay on Voice.
    case focusedDim, cursorEffects, rings, canvas, terminalDrop, dmgInstall
    /// The second set (Sven, Q821), under the names their links had: Keep awake (System's card), the zoom box (Captures),
    /// the keyboard's lock (Binds' Cleaning), the desktop's widgets (a page of its own in Desktop), web apps (Install's tab),
    /// folder designs (Files' Folders), and Bitwarden and lazygit (Launcher › Abilities).
    case keepAwake, zoomBox, cleaning, widgets, webApps, folders, bitwarden, lazygit
    /// Workspaces' window shelf, shown while the picked workspace is Stage.
    case windowShelf
    /// Clipboard's places on its page (Sven, 2026-11-23: "the ones in more should be just in the normal clipboard page"):
    /// the apps never recorded, card numbers and keys that expire, the panel's Return and sort, and the tags.
    case clipNever, clipExpire, clipPanel, clipTags
    /// The Dock's place on its front, in the look's column beside the widgets (pages-fill, Sven 2026-11-25): magnification,
    /// placement, icon colours and the visualizer.
    case dockLook
    /// Open with's place on its front, back from More with its More (pages round 4, Sven's Q103): the app or site each
    /// role key opens.
    case appsForKeys
    /// Voice's More (simplify-pages T12) and its places: the recent takes, the replacements, and Read aloud's media and
    /// better voices; dictation's keys and switches (pilot-ui-redesign T18, S1 B), the taught words (pages round 4,
    /// Sven's Q101) and what shows while you speak (Sven, 2026-11-23) are places on the front.
    /// Every speech model is on More since T18.
    /// `readAloud` is its key, speed and voices on the front, where its card in Extras leads (spec extras-page).
    case readAloud, voiceMore, voiceDictation, voiceTakes, voiceWords, voiceReplacements, voiceReadAloud, voiceModels, voiceShows
    /// Captures' places, each on the tab it is about (pages-fill, Sven 2026-11-25: "recording blocks shouldnt be next to
    /// screen capture settings"): the capture options and the other capture keys on Capture, a recording's quality,
    /// resolution, frame rate and clicks on Recording.
    case captureOptions, captureKeys, recordingQuality
    /// Launcher's More (simplify-pages T15) and its place beside `aliases` and `quicklinks`: Translate's pair; and the rows
    /// the root can list too, a place on Your menu again (pages round 4, Sven's Q96).
    case menuMore, menuExtras, translate
    /// What Update lists, the self-updating casks: a place on Install's front (pages round 4, Sven's Q104).
    case installMore, installLists
    /// System's places on its front: the sound input, the keyboard layout and the mouse's speeds (Sven, 2026-11-11, after
    /// 2276). Each part's keys sit in its own card (pages round 5).
    case soundInput, keyboardLayout, mouseSpeed
    /// AI Setup's places, back from More with AI's More (pages round 4, Sven's Q105): the fallback provider, the AI's keys
    /// and when a chat starts over.
    case aiFallback, aiKeys, aiNewChat
    /// Your own AI commands on a selection (launcher-best T10).
    case aiCommands
    /// Workspaces' places, each for the workspace picked: what opens there (Sven, 2026-11-11, after 2276), the rules, a
    /// preset and the window snapshot (Sven's round 3 notes on build 2300), each workspace's monitor (pages round 4, Sven's
    /// Q97), and since its More went (Sven, 2026-11-23) the Scrolling layout's rules, shown while it is Scrolling, and the
    /// swipe under Monitors.
    case workspaceOpens, workspaceRules, workspaceScrolling, workspaceMonitors, workspaceSwipe

    public var page: AppPage {
        switch self {
        case .plainCombos, .conflicts, .overlay, .mouse, .allActions, .keySwaps, .stepBack, .exportImport: .binds
        case .abilities, .aliases, .quicklinks, .menuMore, .menuExtras, .translate, .appsShowAs, .launcherLook: .menu
        case .fileSearch, .folders, .opensWith: .files
        case .reports: .upkeep
        case .catalogue, .helpers, .hiddenApps, .installMore, .installLists: .install
        case .soundInput, .keyboardLayout, .mouseSpeed: .system
        case .workspaceOpens, .workspaceRules, .workspaceScrolling, .workspaceMonitors, .workspaceSwipe, .windowShelf: .workspaces
        case .permissions, .about, .hyperKey, .status, .data: .general
        case .notifications, .menuBarItems: .menuBar
        case .floatApps, .floatTitles, .motion, .focusedWindow, .focusedBorder: .tiling
        case .rings: .menu
        case .keepAwake: .keepAwake
        case .readAloud, .canvas, .terminalDrop, .dmgInstall, .widgets, .webApps, .focusedDim, .cursorEffects, .zoomBox, .cleaning, .bitwarden, .lazygit: .extras
        case .clipNever, .clipExpire, .clipPanel, .clipTags, .passwordFields: .clipboard
        case .dockLook: .dock
        case .appsForKeys: .openWith
        case .voiceMore, .voiceDictation, .voiceTakes, .voiceWords, .voiceReplacements, .voiceReadAloud, .voiceModels, .voiceShows: .voice
        case .captureOptions, .captureKeys, .recordingQuality: .captures
        case .extensionCatalogue: .extensions
        case .aiSetup, .aiFallback, .aiKeys, .aiCommands, .aiNewChat: .ai
        case .recording, .captureHistory: .captures
        case .wallpaper, .themeCatalogue, .glassTuning, .cursor, .wallpaperCycle: .look
        }
    }

    /// The part a `tab=` name stands for on `page`: its raw name, but on Extensions `catalogue` is its own Catalogue,
    /// not Install's.
    /// `more` is the page's More tab.
    public static func tab(_ name: String, on page: AppPage) -> AppSection? {
        // AI's More went back onto Setup (pages round 4): its link lands there, not on the chat.
        if name == "more" { return more(of: page) ?? (page == .ai ? .aiSetup : nil) }
        return page == .extensions && name == "catalogue" ? .extensionCatalogue : AppSection(rawValue: name)
    }

    /// A page's More tab (simplify-pages T7), nil while its front holds everything. A page that gains one adds it here and
    /// its blocks to `onMoreTab`.
    public static func more(of page: AppPage) -> AppSection? {
        switch page {
        case .voice: .voiceMore
        case .menu: .menuMore
        case .install: .installMore
        default: nil
        }
    }

    /// The places that are blocks on their page's More tab.
    private static let onMoreTab: Set<AppSection> = [
                                                     .voiceTakes, .voiceReplacements, .voiceReadAloud, .voiceModels,
                                                     .translate, .aliases, .quicklinks,
                                                     .hiddenApps,
                                                     .appsShowAs, .launcherLook]

    /// The places that are blocks on their page's front (Sven, 2026-11-11, after 2276: back from More): a link or the search
    /// opens the front and scrolls to the block (the window's `blockFocus`, as for a block on More).
    private static let onFrontOf: Set<AppSection> = [.keepAwake, .workspaceOpens, .workspaceRules, .workspaceScrolling, .windowShelf, .workspaceMonitors,
                                                     .workspaceSwipe, .focusedWindow, .floatApps, .floatTitles, .motion, .appsForKeys,
                                                     .aiFallback, .aiKeys, .aiCommands, .aiNewChat,
                                                     .hyperKey, .permissions, .status, .data, .notifications, .about,
                                                     .keySwaps, .stepBack, .overlay, .menuExtras, .glassTuning, .cursor, .wallpaperCycle,
                                                     .soundInput, .keyboardLayout, .mouseSpeed, .voiceDictation, .voiceShows,
                                                     .voiceWords, .installLists, .fileSearch,
                                                     .clipNever, .clipExpire, .clipPanel, .clipTags, .passwordFields,
                                                     // pages-fill (Sven, 2026-11-25): blocks about their tab, back from More.
                                                     .captureOptions, .captureKeys, .recordingQuality, .reports, .exportImport,
                                                     .helpers, .dockLook, .focusedBorder]

    /// A block on its page's front that a link or the search scrolls to.
    public var onFront: Bool { Self.onFrontOf.contains(self) }

    /// The tab a front block sits on when it is not the page's first view (pages round 4): the AI's fallback, keys and new chat on AI's Setup, and what Install lists on its Catalogue
    /// (Install is only its parts). Nil for the page's own first view.
    public var frontTab: AppSection? {
        switch self {
        case .aiFallback, .aiKeys, .aiCommands, .aiNewChat: .aiSetup
        case .installLists, .helpers: .catalogue
        // A recording's quality is Recording's (pages-fill); the bell's cards are among Menu bar's Items.
        case .recordingQuality: .recording
        case .notifications: .menuBarItems
        default: nil
        }
    }

    public var isMore: Bool { Self.more(of: page) == self }

    /// The More tab a place sits on: a link or a search to it opens that tab and marks the place's block there.
    public var onMore: AppSection? { Self.onMoreTab.contains(self) ? Self.more(of: page) : nil }

    /// Binds' tab drawn as a plain page under the frame's bar, not on the keyboard: Mouse (Keys' More went under the board,
    /// pages-fill).
    public var isPlainBindsPage: Bool { self == .mouse }

    /// Conflicts open as a sheet over Binds rather than as a tab.
    public var opensAsSheet: Bool { self == .conflicts }
    /// Shown as a tab across the page's top; Plain combos is Binds' last sublayer tab instead (card agent-bo-95422894),
    /// conflicts a sheet.
    public var isTab: Bool {
        !opensAsSheet && !isMerged && !isToolPage
    }

    /// A page of its own opened from Extras rather than a tab across its top (spec extras-page): the window shows it as it
    /// shows a tab, and the sidebar lists it while its tool is on.
    public var isToolPage: Bool { page == .extras }

    /// Parts drawn on their page's own body: Plain combos as a sublayer, the places on a More tab or a front, the extension
    /// catalogue (Q601) and Look's Wallpaper, which a link scrolls to. The search still lands on them.
    public var isMerged: Bool { self == .plainCombos || onMore != nil || onFront || self == .extensionCatalogue || self == .wallpaper }

    public var title: String {
        switch self {
        case .plainCombos: "Without Hyper"
        case .conflicts: "Conflicts"
        case .abilities: "Abilities"
        case .aliases: "Aliases"
        case .quicklinks: "Quicklinks"
        case .fileSearch: "File search"
        case .folders: "Folder designs"
        case .opensWith: "Open with"
        case .reports: "Reports"
        case .catalogue: "Search"
        case .webApps: "Web apps"
        case .helpers: "Command-line tools"
        case .hiddenApps: "Hidden apps"
        case .permissions: "Permissions"
        case .hyperKey: "Hyper key"
        case .status: "Status"
        case .data: "Data"
        case .notifications: "Notifications"
        case .voiceMore, .menuMore, .installMore: "More"
        case .menuBarItems: "Items"
        case .dockLook: "Look"
        case .focusedBorder: "Border"
        case .focusedDim: "Shake to dim"
        case .cursorEffects: "Cursor effects"
        case .canvas: "Canvas"
        case .terminalDrop: "Terminal drop"
        case .workspaceOpens: "Opens here"
        case .workspaceRules: "Rules and snapshot"
        case .workspaceScrolling: "Scrolling"
        case .workspaceMonitors: "Monitors"
        case .workspaceSwipe: "Swipe"
        case .cleaning: "Keyboard lock"
        case .aiFallback: "Fallback"
        case .aiKeys: "Keys"
        case .aiCommands: "Commands"
        case .aiNewChat: "Chat"
        case .soundInput: "Input"
        case .keyboardLayout: "Keyboard layout"
        case .mouseSpeed: "Mouse"
        case .keepAwake: "Keep awake"
        case .installLists: "What Pilot lists"
        case .dmgInstall: "Disk images"
        case .menuExtras: "More rows"
        case .translate: "Translate"
        case .captureOptions: "Capture options"
        case .captureKeys: "More capture keys"
        case .zoomBox: "Zoom box"
        case .widgets: "Desktop widgets"
        case .bitwarden: "Bitwarden"
        case .lazygit: "lazygit"
        case .recordingQuality: "Recording quality"
        case .voiceDictation: "Dictation"
        case .voiceModels: "Speech models"
        case .voiceShows: "Dictation on screen"
        case .voiceTakes: "Recent takes"
        case .voiceWords: "Words"
        case .voiceReplacements: "Replacements"
        case .readAloud, .voiceReadAloud: "Read aloud"
        case .appsForKeys: "Apps for keys"
        case .clipNever: "Never record from"
        case .clipExpire: "Card numbers and keys"
        case .clipPanel: "In the panel"
        case .clipTags: "Tags"
        case .passwordFields: "Password fields"
        case .floatApps: "Always float: apps"
        case .floatTitles: "Always float: window titles"
        case .motion: "Mouse and motion"
        case .focusedWindow: "Focused window"
        case .windowShelf: "Window shelf"
        case .exportImport: "Export and import"
        case .about: "About"
        case .extensionCatalogue: "Catalogue"
        case .overlay: "Overlay"
        case .mouse: "Mouse"
        case .allActions: "All actions"
        case .keySwaps: "Swap keys"
        case .stepBack: "Remote desktops"
        case .rings: "Rings"
        case .aiSetup: "Setup"
        case .recording: "Recording"
        case .captureHistory: "History"
        case .wallpaper: "Wallpaper"
        case .themeCatalogue: "Catalogue"
        case .appsShowAs: "Apps show as"
        case .launcherLook: "Hyper+Space look"
        case .glassTuning: "Transparency and blur"
        case .cursor: "Cursor"
        case .wallpaperCycle: "Wallpaper folders"
        }
    }

    var keywords: [String] {
        switch self {
        case .plainCombos: ["plain combo", "plain combos", "left option", "alt", "vim"]
        case .conflicts: ["clash", "macos shortcut", "mission control"]
        case .abilities: ["ability", "abilities", "what can pilot do", "every action", "features", "discover", "try"]
        case .aliases: ["alias", "aliases", "short name"]
        case .quicklinks: ["quicklink", "keyword", "search link", "bookmark"]
        case .fileSearch: ["file search", "hidden files", "never index", "index", "find files"]
        case .opensWith: []
        case .folders: ["folder", "folder icon", "folder design", "folder colour", "custom icon", "dress folders", "reset folder icon"]
        case .reports: ["report", "run", "output", "exit code"]
        case .catalogue: ["install search", "homebrew", "cask", "formula", "app store", "font", "fonts", "install fonts", "typeface"]
        case .webApps: ["web app", "url", "site", "sign out"]
        case .helpers: ["helper", "helpers", "homebrew", "brew", "mole", "mas", "npm", "cargo", "command-line tools"]
        case .hiddenApps: ["hide app", "hidden app", "unhide", "hide from finder", "declutter", "chess"]
        case .permissions: ["accessibility", "full disk access", "permission", "microphone", "screen recording", "input monitoring",
                            "system events", "automation"]
        case .hyperKey: ["hyper keys", "layer keys", "left option", "right option", "left command", "right command", "left control",
                         "right control", "press a key", "choose your hyper", "another key", "f19", "escape", "quick tap", "hold hyper", "overlay delay"]
        case .passwordFields: ["password field", "use hyper in password fields", "try hyper in password fields", "secure input"]
        case .status: ["key engine", "keyboard engine", "password field lock", "secure input", "tiler", "health", "diagnostics", "log", "running"]
        case .data: ["folder", "application support", "pilot command", "cli", "link", "more pages", "uninstall", "terminal",
                     "ghostty"]
        case .notifications: ["notification", "notifications", "banner", "bell", "cards", "notification center", "hide banner"]
        // Menu bar's Items (pages-fill): each group's items and styles, the clock.
        case .menuBarItems: ["clock", "date and time", "two zones", "workspaces", "menu bar items", "item", "items", "styles", "readings",
                             "cpu", "memory", "battery", "volume", "wi-fi", "timer", "spacer", "divider", "group"]
        case .voiceMore, .menuMore, .installMore: []
        // The Dock front's finer words, moved with their rows to its More (pilot-ui-redesign T17).
        // "magnify" is the zoom box's (Sven, 2026-12-19); "magnification" stays the Dock's.
        case .dockLook: ["magnification", "placement", "attached", "floating", "icon colours", "icon colors", "tint",
                         "theme icons", "visualizer", "visualiser", "bars", "taken out", "keep in dock", "removed from dock"]
        case .themeCatalogue: ["theme catalogue", "browse themes", "more themes", "get theme", "download theme", "update theme", "remove theme",
                               "theme gallery"]
        case .workspaceOpens: ["opens here", "open what is missing", "open now", "at login", "keep this layout"]
        case .workspaceRules: ["app rule", "always opens on", "always lands here", "from a preset", "preset"]
        case .workspaceScrolling: ["scrolling", "centre column", "center column", "column width", "focus stays"]
        case .workspaceMonitors: ["monitor", "display", "which screen"]
        case .workspaceSwipe: ["swipe", "trackpad", "three fingers"]
        case .cleaning: ["cleaning", "lock keyboard", "keyboard lock", "clean the keyboard", "wipe"]
        case .aiFallback: ["fallback", "backup ai", "when the ai fails"]
        case .aiKeys: ["ai keys", "ask ai key", "fix text", "fix selected text", "selection tools", "selection pill", "rewrite selected text"]
        case .aiCommands: ["ai commands", "your own ai commands", "custom prompts", "prompt on selection", "rewrite selection"]
        case .aiNewChat: ["new chat after", "new chat", "start a new chat", "chat resets", "answer style", "answer length", "short answers"]
        case .soundInput: ["input", "microphone", "mic", "input volume", "input device"]
        case .keyboardLayout: ["keyboard layout", "input source", "layout", "typing in"]
        case .mouseSpeed: ["pointer speed", "tracking speed", "mouse speed", "cursor speed", "cycle speeds"]
        // Caffeinate is macOS's own command for it; Caffeine, Amphetamine and Insomnia are the apps people know it by.
        case .keepAwake: ["awake", "stay awake", "sleep", "no sleep", "prevent sleep", "caffeine", "caffeinate", "caffeinated",
                          "insomnia", "amphetamine", "coffee", "display sleep", "how long"]
        case .installLists: ["self-updating", "casks", "update themselves"]
        case .dmgInstall: ["dmg", "dmg install", "disk image", "install dmgs", "drag to applications", "downloaded app", "eject", "mount", "auto install"]
        case .menuExtras: ["more rows", "add a row", "extra rows", "rows to add", "rows you can add"]
        case .translate: ["translate", "translation", "language", "translate into"]
        case .captureOptions: ["capture menu", "hide desktop icons", "hide icons", "thumbnail", "thumbnail place", "scrolling capture",
                               "scrolls for you", "delay"]
        case .captureKeys: ["capture keys", "read text", "qr code", "ocr", "ui element", "subject", "background removed", "mark up",
                            "pick a colour", "colour picker", "last area", "edit the last capture", "scrolling upward"]
        case .zoomBox: ["zoom", "zoom box", "zoom key", "magnify", "magnifier", "presentation", "present", "no zoom box in",
                        "whiteboard", "blackboard", "draw on screen", "annotate"]
        case .widgets: ["widget", "widgets", "desktop widget", "ubersicht", "übersicht", "trust this widget", "this mac", "clock", "note", "snap to grid", "grid", "align"]
        case .bitwarden: ["bitwarden", "password manager", "fill a login", "generate a password", "password generator", "passwords", "length", "symbols",
                          "clear after"]
        case .lazygit: ["lazygit", "git", "repo", "repos folder"]
        case .recordingQuality: ["quality", "resolution", "frame rate", "fps", "show clicks", "retina"]
        case .voiceDictation: ["dictation key", "dictate", "speech model", "microphone", "copy the words", "pause media", "other sound", "lower sound", "mute", "quiet",
                               "clean up what I say", "um", "ums", "repeats", "new line", "symbols", "fix by voice", "correct", "correction", "scratch that",
                               "rewrite", "rewrite by voice", "prompt"]
        case .voiceModels: ["speech models", "parakeet", "whisper", "download a model", "remove a model", "use a model"]
        case .voiceShows: ["while you speak", "on screen", "show it in", "pill", "position", "waveform", "waveform colour",
                           "words as you say them"]
        case .voiceTakes: ["recent takes", "fix a take", "fix what you just said", "take", "you said", "put back what I said", "paste last take"]
        case .voiceWords: ["words", "vocabulary", "custom words", "teach"]
        case .voiceReplacements: ["replacements", "replace", "replacement"]
        case .readAloud: ["read aloud", "speech speed", "voices", "kokoro", "read selected text"]
        case .voiceReadAloud: ["pause media while reading aloud", "media playing", "get better voices", "premium voices", "enhanced voices"]
        case .appsForKeys: ["apps for keys", "role", "role key", "terminal app", "notes app", "password manager", "music app", "mail app"]
        case .clipNever: ["never record", "never record from", "ignore app", "exclude app", "password manager"]
        case .clipExpire: ["expire", "card number", "card numbers", "copied key", "secret", "minutes"]
        case .clipPanel: ["return", "paste or copy", "copy only", "sort", "sort by", "reversed", "order"]
        // Clear history sits under the tags (T17).
        case .clipTags: ["tags", "tag", "tag colour", "clear history"]
        case .floatApps: ["always float", "float apps", "float", "floating"]
        case .floatTitles: ["window title", "float titles", "title"]
        case .motion: ["drag", "drag windows", "move windows", "resize", "glide", "animate", "animate windows", "focus follows mouse", "hover", "follow mouse"]
        // The front's words: the two presets and the shake's switch (pilot-ui-redesign T16); the exact rows' words moved
        // with them to Tiling's More.
        case .focusedWindow: ["focused window", "border", "soft", "strong"]
        case .focusedBorder: ["border width", "border colour", "border color", "thick", "thin"]
        case .focusedDim: ["dim", "dim other windows", "shake", "shake the mouse", "soft", "strong", "blur", "darken", "how dark", "defocus", "swings", "how hard to shake", "within", "contrast", "readable"]
        case .cursorEffects: ["effects", "trail", "halo", "halos", "ring", "ripple", "spotlight", "cursor trail", "effect colour"]
        case .canvas: ["canvas", "whiteboard", "drawing", "sketch", "diagram", "excalidraw", "new canvas"]
        case .terminalDrop: ["terminal", "drop-down terminal", "quake", "ghostty", "shell", "drop"]
        case .windowShelf: ["window shelf", "shelf", "stage", "stills", "live", "window pictures"]
        case .exportImport: ["export", "import", "pack", "second mac", "backup"]
        case .about: ["version", "made with", "licence", "credits", "acknowledgements", "open source", "feedback", "bug", "crash"]
        // Pomodoro's old page's words too: it is the catalogue's Pomodoro extension now (2026-10-10).
        case .extensionCatalogue: ["extension catalogue", "install extension", "get extension", "update extension", "pomodoro", "timer", "focus",
                                   "break"]
        case .overlay: ["overlay", "hold hyper", "cheat sheet", "what the overlay shows", "show in overlay", "my own pick", "most used"]
        case .mouse: ["mouse", "mouse button", "side button", "extra button", "hyperx", "learn button", "hold button"]
        case .allActions: ["all actions", "every action", "actions list", "binds list", "not bound", "unbound", "bind an action"]
        case .keySwaps: ["swap keys", "swap", "remap", "key mapping", "hidutil"]
        case .stepBack: ["remote desktop", "screen sharing", "windows app", "step back", "another computer", "vnc", "rdp", "ignore apps"]
        case .rings: ["ring", "ring menu", "radial menu", "pie menu", "wheel", "flick", "opie", "wedge", "hold to open"]
        // Its keys, fallback and new chat are places of their own on Setup (pages round 4).
        case .aiSetup: ["provider", "api key", "model", "effort", "anthropic", "openai", "ollama", "codex", "sign in"]
        case .recording: ["recording", "screen recording", "record", "movies", "mp4", "countdown", "count down", "recordings folder", "camera", "camera background", "blur", "camera filter", "bubble shape"]
        case .captureHistory: ["capture history", "past captures", "old screenshots", "combine images", "stitch images", "size cap"]
        case .wallpaper: ["wallpaper", "desktop picture", "background", "next wallpaper", "previous wallpaper", "change on its own"]
        case .appsShowAs: ["apps show as", "app icons", "icon only", "title only", "app names"]
        case .launcherLook: ["menu look", "hub", "column", "favourites", "suggestions", "search box", "action bar", "hyper space look"]
        case .glassTuning: ["transparency", "blur", "see through", "frosted"]
        case .cursor: ["cursor", "pointer", "cursor colour", "cursor shape", "cursor size", "bigger cursor",
                       "pilot draws it", "restore cursor", "classic cursor"]
        case .wallpaperCycle: ["wallpaper folders", "own folders", "per workspace wallpaper", "per screen wallpaper", "cycle wallpaper", "shuffle",
                               "wallpaper order", "screens", "every screen", "browse as gallery", "next wallpaper key"]
        }
    }
}

/// Where the window opens: a page, and the part of it.
public struct AppPlace: Hashable, Sendable {
    public let page: AppPage
    public let section: AppSection?

    public init(_ page: AppPage, _ section: AppSection? = nil) { self.page = page; self.section = section }
    public init(_ section: AppSection) { self.init(section.page, section) }

    /// Names that are neither a page's nor a part's now, each where it went: Launcher (the menu page's name since P37, still `menu` in links); the Menu bar page's lower-case spellings
    /// (card agent-bo-95422913), Pomodoro (an extension now), and every page and part the C3 rework renamed, moved or
    /// folded: Pilot is General, Setup is System, History is Stats, Defaults and its Default apps are Open with,
    /// Snapshots are on Workspaces, and the on/off switch (Other apps' old name) is on Home; convert lands on Files.
    /// Monitors and the swipe left Tiling for Workspaces (Sven's Q207 page map, 2026-10-17).
    static let renamed: [String: AppPlace] = [
        "topBar": AppPlace(.menuBar), "topbar": AppPlace(.menuBar), "menubar": AppPlace(.menuBar),
        // The Pilot menu's page went with its arrangement (2026-11-20): a link or a saved page lands on Menu bar.
        "pilotMenu": AppPlace(.menuBar), "pilotmenu": AppPlace(.menuBar), "dropdown": AppPlace(.menuBar),
        "installCatalogue": AppPlace(.catalogue), "pomodoro": AppPlace(.extensionCatalogue),
        "pilot": AppPlace(.general), "setup": AppPlace(.system), "history": AppPlace(.menuBar), "stats": AppPlace(.menuBar), "defaults": AppPlace(.openWith),
        "defaultApps": AppPlace(.openWith), "snapshots": AppPlace(.workspaceRules), "onOff": AppPlace(.home), "otherApps": AppPlace(.general),
        "convert": AppPlace(.files), "ask": AppPlace(.ai), "monitors": AppPlace(.workspaceMonitors), "swipe": AppPlace(.workspaceSwipe),
        "launcher": AppPlace(.menu), "windows": AppPlace(.workspaces),
        // System's More, gone since its parts came back to the front (Sven, 2026-11-11, after 2276).
        "systemMore": AppPlace(.system),
        // More tabs gone since Sven ticked their blocks back onto the fronts (pages round 4).
        "openWithMore": AppPlace(.openWith), "clipboardMore": AppPlace(.clipboard),
        "aiMore": AppPlace(.aiSetup), "pilotMore": AppPlace(.general),
        // Look's More, gone with its last two blocks: the window layout (pilot-ui-redesign T3) and the style (feature trim).
        "lookMore": AppPlace(.look),
        // The Fonts page, gone with the fonts for other apps (Sven, 2026-11-23), then Look's Font with Pilot's own (2026-11-24):
        // fonts install from Install's search.
        "fonts": AppPlace(.catalogue),
        // Workspaces' More, gone (Sven, 2026-11-23): its blocks are on the page, Scrolling's and the shelf's under the
        // editor while their layout is picked, the swipe under Monitors.
        "workspacesMore": AppPlace(.workspaces),
        // Clipboard's More, gone again (Sven, 2026-11-23): its blocks are on the page.
        "clipMore": AppPlace(.clipboard),
        // The More tabs that went with pages-fill (Sven, 2026-11-25): their blocks are on their pages.
        "capturesMore": AppPlace(.captures), "upkeepMore": AppPlace(.upkeep), "bindsMore": AppPlace(.binds),
        "dockMore": AppPlace(.dock), "tilingMore": AppPlace(.tiling),
    ]

    /// The place a page name stands for: a page, a part, an old name, or nil.
    public static func named(_ name: String) -> AppPlace? {
        renamed[name] ?? AppPage(rawValue: name).map { AppPlace($0) } ?? AppSection(rawValue: name).map { AppPlace($0) }
    }

    /// The place `pilot://open?page=<page>[&tab=<section>]` names, the old page names included; nil when it names none or
    /// an unknown one (the window opens as usual). A tab that moved off its old page in C3 follows it there:
    /// `page=workspaces&tab=tiling` opens Tiling, `page=binds&tab=abilities` Launcher › Abilities, `page=install&tab=reports`
    /// Update & Clean at its Reports. Sven 2026-10-10: `page=clipboard&tab=snippets` opens
    /// Snippets, `page=menu&tab=fileSearch` Files › File search; `page=stats` opens Menu bar, where the readings are.
    public static func linked(_ url: URL) -> AppPlace? {
        guard let place = url.queryValue("page").flatMap(named) else { return nil }
        // System's section, a card on its front or the keyboard layout's or the mouse's place.
        if place == AppPlace(.system), let setup = SetupSection.linked(url) { return setup.place }
        guard let name = url.queryValue("tab") else { return place }
        // A tab on the page the name landed on wins even when the name was a part: `page=tiling&tab=motion` lands on the block.
        if let tab = AppSection.tab(name, on: place.page), tab.page == place.page { return AppPlace(tab) }
        guard place.section == nil else { return place }
        // A tool's own page in Extras is found from whatever page it left.
        return movedTabs[name] ?? AppSection(rawValue: name).flatMap { $0.isToolPage ? AppPlace($0) : nil } ?? place
    }

    /// The tabs that left their page in C3, or took a new name, by their old `tab=` name.
    static let movedTabs: [String: AppPlace] = [
        "tiling": AppPlace(.tiling), "abilities": AppPlace(.abilities), "reports": AppPlace(.reports),
        "defaultApps": AppPlace(.openWith), "snapshots": AppPlace(.workspaceRules), "history": AppPlace(.menuBar),
        "snippets": AppPlace(.snippets), "fileSearch": AppPlace(.fileSearch), "stats": AppPlace(.menuBar),
        "monitors": AppPlace(.workspaceMonitors), "swipe": AppPlace(.workspaceSwipe),
        // The page map (2026-10-17): General's export and import is Binds'; Helpers, once a General block, is Install's.
        "exportImport": AppPlace(.exportImport), "helpers": AppPlace(.helpers),
        // The window shelf left Tiling's More for Workspaces' (Sven, 2026-11-11, after 2276); the mouse's buttons left
        // Binds for System (Sven's Q68) and came back (round 3), so `page=system&tab=mouse` lands on Binds; Tiling's
        // mouse and motion went there too (Q78) and came back (Q81), so `page=system&tab=motion` lands on Tiling's front.
        "windowShelf": AppPlace(.windowShelf), "mouse": AppPlace(.mouse), "motion": AppPlace(.motion),
    ]

    /// Places whose title holds the query first (a page's, then a part's), then places with a setting that does; when
    /// none, those a typo of it finds, the closest first, a title before a setting (FuzzyRanker.Filter); empty for a
    /// blank query.
    public static func search(_ query: String) -> [AppPlace] {
        let filter = FuzzyRanker.Filter(query)
        guard !filter.typed.isEmpty else { return [] }
        // A More tab is found by its blocks, each a place of its own, never by its title.
        let all = AppPage.allCases.map { AppPlace($0) } + AppSection.allCases.filter { !$0.isMore }.map { AppPlace($0) }
        let byTitle = all.filter { filter.holds([$0.title]) }
        let held = byTitle + all.filter { place in !byTitle.contains(place) && filter.holds(place.keywords) }
        guard held.isEmpty else { return held }
        return FuzzyRanker.Filter.closest(all) { place in
            filter.edits([place.title]).map { $0 * 2 } ?? filter.edits(place.keywords).map { $0 * 2 + 1 }
        }
    }

    /// "Update & Clean › Reports", or the page's title; messages name a place by it, so a renamed page renames them too
    /// (card agent-bo-95423031).
    public var title: String { section.map { $0.title } ?? page.title }
    /// A place on a More tab or on a front's other tab names the tab too: "Pilot › More › Permissions", "Captures ›
    /// Recording › Recording quality".
    public var path: String { parts.joined(separator: " › ") }
    private var parts: [String] {
        guard let section else { return [page.title] }
        return [page.title, section.onMore?.title ?? section.frontTab?.title, section.title].compactMap(\.self)
    }

    /// The path from the panel's tab bar (pilot-ui-redesign T1): its tab, or More and its area, then `path`, a page named
    /// as its area once: "Tools › Captures", "More › Extensions", "More › Mac › Update & Clean". Under More a page's own More
    /// tab is not named again, so More reads once: "More › Mac › Update & Clean › Reports" (pilot-ui-redesign T3).
    public func tabPath(count: Int = AppArea.tabCount) -> String {
        let area = page.area, inMore = AppArea.tabs(count: count).more.contains(area)
        var rest = page.title == area.title ? Array(parts.dropFirst()) : parts
        if inMore, let more = section?.onMore?.title, let at = rest.firstIndex(of: more) { rest.remove(at: at) }
        return ((inMore ? ["More", area.title] : [area.title]) + rest).joined(separator: " › ")
    }
    var keywords: [String] { section?.keywords ?? page.keywords }
}

/// A part of the System page (Setup until C3) a key or a link opens it at (card agent-bo-95422805): Hyper+Ctrl+A, B and W
/// land on Sound, Bluetooth and Wi-Fi.
public enum SetupSection: String, CaseIterable, Sendable {
    case sound, wifi, bluetooth, displays, keepAwake, keyboard, mouse

    /// The section `pilot://open?page=system&section=<name>` (or the old `page=setup`) names; nil when it names none or an unknown one.
    public static func linked(_ url: URL) -> SetupSection? { url.queryValue("section").flatMap(SetupSection.init(rawValue:)) }

    /// Where a link or a key to this part lands: System, or the keyboard layout's or the mouse's place on its front, or Keep awake's page in Extras.
    public var place: AppPlace {
        switch self {
        case .keyboard: AppPlace(.keyboardLayout)
        case .mouse: AppPlace(.mouseSpeed)
        case .keepAwake: AppPlace(.keepAwake)
        default: AppPlace(.system)
        }
    }
}

extension URL {
    /// The value of one query item: pilot://press?key=k → queryValue("key") is "k".
    public func queryValue(_ name: String) -> String? {
        URLComponents(url: self, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }
}

/// The Dock rule (approved mockup GhzZ3FBlEJA): Pilot runs from login with only its menu-bar icon, gains a Dock icon
/// and a Cmd+Tab entry while one of its windows is open, and loses them when the last one closes.
public enum DockIcon: Sendable, Equatable {
    case menuBarOnly, dock

    public static func policy(openWindows: Int) -> DockIcon { openWindows > 0 ? .dock : .menuBarOnly }
}

/// Who tiles, as Pilot names it (card agent-bo-95423025).
public let tilerName = "Pilot's tiler"

/// Home's Needs you (card agent-bo-95422787; design round 4 names it Needs you again): only what Pilot knows is wrong right now, most blocking first, with the page
/// that fixes it where one does (Pilot's last error has none); empty when all is well.
public enum HomeProblems {
    public struct Problem: Sendable {
        /// `tiler`: Pilot's tiler is not answering.
        /// Its raw value is what `pilot status --part problems` says.
        public enum Kind: String, Sendable { case accessibility, secureInput, tiler, error }
        public let kind: Kind
        public let title: String
        public var detail: String?
        public var place: AppPlace?
        /// The action its button runs in place of opening `place`: Generate a password while a password field has the
        /// keyboard (Sven, 2026-11-14).
        public var action: String?
        /// The password field keeps Hyper waiting: Clipboard's switch for it is off, or no Hyper key can run there.
        public var hyperWaits = false

        public init(kind: Kind, title: String, detail: String? = nil, place: AppPlace? = nil, action: String? = nil) {
            self.kind = kind; self.title = title; self.detail = detail; self.place = place; self.action = action
        }
    }

    /// The password generator's action, offered on the password field problem.
    public static let passwordAction = "apps.generatePassword"

    /// `secureInput`: who holds secure input while it is on, nil while it is off. `password`: the generator is listed, so
    /// a password field still open (not one an app that quit left locked) offers it. `hyperWorks`: a Hyper key is
    /// taken on there, Clipboard's switch on and the key one that can be (Engine.hyperWorksInFields).
    public static func list(accessibilityGranted: Bool, secureInput: SecureInputHolder?, tilerRunning: Bool,
                            lastError: String?, password: Bool = false, hyperWorks: Bool) -> [Problem] {
        var list: [Problem] = []
        if !accessibilityGranted { list.append(Problem(kind: .accessibility, title: "Accessibility is not granted", detail: "Pilot sees no keys until it is", place: AppPlace(.general))) }
        // Accessibility's Grant is Needs you on Pilot's front until it is granted; Password field lock is on its Status.
        if let secureInput {
            let detail = secureInput.detail(hyperWorks: hyperWorks)
            var problem = Problem(kind: .secureInput, title: secureInput.title, detail: detail, place: AppPlace(.status))
            problem.hyperWaits = !hyperWorks
            if password, secureInput.fieldOpen {
                problem.action = passwordAction
                problem.detail = "\(detail). Make a password copies one; ⌘V puts it in the field"
            }
            list.append(problem)
        }
        if !tilerRunning {
            list.append(Problem(kind: .tiler, title: "\(tilerName) is not running",
                                detail: "Tiling and workspaces are off", place: AppPlace(.tiling)))
        }
        if let lastError { list.append(Problem(kind: .error, title: lastError)) }
        return list
    }
}

/// Who holds secure input, as far as macOS says. It records only the last process to turn it on, "best effort" (Apple
/// DTS, developer.apple.com/forums/thread/726353): an app that quit, or the login window once unlocked, names nobody,
/// and another app may still hold it (2026-10-21: Vesktop quit, the lock stayed; a lock and unlock did not clear it).
public enum SecureInputHolder: Sendable, Equatable {
    /// The app that turned it on, still running.
    case app(String)
    /// The app that turned it on quit, its name when known, and secure input stayed on.
    case quit(String?)
    /// No app macOS names: none, or the login window while the screen is unlocked.
    case unknown

    /// The fix when the named app is no help: quit whichever app has a password field open, else log out.
    static let unstick = "Quit the app with a password field open (a password manager, say); logging out always clears it"

    /// A password field may still be open: not when the app that turned it on quit.
    public var fieldOpen: Bool { if case .quit = self { false } else { true } }

    /// Home's line adds ", so Hyper waits." when it does.
    public var title: String {
        switch self {
        case .app(let name): "\(name) has the keyboard (a password field)"
        case .quit(let name): "\(name ?? "An app") quit but left the keyboard locked"
        case .unknown: "A password field has the keyboard"
        }
    }

    public func detail(hyperWorks: Bool) -> String {
        let hyper = hyperWorks ? "Snippets and your other shortcuts wait until you leave it" : "Hyper is off until you leave it"
        return switch self {
        case .app: hyper
        case .quit: "Another app may still hold it. \(Self.unstick)"
        case .unknown: "\(hyper). Stuck? \(Self.unstick)"
        }
    }
}

/// Home's workspace map: workspaces 1 to the highest in use or focused (at least `atLeast`), an empty one drawn as
/// such, then any named workspace that has windows. Given the workspaces `kept`, one deleted (Sven 2026-10-17) is no
/// empty cell, and `atLeast` counts kept ones: kept 1, 2, 4 and 5 draw 1, 2, 4 and 5.
public enum HomeWorkspaces {
    /// The most empty cells Home's layouts draw.
    public static let drawn = 4

    public static func cells(_ occupied: [OccupiedWorkspace], focused: String?, atLeast: Int = drawn, kept: [String]? = nil) -> [OccupiedWorkspace] {
        let byName = Dictionary(occupied.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let live = (occupied.map(\.name) + [focused].compactMap { $0 }).compactMap(Int.init)
        let least = kept.map { $0.prefix(atLeast).compactMap(Int.init).max() ?? 0 } ?? atLeast
        let top = live.reduce(least, max)
        let shown = Set((kept?.compactMap(Int.init) ?? Array(1...max(top, 1))).filter { $0 <= top } + live)
        let numbered = shown.sorted().map { byName[String($0)] ?? OccupiedWorkspace(name: String($0), apps: []) }
        return numbered + occupied.filter { Int($0.name) == nil }
    }
}

/// Opening the app window while the screen is locked (card agent-bo-95422757): the tiler reads nothing through
/// Accessibility then, so a window made on a locked screen is never registered and never tiles. The open waits for the
/// unlock instead, and the window is made then, which the tiler sees as any new window.
public struct LockedOpen: Sendable {
    public enum Decision: Equatable, Sendable {
        /// Make the window now, at this place (nil: the page shown last).
        case show(AppPlace?)
        case wait
    }

    private var waiting = false
    private var page: AppPlace?

    public init() {}

    /// An open on an unlocked screen shows at once and drops one that waited, so the unlock never shows an older page.
    public mutating func request(_ page: AppPlace?, screenLocked: Bool) -> Decision {
        guard screenLocked else {
            (waiting, self.page) = (false, nil)
            return .show(page)
        }
        waiting = true
        if let page { self.page = page }
        return .wait
    }

    /// The screen unlocked: the open that waited, once.
    public mutating func unlocked() -> Decision? {
        guard waiting else { return nil }
        defer { waiting = false; page = nil }
        return .show(page)
    }
}

