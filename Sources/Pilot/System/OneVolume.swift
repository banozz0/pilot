import CoreAudio
import Foundation
import OSLog

/// One volume for every speaker (Sven, 2026-12-12: "i want like 1 audio slider"): macOS keeps a level per device, so a
/// switch moved the slider to whatever the new one last had. While on, the new output, whoever picked it, takes the level
/// and mute the last one had. An output whose volume macOS keeps fixed (some HDMI and DisplayPort screens) is passed over,
/// and the level waits for the next one that has a volume. Listeners only, no timer.
@MainActor
final class OneVolume {
    static let shared = OneVolume(audio: CoreAudioSystem())

    private let audio: AudioSystem
    private var wanted = false
    /// Set by the app's launch alone: a test run, a sandbox host and the settings process never touch the Mac's volume.
    private var launched = false
    private var device: AudioDeviceID?
    /// Held here, not read from the last output at the switch: an unplugged one is already gone.
    private var level: (value: Float, muted: Bool)?
    private var watch: Watch?
    /// A take has other sound lowered or muted (PilotDictation.soundHolds): what the output has now is not Sven's level, so
    /// the one from before the take stays, for the headphones he plugs in meanwhile too.
    var isHeldDown = false { didSet { if oldValue, !isHeldDown { note() } } }

    init(audio: AudioSystem, launched: Bool = false) { (self.audio, self.launched) = (audio, launched) }

    var following: Bool { watch != nil }

    /// A process's first CoreAudio call connects to its daemon, slow while a login is busy: made off the main thread, which
    /// runs the key tap.
    func launch(on: Bool) {
        guard !LaunchProbe.isOn else { return LaunchProbe.skipped("one volume") }
        wanted = on
        Task.detached(priority: .utility) {
            if on { CoreAudioSystem.connect() }
            await MainActor.run {
                self.launched = true
                self.set(self.wanted)
            }
        }
    }

    /// The setting's switch: on starts from the level the output has now, so turning it on changes nothing.
    func set(_ on: Bool) {
        wanted = on
        guard launched, on != following else { return }
        guard on else {
            watch?.cancel()
            (watch, device, level) = (nil, nil, nil)
            return
        }
        follow(audio.defaultDevice(.output))
        note()
    }

    private func follow(_ output: AudioDeviceID?) {
        device = output
        watch?.cancel()
        watch = audio.watch([output].compactMap(\.self)) { [weak self] _ in self?.changed() }
    }

    /// The output is compared first, whatever changed: a new one's own level is never taken for a move of the slider.
    private func changed() {
        guard watch != nil else { return }
        let output = audio.defaultDevice(.output)
        if output == device { return note() }
        follow(output)
        if level == nil { note() } else { carry() }
    }

    /// The level as it is now. A device rounds to its own steps, so a hair's difference keeps the level asked for, or it
    /// would creep with each switch.
    private func note() {
        guard !isHeldDown, let device, let now = audio.volume(device, .output), now.settable else { return }
        let muted = audio.muted(device, .output)
        // The silence `carry` gave an output with no mute is no level of its own: the one held stays for the next.
        if muted == nil, now.value < 0.01, level?.muted == true { return }
        let value = level.map { abs($0.value - now.value) < 0.01 ? $0.value : now.value } ?? now.value
        level = (value, muted ?? false)
    }

    /// The new output takes the level: muted before its volume moves, unmuted after, so a switch is never louder on the way.
    private func carry() {
        guard let device, let level, let now = audio.volume(device, .output), now.settable else { return }
        let muted = audio.muted(device, .output)
        // One with no mute of its own goes silent by its volume, as the slider shows it.
        let value = level.muted && muted == nil ? 0 : level.value
        if level.muted, muted == false { _ = audio.setMuted(true, device, .output) }
        let set = audio.setVolume(value, device, .output)
        if !level.muted, muted == true { _ = audio.setMuted(false, device, .output) }
        slog.notice("one volume: output \(device) \(set ? "set to" : "refused", privacy: .public) \(Int((value * 100).rounded()))%\(level.muted ? ", muted" : "", privacy: .public)")
    }
}
