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
            .bool("notifications.enabled", "Notifications", note: "Shows other apps' notifications as Pilot cards, in the place you pick with Show in.", page: "general", standard: false,
                  read: { notifications.enabled }, write: { notifications.enabled = $0 }),
            .bool("notifications.hideMacBanners", "Hide macOS's own banner", note: "While Pilot's card shows.", page: "general", standard: false,
                  read: { notifications.hideMacBanners }, write: { notifications.hideMacBanners = $0 }),
            .choice(NotificationSettings.showInKey, "Show notifications in", note: "floating is a bell you can drag, with the cards beside it. topBar puts the bell in the top bar and the cards under it. dock puts the bell at the end of the dock and the cards over it. If Pilot's dock is off they show in the top bar, and if the top bar is off they float.",
                    page: "general", NotificationSettings.ShowIn.allCases, standard: .floating,
                    read: { notifications.showIn }, write: { notifications.showIn = $0 }),
            .choice(NotificationSettings.layerKey, "Where floating notifications rest", note: "Above your apps, or below them on the desktop. A new card shows above apps either way.",
                    page: "general", NotificationSettings.Layer.allCases, standard: .above,
                    read: { notifications.layer }, write: { notifications.layer = $0 }),
            .int(NotificationSettings.popupSecondsKey, "Notification pop-up time", note: "How many seconds a pop-up shows before it hides. It stays in the bell's list.",
                 page: "general", range: NotificationSettings.popupRange, standard: NotificationSettings.popupDefault,
                 read: { notifications.popupSeconds }, write: { notifications.popupSeconds = $0 }),
        ])
    }

    /// Keep awake's times, the bar menu's chips and Setup's For (GitHub issue 4): words as `pilot system awake --for` takes
    /// them, comma-separated, sorted on the way in.
    func registerKeepAwake(_ awake: KeepAwake) {
        typealias Length = KeepAwake.Length
        register([
            .text(KeepAwake.timesKey, "Keep awake times", note: "The times in the bar menu and on System. Takes until-off and up to \(Length.most) lengths from 1m to 24h, separated with commas.",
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
            .choice("wallpaper.order", "Wallpaper order", note: "By name or shuffled. It's the Shuffle switch on the page.", page: "wallpapers", WallpaperCycle.Order.allCases, standard: .name,
                    read: { wallpaper.order }, write: { wallpaper.order = $0 }),
            .choice("wallpaper.scope", "Screens that Next wallpaper changes", note: "The screen in front, or every screen. Previous follows it too.", page: "wallpapers",
                    WallpaperCycle.Scope.allCases, standard: .focusedScreen, read: { wallpaper.scope }, write: { wallpaper.scope = $0 }),
            // Q113 merged wallpaper.folders and wallpaper.workspaces. A screen's own folders are `pilot add wallpaper-sources
            // --screen`, a workspace's `--workspace`.
            .choice("wallpaper.ownFolders", "Own wallpaper folders", note: "For nothing, each screen or each workspace. With nothing, every screen uses the shared folders.", page: "wallpapers",
                    WallpaperCycle.OwnFolders.allCases, standard: .nothing, read: { wallpaper.ownFolders }, write: { wallpaper.ownFolders = $0 }),
            // No page row since Q113: on, as it ships.
            .bool("wallpaper.fitShape", "Only images that fit the screen", note: "It's on unless you turn it off here. Then every screen goes through every image.", page: "wallpapers",
                  standard: true, read: { wallpaper.fitShape }, write: { wallpaper.fitShape = $0 }),
            // Wallpapers' two picks (Sven 2026-11-14; tiles since 2026-12-29): stored here, and Next steps through My folder
            // (ThemeCoordinator.adoptMyFolders; no screen changes). The page's pick also applies the theme in use again, or
            // steps each screen when there is none, while a set never changes a screen.
            .bool("wallpaper.themeFolderOn", "Wallpapers from your own folder", note: "When it's on, a theme you apply uses the images in wallpaper.themeFolder instead of its own, wide or tall to match each screen. With no theme in use, turning it on replaces the shared folders at once. When it's off, wallpapers come from the theme.",
                  page: "wallpapers", standard: false, read: { wallpaper.themeFolderOn }, write: { wallpaper.themeFolderOn = $0; ThemeCoordinator.adoptMyFolders() }),
            .text("wallpaper.themeFolder", "Your own wallpaper folder", note: "Used while wallpaper.themeFolderOn is on. Separate folders or images with a colon, or leave it empty for none. While that is on and no theme is in use, it replaces the shared folders at once.",
                  page: "wallpapers", standard: "", read: { Self.joined(wallpaper.themeFolders) },
                  write: { text throws(ControlError) in wallpaper.themeFolders = try Self.pictureFolders(text)
                      ThemeCoordinator.adoptMyFolders() }),
            // The page's picker: a minute count it does not list would show as no pick.
            .choice("wallpaper.interval", "Minutes between wallpapers", note: "With 0 they never change on their own.", page: "wallpapers",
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
            .int(PilotSettings.notesReopenKey, "Reopen the last note for", note: "In minutes. Until then the notes key opens the note you left. With 0 it always opens Scratch.", page: "notes",
                 range: NotesReopen.range, standard: NotesReopen.standard,
                 read: { settings.notesReopenMinutes }, write: { settings.notesReopenMinutes = $0 }),
            .bool(PilotSettings.notesPinnedKey, "Quick notes pinned", note: "Stays on screen over other windows until you unpin it.", page: "notes",
                  standard: false, read: { settings.notesPinned }, write: {
                      settings.notesPinned = $0
                      NotesPanel.shared.pinnedChanged()
                  }),
            .bool(PilotSettings.notesTiledKey, "Quick notes tiled", note: "Takes the right quarter of the screen, beside the tiled windows. When it's off, it floats over them.", page: "notes",
                  standard: false, read: { settings.notesTiled }, write: {
                      settings.notesTiled = $0
                      NotesPanel.shared.tiledChanged()
                  }),
            .bool(PilotSettings.notesWindowKey, "Quick notes as a tile", note: "The tiler lays it out like any window on its workspace, and the workspace binds move it. Turning it on turns pinned and tiled off.", page: "notes",
                  standard: false, read: { settings.notesWindow }, write: {
                      settings.notesWindow = $0
                      NotesPanel.shared.windowChanged()
                  }),
            .choice(PilotSettings.notesLookKey, "Quick notes look", note: "The theme's, with its glass while Glass is on, or a solid fill.", page: "notes",
                    NotesLook.allCases, standard: .theme, read: { settings.notesLook }, write: {
                        settings.notesLook = $0
                        NotesPanel.shared.lookChanged()
                    }),
            .colour(PilotSettings.notesSolidColourKey, "Quick notes fill", note: "Used while notes.look is solid.", page: "notes",
                    read: { settings.notesSolidColour }, write: { settings.notesSolidColour = $0 }),
            // Voice › Dictation's speech model; automatic is the first one on disk. One not on disk waits for its
            // download on the page.
            .choice(SpeechModels.key, "Speech model", page: "voice", ["automatic"] + SpeechChoice.offered.map(\.rawValue), standard: "automatic",
                    read: { dictation.models.pick?.rawValue ?? "automatic" },
                    write: { dictation.models.pick = SpeechChoice(rawValue: $0) }),
            // Pilot's own dictation: what the pill shows while Sven speaks, and whether a typed take stays on the clipboard.
            .choice(PilotDictation.whileSpeakingKey, "While you speak, dictation shows", page: "voice", PilotDictation.WhileSpeaking.allCases,
                    standard: .waveform, read: { dictation.whileSpeaking }, write: { dictation.whileSpeaking = $0 }),
            .choice(PilotDictation.showInKey, "Show dictation in", note: "Its popup, the top bar or both.", page: "voice",
                    PilotDictation.ShowIn.allCases, standard: .pill, read: { dictation.showIn }, write: { dictation.showIn = $0 }),
            .choice(PilotDictation.popupKey, "Dictation popup", note: "The pill, your words beside the text cursor in apps that say where it is, or a small wave without words.", page: "voice",
                    PilotDictation.Popup.allCases, standard: .pill, read: { dictation.popup }, write: { dictation.popup = $0 }),
            .choice(PilotDictation.barSideKey, "Dictation in the top bar", note: "Left is after Pilot's mark.", page: "voice",
                    TopBarSide.allCases, standard: .left, read: { dictation.barSide }, write: { dictation.barSide = $0 }),
            .colour(PilotDictation.waveColourKey, "Dictation's waveform colour", page: "voice", plain: { dictation.waveColour },
                    write: { dictation.waveColour = $0 }),
            .bool(PilotDictation.copyKey, "Copy dictated words", note: "Also leaves them on the clipboard.", page: "voice", standard: false,
                  read: { dictation.copiesText }, write: { dictation.copiesText = $0 }),
            .bool(PilotDictation.pauseMediaKey, "Pause media while dictating", note: "It plays again after.", page: "voice", standard: false,
                  read: { dictation.pausesMedia }, write: { dictation.pausesMedia = $0 }),
            .choice(PilotDictation.otherSoundKey, "Other sound while dictating", note: "Leaves it alone, lowers it or mutes it, and brings it back after.",
                    page: "voice", PilotDictation.OtherSound.allCases, standard: .leave,
                    read: { dictation.otherSound }, write: { dictation.otherSound = $0 }),
            .bool(PilotDictation.cleanUpKey, "Clean up what I say", note: "Takes out ums, repeats and corrections, and writes symbols, links and new lines.", page: "voice",
                  standard: true, read: { dictation.cleansUp }, write: { dictation.cleansUp = $0 }),
            .bool(PilotDictation.fixByVoiceKey, "Fix by voice", note: "Changes what you said when you say \"correct what I just said with …\" or \"scratch that\".", page: "voice",
                  standard: true, read: { dictation.fixesByVoice }, write: { dictation.fixesByVoice = $0 }),
            .bool(PilotDictation.askAIKey, "Rewrite by voice", note: "Sends your words to the AI on AI › Setup when you say \"rewrite what I just said\" or \"turn what I just said into a prompt\".", page: "voice",
                  standard: true, read: { dictation.asksAI }, write: { dictation.asksAI = $0 }),
            // The one key that alone starts and stops dictation (Q224); a layer key is Hyper, never this too.
            .choice(PilotSettings.dictationKeyKey, "Dictation key", note: "Pressed on its own, or held.", page: "voice", DictationKey.allCases,
                    standard: .off, read: { settings.dictationKey }, write: { key throws(ControlError) in
                        guard key.isFree(layerKeys: settings.layerKeys) else {
                            throw ControlError(.badValue, "\(key.rawValue) is a Hyper key: turn it off as one on the Keys page first")
                        }
                        settings.dictationKey = key
                    }),
            .choice(PilotSettings.dictationKeyModeKey, "Dictation key mode", page: "voice", DictationKeyMode.allCases, standard: .toggle,
                    read: { settings.dictationKeyMode }, write: { settings.dictationKeyMode = $0 }),
            .bool("update.selfUpdatingCasks", SelfUpdatingRow.title, page: "installLists", standard: false,
                  read: { settings.updateSelfUpdatingCasks }, write: { settings.updateSelfUpdatingCasks = $0 }),
            // Key binds, one of the four switches (spec pilot-ui-redesign T4): off, only the launcher's key still runs.
            .bool("switch.on", "Key binds", note: "Turns Pilot's binds on. When it's off, only the launcher's key works.", page: "home", standard: false, confirms: true,
                  read: { pilotSwitch.isOn }, write: { pilotSwitch.set($0) }),
        ])
    }
}
