import Foundation
import PilotCore

extension SettingsSchema {
    /// Settings › General's keys, Clipboard's Hyper in password fields, Launcher's translate pair (System's until the page map, Sven 2026-10-17) and System's
    /// brightness keys, all on the engine's PilotSettings; and Home's Hyper switch, which holds for this session only, as
    /// the page's does.
    func registerGeneral(_ settings: PilotSettings, hyper: SessionSwitch) {
        register([
            .bool("hyper.on", "Hyper key", note: "It's on again every time Pilot starts.", page: "home", standard: true,
                  read: { hyper.isOn }, write: { hyper.set($0) }),
            // Each key listed is Hyper alone. The page confirms turning Caps Lock off; the command waits on the Allow gate
            // for any change. "layerKey" still, so `pilot set layerKey rightCommand` works as before.
            .choices("layerKey", "Hyper keys", page: "binds", LayerKey.allCases, standard: [.capsLock], confirms: true,
                     read: { settings.layerKeys }, write: { settings.setLayerKeys($0, from: .settings) },
                     check: { keys throws(ControlError) in
                         guard !LayerKey.hasTwins(keys) else {
                             throw ControlError(.badValue, "one side of Control, Option or Command at most, so the other stays itself")
                         }
                     }, also: LayerKey.customWords),
            // Off, Binds asks for a Hyper key before anything else; any pick turns it on.
            .bool(PilotSettings.layerKeyChosenKey, "Hyper key chosen", note: "When it's off, Binds asks you to choose one.", page: "binds", standard: true,
                  read: { settings.layerKeyChosen }, write: { settings.layerKeyChosen = $0 }),
            // Binds › Swap keys (Q406): "capsLock:leftControl,escape:tab" sets every pair at once, "" none; pilot add|remove
            // key-swaps changes one. It changes typing, so it waits on Allow.
            .text("keySwaps", "Swapped keys", note: "Write each pair as first:second, and separate pairs with commas.", page: "binds", standard: "", confirms: true,
                  read: { settings.keySwaps.map(\.word).joined(separator: ",") },
                  // Another tool's mapping is the engine's to see: a swap it catches waits, as on the page.
                  write: { words throws(ControlError) in
                      var swaps: [KeySwap] = []
                      for word in words.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !word.isEmpty {
                          swaps = try KeySwap.adding(KeySwap.parsed(word), to: swaps, layerKeys: settings.layerKeys, foreign: [])
                      }
                      settings.keySwaps = swaps
                  }),
            .text(StepBackApps.key, "Apps that get every key", note: "Pilot takes no keys while one of these is in front. Use it for remote desktops. Separate bundle ids with commas.", page: "binds",
                  standard: StepBackApps.standard.map(\.id).joined(separator: ","), read: { settings.stepBackApps.joined(separator: ",") },
                  write: { settings.stepBackApps = $0.split(separator: ",").map(String.init) }),
            .bool("quickTapEscape", "A tap of the Hyper key is Escape", page: "binds", standard: false,
                  read: { settings.quickTapEscape }, write: { settings.quickTapEscape = $0 }),
            .bool(PilotSettings.hyperInFieldsKey, "Use Hyper in password fields", note: "Your binds keep working there, with or without Hyper, whichever key Hyper is. Option alone with a letter, digit or sign doesn't, because macOS keeps it for typing. Right Control also acts as Hyper, or left Control if that is one of your Hyper keys. It doesn't work when both Control keys are Hyper.",
                  page: "clipboard", standard: false, read: { settings.hyperInFields }, write: { settings.hyperInFields = $0 }),
            .number("overlay.delay", "Overlay delay", note: "How many seconds you hold Hyper before your binds show.", page: "binds", range: HoldOverlay.delayRange,
                    standard: HoldOverlay.delay, read: { settings.overlayDelay }, write: { settings.overlayDelay = $0 }),
            .bool("overlay.enabled", "Holding Hyper shows your binds", page: "binds", standard: false,
                  read: { settings.overlayEnabled }, write: { settings.overlayEnabled = $0 }),
            .bool("launchAtLogin", "Launch at login", page: "general", standard: PilotSettings.launchAtLoginDefault,
                  read: { settings.launchAtLogin }, write: { settings.launchAtLogin = $0 }),
            // The feature trim (2026-11-19): System in the sidebar. Off for a new install; an existing one started on.
            .bool("general.morePages", "More pages", note: "Adds System to the sidebar.", page: "general", standard: false,
                  read: { settings.morePages }, write: { settings.morePages = $0 }),
            .choice("translate.home", "Translate into", page: "menu", TranslatePair.languages, standard: TranslatePair.standard.home,
                    read: { settings.translatePair.home }, write: { settings.translatePair = settings.translatePair.with(home: $0) }),
            .choice("translate.other", "Your language goes into", page: "menu", TranslatePair.languages,
                    standard: TranslatePair.standard.other,
                    read: { settings.translatePair.other }, write: { settings.translatePair = settings.translatePair.with(other: $0) }),
            .bool("displays.brightnessKeys", "Brightness keys follow the focused window", page: "system", standard: false,
                  read: { settings.brightnessKeys }, write: { settings.brightnessKeys = $0 }),
            .bool(PilotSettings.oneVolumeKey, "One volume for every speaker", note: "A new output takes the volume and mute of the last one. When it's off, each output keeps its own. Outputs with a fixed volume, such as some HDMI and DisplayPort screens, are skipped.",
                  page: "system", standard: true, read: { settings.oneVolume }, write: { settings.oneVolume = $0 }),
        ])
    }
}
