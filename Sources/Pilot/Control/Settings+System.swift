import Foundation
import PilotCore

/// Pilot's on/off switch as the settings reach it; PilotSwitch is the app's, a test passes a fake, since the real one
/// arms and disarms the binds.
@MainActor
protocol PilotSwitching: AnyObject {
    var isOn: Bool { get }
    func set(_ on: Bool)
}

extension PilotSwitch: PilotSwitching {}

extension SettingsSchema {
    /// Other apps' notifications in Pilot: General's two switches, off by default, where they show and how long a pop-up stays.
    func registerNotifications(_ notifications: NotificationSettings) {
        register([
            .bool("notifications.enabled", "Show other apps' notifications as Pilot cards, where Show in says", page: "general", standard: false,
                  read: { notifications.enabled }, write: { notifications.enabled = $0 }),
            .bool("notifications.hideMacBanners", "Hide macOS's own banner while Pilot's card shows", page: "general", standard: false,
                  read: { notifications.hideMacBanners }, write: { notifications.hideMacBanners = $0 }),
            .choice(NotificationSettings.showInKey, "Notifications show floating (a bell you can drag, cards beside it), in the top bar (a bell item, cards under it) or in the dock (a bell at its end, cards over it); the dock while Pilot's is off shows in the top bar, and the top bar while off falls back to floating",
                    page: "general", NotificationSettings.ShowIn.allCases, standard: .floating,
                    read: { notifications.showIn }, write: { notifications.showIn = $0 }),
            .choice(NotificationSettings.layerKey, "Floating notifications' bell and list rest above apps or below them on the desktop; a new card shows above apps either way",
                    page: "general", NotificationSettings.Layer.allCases, standard: .above,
                    read: { notifications.layer }, write: { notifications.layer = $0 }),
            .int(NotificationSettings.popupSecondsKey, "Seconds a notification's pop-up shows before it hides itself; it stays in the bell's list",
                 page: "general", range: NotificationSettings.popupRange, standard: NotificationSettings.popupDefault,
                 read: { notifications.popupSeconds }, write: { notifications.popupSeconds = $0 }),
        ])
    }

    /// Keep awake's times, the bar menu's chips and Setup's For (GitHub issue 4): words as `pilot system awake --for` takes
    /// them, comma-separated, sorted on the way in.
    func registerKeepAwake(_ awake: KeepAwake) {
        typealias Length = KeepAwake.Length
        register([
            .text(KeepAwake.timesKey, "Keep awake's times in the bar menu and System: until-off and up to \(Length.most) lengths from 1m to 24h, comma-separated",
                  page: "keepAwake", standard: Length.standard.map(\.word).joined(separator: ","),
                  read: { awake.times.map(\.word).joined(separator: ",") },
                  write: { text throws(ControlError) in try awake.setTimes(Length.times(Self.words(text))) }),
        ])
    }

    /// The rest of Pilot's own settings: Wallpapers' cycle, the overlay's mode, the notes folder,
    /// This Mac's public IP, Update's self-updating casks and Pilot's switch. The switch's keys wait on the Allow gate, as
    /// the switch is Sven's alone; the live system values (brightness, volume, dark mode …) are actions, not settings.
    func registerSystem(settings: PilotSettings, wallpaper: WallpaperSettings, pilotSwitch: any PilotSwitching,
                        dictation: PilotDictation, notesIn: @escaping @MainActor (URL) -> Int, changeNotes: @escaping @MainActor (URL) throws -> Void) {
        register([
            .choice("wallpaper.order", "Wallpapers go by name, or shuffled (the page's Shuffle switch)", page: "wallpapers", WallpaperCycle.Order.allCases, standard: .name,
                    read: { wallpaper.order }, write: { wallpaper.order = $0 }),
            .choice("wallpaper.scope", "Which screens the Next wallpaper key and Previous change, the one in front or every screen", page: "wallpapers",
                    WallpaperCycle.Scope.allCases, standard: .focusedScreen, read: { wallpaper.scope }, write: { wallpaper.scope = $0 }),
            // Q113 merged wallpaper.folders and wallpaper.workspaces. A screen's own folders are `pilot add wallpaper-sources
            // --screen`, a workspace's `--workspace`.
            .choice("wallpaper.ownFolders", "Wallpaper own folders for: nothing (every screen the shared folders), each screen, or each workspace", page: "wallpapers",
                    WallpaperCycle.OwnFolders.allCases, standard: .nothing, read: { wallpaper.ownFolders }, write: { wallpaper.ownFolders = $0 }),
            // No page row since Q113: on, as it ships.
            .bool("wallpaper.fitShape", "Only images that fit the screen, on unless set here: off, every screen steps through every image", page: "wallpapers",
                  standard: true, read: { wallpaper.fitShape }, write: { wallpaper.fitShape = $0 }),
            // Wallpapers' two picks (Sven 2026-11-14; tiles since 2026-12-29): stored here, and Next steps through My folder
            // (ThemeCoordinator.adoptMyFolders; no screen changes). The page's pick also applies the theme in use again, or
            // steps each screen when there is none, while a set never changes a screen.
            .bool("wallpaper.themeFolderOn", "Wallpapers come from your own folder, on, or from the theme, off: on, a theme apply sets wallpaper.themeFolder's images (wide and tall by each screen's shape) in place of the theme's own; with no theme in use, on replaces the shared folders at once",
                  page: "wallpapers", standard: false, read: { wallpaper.themeFolderOn }, write: { wallpaper.themeFolderOn = $0; ThemeCoordinator.adoptMyFolders() }),
            .text("wallpaper.themeFolder", "Your own wallpaper folder, used while wallpaper.themeFolderOn is on; several folders or images joined with a colon, empty for none; while on and no theme in use, it replaces the shared folders at once",
                  page: "wallpapers", standard: "", read: { Self.joined(wallpaper.themeFolders) },
                  write: { text throws(ControlError) in wallpaper.themeFolders = try Self.pictureFolders(text)
                      ThemeCoordinator.adoptMyFolders() }),
            // The page's picker: a minute count it does not list would show as no pick.
            .choice("wallpaper.interval", "Change on their own, every minutes (0 never)", page: "wallpapers",
                    WallpaperCycle.intervals.map(String.init), standard: "0",
                    read: { String(wallpaper.interval) }, write: { wallpaper.interval = Int($0) ?? wallpaper.interval }),
            .choice("overlayMode", "The overlay shows", page: "binds", OverlayPage.Mode.allCases, standard: .every,
                    read: { settings.overlayMode }, write: { settings.overlayMode = $0 }),
            .text("notes.folder", "Notes folder", page: "notes", standard: NotesFolder.pilotDefault.path,
                  read: { NotesFolder.folder(settings.notesFolder).path }, write: { path throws(ControlError) in
                      let new = URL(filePath: try Self.folder(path), directoryHint: .isDirectory)
                      let old = NotesFolder.folder(settings.notesFolder)
                      guard !NotesFolder.same(new, old) else { return }
                      // Moving Sven's notes is the page's question, never the command's.
                      let count = notesIn(old)
                      guard count == 0 else {
                          throw ControlError(.badValue, "\(count) notes are in \(old.path): pick the new folder on the Notes page, which moves them")
                      }
                      do { try changeNotes(new) } catch { throw ControlError(.badValue, "notes folder not changed: \(error.localizedDescription)") }
                  }),
            .int(PilotSettings.notesReopenKey, "The notes key reopens the note left for this many minutes (0 always Scratch)", page: "notes",
                 range: NotesReopen.range, standard: NotesReopen.standard,
                 read: { settings.notesReopenMinutes }, write: { settings.notesReopenMinutes = $0 }),
            .bool(PilotSettings.notesPinnedKey, "Quick notes pinned: stays on screen over other windows until unpinned", page: "notes",
                  standard: false, read: { settings.notesPinned }, write: {
                      settings.notesPinned = $0
                      NotesPanel.shared.pinnedChanged()
                  }),
            .bool(PilotSettings.notesTiledKey, "Quick notes tiled: the right quarter of the screen, beside the tiled windows; off floats them", page: "notes",
                  standard: false, read: { settings.notesTiled }, write: {
                      settings.notesTiled = $0
                      NotesPanel.shared.tiledChanged()
                  }),
            .bool(PilotSettings.notesWindowKey, "Quick notes a tile: a window the tiler lays out on its workspace, moved with the workspace binds; on turns pinned and tiled off", page: "notes",
                  standard: false, read: { settings.notesWindow }, write: {
                      settings.notesWindow = $0
                      NotesPanel.shared.windowChanged()
                  }),
            .choice(PilotSettings.notesLookKey, "Quick notes' look: the theme's (its glass while Glass is on), or a solid fill", page: "notes",
                    NotesLook.allCases, standard: .theme, read: { settings.notesLook }, write: {
                        settings.notesLook = $0
                        NotesPanel.shared.lookChanged()
                    }),
            .colour(PilotSettings.notesSolidColourKey, "Quick notes' solid fill, while notes.look is solid", page: "notes",
                    read: { settings.notesSolidColour }, write: { settings.notesSolidColour = $0 }),
            // Voice › Dictation's speech model; automatic is the first one on disk. One not on disk waits for its
            // download on the page.
            .choice(SpeechModels.key, "Speech model", page: "voice", ["automatic"] + SpeechChoice.offered.map(\.rawValue), standard: "automatic",
                    read: { dictation.models.pick?.rawValue ?? "automatic" },
                    write: { dictation.models.pick = SpeechChoice(rawValue: $0) }),
            // Pilot's own dictation: what the pill shows while Sven speaks, and whether a typed take stays on the clipboard.
            .choice(PilotDictation.whileSpeakingKey, "While you speak, dictation shows", page: "voice", PilotDictation.WhileSpeaking.allCases,
                    standard: .waveform, read: { dictation.whileSpeaking }, write: { dictation.whileSpeaking = $0 }),
            .choice(PilotDictation.showInKey, "Dictation shows in its popup, the top bar or both", page: "voice",
                    PilotDictation.ShowIn.allCases, standard: .pill, read: { dictation.showIn }, write: { dictation.showIn = $0 }),
            .choice(PilotDictation.popupKey, "Dictation's popup: the pill, your words beside the text cursor where the app says where it is, or a small wave with no words", page: "voice",
                    PilotDictation.Popup.allCases, standard: .pill, read: { dictation.popup }, write: { dictation.popup = $0 }),
            .choice(PilotDictation.barSideKey, "In the top bar, dictation sits left (after Pilot's mark), centre or right", page: "voice",
                    TopBarSide.allCases, standard: .left, read: { dictation.barSide }, write: { dictation.barSide = $0 }),
            .colour(PilotDictation.waveColourKey, "Dictation's waveform colour", page: "voice", plain: { dictation.waveColour },
                    write: { dictation.waveColour = $0 }),
            .bool(PilotDictation.copyKey, "Dictation also leaves its words on the clipboard", page: "voice", standard: false,
                  read: { dictation.copiesText }, write: { dictation.copiesText = $0 }),
            .bool(PilotDictation.pauseMediaKey, "Dictation pauses what is playing and plays it again after", page: "voice", standard: false,
                  read: { dictation.pausesMedia }, write: { dictation.pausesMedia = $0 }),
            .choice(PilotDictation.otherSoundKey, "While you dictate, the Mac's other sound is left alone, lowered or muted, and comes back after",
                    page: "voice", PilotDictation.OtherSound.allCases, standard: .leave,
                    read: { dictation.otherSound }, write: { dictation.otherSound = $0 }),
            .bool(PilotDictation.cleanUpKey, "Dictation cleans up what you say: ums, repeats and corrections out, symbols, links and new lines written", page: "voice",
                  standard: true, read: { dictation.cleansUp }, write: { dictation.cleansUp = $0 }),
            .bool(PilotDictation.fixByVoiceKey, "Dictation changes what you said when you say \"correct what I just said with …\" or \"scratch that\"", page: "voice",
                  standard: true, read: { dictation.fixesByVoice }, write: { dictation.fixesByVoice = $0 }),
            .bool(PilotDictation.askAIKey, "Dictation sends your words to the AI on AI › Setup when you say \"rewrite what I just said\" or \"turn what I just said into a prompt\"", page: "voice",
                  standard: true, read: { dictation.asksAI }, write: { dictation.asksAI = $0 }),
            // The one key that alone starts and stops dictation (Q224); a layer key is Hyper, never this too.
            .choice(PilotSettings.dictationKeyKey, "Dictation key (a tap alone, or held)", page: "voice", DictationKey.allCases,
                    standard: .off, read: { settings.dictationKey }, write: { key throws(ControlError) in
                        guard key.isFree(layerKeys: settings.layerKeys) else {
                            throw ControlError(.badValue, "\(key.rawValue) is a Hyper key: turn it off as one on the Pilot page first")
                        }
                        settings.dictationKey = key
                    }),
            .choice(PilotSettings.dictationKeyModeKey, "Dictation key mode", page: "voice", DictationKeyMode.allCases, standard: .toggle,
                    read: { settings.dictationKeyMode }, write: { settings.dictationKeyMode = $0 }),
            .bool("update.selfUpdatingCasks", SelfUpdatingRow.title, page: "installLists", standard: false,
                  read: { settings.updateSelfUpdatingCasks }, write: { settings.updateSelfUpdatingCasks = $0 }),
            // Key binds, one of the four switches (spec pilot-ui-redesign T4): off, only the launcher's key still runs.
            .bool("switch.on", "Key binds on (Pilot's binds armed; off, only the launcher's key runs)", page: "home", standard: false, confirms: true,
                  read: { pilotSwitch.isOn }, write: { pilotSwitch.set($0) }),
        ])
    }
}
