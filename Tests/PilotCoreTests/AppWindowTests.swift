import Foundation
import Testing
@testable import PilotCore

@Suite("App window")
struct AppWindowTests {
    @Test("Every page in Home, ten areas and Pilot at the foot (the pages split, Sven 2026-11-15; Apps went, 2026-12-27); Cmd+1 to 9 open the first nine in the tab bar's order (Q484), Cmd+E Extensions, Cmd+, Pilot; the menu's page is Launcher in an area of its own (P37), Windows under Keys (Q289), AI and Extensions areas of their own (build 19 notes)")
    func pages() {
        #expect(AppPage.allCases.map(\.title) == ["Home", "Binds", "Launcher", "Workspaces", "Tiling", "Menu bar", "Dock", "Wallpapers", "Cursor", "Themes", "System",
                                                   "Update & Clean", "Clipboard", "Captures", "Snippets", "Notes", "Files", "AI", "Voice",
                                                   "Pilot", "Extensions", "Extras"])
        #expect(AppArea.allCases.map(\.title) == ["Home", "Keys", "Windows", "Launcher", "Desktop", "Themes", "Mac", "Tools", "AI", "Extensions", "Pilot"])
        // Every page in exactly one area.
        #expect(AppArea.allCases.flatMap(\.pages).sorted { $0.rawValue < $1.rawValue } == AppPage.allCases.sorted { $0.rawValue < $1.rawValue })
        for page in AppPage.allCases { #expect(page.area.pages.contains(page), "\(page)") }
        #expect(AppArea.home.pages == [.home] && AppArea.keys.pages == [.binds] && AppArea.launcher.pages == [.menu] && AppArea.extensions.pages == [.extensions])
        // Windows (Workspaces and Tiling, listed in its sidebar, Q291) under Keys, and Extensions in Launcher (Sven on Q289).
        #expect(AppArea.windows.pages == [.workspaces, .tiling] && AppArea.windows.key == "3" && AppArea.launcher.key == "4")
        // Pilot menu beside Menu bar (Sven, 2026-11-12, Q182); Dock between them, its own page (dock round 4, 2026-11-13).
        // The split (Sven, 2026-11-15): Look is an area of its own; Fonts went (2026-11-23), then Look's Font (2026-11-24): a link to it lands on Pilot's command-line tools.
        // Wallpapers and Cursor left Look, which is Themes alone (Sven, 2026-12-29, Q868).
        #expect(AppArea.desktop.pages == [.menuBar, .dock, .wallpapers, .cursor])
        #expect(AppArea.look.pages == [.look] && AppPlace.named("fonts") == AppPlace(.helpers))
        // Majors first (simplify-pages T11): ⌘9 opens Update & Clean; Login & Background beside it (2026-11-16).
        #expect(AppArea.mac.pages == [.upkeep, .system] && AppArea.mac.key == "9")
        #expect(AppArea.tools.pages == [.clipboard, .notes, .files, .voice, .captures, .snippets, .extras])
        // The Developer area, Configs and Repos, left Pilot (Sven, 2026-11-22, Q351): nothing finds them.
        #expect(AppPlace.search("zshrc").isEmpty && AppPlace.named("configs") == nil)
        // AI is an area of its own (Sven 2026-10-16), on Cmd+8.
        #expect(AppArea.ai.pages == [.ai] && AppArea.ai.key == "8")
        #expect(AppArea.pilot.pages == [.general])
        #expect(AppArea.tabOrder.map(\.key) == ["1", "2", "3", "4", "5", "6", "7", "8", "9", "e", ","])
        #expect(AppArea.tools.key == "5" && AppArea.desktop.key == "7")
        #expect(AppArea.main.count == 10 && !AppArea.main.contains(.pilot))
        // Ctrl+Tab steps through the area's pages, round to the first; a page alone stays.
        #expect(AppArea.next(after: .cursor) == .menuBar && AppArea.next(after: .dock) == .wallpapers && AppArea.next(after: .look) == .look)
        #expect(AppArea.next(after: .menu) == .menu && AppArea.next(after: .extensions) == .extensions && AppArea.next(after: .workspaces) == .tiling && AppArea.next(after: .tiling) == .workspaces)
        #expect(AppArea.next(after: .home) == .home && AppArea.next(after: .general) == .general)
        // The window layout went with the panel (pilot-ui-redesign T3); under the panel's More a page's own More reads once.
        #expect(AppPlace(.reports).tabPath(count: 8) == "More › Mac › Update & Clean › Reports")
        #expect(AppPlace(.reports).tabPath(count: 9) == "Mac › Update & Clean › Reports")
        // Direction 1: Home takes the width, any other page has its area's list, which folds under 900 pt; a search shows it.
        #expect(!RailLayout.showsList(.home, width: 1440, searching: false) && RailLayout.showsList(.home, width: 1440, searching: true))
        // AI takes the width as Home does, its tabs in the header; Windows lists its pages, Extensions its extensions.
        #expect(!RailLayout.showsList(.ai, width: 1440, searching: false) && RailLayout.showsList(.extensions, width: 1440, searching: false))
        #expect(RailLayout.showsList(.workspaces, width: 1440, searching: false) && RailLayout.showsList(.tiling, width: 1000, searching: false))
        #expect(RailLayout.showsList(.files, width: 1000, searching: false) && !RailLayout.showsList(.files, width: 760, searching: false))
        #expect(RailLayout.showsList(.menuBar, width: 760, searching: true) && !RailLayout.showsList(.menu, width: 1440, searching: false))
        // An area of one page takes the width as AI does: Keys (Binds), Launcher and Pilot too (Sven 2026-10-18); Windows and Extensions list theirs.
        #expect(!RailLayout.showsList(.binds, width: 1600, searching: false) && !RailLayout.showsList(.general, width: 1440, searching: false))
        #expect(RailLayout.showsList(.binds, width: 1440, searching: true))
        #expect([760, 1000, 1440, 1600, 2000].map(RailLayout.bucket) == [800, 1000, 1440, 1440, 1440])
        #expect(RailLayout.narrow(760) && !RailLayout.narrow(900) && !RailLayout.narrow(0))
        #expect(RailLayout.listWidth(1440) == 236 && RailLayout.listWidth(1000) == 212)
        #expect(RailLayout.hint(.mac) == "⌘9 Mac · ⌃Tab next page" && RailLayout.hint(.keys) == "⌘2 Keys" && RailLayout.hint(.pilot) == "⌘, Pilot")
        #expect(RailLayout.hint(.ai) == "⌘8 AI" && RailLayout.hint(.windows) == "⌘3 Windows · ⌃Tab next page" && RailLayout.hint(.launcher) == "⌘4 Launcher")
        #expect(RailLayout.hint(.extensions) == "⌘E Extensions" && RailLayout.hint(.extensions, rows: 3) == "⌘E Extensions · ⌃Tab next page")
        // The parts as tabs in the page's header, the sidebar listing pages only (P36): Launcher's and Files' own content first.
        #expect(AppPage.menu.tabs.map(\.title) == ["Your menu", "Abilities", "More"])
        // Folder designs and Open with are Files' tabs (Sven, 2026-12-27).
        #expect(AppPage.files.tabs.map(\.title) == ["Files", "Folder designs", "Open with"])
        // Clipboard and the Dock, one page each: the Dock's More went with pages-fill (Sven, 2026-11-25).
        #expect(AppPage.clipboard.tabs.isEmpty && AppPage.dock.tabs.isEmpty && AppSection.dockLook.onFront)
        #expect(AppPage.snippets.tabs.isEmpty)
        // Reports on Update & Clean's front (pages-fill, Sven 2026-11-25: about the page). Install went: what it held is a
        // place on Pilot's front and Update & Clean's (Sven, 2026-12-27).
        #expect(AppPage.upkeep.tabs.isEmpty && AppSection.reports.onMore == nil && AppSection.reports.onFront && AppSection.reports.page == .upkeep)
        #expect([AppSection.helpers, .hiddenApps, .installLists].allSatisfy(\.onFront) && AppSection.helpers.page == .general && AppSection.installLists.page == .upkeep)
        // Overlay, Swap keys and Export and import are places under the board (pages round 4; pages-fill, Sven 2026-11-25).
        #expect(AppPage.binds.tabs.map(\.title) == ["Keyboard", "Mouse", "All actions"] && AppSection.exportImport.onFront)
        // The page map (Sven 2026-10-17): AI holds its setup, Captures its recording.
        #expect(AppPage.ai.tabs.map(\.title) == ["Chat", "Setup"])
        // Recordings are beside pictures on Captures' front (Q945), what is set once in popups.
        #expect(AppPage.captures.tabs.map(\.title) == ["Captures", "History"])
        #expect([AppSection.recordingQuality, .captureOptions, .captureKeys, .captureCamera, .captureTalk].allSatisfy { $0.onFront && $0.frontTab == nil && $0.popupCard == $0 })
        #expect(AppSection.recording.onFront && AppSection.recording.popupCard == nil)
        // Menu bar is one page again (Sven, 2027-01-01): its items and the bell's cards are on it.
        #expect(AppPage.menuBar.tabs.isEmpty && AppSection.menuBarItems.onFront && AppSection.notifications.frontTab == nil)
        // Workspaces' More went (Sven, 2026-11-23): its blocks are on the page.
        #expect(AppPage.workspaces.tabs.isEmpty)
        // System's parts are cards on its front, no More (Sven, 2026-11-11, after 2276).
        #expect(AppPage.system.tabs.isEmpty)
        // Open with's blocks back on its front, its More gone (pages round 4, Sven's Q103); Tiling's More, back for the
        // Focused window's exact rows (pilot-ui-redesign T16), gone again with pages-fill: they are on its front.
        #expect(AppSection.appsForKeys.frontTab == .openWith && AppPage.tiling.tabs.isEmpty && AppSection.focusedBorder.onFront)
        // Extras (spec extras-page): no tabs across its top, a place per card, each named by its tool; Dictation is Voice's and Cursor effects Cursor's.
        #expect(AppPage.extras.tabs.isEmpty && AppPage.extras.sections.allSatisfy { !$0.isTab && $0.popupCard == $0 })
        #expect(SmallTool.extras.map(\.place) == AppPage.extras.sections)
        for tool in SmallTool.allCases { #expect(tool.place.title == tool.name) }
        #expect(AppPlace(.rings).tabPath() == "Tools › Extras › Rings" && SmallTool.dictation.place.page == .voice && SmallTool.cursorEffects.place.page == .cursor)
        // Pilot's blocks back on its front, its More gone (pages round 4, Sven's Q106).
        #expect(AppPage.general.tabs.isEmpty)
    }

    /// Every name pilot://open has used for a page or a part, the 21 before the round-4 cut and the 7 C3 renamed or moved,
    /// and where it lands now (C3).
    static let moved: [(String, AppPlace)] = [
        ("home", AppPlace(.home)), ("binds", AppPlace(.binds)), ("plainCombos", AppPlace(.binds, .plainCombos)),
        ("conflicts", AppPlace(.binds, .conflicts)), ("workspaces", AppPlace(.workspaces)),
        ("snapshots", AppPlace(.workspaceRules)), ("tiling", AppPlace(.tiling)), ("topBar", AppPlace(.menuBar)),
        ("webApps", AppPlace(.extras, .webApps)), ("installCatalogue", AppPlace(.general, .helpers)),
        ("defaultApps", AppPlace(.files, .openWith)), ("clipboard", AppPlace(.clipboard)),
        // Pomodoro became an extension (2026-10-10): its old link opens the Extensions page's catalogue, where it is installed.
        ("pomodoro", AppPlace(.extensions, .extensionCatalogue)), ("setup", AppPlace(.system)), ("general", AppPlace(.general)), ("look", AppPlace(.look)),
        ("permissions", AppPlace(.general, .permissions)), ("exportImport", AppPlace(.binds, .exportImport)),
        // The on/off switch lives on Home; C3 took the Other apps block off General.
        ("onOff", AppPlace(.home)), ("about", AppPlace(.general, .about)),
        // C3's renames and moves.
        ("pilot", AppPlace(.general)), ("stats", AppPlace(.menuBar)), ("defaults", AppPlace(.files, .openWith)),
        ("otherApps", AppPlace(.general)), ("abilities", AppPlace(.menu, .abilities)), ("reports", AppPlace(.upkeep, .reports)),
        ("menubar", AppPlace(.menuBar)),
        // Activity's History tab became Stats, which went in the feature trim: its readings are the Menu bar's (2026-11-19).
        ("history", AppPlace(.menuBar)),
        // Snippets left Clipboard for a page; convert names the Files page (Sven 2026-10-10).
        ("snippets", AppPlace(.snippets)), ("convert", AppPlace(.files)),
        // AI was Ask (2026-10-11 to the page map); its raw name stays, so page=ai still opens it.
        ("ask", AppPlace(.ai)),
        // The page map (Sven 2026-10-17): Launcher names the menu's page.
        ("launcher", AppPlace(.menu)),
        // Widgets was a page in Desktop until Extras took it (Q821).
        ("widgets", AppPlace(.extras, .widgets)),
        // The Apps area went (Sven, 2026-12-27): Install's tools are on Pilot, Open with is Files' tab.
        ("install", AppPlace(.general, .helpers)), ("openWith", AppPlace(.files, .openWith)),
    ]

    @Test("Every old page name still opens: pilot://open lands on the page and part it went to, and a tab that moved follows it")
    func oldLinks() {
        #expect(Self.moved.count == 35 && Set(Self.moved.map(\.0)).count == 35)
        for (name, place) in Self.moved {
            #expect(AppPlace.linked(URL(string: "pilot://open?page=\(name)")!) == place, "\(name)")
            if let section = place.section { #expect(place.page.sections.contains(section), "\(name)") }
        }
        // The new names work too, and every section opens by its own name.
        for page in AppPage.allCases { #expect(AppPlace.linked(URL(string: "pilot://open?page=\(page.rawValue)")!) == AppPlace(page)) }
        for section in AppSection.allCases {
            #expect(AppPlace.linked(URL(string: "pilot://open?page=\(section.page.rawValue)&tab=\(section.rawValue)")!) == AppPlace(section.page, section))
        }
        // The tabs C3 moved to another page, by their old page and tab.
        let tabs: [(String, AppPlace)] = [
            ("page=workspaces&tab=tiling", AppPlace(.tiling)),
            // What moved to Extras (spec extras-page), by the page each was on.
            ("page=tiling&tab=focusedDim", AppPlace(.extras, .focusedDim)), ("page=menu&tab=rings", AppPlace(.extras, .rings)),
            ("page=binds&tab=rings", AppPlace(.extras, .rings)), ("page=install&tab=dmgInstall", AppPlace(.extras, .dmgInstall)),
            ("page=files&tab=finderCut", AppPlace(.extras, .finderCut)), ("page=finderCut", AppPlace(.extras, .finderCut)),
            ("page=focusedDim", AppPlace(.extras, .focusedDim)), ("page=rings", AppPlace(.extras, .rings)), ("page=dmgInstall", AppPlace(.extras, .dmgInstall)),
            // The second set (Q821).
            ("page=install&tab=webApps", AppPlace(.extras, .webApps)), ("page=files&tab=folders", AppPlace(.files, .folders)),
            ("page=captures&tab=zoomBox", AppPlace(.extras, .zoomBox)), ("page=binds&tab=cleaning", AppPlace(.binds, .cleaning)),
            ("page=system&tab=keepAwake", AppPlace(.system, .keepAwake)),
            // Extras for two dev builds, then back or on (Sven, 2026-12-27).
            ("page=extras&tab=keepAwake", AppPlace(.system, .keepAwake)), ("page=extras&tab=cleaning", AppPlace(.binds, .cleaning)),
            ("page=extras&tab=folders", AppPlace(.files, .folders)), ("page=extras&tab=bitwarden", AppPlace(.menu, .abilities)),
            ("page=extras&tab=cursorEffects", AppPlace(.cursor, .cursorEffects)), ("page=look&tab=cursorEffects", AppPlace(.cursor, .cursorEffects)),
            ("page=look&tab=wallpaper", AppPlace(.wallpapers)), ("page=look&tab=wallpaperCycle", AppPlace(.wallpapers)), ("page=wallpaper", AppPlace(.wallpapers)),
            ("page=themes", AppPlace(.look)), ("page=voice&tab=readAloud", AppPlace(.extras, .readAloud)),
            ("page=voice&tab=voiceReadAloud", AppPlace(.extras, .readAloud)),
            // Install's parts by their old page, and its More.
            ("page=install&tab=helpers", AppPlace(.general, .helpers)), ("page=install&tab=hiddenApps", AppPlace(.general, .hiddenApps)),
            ("page=install&tab=installMore", AppPlace(.general, .hiddenApps)), ("page=install&tab=installLists", AppPlace(.upkeep, .installLists)),
            ("page=openWith&tab=appsForKeys", AppPlace(.files, .appsForKeys)),
            ("page=tiling&tab=focusedWindow", AppPlace(.focusedWindow)), ("page=look&tab=cursor", AppPlace(.cursor)), ("page=cursor", AppPlace(.cursor)),
            // Tiling's links, and build 19's Windows page (Workspaces with a Tiling tab): each lands on Tiling or its block.
            ("page=tiling&tab=motion", AppPlace(.motion)), ("page=windows&tab=tiling", AppPlace(.tiling)),
            ("page=tiling&tab=floatApps", AppPlace(.floatApps)), ("page=windows", AppPlace(.workspaces)), ("page=binds&tab=abilities", AppPlace(.menu, .abilities)),
            ("page=install&tab=reports", AppPlace(.upkeep, .reports)),
            ("page=defaults&tab=defaultApps", AppPlace(.files, .openWith)), ("page=workspaces&tab=snapshots", AppPlace(.workspaceRules)),
            ("page=pilot&tab=about", AppPlace(.general, .about)), ("page=setup&section=wifi", AppPlace(.system)),
            ("page=extensions&tab=catalogue", AppPlace(.extensions, .extensionCatalogue)), ("page=install&tab=catalogue", AppPlace(.general, .helpers)),
            ("page=clipboard&tab=snippets", AppPlace(.snippets)), ("page=menu&tab=fileSearch", AppPlace(.files, .fileSearch)),
            // The page map's moves: General's export and import is Binds'; its helpers were Install's until that went.
            ("page=general&tab=exportImport", AppPlace(.binds, .exportImport)), ("page=pilot&tab=exportImport", AppPlace(.binds, .exportImport)),
            ("page=general&tab=helpers", AppPlace(.general, .helpers)),
        ]
        for (query, place) in tabs { #expect(AppPlace.linked(URL(string: "pilot://open?\(query)")!) == place, "\(query)") }
        #expect(AppPlace.linked(URL(string: "pilot://open?page=home&tab=nope")!) == AppPlace(.home))
        #expect(AppPlace.linked(URL(string: "pilot://open")!) == nil)
        #expect(AppPlace.linked(URL(string: "pilot://open?page=nope")!) == nil)
    }

    /// Each page's search words before the cut (main at 5c058ad), by its old name, less the old tiler's config file
    /// ones R3 removed with it (2026-10-10).
    static let oldKeywords: [String: [String]] = [
        // Most used went with Home's blocks (pilot-ui-redesign T6).
        "home": ["status", "problems", "needs you"],
        "binds": ["bind", "key", "shortcut", "preset", "omarchy", "my binds", "sublayer", "reset", "hyper", "layer key", "caps lock"],
        "plainCombos": ["plain combo", "left option", "alt", "vim"],
        "conflicts": ["clash", "macos shortcut", "mission control"],
        "workspaces": ["app rule", "always opens on", "layout", "float"],
        "tiling": ["gaps", "inner", "outer", "rescue"],
        "topBar": ["menu bar", "status bar", "waybar", "hide", "autohide", "clock", "workspaces"],
        "webApps": ["web app", "url", "site", "sign out"],
        "installCatalogue": ["install", "homebrew", "cask", "formula", "font"],
        "defaultApps": ["default app", "open with", "main editor", "editor", "vs code"],
        "clipboard": ["clipboard", "history", "paste", "keep", "never record", "images"],
        "pomodoro": ["focus", "break", "timer"],
        "setup": ["sound", "volume", "mute", "output", "input", "microphone", "speakers", "keep awake", "caffeinate", "sleep", "bluetooth",
                  "headphones", "airpods", "connect", "wi-fi", "wifi", "network", "join", "display", "resolution", "monitor", "screen",
                  "refresh rate"],
        "general": ["escape", "overlay", "launch at login"],
        "look": ["theme", "accent", "colours", "ghostty", "omarchy"],
        "permissions": ["accessibility", "secure input", "health", "diagnostics", "log"],
        "exportImport": ["export", "import", "pack", "second mac"],
        // The apps Other apps named (Karabiner-Elements, Hammerspoon, yabai, skhd) left with it in C3; the switch's words find Home.
        "onOff": ["switch", "bad day"],
        "about": ["version", "made with", "licence"],
    ]

    @Test("The keyboard layout's words find System › Keyboard layout (Setup until C3), where section 7 moved it from Look (card agent-bo-95422898)")
    func keyboardLayoutFindsSetup() {
        for word in ["keyboard layout", "input source"] {
            #expect(AppPlace.search(word).contains(AppPlace(.keyboardLayout)) && !AppPlace.search(word).contains(AppPlace(.look)), "\(word)")
        }
    }

    @Test("Translate's language pair feeds the menu's answer, so its words find Launcher › More › Translate (page map, Sven 2026-10-17; was System's; More since simplify-pages T15)")
    func translateFindsLauncher() {
        for word in ["translate", "translation", "language"] { #expect(AppPlace.search(word) == [AppPlace(.translate)], "\(word)") }
    }

    /// Old words whose controls left Pilot's front for a block on its More (simplify-pages T8).
    static let movedToMore: [String: AppSection] = ["escape": .hyperKey, "overlay": .overlay, "secure input": .status, "health": .status,
                                                    "diagnostics": .status, "log": .status, "never record": .clipNever,
                                                    // System's input (simplify-pages T17).
                                                    "input": .soundInput, "microphone": .soundInput,
                                                    // Workspaces' rules and snapshot (simplify-pages T18); float lives on Tiling.
                                                    "app rule": .workspaceRules, "always opens on": .workspaceRules, "float": .floatApps,
                                                    "snapshot": .workspaceRules, "save": .workspaceRules, "restore": .workspaceRules,
                                                    "reopen": .workspaceRules,
                                                    // The clock and the workspaces item, on Menu bar's Items (pages-fill, M3).
                                                    "clock": .menuBarItems, "workspaces": .menuBarItems,
                                                    // Keep awake, a card of System's with words of its own (GitHub issue 4).
                                                    "keep awake": .keepAwake, "caffeinate": .keepAwake, "sleep": .keepAwake,
                                                    // The whole setup as one file, a card of Pilot's.
                                                    "second mac": .yourSetup]

    @Test("Every word that found a page before the cut finds where that page went, and its old title does too")
    func oldKeywordsFindTheirPlace() {
        #expect(Self.oldKeywords.count == 19 && Set(Self.oldKeywords.keys).isSubset(of: Set(Self.moved.map(\.0))))
        for (name, place) in Self.moved where Self.oldKeywords[name] != nil {
            for word in Self.oldKeywords[name] ?? [] {
                // A word whose control moved to a More tab finds its block there (simplify-pages T8).
                let found = AppPlace.search(word)
                #expect(found.contains(place) || Self.movedToMore[word].map { found.contains(AppPlace($0)) } == true,
                        "\(name): \"\(word)\" finds \(found.map(\.path))")
            }
        }
    }

    @Test("Search still finds every setting: a page's or section's title, or a setting on it, lands where it lives now")
    func search() {
        #expect(AppPlace.search("gaps") == [AppPlace(.tiling)])
        #expect(AppPlace.search("GAPS") == [AppPlace(.tiling)])
        #expect(AppPlace.search("clip") == [AppPlace(.clipboard)])
        #expect(AppPlace.search("caps lock") == [AppPlace(.binds)])
        #expect(AppPlace.search("editor") == [AppPlace(.files, .openWith)])
        #expect(AppPlace.search("api key") == [AppPlace(.ai, .aiSetup)] && AppPlace.search("claude").first == AppPlace(.ai))
        #expect(AppPlace.search("ask").contains(AppPlace(.ai)), "Ask was AI's name")
        #expect(AppPlace.search("launcher") == [AppPlace(.menu)] && AppPlace.search("agents.md").isEmpty)
        #expect(AppPlace.search("homebrew").contains(AppPlace(.general, .helpers)) && AppPlace.search("export") == [AppPlace(.binds, .exportImport)])
        #expect(AppPlace.search("border").contains(AppPlace(.tiling)) && AppPlace.search("fps") == [AppPlace(.captures, .recordingQuality)])
        #expect(AppPlace.search("favourites").first == AppPlace(.menu, .favourites) && AppPlace.search("favorites").first == AppPlace(.menu, .favourites))
        #expect(AppPlace.search("alias").first == AppPlace(.menu, .aliases) && AppPlace.search("never index") == [AppPlace(.files, .fileSearch)])
        #expect(AppPlace.search("wallpaper").first == AppPlace(.wallpapers) && AppPlace.search("cursor").first == AppPlace(.cursor))
        #expect(AppPlace.search("convert") == [AppPlace(.files)] && AppPlace.search("heic") == [AppPlace(.files)])
        for word in ["sound", "volume", "output"] { #expect(AppPlace.search(word).first == AppPlace(.system), "\(word)") }
        for word in ["um", "correct", "scratch that"] { #expect(AppPlace.search(word).contains(AppPlace(.voice, .voiceDictation)), "\(word)") }
        // The input is its own place on System's front.
        #expect(AppPlace.search("microphone").contains(AppPlace(.soundInput)))
        // Setup was System's name; the three titles with the word come first now, System right after them.
        #expect(AppPlace.search("setup").prefix(4) == [AppPlace(.yourSetup), AppPlace(.openSetup), AppPlace(.ai, .aiSetup), AppPlace(.system)])
        #expect(AppPlace.search("  ").isEmpty && AppPlace.search("zzz").isEmpty)
        #expect(AppPlace.search("work").first == AppPlace(.workspaces))
        // Each old part is found by its old title, at its new place.
        for (name, place) in Self.moved where place.section != nil {
            let title = place.section!.title
            #expect(AppPlace.search(title).contains(place), "\(name) by \(title)")
        }
        #expect(AppPlace.search("top bar").first == AppPlace(.menuBar) && AppPlace.search("karabiner").isEmpty)
        // A tool that moved is found by the words its settings had where they were (spec extras-page).
        let moved: [(String, AppSection)] = [("shake", .focusedDim), ("dim", .focusedDim), ("halo", .cursorEffects), ("trail", .cursorEffects),
                                             ("ring", .rings), ("rings", .rings), ("dmg", .dmgInstall), ("⌘X then ⌘V moves files", .finderCut), ("finder", .finderCut), ("terminal drop", .terminalDrop), ("read aloud", .readAloud),
                                             ("keep awake", .keepAwake), ("caffeinate", .keepAwake), ("magnify", .zoomBox), ("whiteboard", .zoomBox),
                                             ("clean", .cleaning), ("lock keyboard", .cleaning), ("widgets", .widgets), ("übersicht", .widgets),
                                             ("web app", .webApps), ("folder icon", .folders)]
        for (word, tool) in moved { #expect(AppPlace.search(word).contains(AppPlace(tool)), "\(word)") }
    }

    @Test("pilot://open?page=setup&section= names a System section; none or an unknown one names none (card agent-bo-95422805)")
    func setupSection() {
        for section in SetupSection.allCases {
            #expect(SetupSection.linked(URL(string: "pilot://open?page=setup&section=\(section.rawValue)")!) == section)
        }
        #expect(SetupSection.keepAwake.place == AppPlace(.keepAwake) && SetupSection.sound.place == AppPlace(.system))
        #expect(SetupSection.linked(URL(string: "pilot://open?page=setup")!) == nil)
        #expect(SetupSection.linked(URL(string: "pilot://open?page=setup&section=nope")!) == nil)
    }

    @Test("The Dock shows Pilot only while one of its windows is open")
    func dock() {
        #expect(DockIcon.policy(openWindows: 0) == .menuBarOnly)
        #expect(DockIcon.policy(openWindows: 1) == .dock)
        #expect(DockIcon.policy(openWindows: 2) == .dock)
    }


    @Test("Home draws workspaces 1 to the highest in use, at least 4, empty ones included, named ones after")
    func homeWorkspaces() {
        let one = OccupiedWorkspace(name: "1", apps: ["Ghostty"]), six = OccupiedWorkspace(name: "6", apps: ["Zen"])
        let named = OccupiedWorkspace(name: "scratch", apps: ["Notes"])
        #expect(HomeWorkspaces.cells([one], focused: "1").map(\.name) == ["1", "2", "3", "4"])
        #expect(HomeWorkspaces.cells([one], focused: "1")[1].apps.isEmpty)
        #expect(HomeWorkspaces.cells([one, six, named], focused: "2").map(\.name) == ["1", "2", "3", "4", "5", "6", "scratch"])
        #expect(HomeWorkspaces.cells([], focused: "7").map(\.name) == ["1", "2", "3", "4", "5", "6", "7"])
        #expect(HomeWorkspaces.cells([six], focused: "6")[5] == six)
        // A deleted workspace (Sven 2026-10-17) is no empty cell, and the four drawn are four kept ones.
        let kept = ["1", "2", "4", "5", "6"]
        #expect(HomeWorkspaces.cells([one], focused: "1", kept: kept).map(\.name) == ["1", "2", "4", "5"])
        #expect(HomeWorkspaces.cells([one, six, named], focused: "2", kept: kept).map(\.name) == ["1", "2", "4", "5", "6", "scratch"])
        #expect(HomeWorkspaces.cells([], focused: nil, kept: ["1", "2"]).map(\.name) == ["1", "2"])
    }
}

/// Home's Needs you (card agent-bo-95422787; design round 4, card agent-bo-95422893).
@Suite("Home needs you")
struct HomeProblemsTests {
    @Test("Problems lists only what is wrong, most with the page that fixes it, and nothing when all is well")
    func problems() {
        #expect(HomeProblems.list(accessibilityGranted: true, secureInput: nil, tilerRunning: true,
                                  lastError: nil, hyperWorks: true).isEmpty)
        let all = HomeProblems.list(accessibilityGranted: false, secureInput: .app("Vesktop"), tilerRunning: false,
                                    lastError: "Could not remap Caps Lock.", hyperWorks: true)
        #expect(all.map(\.title) == ["\(AccessPage.current.name) is not granted", "A password field in Vesktop is open", "Pilot's tiler is not running",
                                      "Could not remap Caps Lock."])
        // Accessibility's Grant is on Pilot's front, Password field lock on More › Status (simplify-pages T8).
        #expect(all.map(\.place) == [AppPlace(.general), AppPlace(.status), AppPlace(.tiling), nil])
        #expect(all[2].kind == .tiler)
    }
}

/// Card agent-bo-95422757: the tiler reads nothing through Accessibility while the screen is locked, so a window made then
/// is never tiled; Pilot's app window asked for on a locked screen waits for the unlock instead.
@Suite("App window on a locked screen")
struct LockedOpenTests {
    @Test("Unlocked, an open shows at once; locked, it waits and the unlock shows the page last asked for")
    func waits() {
        let tiling = AppPlace(.tiling), conflicts = AppPlace(.binds, .conflicts)
        var gate = LockedOpen()
        #expect(gate.request(tiling, screenLocked: false) == .show(tiling))
        #expect(gate.unlocked() == nil, "nothing waits")
        #expect(gate.request(conflicts, screenLocked: true) == .wait)
        #expect(gate.request(nil, screenLocked: true) == .wait, "an open with no page keeps the page asked for")
        #expect(gate.request(AppPlace(.home), screenLocked: true) == .wait)
        #expect(gate.unlocked() == .show(AppPlace(.home)))
        #expect(gate.unlocked() == nil, "shown once")
        #expect(gate.request(nil, screenLocked: true) == .wait)
        #expect(gate.unlocked() == .show(nil), "no page asked for: the page shown last")
        // Moody's REJECT http://localhost:8228/p/ZIMZfj0ZVog: an open on an unlocked screen while one waits replaces it,
        // so the unlock never shows an older page over the newer one.
        #expect(gate.request(AppPlace(.binds), screenLocked: true) == .wait)
        #expect(gate.request(tiling, screenLocked: false) == .show(tiling))
        #expect(gate.unlocked() == nil)
    }

    @Test("The Menu bar page replaces the Top bar page: its links and the old ones land on it, its settings find it")
    func menuBarPage() {
        for link in ["menubar", "menuBar", "topbar", "topBar"] {
            #expect(AppPlace.linked(URL(string: "pilot://open?page=\(link)")!) == AppPlace(.menuBar), "\(link)")
        }
        #expect(AppPage.menuBar.title == "Menu bar")
        #expect(AppPlace.search("top bar").first == AppPlace(.menuBar) && AppPlace.search("waybar") == [AppPlace(.menuBar)]
                && AppPlace.search("in the menu bar").contains(AppPlace(.menuBar)))
        #expect(AppPlace.linked(URL(string: "pilot://open?page=nowhere")!) == nil)
    }
}
