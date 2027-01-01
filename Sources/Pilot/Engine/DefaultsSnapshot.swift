import Foundation
import PilotCore

/// Off until onboarding (ADR 0020; off-until-onboarding T6 part A): every feature switch's default is off but Hyper, so a
/// Pilot that ran before keeps what it had by having each switch whose default flipped written once, with the value it read
/// before the flip, at the first launch of this version, before any store reads it. A key already written is never
/// touched; a new install writes none (but launcher.look, keepLauncherLook, and layerKey.chosen, askForHyperKey). The marker is written on every store, a new install's too, so its second launch
/// never reads as "ran before" and writes the old values.
@MainActor
enum DefaultsSnapshot {
    static let marker = "defaults.snapshot"

    /// What the snapshot did, said once at launch.
    enum Outcome: Equatable {
        case wrote([String])
        case newInstall
        case done
        /// Another role's launch (the settings child, a probe): it writes nothing.
        case otherRole(LaunchRole)
    }

    /// The flipped switches, each by its raw stored key, with the value it read before the flip: `old` is whether this
    /// store counted as an install from before 2026-11-19 (Install's `startsOn`, which went with the flip).
    static func flipped(old: Bool) -> [(key: String, value: Any)] {
        [
            // On for every install before the flip.
            ("switch.on", true), ("launcher.on", true), ("overlay.enabled", true), ("clipboard.recording", true),
            ("launchAtLogin", true), (BrowserSettings.bookmarksKey, true),
            // Snippets ran with no switch before off-until-onboarding T4; its switch was on until set.
            (SnippetLibrary.onKey, true),
            // On for an install from before 2026-11-19, off for one since (Sven, 2026-11-19).
            (PilotSettings.tilingKey, old), ("quickTapEscape", old), ("displays.brightnessKeys", old),
            ("look.windowBorder", old), ("look.defocusShake", old), ("files.imageText", old),
            (ShelfPictures.key, (old ? ShelfPictureMode.stills : .off).rawValue),
            ("windows.dragModifier", (old ? DragModifier.default : .off).rawValue),
        ]
    }

    /// Once per store, first thing at the app's launch (PilotApp, before the Engine) and the sandbox host's. "Ran before"
    /// is read here, ahead of Install.isNew's first read, which saves `install.new` and would make every store look run:
    /// the key saved, binds.json, or onboarding's key. Install.isNew is then read on every path, before the Engine's binds
    /// load makes binds.json, so a fresh install saves `install.new = true`. Then each unwritten flipped key, then the marker.
    @discardableResult
    static func take(_ defaults: UserDefaults = .pilot(), role: LaunchRole = .app) -> Outcome {
        guard role == .app else { return report(.otherRole(role)) }
        let ranBefore = ranBefore(defaults)
        let isNew = Install.isNew
        keepLauncherLook(defaults, ranBefore: ranBefore)
        askForHyperKey(defaults, ranBefore: ranBefore)
        guard defaults.object(forKey: marker) == nil else { return report(.done) }
        var written: [String] = []
        if ranBefore {
            for (key, value) in flipped(old: !isNew) where defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
                written.append(key)
            }
        } else {
            startLight(defaults)
        }
        defaults.set(1, forKey: marker)
        defaults.synchronize()
        return report(ranBefore ? .wrote(written) : .newInstall)
    }

    /// Pilot ran on this store before: `install.new` saved (every launch since ADR 0020 saves it), or Install.ranBefore's
    /// signs, binds.json (`files`, read only when the keys say nothing) or onboarding's key.
    static func ranBefore(_ defaults: UserDefaults, files: @autoclosure () -> Bool = Binds.ranBefore) -> Bool {
        defaults.object(forKey: Install.key) != nil || Install.ranBefore(defaults, files: files())
    }

    /// Hyper+Space's look, saved once per store whatever the marker says (launcher-familiar): Hub where Pilot never ran,
    /// Column where it ran before, an install since ADR 0020 included, so an existing user keeps Column. A saved one stands.
    @discardableResult
    static func keepLauncherLook(_ defaults: UserDefaults, ranBefore: Bool) -> LauncherLook {
        if let saved = defaults.string(forKey: LauncherLook.key) {
            // An earlier build's word (`wide`, `line`) is rewritten as today's once; one Pilot does not know stays.
            guard let look = LauncherLook.named(saved) else { return LauncherLook.standard }
            if look.rawValue != saved { defaults.set(look.rawValue, forKey: LauncherLook.key) }
            return look
        }
        let look: LauncherLook = ranBefore ? .column : .hub
        defaults.set(look.rawValue, forKey: LauncherLook.key)
        log.notice("snapshot: launcher look \(look.rawValue, privacy: .public) (\(ranBefore ? "ran before" : "a new install", privacy: .public))")
        return look
    }

    /// A store where Pilot never ran has no Hyper key chosen yet, saved at its first launch; one where it ran before gets
    /// nothing, as nothing saved says whether its Caps Lock was picked, and it never asks. A saved answer stands.
    static func askForHyperKey(_ defaults: UserDefaults, ranBefore: Bool) {
        guard !ranBefore, defaults.object(forKey: PilotSettings.layerKeyChosenKey) == nil else { return }
        defaults.set(false, forKey: PilotSettings.layerKeyChosenKey)
    }

    /// A new Mac starts with the small tools that only open hidden (spec extras-page T12): Extras offers them, and one that
    /// gets a key, from a preset or by hand, is offered again (SmallToolSettings.keyed). The others follow their own
    /// setting: off at first, but for Finder cut and paste. A Mac where Pilot ran before gets no list, which hides nothing.
    static func startLight(_ defaults: UserDefaults) {
        guard defaults.object(forKey: SmallToolSettings.hiddenKey) == nil else { return }
        defaults.set(SmallTool.allCases.filter { $0.kind == .hidden }.map(\.id).sorted(), forKey: SmallToolSettings.hiddenKey)
    }

    private static func report(_ outcome: Outcome) -> Outcome {
        let line = switch outcome {
        case .wrote(let keys): "wrote \(keys.count) keys: \(keys.joined(separator: ", "))"
        case .newInstall: "skipped (a new install: the new defaults are its own)"
        case .done: "skipped (taken before)"
        case .otherRole(let role): "skipped (\(role.rawValue) role)"
        }
        log.notice("snapshot: \(line, privacy: .public)")
        return outcome
    }
}
