import Foundation
import PilotCore

extension SettingsSchema {
    /// Settings › General's keys, Clipboard's Hyper in password fields, Launcher's translate pair (System's until the page map, Sven 2026-10-17) and System's
    /// brightness keys, all on the engine's PilotSettings; and Home's Hyper switch, which holds for this session only, as
    /// the page's does.
    func registerGeneral(_ settings: PilotSettings, hyper: SessionSwitch) {
        register([
            .bool("hyper.on", "Hyper key on (on again at every launch)", page: "home", standard: true,
                  read: { hyper.isOn }, write: { hyper.set($0) }),
            // Each key listed is Hyper alone. The page confirms turning Caps Lock off; the command waits on the Allow gate
            // for any change. "layerKey" still, so `pilot set layerKey rightCommand` works as before.
            .choices("layerKey", "Hyper keys", page: "general", LayerKey.allCases, standard: [.capsLock], confirms: true,
                     read: { settings.layerKeys }, write: { settings.setLayerKeys($0, from: .settings) },
                     check: { keys throws(ControlError) in
                         guard !LayerKey.hasTwins(keys) else {
                             throw ControlError(.badValue, "one side of Control, Option or Command at most, so the other stays itself")
                         }
                     }, also: LayerKey.customWords),
            // Off, Binds asks for a Hyper key before anything else; any pick turns it on.
            .bool(PilotSettings.layerKeyChosenKey, "A Hyper key was chosen; off, Binds asks for one", page: "binds", standard: true,
                  read: { settings.layerKeyChosen }, write: { settings.layerKeyChosen = $0 }),
            // Binds › Swap keys (Q406): "capsLock:leftControl,escape:tab" sets every pair at once, "" none; pilot add|remove
            // key-swaps changes one. It changes typing, so it waits on Allow.
            .text("keySwaps", "Swapped keys, first:second each", page: "binds", standard: "", confirms: true,
                  read: { settings.keySwaps.map(\.word).joined(separator: ",") },
                  // Another tool's mapping is the engine's to see: a swap it catches waits, as on the page.
                  write: { words throws(ControlError) in
                      var swaps: [KeySwap] = []
                      for word in words.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !word.isEmpty {
                          swaps = try KeySwap.adding(KeySwap.parsed(word), to: swaps, layerKeys: settings.layerKeys, foreign: [])
                      }
                      settings.keySwaps = swaps
                  }),
            .text(StepBackApps.key, "Apps where every key goes to the app and Pilot takes none, as remote desktops (bundle ids, comma-separated)", page: "binds",
                  standard: StepBackApps.standard.map(\.id).joined(separator: ","), read: { settings.stepBackApps.joined(separator: ",") },
                  write: { settings.stepBackApps = $0.split(separator: ",").map(String.init) }),
            .bool("quickTapEscape", "A tap of the Hyper key is Escape", page: "general", standard: false,
                  read: { settings.quickTapEscape }, write: { settings.quickTapEscape = $0 }),
            .bool(PilotSettings.hyperInFieldsKey, "Use Hyper in password fields: your binds keep working there, with Hyper, whichever key that is, or without, but not Option alone with a letter, digit or sign, which macOS keeps for typing; a right Control key acts as Hyper too (left Control when that is a Hyper key); not with both Controls as Hyper",
                  page: "clipboard", standard: false, read: { settings.hyperInFields }, write: { settings.hyperInFields = $0 }),
            .number("overlay.delay", "Seconds Hyper is held before the overlay shows", page: "general", range: HoldOverlay.delayRange,
                    standard: HoldOverlay.delay, read: { settings.overlayDelay }, write: { settings.overlayDelay = $0 }),
            .bool("overlay.enabled", "Holding Hyper shows your binds", page: "general", standard: false,
                  read: { settings.overlayEnabled }, write: { settings.overlayEnabled = $0 }),
            .bool("launchAtLogin", "Launch at login", page: "general", standard: PilotSettings.launchAtLoginDefault,
                  read: { settings.launchAtLogin }, write: { settings.launchAtLogin = $0 }),
            // The feature trim (2026-11-19): System in the sidebar. Off for a new install; an existing one started on.
            .bool("general.morePages", "More pages: System in the sidebar", page: "general", standard: false,
                  read: { settings.morePages }, write: { settings.morePages = $0 }),
            .choice("translate.home", "Translate into", page: "menu", TranslatePair.languages, standard: TranslatePair.standard.home,
                    read: { settings.translatePair.home }, write: { settings.translatePair = settings.translatePair.with(home: $0) }),
            .choice("translate.other", "Your language goes into", page: "menu", TranslatePair.languages,
                    standard: TranslatePair.standard.other,
                    read: { settings.translatePair.other }, write: { settings.translatePair = settings.translatePair.with(other: $0) }),
            .bool("displays.brightnessKeys", "Brightness keys follow the focused window", page: "system", standard: false,
                  read: { settings.brightnessKeys }, write: { settings.brightnessKeys = $0 }),
            .bool(PilotSettings.oneVolumeKey, "One volume for every speaker: a new output takes the volume and mute the last one had; off, each keeps its own. An output with a fixed volume, as some HDMI and DisplayPort screens have, is skipped",
                  page: "system", standard: true, read: { settings.oneVolume }, write: { settings.oneVolume = $0 }),
        ])
    }
}
