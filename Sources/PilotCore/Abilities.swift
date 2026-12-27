import Foundation

/// Every ability Pilot has, findable in one list (story 155, task C7; Sven 2026-10-09: he did not know Quick AI, Next
/// wallpaper or file search existed): each registered action with one line of what it does and its key, and what the
/// Hyper+Space menu answers when typed, which no action names. Launcher › Abilities draws it (page map, Sven 2026-10-17:
/// the Menu page is Launcher).
public enum Abilities {
    public struct Ability: Identifiable, Equatable, Sendable {
        /// The action's id, or `typed.<name>` for what the menu answers.
        public var id: String
        public var name: String
        /// One line of what it does.
        public var what: String
        /// The key that runs it now, "Hyper+Ctrl+Space"; a typed ability's is the menu's key. Nil: no key yet.
        public var key: String?
        /// What Try types into the menu (empty: nothing) for a typed ability; nil for an action, which Set key binds.
        public var typing: String?
        /// A held key and a drag, as the zoom box: no action to bind and nothing to type, its key the setting's.
        public var gesture = false
        /// Try runs it from the app window: not for one that acts on the window in front (Pilot's own then), types into
        /// it, powers the Mac off, cuts the network or rewrites another app's settings.
        public var canTry = true

        /// The action Set key binds; nil for a typed ability, which has none.
        public var action: String? { typing == nil && !gesture ? id : nil }
    }

    public struct Group: Identifiable, Equatable, Sendable {
        /// The actions' module, nil for what the menu answers when typed.
        public var module: String?
        public var abilities: [Ability]
        public var id: String { module ?? "typed" }
        public var title: String { module.map(Abilities.title) ?? "Type in the menu" }
    }

    /// What the menu answers when typed at its root, which no action names (the calculator, file search, Ask AI);
    /// `groups` gives each the menu's key.
    public static let typed: [Ability] = [
        typed("calculator", "Calculator", "Type a sum or a unit, 12*7 or 20 hours into seconds; Return copies the answer.", "12*7"),
        typed("world", "Money, time zones and dates", "40 eur in usd, time in tokyo, today + 30 days; Return copies it.", "time in tokyo"),
        typed("ask", "Ask AI", "Type ask and a question; Return answers it in the menu, by the AI picked on the AI page, on your own plan or key. Type a follow-up and Return; Cmd+Return continues in the AI chat.", "ask "),
        typed("translate", "Translate", "Type tr and the words; Return copies the translation.", "tr hola"),
        typed("define", "Define", "Type def and a word; its meanings, synonyms and Spanish fill the menu, Return pastes the one picked.",
              "def serendipity"),
        typed("reminder", "Reminders", "Type a time and words, 20m stretch or remind me in 3 days to call mum; Pilot reminds you then, up to a year ahead.",
              "20m stretch"),
        typed("event", "Calendar events", "Type event, the words and a day or time, event lunch with Ana tomorrow 1pm; Return adds it to your calendar without opening Calendar.",
              "event "),
        typed("files", "File search", "Type part of a file's name; Cmd+K on a file opens it, shows it in Quick Look, reveals, converts or trashes it."),
        // Sven, 2026-12-09: "we need more options for example add to dock", and Uninstall in one step.
        typed("appActions", "App actions", "Cmd+K on an app: Add to Dock, Hide, Move to workspace, Quit, or Uninstall…, which asks for that app at once. Type uninstall to browse Remove.",
              "uninstall"),
        typed("windows", "Windows", "Type a window's title to bring it forward, on any workspace."),
        typed("menuItems", "Menu items of the app you were in", "Type a menu item's name to click it without the mouse."),
        // P38: the drive catalogue's commands of the apps on this Mac.
        typed("appCommands", "App commands", "Type an app's name or what it does, music or new event; Return runs that app's own command.",
              "new event"),
        typed("emoji", "Emoji", "Type a word, fire or heart; Return types the emoji where you were.", "fire"),
        typed("quicklinks", "Quicklinks", "Type a quicklink's keyword and words to open a search; make them on Launcher › More › Quicklinks."),
        // Its GIFs folder and GIPHY key sit under this row on Launcher › Abilities (page map, Sven 2026-10-17).
        typed("stickers", "Stickers and GIFs", "Open Actions › Stickers and GIFs: emoji as pictures, your GIFs folder and GIPHY's; Return pastes one.",
              "stickers"),
        typed("snippets", "Snippets", "Type a snippet's keyword in any app, or here, to paste its text; write them on the Snippets page, or with New snippet in the menu's Snippets, which saves what you typed there when no snippet matches."),
    ]

    private static func typed(_ id: String, _ name: String, _ what: String, _ typing: String = "") -> Ability {
        Ability(id: "typed.\(id)", name: name, what: what, typing: typing)
    }

    /// The zoom box (spec zoom-box), a held key and a drag that no action names: listed with the captures, its key the
    /// setting's ("Option+drag", none while off), with no Set key or Try (its page in Extras picks the key).
    public static func zoomBox(key: DragModifier) -> Ability {
        Ability(id: "mouse.zoomBox", name: "Zoom box",
                what: "Hold its key and drag a box: the box fills its screen, live, for a presentation; Space freezes it to draw on, Escape zooms out. Its key is on \(ZoomBoxKey.place).",
                key: key == .off ? nil : "\(key.spoken)+drag", gesture: true, canTry: false)
    }

    /// The groups the list shows, typed first (what nothing else names), then by module; each by name. `actions` are the
    /// Binds screen's (BindsPage.actions), so every action Binds lists is here; a typed ability wears the key of `menu`,
    /// the Hyper+Space menu's action. Modules come in the keyboard legend's order (BindsKeyboard.module).
    /// The zoom box joins the captures, `zoomKey` its key.
    public static func groups(actions: [BindsPage.ActionInfo], store: BindStore, menu: String, zoomKey: DragModifier = .off,
                              search: String = "") -> [Group] {
        let menuKey = store.trigger(for: menu)?.label
        let byModule = Dictionary(grouping: actions, by: \.module)
        let modules = byModule.keys.sorted { (BindsKeyboard.module($0), $0) < (BindsKeyboard.module($1), $1) }
        let all = [Group(module: nil, abilities: typed.map { var a = $0; a.key = menuKey; return a })] + modules.map { module in
            let rows = (byModule[module] ?? []).map { a in
                Ability(id: a.id, name: a.label, what: what(a.id, label: a.label), key: store.trigger(for: a.id)?.label, canTry: canTry(a.id))
            } + (module == Module.captures.rawValue ? [zoomBox(key: zoomKey)] : [])
            return Group(module: module, abilities: rows.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        }
        let filter = FuzzyRanker.Filter(search)
        guard !filter.typed.isEmpty else { return all }
        let keywords = Dictionary(actions.map { ($0.id, $0.keywords ?? "") }, uniquingKeysWith: { a, _ in a })
        func found(_ test: ([String]) -> Bool) -> [Group] {
            all.compactMap { group in
                let hits = group.abilities.filter { a in test([a.name, a.what, group.title, a.key ?? "", keywords[a.id] ?? ""]) }
                return hits.isEmpty ? nil : Group(module: group.module, abilities: hits)
            }
        }
        return filter.search(found)
    }

    /// Abilities ship minimal (Sven 2026-10-10): these drive one app or one setup, so a new Mac lists none of them until
    /// the app is here and they are added from Launcher › Abilities › More abilities. One that holds a key is always listed,
    /// so a bind never hides. The app links a preset makes (`apps.open:`, `apps.url:`) need no entry: one that holds a key is listed (Classic's Ghostex, Codex…).
    /// Each needs its InstallCheck met: an app by bundle id, a file, or a command.
    public static let optional: [String: InstallCheck] = [
        "apps.bitwardenFill": .bundle(Bitwarden.bundle), "apps.bitwardenForget": .bundle(Bitwarden.bundle),
        "apps.bitwardenLock": .bundle(Bitwarden.bundle), "apps.bitwardenGenerator": .bundle(Bitwarden.bundle),
        "apps.bitwardenSearch": .bundle(Bitwarden.bundle), "apps.generatePassword": .bundle(Bitwarden.bundle),
        "apps.lazygit": .command("lazygit"),
    ]

    /// Pilot's own actions that work one app, by its bundle id, so typing the app's name lists them under it (T41): the
    /// optional ones that need an app (Bitwarden's Generate a password) and these, which are always listed.
    static let appActions: [String: String] = [
        "system.newEvent": "com.apple.iCal", "system.openFullDiskAccess": "com.apple.systempreferences",
    ]

    /// The app one of Pilot's own actions works, nil for an action of no one app.
    public static func app(of id: String) -> String? {
        if case .bundle(let bundle)? = optional[id] { return bundle }
        return appActions[id]
    }

    /// Whether the Binds screen, the menu and Abilities list an action: a shipped one always, an optional one while it
    /// holds a key, or once added with what it needs here; one of a small tool switched off (`hidden`) only while it holds a key.
    public static func isListed(_ id: String, bound: Bool, added: Set<String>, has: (InstallCheck) -> Bool, hidden: Bool = false) -> Bool {
        if hidden { return bound }
        guard let need = optional[id] else { return true }
        return bound || (added.contains(id) && has(need))
    }

    /// More abilities: the optional ones not listed whose app is here, by name, for Add; `actions` is every action,
    /// the unlisted included.
    public static func addable(actions: [BindsPage.ActionInfo], listed: (String) -> Bool, has: (InstallCheck) -> Bool,
                               hidden: Set<SmallTool> = [], search: String = "") -> [Ability] {
        let rows = addableActions(actions: actions, listed: listed, has: has, hidden: hidden).map { a -> (row: Ability, fields: [String]) in
            let row = Ability(id: a.id, name: a.label, what: what(a.id, label: a.label), canTry: false)
            return (row, [row.name, row.what, title(a.module), a.keywords ?? ""])
        }
        return FuzzyRanker.Filter(search).filter(rows, \.fields).map(\.row)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The actions More abilities offers: optional, not listed, whose app is here, and those of the small tools in `hidden`.
    /// The bind editor's search finds them too.
    public static func addableActions(actions: [BindsPage.ActionInfo], listed: (String) -> Bool,
                                      has: (InstallCheck) -> Bool, hidden: Set<SmallTool> = []) -> [BindsPage.ActionInfo] {
        actions.filter { a in
            if SmallTool.hiding(a.id, hidden: hidden) != nil { return !listed(a.id) && optional[a.id].map(has) != false }
            return optional[a.id].map { !listed(a.id) && has($0) } ?? false
        }
    }

    public static func title(_ module: String) -> String { module == "engine" ? "Pilot" : module.prefix(1).uppercased() + module.dropFirst() }

    /// What an action does in one line; one Pilot makes per app, site or script names what it opens or runs.
    public static func what(_ id: String, label: String) -> String {
        if let line = lines[id] { return line }
        for (prefix, line) in prefixed where id.hasPrefix(prefix) {
            return line.replacingOccurrences(of: "%", with: String(id.dropFirst(prefix.count)))
                .replacingOccurrences(of: "@", with: label)
        }
        return "Runs \(label)."
    }

    /// Try is offered unless running it from the app window would act on Pilot's own window, type into it, power the Mac
    /// off, cut the network, wipe notifications, run a script, or rewrite another app's settings.
    public static func canTry(_ id: String) -> Bool {
        if noTry.contains(id) { return false }
        return !noTryPrefixes.contains { id.hasPrefix($0) }
    }

    static let noTryPrefixes = ["windows.", "drive.", "workspaces.move:", "workspaces.moveFollow:", "scripts.run:", "ext.", "ai.rewrite."]
    static let noTry: Set<String> = [
        "workspaces.openLayout", "workspaces.rescue", "workspaces.toggleGaps", "workspaces.cycleLayout",
        "system.lock", "system.sleep", "system.restart", "system.shutDown", "system.logOut", "system.wifi", "system.bluetooth", "system.ejectAll",
        "system.clearAllNotifications", "system.clearNotification", "system.idleLock",
        "engine.hyper", "engine.tilingOff", "engine.openWindow", "bar.peekMenuBar",
        "apps.pastePlain", "apps.bitwardenFill", "apps.bitwardenLock", "apps.bitwardenForget", "ai.fix", "ai.selection", "apps.selectionActions", "ai.selectionTools", "speech.readAloud",
        "dictation.toggle", "dictation.hold", "dictation.asSpoken", "dictation.pasteLast", "cursor.spotlight",
    ]

    /// Actions made per app, site, script or setting, by id prefix: % is the rest of the id, @ the action's label.
    static let prefixed: [(String, String)] = [
        ("workspaces.go:", "Shows workspace % and its windows."),
        ("rings.open:", "Held, opens this ring of actions at the pointer: flick toward one and let go to run it."),
        ("dock.set:", "@: Pilot's dock shows that dock's apps; running apps still show, none is quit or hidden."),
        ("workspaces.move:", "Sends the window in front to workspace %."),
        ("workspaces.moveFollow:", "Sends the window in front to workspace % and goes there with it."),
        ("apps.open:", "Opens @, or brings it forward."),
        ("apps.web:", "Opens the web app @."),
        ("apps.url:", "Opens @ in your browser."),
        ("apps.private:", "Opens @ in a private window."),
        ("links.open:", "Opens the quicklink @."),
        ("scripts.run:", "Runs your script @."),
        ("ext.", "Runs the extension command @."),
        ("ai.rewrite.", "@: the AI's rewrite goes straight over the text you selected, no bubble; the tip offers Undo."),
        ("drive.shell:", "Runs a shell command: @."),
        ("drive.url:", "Opens @."),
        ("drive.menu:", "Clicks @ in the app's menu."),
        ("drive.key:", "Presses @ in the app in front."),
        ("drive.shortcut:", "Runs the Shortcut @."),
        ("drive.", "Drives the app in front: @."),
        ("system.output:", "Sends the Mac's sound to @."),
    ]

    /// Every action's line; the pill's two only once it ships (PillFeature), as SystemModule registers them only then.
    static let lines: [String: String] = PillFeature.released ? everyLine
        : everyLine.filter { $0.key != "system.pill" && $0.key != "system.nextPillView" }

    private static let everyLine: [String: String] = [
        // Pilot
        "engine.sheet": "Opens every bind in the menu's Learn › Keybindings; Return runs one.",
        "engine.openWindow": "Opens this window.",
        "engine.hyper": "Turns the Hyper key off and on again, for a game or someone else at the keyboard.",
        "engine.topBar": "Shows or hides Pilot's top bar.",
        "engine.reportBug": "Opens a new GitHub issue with what a fix needs already filled in.",
        "engine.suggestIdea": "Opens a new GitHub issue for an idea.",
        "engine.restartTiler": "Starts Pilot's tiler again when it stopped answering, as Home's Restart does.",
        "engine.grantAccessibility": "Asks for \(AccessPage.current.name) and opens its pane in System Settings, with \(AccessPage.current.takesDrag ? "Pilot's icon beside it to drag into the list" : "the steps beside it").",
        "system.openFullDiskAccess": "Opens Full Disk Access in System Settings, where Pilot's switch lives.",
        "engine.tilingOn": "Turns tiling on, as Windows › Tiling's switch does: off until set.",
        "engine.tilingOff": "Stops tiling and brings every workspace's windows onto the screen, as the dropdown's Tiling switch does.",
        "engine.support": "Opens Pilot's GitHub Sponsors page.",
        // Apps
        "ai.ask": "Opens the AI chat under the top bar; the AI picked on the AI page answers, and the chat keeps going.",
        "ai.chat": "Opens or closes the AI chat under the top bar, the conversation as you left it.",
        "terminal.drop": "Opens or closes a terminal under the top bar; the shell keeps running while it is hidden, and ends 15 minutes on if no command or job runs; Escape twice closes it.",
        "ai.fix": "Fixes the spelling and grammar of the text you selected, in place, with the AI picked on the AI page.",
        "ai.selection": "Opens a chat bubble beside the text you selected: ask about it, or pick a rewrite and Cmd+Return replaces it.",
        "ai.selectionTools": "Shows Ask AI, Rewrite (in place), Read aloud, Copy and Translate (and Summarise, with that extension) at the pointer for the text you selected; Hyper+drag over text shows them too.",
        "speech.readAloud": "Reads the text you selected aloud in the best voice for its language; press it again to stop.",
        "apps.activityMonitor": "Opens Activity Monitor.",
        "apps.agent": "Opens a coding agent, Claude Code or Codex, in a new terminal window (Open with › Apps for keys).",
        "apps.ai": "Opens your AI app or site (Open with › Apps for keys).",
        "apps.appsMenu": "Opens the menu on Apps.",
        "apps.selectionActions": "Offers what to do with what you selected: text gets Translate, Ask AI and Send to an app; Finder files and the file buffer get the file actions.",
        "apps.nextApp": "Brings forward the app you were in before, as a Command-Tab tap; again goes back.",
        "apps.previousApp": "Brings forward the app you used longest ago, as a Command-Shift-Tab tap; again walks back through them all.",
        "apps.reports": "Shows every Update and Clean run kept: what ran, how it ended, its output.",
        "apps.update": "Opens Update in Hyper+Space: what can be updated, run only after you confirm.",
        "apps.themeCatalogue": "Opens Look › Catalogue: every theme in Pilot's catalogue on its own desk, to get, update, apply or remove.",
        "apps.install": "Opens Install: search Homebrew, the App Store, GitHub and the package tools, each installed after you confirm.",
        "apps.clean": "Opens Clean in Hyper+Space: what Mole would clear, run only after you confirm.",
        "apps.bitwardenFill": "Fills the login for the site in front from Bitwarden.",
        "apps.bitwardenForget": "Forgets the unlocked Bitwarden session, so the next fill asks again.",
        "apps.bitwardenGenerator": "Opens Bitwarden's password generator.",
        "apps.bitwardenLock": "Locks every Bitwarden vault.",
        "apps.bitwardenSearch": "Searches your Bitwarden vault.",
        "apps.browser": "Opens your browser.",
        "apps.calendar": "Opens Calendar.",
        "dock.nextSet": "Shows the next of your docks in Pilot's dock, All after the last; running apps still show.",
        "apps.clipboard": "Opens clipboard history: search, pin and paste what you copied.",
        "apps.clipboardOptionV": "Opens clipboard history on Option+V, as ClipBook did.",
        "apps.editor": "Opens your main editor (Open with › Editor).",
        "apps.emoji": "Opens the emoji grid; Return types the emoji where you were, ⌘Return copies it.",
        "apps.files": "Opens a Finder window.",
        "apps.finderCut": "Cuts the files selected in Finder, as ⌘X there does; ⌘V in Finder then moves them into the folder in front.",
        "apps.generatePassword": "Makes a strong password with Bitwarden.",
        "apps.launcher": "Opens the Hyper+Space menu: apps, windows, files, actions and answers.",
        "apps.lazygit": "Picks a repo in the repos folder (~/code unless picked) and opens lazygit on it in Ghostty.",
        "apps.mail": "Opens your mail app or site.",
        "apps.messages": "Opens your chat app or site.",
        "apps.music": "Opens your music app or site.",
        "apps.notes": "Opens Apple Notes.",
        "apps.passwords": "Opens Passwords.",
        "apps.pastePlain": "Pastes what you copied as plain text, without its formatting.",
        "apps.terminal": "Opens a terminal.",
        "apps.webApp": "Makes a site into a Mac app of its own, in Extras › Web apps.",
        "canvas.new": "Makes a new canvas in the style kept for new ones and opens its window: an endless page to draw on, saved as you go.",
        "canvas.list": "Lists your canvases in the launcher, pinned ones first, then the last edited; Return opens one, Cmd+K renames, pins or trashes it.",
        "notes.toggle": "Opens the quick notes panel, on the note you left when you were on it a moment ago; notes are Markdown files in your notes folder.",
        "notes.pin": "Pins the quick notes panel on screen, or unpins it: pinned, it floats over other windows and stays open on a click outside.",
        "notes.tile": "Tiles the quick notes panel among the windows, or floats it again: a tile takes a slot on its workspace and moves with the workspace binds.",
        // Captures
        "captures.activeWindow": "Captures a window you click, without its shadow.",
        "captures.area": "Freezes the screen and captures an area you drag.",
        "captures.fullscreen": "Captures the whole screen the pointer is on.",
        "captures.menu": "Opens the menu on Capture.",
        "captures.ocr": "Reads the text in an area you drag and copies it.",
        "captures.makeQR": "Makes a QR code of the text you copied, or what you type; copy it as a picture or save it with your captures.",
        "captures.readQR": "Reads a QR code in an area you drag on the screen; copy its text, or open its link.",
        "captures.readQRScreen": "Reads a QR code in an area you drag on the screen; copy its text, or open its link.",
        "captures.pauseRecording": "Pauses the screen recording, or resumes it.",
        "captures.restartRecording": "Drops the recording so far and counts down to record the same again.",
        "captures.deleteRecording": "Stops the recording and deletes it; nothing is saved.",
        "captures.editLast": "Opens your last capture in the editor: the newest thumbnail (a recording's in the video editor), or the newest file in your captures folder.",
        "captures.editVideo": "Opens a recording you pick in the video editor: trim, crop, speed, zooms that follow your clicks, a backdrop, then MP4 or GIF.",
        "captures.pinLast": "Pins your last capture over every window; scroll zooms it, Esc closes it.",
        "captures.repeatArea": "Captures the area you last dragged again, on the same screen.",
        "captures.scrollingUp": "A scrolling capture that goes up, for a chat read from the bottom.",
        "captures.toggleDesktopIcons": "Leaves the desktop icons out of captures and recordings, or puts them back in; the desktop never changes.",
        "captures.restoreThumbnail": "Shows the last capture thumbnail you closed again.",
        "captures.delayed": "Counts down, then freezes the screen for you to drag an area, so a menu you opened is in it.",
        "captures.subject": "Captures an area with its background removed, on your Mac: a person, a product, a logo.",
        "captures.pickColour": "Freezes the screen under a pixel magnifier; a click copies the colour's hex, Shift-click its RGB.",
        "captures.screenRecording": "Opens the recording toolbar: a display, a window, an area or the camera alone, with a camera bubble and a mic; the key again stops it.",
        "captures.scrolling": "Captures a page taller than the screen; Pilot scrolls it for you, or you do.",
        "captures.talkMarkup": "Lets you talk while you draw on the live screen. Press the key again and Pilot pastes your words and the marked-up pictures where you type.",
        "captures.tool": "Opens the capture box: pick Area, Window, Full screen, Scroll, Record or Text on its bar or by its letter, then press Return.",
        // Drive
        "drive.copy": "Copy in the app in front.",
        "drive.cut": "Cut in the app in front.",
        "drive.nextTab": "Next tab in the app in front.",
        "drive.paste": "Paste in the app in front.",
        "drive.previousTab": "Previous tab in the app in front.",
        "drive.moveTabLeft": "Moves the tab in front one place left with the app's own Move Tab Left menu item; an app without one says so.",
        "drive.moveTabRight": "Moves the tab in front one place right with the app's own Move Tab Right menu item; an app without one says so.",
        "drive.zoomIn": "Zooms in the app in front with its own Zoom In menu item, as Command-plus does.",
        "drive.zoomOut": "Zooms out the app in front with its own Zoom Out menu item, as Command-minus does.",
        "drive.actualSize": "Puts the app in front back to actual size with its own menu item, as Command-0 does.",
        "drive.quitApp": "Quits the app in front.",
        "drive.redo": "Redo in the app in front.",
        "drive.selectAll": "Select all in the app in front.",
        "drive.undo": "Undo in the app in front.",
        "extensions.catalogue": "Lists the extensions in Pilot's catalogue, such as Pomodoro; Return installs or updates one.",
        "extensions.openFolder": "Opens the folder your extensions live in.",
        "scripts.openFolder": "Opens the folder your scripts live in; each shows in the menu.",
        // Media
        "media.mute": "Mutes or unmutes the sound.",
        "media.next": "Skips to the next track.",
        "media.playPause": "Plays or pauses what is playing.",
        "media.previous": "Goes back a track.",
        "media.volumeDown": "Turns the volume down.",
        "media.volumeUp": "Turns the volume up.",
        // System
        "bar.peekMenuBar": "Shows the macOS menu bar while the key is held.",
        "bar.otherApps": "Opens the Other apps panel under the top bar, with every other app's menu bar icon: type to find one, Return opens its menu. Press again to close it.",
        "system.bluetooth": "Turns Bluetooth on or off; asks first when Bluetooth keyboards and mice are the only input.",
        "system.bluetoothSettings": "Opens System on Bluetooth.",
        "system.brightnessDown": "Dims the screen the window in front is on.",
        "system.brightnessDownAll": "Dims every screen.",
        "system.brightnessUp": "Brightens the screen the window in front is on.",
        "system.brightnessUpAll": "Brightens every screen.",
        "system.clearAllNotifications": "Clears every notification.",
        "system.clearNotification": "Clears the latest notification.",
        "system.darkMode": "Switches macOS between dark and light.",
        "system.desktopIcons": "Hides Finder's icons on the desktop, or shows them again; Finder restarts once so it takes the change.",
        "system.displaySettings": "Opens System on Displays.",
        "system.rotateDisplay": "Turns a screen to 0, 90, 180 or 270 degrees; it stays unless you press Revert within 15 s.",
        "system.focusSettings": "Opens Focus in System Settings.",
        "system.idleLock": "Locks the Mac after it sits idle, or stops it locking.",
        "cursor.spotlight": "Dims the screen around the pointer while the key is held, with Spotlight on in Look.",
        "system.keepAwake": "Keeps the Mac awake for the time picked, or lets it sleep again; a click on its menu bar item picks the time.",
        "system.newEvent": "Opens the menu with event typed: add the words and a day or time, and Return adds it to your calendar.",
        "dictation.toggle": "Starts or stops dictation. Pilot types what you say where your cursor is.",
        "dictation.asSpoken": "Changes your last take back to the exact words you said.",
        "dictation.pasteLast": "Types your last take again, where your cursor is.",
        "dictation.hold": "Dictates while you hold the key, and stops when you let go.",
        "system.ejectAll": "Ejects every external drive, SD card and disk image; a disk that stays says what holds it.",
        "system.killProcess": "Picks a running process in the menu and stops it.",
        "system.lock": "Locks the screen.",
        "system.lockKeyboard": "Stops every key so you can wipe the keyboard; hold Esc 3 s, click Unlock, or wait 2 minutes to end it.",
        "system.logOut": "Logs out.",
        "system.menu": "Opens the menu on System: power, sound, Wi-Fi, display, Focus.",
        "system.activityMenu": "Opens the menu on Activity: what runs, busiest first, to quit or force quit.",
        "system.missionControl": "Opens Mission Control.",
        "system.pointerSpeedCycle": "Steps the pointer speed through Slow, Normal and Fast, as System › Mouse saves them.",
        "system.pointerSpeedSlow": "Moves the pointer at the Slow speed System › Mouse saves.",
        "system.pointerSpeedNormal": "Moves the pointer at the Normal speed System › Mouse saves.",
        "system.pointerSpeedFast": "Moves the pointer at the Fast speed System › Mouse saves.",
        "system.screenZoom": "Turns macOS screen zoom on or off. Needs Use keyboard shortcuts to zoom on in System Settings › Accessibility › Zoom; until it is, a press says so.",
        "system.screenZoomIn": "Zooms the whole screen in; a held key keeps zooming. Needs Use keyboard shortcuts to zoom on in System Settings › Accessibility › Zoom.",
        "system.screenZoomOut": "Zooms the whole screen out; a held key keeps zooming. Needs Use keyboard shortcuts to zoom on in System Settings › Accessibility › Zoom.",
        "system.nextWallpaper": "Puts the next wallpaper on; Look › Wallpaper picks the images, the order and the screens.",
        "system.nextWallpaperAll": "Puts the next wallpaper on every screen at once, each from its own folders.",
        "system.nightShift": "Turns Night Shift on or off.",
        "system.pill": "Drops the pill's views from the top bar, or with the top bar off from the top of the screen; arrows and Tab switch views, Return acts on the lit row.",
        "system.nextPillView": "Shows the pill's next view on the top bar without opening it.",
        "system.themeCarousel": "Browses the theme packs your style takes in the Carousel, each drawn as a desktop with your apps; Return applies one after its Allow.",
        "system.wallpaperCarousel": "Browses the current theme's wallpapers, or the folders that cycle, in the Carousel; Return sets one, F keeps it as a favourite.",
        "system.openNotification": "Opens the latest notification.",
        "system.notificationDrawer": "Opens the list of notifications Pilot has shown.",
        "system.previousWallpaper": "Goes back to the wallpaper before.",
        "system.previousWallpaperAll": "Goes back to the wallpaper before on every screen at once.",
        "system.restart": "Restarts the Mac.",
        "system.shutDown": "Shuts the Mac down.",
        "system.sleep": "Puts the Mac to sleep.",
        "system.soundSettings": "Opens System on Sound.",
        "system.translationLanguages": "Opens where macOS downloads languages for Translate.",
        "system.wifi": "Turns Wi-Fi on or off.",
        "system.wifiSettings": "Opens System on Wi-Fi.",
        // Windows
        "windows.balance": "Gives every tiled window on the workspace the same size.",
        "windows.centre": "Floats the window in front and centres it.",
        "windows.centreColumn": "Scrolls the strip to put the column in front in the middle.",
        "windows.leaveStack": "Takes the window in front out of its stack into a column of its own on a scrolling strip.",
        "windows.maximiseColumn": "Makes the column in front full width on a scrolling strip, or gives it its width back.",
        "windows.close": "Closes the window in front.",
        "windows.closeAll": "Closes every window of the app in front.",
        "windows.closeOthers": "Closes every window on the workspace but the one in front.",
        "windows.cycle": "Brings forward the app's next window.",
        "windows.cycleBack": "Brings forward the app's previous window, back the way Next window of the app went.",
        "windows.cycleColumnWidth": "Steps the column in front to its next width on a scrolling strip.",
        "windows.cycleColumnWidthBack": "Steps the column in front back to its previous width on a scrolling strip.",
        "windows.defocus": "Blurs and dims everything but the window in front.",
        "windows.firstThird": "Puts the window in front on the screen's first third.",
        "windows.firstThreeQuarters": "Puts the window in front on the screen's first three quarters.",
        "windows.firstTwoThirds": "Puts the window in front on the screen's first two thirds.",
        "windows.flipSplit": "Turns the split the window is in from side by side to stacked, or back.",
        "windows.focusDisplayLeft": "Moves focus to the screen on the left.",
        "windows.focusDisplayRight": "Moves focus to the screen on the right.",
        "windows.focusDown": "Moves focus to the window below.",
        "windows.focusLeft": "Moves focus to the window on the left.",
        "windows.focusNext": "Moves focus to the next window on the workspace.",
        "windows.focusPrevious": "Moves focus to the window before.",
        "windows.focusRight": "Moves focus to the window on the right.",
        "windows.focusUp": "Moves focus to the window above.",
        "windows.fullscreen": "Makes the window in front fill the screen, or not.",
        "windows.grow": "Makes the window in front bigger.",
        "windows.growHeight": "Makes the window in front taller.",
        "windows.growWidth": "Makes the window in front wider.",
        "windows.joinDown": "Groups the window in front with the one below.",
        "windows.joinLeft": "Groups the window in front with the one on the left.",
        "windows.joinRight": "Groups the window in front with the one on the right.",
        "windows.joinUp": "Groups the window in front with the one above.",
        "windows.lastQuarter": "Puts the window in front on the screen's last quarter.",
        "windows.lastThird": "Puts the window in front on the screen's last third.",
        "windows.lastTwoThirds": "Puts the window in front on the screen's last two thirds.",
        "windows.maximise": "Floats the window in front and fills the screen with it.",
        "windows.middleThird": "Puts the window in front on the screen's middle third.",
        "windows.minimise": "Minimises the window in front.",
        "windows.nudgeDown": "Moves a floating window down a step, or swaps a tiled one with the one below.",
        "windows.nudgeLeft": "Moves a floating window left a step, or swaps a tiled one with the one on the left.",
        "windows.nudgeRight": "Moves a floating window right a step, or swaps a tiled one with the one on the right.",
        "windows.nudgeUp": "Moves a floating window up a step, or swaps a tiled one with the one above.",
        "windows.popOut": "Floats the window in front out of the tiles, centred.",
        "windows.resetLayout": "Puts the workspace's tiles back in their plain layout.",
        "windows.sendToDisplayLeft": "Moves the window in front to the screen on the left.",
        "windows.sendToDisplayRight": "Moves the window in front to the screen on the right.",
        "windows.sendToNextWorkspace": "Moves the window in front to the next workspace; you stay where you are.",
        "windows.sendToPreviousWorkspace": "Moves the window in front to the workspace before; you stay where you are.",
        "windows.shrink": "Makes the window in front smaller.",
        "windows.shrinkHeight": "Makes the window in front shorter.",
        "windows.shrinkWidth": "Makes the window in front narrower.",
        "windows.snapLeft": "Floats the window in front onto the screen's left half.",
        "windows.snapRight": "Floats the window in front onto the screen's right half.",
        "windows.snapTop": "Floats the window in front onto the screen's top half.",
        "windows.snapBottom": "Floats the window in front onto the screen's bottom half.",
        "windows.swapDown": "Swaps the window in front with the one below.",
        "windows.swapLeft": "Swaps the window in front with the one on the left.",
        "windows.swapRight": "Swaps the window in front with the one on the right.",
        "windows.swapUp": "Swaps the window in front with the one above.",
        "windows.showDesktop": "Moves every window on the workspace out of the way, and puts them back as they were.",
        "windows.toggleScrolling": "Lays the workspace's windows out as columns on a strip that scrolls, or tiles them again.",
        "windows.toggleFloat": "Floats the window in front, or tiles it again.",
        "windows.toggleFloatWorkspace": "Floats every window on the workspace, or tiles them again.",
        "windows.vimFocusDown": "Moves focus down; a second action, so a second key can do it too.",
        "windows.vimFocusLeft": "Moves focus left; a second action, so a second key can do it too.",
        "windows.vimFocusRight": "Moves focus right; a second action, so a second key can do it too.",
        "windows.vimFocusUp": "Moves focus up; a second action, so a second key can do it too.",
        "windows.vimSwapDown": "Swaps with the window below; a second action, so a second key can do it too.",
        "windows.vimSwapLeft": "Swaps with the window on the left; a second action, so a second key can do it too.",
        "windows.vimSwapRight": "Swaps with the window on the right; a second action, so a second key can do it too.",
        "windows.vimSwapUp": "Swaps with the window above; a second action, so a second key can do it too.",
        // Workspaces
        "workspaces.cycleLayout": "Turns the workspace's tiles to the next layout.",
        "workspaces.former": "Goes back to the workspace you were on.",
        "workspaces.next": "Shows the next workspace.",
        "workspaces.overview": "Shows all your workspaces and the windows on this one. Type a name or use the arrow keys, then press Return to open a window. ⌘1 to ⌘9 shows another workspace, and the same keys again take you there.",
        "workspaces.openLayout": "Opens the apps the workspace's Opens here lists that are missing and puts each in its spot.",
        "workspaces.previous": "Shows the workspace before.",
        "workspaces.rescue": "Brings back windows stranded off screen or on a lost workspace.",
        "workspaces.toggleGaps": "Takes the gaps between tiles out, or puts them back.",
    ]
}
