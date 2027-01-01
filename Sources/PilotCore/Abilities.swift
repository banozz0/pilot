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
        typed("calculator", "Calculator", "Type a sum or a unit, such as 12*7 or 20 hours into seconds. Press Return to copy the answer.", "12*7"),
        typed("world", "Money, time zones and dates", "Type 40 eur in usd, time in tokyo or today + 30 days. Press Return to copy the answer.", "time in tokyo"),
        typed("ask", "Ask AI", "Type ask and a question, then press Return. The AI you picked on the AI page answers in the menu, on your own plan or key. You can type a follow-up, or press Cmd+Return to go on in the AI chat.", "ask "),
        typed("translate", "Translate", "Type tr and the words. Press Return to copy the translation.", "tr hola"),
        typed("define", "Define", "Type def and a word to see its meanings, its synonyms and the Spanish for it. Press Return to paste the one you picked.",
              "def serendipity"),
        typed("reminder", "Reminders", "Type a time and some words, such as 20m stretch or remind me in 3 days to call mum. Pilot reminds you then, up to a year ahead.",
              "20m stretch"),
        typed("event", "Calendar events", "Type event, some words and a day or time, such as event lunch with Ana tomorrow 1pm. Press Return to add it to your calendar without opening Calendar.",
              "event "),
        typed("files", "File search", "Type part of a file's name. Press Cmd+K on a file to open it, see it in Quick Look, show it in Finder, convert it or move it to the Bin."),
        // Sven, 2026-12-09: "we need more options for example add to dock", and Uninstall in one step.
        typed("appActions", "App actions", "Press Cmd+K on an app for Add to Dock, Hide, Move to workspace, Quit and Uninstall…, which asks you first. Type uninstall to see everything you can remove.",
              "uninstall"),
        typed("windows", "Windows", "Type a window's title to bring it forward, on any workspace."),
        typed("menuItems", "Menu items of the app you were in", "Type a menu item's name to click it without the mouse."),
        // P38: the drive catalogue's commands of the apps on this Mac.
        typed("appCommands", "App commands", "Type an app's name or what you want to do, such as music or new event. Press Return to run that app's own command.",
              "new event"),
        typed("emoji", "Emoji", "Type a word, such as fire or heart. Press Return to type the emoji where you were.", "fire"),
        typed("quicklinks", "Quicklinks", "Type a quicklink's keyword and some words to open a search. You make quicklinks on Launcher › More › Aliases and quicklinks."),
        // Its GIFs folder and GIPHY key sit under this row on Launcher › Abilities (page map, Sven 2026-10-17).
        typed("stickers", "Stickers and GIFs", "Open Actions › Stickers and GIFs to find emoji as pictures, your GIFs folder and GIPHY's GIFs. Press Return to paste one.",
              "stickers"),
        typed("snippets", "Snippets", "Type a snippet's keyword in any app, or here, to paste its text. You write snippets on the Snippets page, or with New snippet in the menu's Snippets. It saves what you typed there when no snippet matches."),
    ]

    private static func typed(_ id: String, _ name: String, _ what: String, _ typing: String = "") -> Ability {
        Ability(id: "typed.\(id)", name: name, what: what, typing: typing)
    }

    /// The zoom box (spec zoom-box), a held key and a drag that no action names: listed with the captures, its key the
    /// setting's ("Option+drag", none while off), with no Set key or Try (its page in Extras picks the key).
    public static func zoomBox(key: DragModifier) -> Ability {
        Ability(id: "mouse.zoomBox", name: "Zoom box",
                what: "Hold its key and drag a box. What is in the box fills the screen, live, which is good for a presentation. Press Space to freeze it and draw on it, or Escape to zoom out. You pick its key on \(ZoomBoxKey.place).",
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
                let hits = group.abilities.filter { a in test([a.name, BinWord.searched(a.what), group.title, a.key ?? "", keywords[a.id] ?? ""]) }
                return hits.isEmpty ? nil : Group(module: group.module, abilities: hits)
            }
        }
        return filter.search(found)
    }

    /// Abilities ship minimal (Sven 2026-10-10): these drive one app or one setup, so a new Mac lists none of them until
    /// the app is here and they are added from Launcher › Abilities › More abilities. One that holds a key is always listed,
    /// so a bind never hides. The app links a preset makes (`apps.open:`, `apps.url:`) need no entry: one that holds a key is listed (Classic's Ghostex, Codex…).
    /// Each needs its InstallCheck met.
    public static let optional: [String: InstallCheck] = [
        "apps.bitwardenFill": .bundle(Bitwarden.bundle), "apps.bitwardenForget": .bundle(Bitwarden.bundle),
        "apps.bitwardenLock": .bundle(Bitwarden.bundle), "apps.bitwardenGenerator": .bundle(Bitwarden.bundle),
        "apps.bitwardenSearch": .bundle(Bitwarden.bundle), "apps.generatePassword": .bundle(Bitwarden.bundle),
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
            return (row, [row.name, BinWord.searched(row.what), title(a.module), a.keywords ?? ""])
        }
        return FuzzyRanker.Filter(search).filter(rows, \.fields).map(\.row)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The actions More abilities offers: optional, not listed, whose app is here, and those of the small tools in `hidden`.
    /// The bind editor's search finds them too.
    public static func addableActions(actions: [BindsPage.ActionInfo], listed: (String) -> Bool,
                                      has: (InstallCheck) -> Bool, hidden: Set<SmallTool> = []) -> [BindsPage.ActionInfo] {
        actions.filter { a in
            if SmallTool.hiding(a.id, hidden: hidden) != nil { return !listed(a.id) }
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
        ("rings.open:", "Opens this ring of actions at the pointer while you hold the key. Move toward an action and let go to run it."),
        ("dock.set:", "@: Pilot's dock shows the apps of that dock. The apps that are running stay there too, and none is quit or hidden."),
        ("workspaces.move:", "Sends the window in front to workspace %."),
        ("workspaces.moveFollow:", "Sends the window in front to workspace % and goes there with it."),
        ("apps.open:", "Opens @, or brings it forward."),
        ("apps.web:", "Opens the web app @."),
        ("apps.url:", "Opens @ in your browser."),
        ("apps.private:", "Opens @ in a private window."),
        ("links.open:", "Opens the quicklink @."),
        ("scripts.run:", "Runs your script @."),
        ("ext.", "Runs the extension command @."),
        ("ai.rewrite.", "@: the AI rewrites the text you selected, right where it is and without a chat bubble. You can undo it from the tip that follows."),
        ("drive.shell:", "Runs the shell command @."),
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
        "engine.sheet": "Lists every bind in the menu, under Learn › Keybindings. Press Return to run one.",
        "engine.openWindow": "Opens this window.",
        "engine.hyper": "Turns the Hyper key off or on again, for when you play a game or someone else uses your keyboard.",
        "engine.topBar": "Shows or hides Pilot's top bar.",
        "engine.reportBug": "Opens a new GitHub issue, with the details that help to fix a problem already filled in.",
        "engine.suggestIdea": "Opens a new GitHub issue for your idea.",
        "engine.restartTiler": "Starts Pilot's tiler again when it no longer answers, just like Restart on Home.",
        "engine.grantAccessibility": "Asks for \(AccessPage.current.name) and opens its page in System Settings, with \(AccessPage.current.takesDrag ? "Pilot's icon beside it to drag into the list" : "the steps beside it").",
        "system.openFullDiskAccess": "Opens Full Disk Access in System Settings, where you turn Pilot on.",
        "engine.tilingOn": "Turns tiling on, just like the switch on Windows › Tiling. Tiling is off until you turn it on.",
        "engine.tilingOff": "Stops tiling and brings the windows of every workspace onto the screen, just like the Tiling switch in Pilot's menu.",
        "engine.support": "Opens Pilot's GitHub Sponsors page.",
        // Apps
        "ai.ask": "Opens the AI chat under the top bar. The AI you picked on the AI page answers, and you can keep asking.",
        "ai.chat": "Opens or closes the AI chat under the top bar. Your conversation is as you left it.",
        "terminal.drop": "Opens or closes a terminal under the top bar. Press Escape twice to close it. What you run keeps going while it is hidden. If nothing is running, the hidden shell ends after 15 minutes.",
        "ai.fix": "Fixes the spelling and grammar of the text you selected, right where it is, with the AI you picked on the AI page.",
        "ai.selection": "Opens a chat bubble beside the text you selected. Ask about it, or pick a rewrite and press Cmd+Return to replace your text.",
        "ai.selectionTools": "Shows Ask AI, Rewrite, Read aloud, Copy and Translate at the pointer for the text you selected, and Summarise if you have that extension. Hyper+drag over text shows them too.",
        "speech.readAloud": "Reads the text you selected aloud in the best voice for its language. Press the key again to stop.",
        "apps.activityMonitor": "Opens Activity Monitor.",
        "apps.agent": "Opens a coding agent, Claude Code or Codex, in a new terminal window. You pick which one on Open with › Apps for keys.",
        "apps.ai": "Opens your AI app or site. You pick it on Open with › Apps for keys.",
        "apps.appsMenu": "Opens the menu on Apps.",
        "apps.selectionActions": "Shows what you can do with what you selected. For text that is Translate, Ask AI and Send to an app. For files in Finder or in the file buffer it is the file actions.",
        "apps.nextApp": "Brings forward the app you were in before, like one tap of Command-Tab. Press it again to go back.",
        "apps.previousApp": "Brings forward the app you used longest ago, like one tap of Command-Shift-Tab. Press it again to walk back through them all.",
        "apps.reports": "Shows the Update and Clean runs that Pilot kept, with what ran, how it ended and its output.",
        "apps.update": "Opens Update in the Hyper+Space menu. It lists what can be updated, and nothing runs until you confirm.",
        "apps.themeCatalogue": "Opens Themes › Catalogue, which shows every theme in Pilot's catalogue on its own desktop. You can get, update, apply or remove each one.",
        "apps.install": "Opens Install, where you search Homebrew, the App Store, GitHub and the package tools. Nothing is installed until you confirm.",
        "apps.clean": "Opens Clean in the Hyper+Space menu. It lists what Mole would clear, and nothing is cleared until you confirm.",
        "apps.bitwardenFill": "Fills in your login from Bitwarden for the site in front.",
        "apps.bitwardenForget": "Forgets that you unlocked Bitwarden, so the next fill asks for your password again.",
        "apps.bitwardenGenerator": "Opens Bitwarden's password generator.",
        "apps.bitwardenLock": "Locks every Bitwarden vault.",
        "apps.bitwardenSearch": "Searches your Bitwarden vault.",
        "apps.browser": "Opens your browser.",
        "apps.calendar": "Opens Calendar.",
        "dock.nextSet": "Shows the next of your docks in Pilot's dock, and All after the last one. The apps that are running stay there too.",
        "apps.clipboard": "Opens your clipboard history, where you can search, pin and paste what you copied.",
        "apps.clipboardOptionV": "Opens your clipboard history with Option+V, as ClipBook did.",
        "apps.editor": "Opens your main editor. You pick it on Open with › Editor.",
        "apps.emoji": "Opens the emoji grid. Press Return to type an emoji where you were, or ⌘Return to copy it.",
        "apps.files": "Opens a Finder window.",
        "apps.finderCut": "Cuts the files you selected in Finder, just like ⌘X there. Then press ⌘V in another folder to move them.",
        "apps.generatePassword": "Makes a strong password with Bitwarden.",
        "apps.launcher": "Opens the Hyper+Space menu, where you find apps, windows, files, actions and answers.",
        "apps.mail": "Opens your mail app or site.",
        "apps.messages": "Opens your chat app or site.",
        "apps.music": "Opens your music app or site.",
        "apps.notes": "Opens Apple Notes.",
        "apps.passwords": "Opens Passwords.",
        "apps.pastePlain": "Pastes what you copied as plain text, without formatting such as fonts and colours.",
        "apps.terminal": "Opens a terminal.",
        "apps.webApp": "Turns a website into its own Mac app, on Extras › Web apps.",
        "canvas.new": "Opens a new canvas, an endless page to draw on that is saved as you go. It starts in the style you keep for new ones.",
        "canvas.list": "Lists your canvases in the launcher, with the pinned ones first and then the last edited. Press Return to open one, or Cmd+K to rename it, pin it or move it to the Bin.",
        "notes.toggle": "Opens the quick notes panel, and goes back to your last note if you just left it. Notes are Markdown files in your notes folder.",
        "notes.pin": "Pins the quick notes panel or unpins it. While it is pinned, it floats over other windows and stays open when you click outside it.",
        "notes.tile": "Places the quick notes panel among your tiled windows, or lets it float again. While it is tiled, it belongs to its workspace and moves with the workspace binds.",
        // Captures
        "captures.activeWindow": "Captures a window you click, without its shadow.",
        "captures.area": "Freezes the screen and captures an area you drag.",
        "captures.fullscreen": "Captures the whole screen the pointer is on.",
        "captures.menu": "Opens the menu on Capture.",
        "captures.ocr": "Reads the text in an area you drag and copies it.",
        "captures.makeQR": "Makes a QR code of the text you copied or type. You can copy it as a picture or save it with your captures.",
        "captures.readQR": "Reads a QR code in an area you drag on the screen. You can copy its text or open its link.",
        "captures.readQRScreen": "Reads a QR code in an area you drag on the screen. You can copy its text or open its link.",
        "captures.pauseRecording": "Pauses the screen recording, or resumes it.",
        "captures.restartRecording": "Throws away the recording so far and counts down to record the same thing again.",
        "captures.deleteRecording": "Stops the recording and deletes it. Nothing is saved.",
        "captures.editLast": "Opens your last capture in the editor, or in the video editor if it is a recording. That is the newest thumbnail on screen, or else the newest file in your captures folder.",
        "captures.editVideo": "Opens a recording you pick in the video editor. You can trim it, crop it, change its speed, add zooms that follow your clicks and a backdrop, and export it as MP4 or GIF.",
        "captures.pinLast": "Pins your last capture over every window. Scroll to zoom it, and press Esc to close it.",
        "captures.repeatArea": "Captures the same area as last time, on the same screen.",
        "captures.scrollingUp": "Makes a scrolling capture that goes up, for a chat that you read from the bottom.",
        "captures.toggleDesktopIcons": "Leaves the desktop icons out of your captures and recordings, or puts them back in. Your desktop itself never changes.",
        "captures.restoreThumbnail": "Shows the last capture thumbnail you closed again.",
        "captures.delayed": "Counts down and then freezes the screen for you to drag an area. That way you can capture a menu that you opened.",
        "captures.subject": "Captures a person, a product or a logo and removes the background. This happens on your Mac.",
        "captures.pickColour": "Freezes the screen and magnifies the pixels under the pointer. Click to copy a colour as hex, or Shift-click to copy it as RGB.",
        "captures.screenRecording": "Opens the recording toolbar. You can record a display, a window, an area or only the camera, and add a camera bubble and a microphone. Press the key again to stop.",
        "captures.scrolling": "Captures a page that is taller than the screen. Pilot can scroll it for you, or you scroll it yourself.",
        "captures.talkMarkup": "Lets you talk while you draw on the live screen. Press the key again and Pilot pastes your words and the marked-up pictures where you type.",
        "captures.tool": "Opens the capture box. Pick Area, Window, Full screen, Scroll, Record or Text on its bar or by its letter, then press Return.",
        // Drive
        "drive.copy": "Copies in the app in front.",
        "drive.cut": "Cuts in the app in front.",
        "drive.nextTab": "Goes to the next tab in the app in front.",
        "drive.paste": "Pastes in the app in front.",
        "drive.previousTab": "Goes to the previous tab in the app in front.",
        "drive.moveTabLeft": "Moves the current tab one place to the left. This works in apps that have Move Tab Left in their menus, and Pilot tells you when an app doesn't.",
        "drive.moveTabRight": "Moves the current tab one place to the right. This works in apps that have Move Tab Right in their menus, and Pilot tells you when an app doesn't.",
        "drive.zoomIn": "Zooms in on the app in front with its own Zoom In menu item, just like Command-plus.",
        "drive.zoomOut": "Zooms out of the app in front with its own Zoom Out menu item, just like Command-minus.",
        "drive.actualSize": "Puts the app in front back to its actual size with its own menu item, just like Command-0.",
        "drive.quitApp": "Quits the app in front.",
        "drive.redo": "Redoes what you undid in the app in front.",
        "drive.selectAll": "Selects everything in the app in front.",
        "drive.undo": "Undoes your last change in the app in front.",
        "extensions.catalogue": "Lists the extensions in Pilot's catalogue, such as Pomodoro. Press Return to install or update one.",
        "extensions.openFolder": "Opens the folder with your extensions.",
        "scripts.openFolder": "Opens the folder with your scripts. Each script shows in the menu.",
        // Media
        "media.mute": "Mutes or unmutes the sound.",
        "media.next": "Skips to the next track.",
        "media.playPause": "Plays or pauses what is playing.",
        "media.previous": "Goes back a track.",
        "media.volumeDown": "Turns the volume down.",
        "media.volumeUp": "Turns the volume up.",
        // System
        "bar.peekMenuBar": "Shows the macOS menu bar while you hold the key.",
        "bar.otherApps": "Opens the Other apps panel under the top bar, with the menu bar icon of every other app. Type to find one and press Return to open its menu. Press the key again to close the panel.",
        "system.bluetooth": "Turns Bluetooth on or off. Pilot asks first if you only have a Bluetooth keyboard and mouse.",
        "system.bluetoothSettings": "Opens System on Bluetooth.",
        "system.brightnessDown": "Dims the screen the window in front is on.",
        "system.brightnessDownAll": "Dims every screen.",
        "system.brightnessUp": "Brightens the screen the window in front is on.",
        "system.brightnessUpAll": "Brightens every screen.",
        "system.clearAllNotifications": "Clears every notification.",
        "system.clearNotification": "Clears the latest notification.",
        "system.darkMode": "Switches macOS between dark and light.",
        "system.desktopIcons": "Hides the icons on your desktop, or shows them again. Finder restarts once to do this.",
        "system.displaySettings": "Opens System on Displays.",
        "system.rotateDisplay": "Turns a screen to 0, 90, 180 or 270 degrees. It stays that way unless you press Revert within 15 seconds.",
        "system.focusSettings": "Opens Focus in System Settings.",
        "system.idleLock": "Makes your Mac lock itself when you haven't used it for a while, or stops that.",
        "cursor.spotlight": "Dims the screen around the pointer while you hold the key. Turn on Spotlight in Desktop › Cursor first.",
        "system.keepAwake": "Keeps your Mac awake for the time you picked, or lets it sleep again. Click its menu bar item to pick the time.",
        "system.newEvent": "Opens the menu with the word event already typed. Add some words and a day or time, then press Return to add it to your calendar.",
        "dictation.toggle": "Starts or stops dictation. Pilot types what you say where your cursor is.",
        "dictation.asSpoken": "Changes your last take back to the exact words you said.",
        "dictation.pasteLast": "Types your last take again, where your cursor is.",
        "dictation.hold": "Dictates while you hold the key, and stops when you let go.",
        "system.ejectAll": "Ejects every external drive, SD card and disk image. If a disk can't be ejected, Pilot tells you what is using it.",
        "system.killProcess": "Picks a running process in the menu and stops it.",
        "system.lock": "Locks the screen.",
        "system.lockKeyboard": "Turns every key off so you can wipe the keyboard. Hold Esc for 3 seconds, click Unlock or wait 2 minutes to end it.",
        "system.logOut": "Logs out.",
        "system.menu": "Opens the menu on System, with power, sound, Wi-Fi, display and Focus.",
        "system.activityMenu": "Opens the menu on Activity. It lists what is running with the busiest first, and you can quit or force quit each one.",
        "system.missionControl": "Opens Mission Control.",
        "system.pointerSpeedCycle": "Switches the pointer speed between Slow, Normal and Fast. You set how fast each one is with Mouse speed on System.",
        "system.pointerSpeedSlow": "Sets the pointer to the Slow speed. To change how fast that is, use Mouse speed on System while Slow is picked.",
        "system.pointerSpeedNormal": "Sets the pointer to the Normal speed. To change how fast that is, use Mouse speed on System while Normal is picked.",
        "system.pointerSpeedFast": "Sets the pointer to the Fast speed. To change how fast that is, use Mouse speed on System while Fast is picked.",
        "system.screenZoom": "Turns macOS screen zoom on or off. First turn on Use keyboard shortcuts to zoom in System Settings › Accessibility › Zoom. Pilot reminds you if it is off.",
        "system.screenZoomIn": "Zooms in on the whole screen, and keeps going while you hold the key. First turn on Use keyboard shortcuts to zoom in System Settings › Accessibility › Zoom.",
        "system.screenZoomOut": "Zooms out of the whole screen, and keeps going while you hold the key. First turn on Use keyboard shortcuts to zoom in System Settings › Accessibility › Zoom.",
        "system.nextWallpaper": "Shows the next wallpaper. You pick where they come from and their order on Desktop › Wallpapers.",
        "system.nextWallpaperAll": "Shows the next wallpaper on every screen at once. Each screen uses its own folders.",
        "system.nightShift": "Turns Night Shift on or off.",
        "system.pill": "Opens the pill's views under the top bar, or at the top of the screen if the top bar is off. Press the arrows or Tab to switch views, and Return to use the highlighted row.",
        "system.nextPillView": "Shows the pill's next view on the top bar without opening it.",
        "system.themeCarousel": "Shows the themes that fit your style in the Carousel, each as a desktop with your apps. Press Return to apply one after you allow it.",
        "system.wallpaperCarousel": "Shows the wallpapers of the current theme, or of the folders you cycle through, in the Carousel. Press Return to use one, or F to make it a favourite.",
        "system.openNotification": "Opens the latest notification.",
        "system.notificationDrawer": "Opens the list of notifications that Pilot has shown.",
        "system.previousWallpaper": "Goes back to the previous wallpaper.",
        "system.previousWallpaperAll": "Goes back to the previous wallpaper on every screen at once.",
        "system.restart": "Restarts the Mac.",
        "system.shutDown": "Shuts the Mac down.",
        "system.sleep": "Puts the Mac to sleep.",
        "system.soundSettings": "Opens System on Sound.",
        "system.translationLanguages": "Opens the place where macOS downloads languages for Translate.",
        "system.wifi": "Turns Wi-Fi on or off.",
        "system.wifiSettings": "Opens System on Wi-Fi.",
        // Windows
        "windows.balance": "Gives every tiled window on the workspace the same size.",
        "windows.centre": "Floats the window in front and centres it.",
        "windows.centreColumn": "Scrolls the strip until the current column is in the middle.",
        "windows.leaveStack": "Takes the window in front out of its stack and gives it its own column on a scrolling strip.",
        "windows.maximiseColumn": "Makes the current column on a scrolling strip as wide as the screen, or gives it its old width back.",
        "windows.close": "Closes the window in front.",
        "windows.closeAll": "Closes every window of the app in front.",
        "windows.closeOthers": "Closes every window on the workspace except the one in front.",
        "windows.cycle": "Brings forward the app's next window.",
        "windows.cycleBack": "Brings forward the app's previous window. It goes the other way round from Next window of the app.",
        "windows.cycleColumnWidth": "Gives the current column on a scrolling strip its next width.",
        "windows.cycleColumnWidthBack": "Gives the current column on a scrolling strip its previous width again.",
        "windows.defocus": "Blurs and dims everything except the window in front.",
        "windows.firstThird": "Puts the window in front on the screen's first third.",
        "windows.firstThreeQuarters": "Puts the window in front on the screen's first three quarters.",
        "windows.firstTwoThirds": "Puts the window in front on the screen's first two thirds.",
        "windows.flipSplit": "Puts the windows that share a split on top of each other instead of side by side, or the other way round.",
        "windows.focusDisplayLeft": "Moves focus to the screen on the left.",
        "windows.focusDisplayRight": "Moves focus to the screen on the right.",
        "windows.focusDown": "Moves focus to the window below.",
        "windows.focusLeft": "Moves focus to the window on the left.",
        "windows.focusNext": "Moves focus to the next window on the workspace.",
        "windows.focusPrevious": "Moves focus to the previous window.",
        "windows.focusRight": "Moves focus to the window on the right.",
        "windows.focusUp": "Moves focus to the window above.",
        "windows.fullscreen": "Makes the window in front fill the screen, or gives it its old size back.",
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
        "windows.nudgeDown": "Moves a floating window down a little. A tiled window swaps places with the one below.",
        "windows.nudgeLeft": "Moves a floating window left a little. A tiled window swaps places with the one on the left.",
        "windows.nudgeRight": "Moves a floating window right a little. A tiled window swaps places with the one on the right.",
        "windows.nudgeUp": "Moves a floating window up a little. A tiled window swaps places with the one above.",
        "windows.popOut": "Lifts the window in front out of the tiles, so it floats in the middle of the screen.",
        "windows.resetLayout": "Puts the tiles of the workspace back in their normal layout.",
        "windows.sendToDisplayLeft": "Moves the window in front to the screen on the left.",
        "windows.sendToDisplayRight": "Moves the window in front to the screen on the right.",
        "windows.sendToNextWorkspace": "Moves the window in front to the next workspace. You stay where you are.",
        "windows.sendToPreviousWorkspace": "Moves the window in front to the previous workspace. You stay where you are.",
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
        "windows.showDesktop": "Puts every window on the workspace away. If you then open an app, only that app comes back. Press the key again to put it away too. Press it on the empty desktop to bring every window back.",
        "windows.toggleScrolling": "Lays out the windows of the workspace as columns on a strip that scrolls, or tiles them again.",
        "windows.toggleFloat": "Floats the window in front, or tiles it again.",
        "windows.toggleFloatWorkspace": "Floats every window on the workspace, or tiles them again.",
        "windows.vimFocusDown": "Moves focus down. This is a second copy of the action, so that a second key can do it too.",
        "windows.vimFocusLeft": "Moves focus left. This is a second copy of the action, so that a second key can do it too.",
        "windows.vimFocusRight": "Moves focus right. This is a second copy of the action, so that a second key can do it too.",
        "windows.vimFocusUp": "Moves focus up. This is a second copy of the action, so that a second key can do it too.",
        "windows.vimSwapDown": "Swaps with the window below. This is a second copy of the action, so that a second key can do it too.",
        "windows.vimSwapLeft": "Swaps with the window on the left. This is a second copy of the action, so that a second key can do it too.",
        "windows.vimSwapRight": "Swaps with the window on the right. This is a second copy of the action, so that a second key can do it too.",
        "windows.vimSwapUp": "Swaps with the window above. This is a second copy of the action, so that a second key can do it too.",
        // Workspaces
        "workspaces.cycleLayout": "Switches the tiles of the workspace to the next layout.",
        "workspaces.former": "Goes back to the workspace you were on before.",
        "workspaces.next": "Shows the next workspace.",
        "workspaces.overview": "Shows all your workspaces and the windows on this one. Type a name or use the arrow keys, then press Return to open a window. ⌘1 to ⌘9 shows another workspace, and the same keys again take you there.",
        "workspaces.openLayout": "Opens the apps in the workspace's Opens here list that aren't open yet, and puts each one in its place.",
        "workspaces.previous": "Shows the previous workspace.",
        "workspaces.rescue": "Brings back windows that got lost off screen or on a workspace that is gone.",
        "workspaces.toggleGaps": "Removes the gaps between tiles, or puts them back.",
    ]
}
