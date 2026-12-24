@testable import Pilot
import Testing

/// The one volume over a fake output; no test touches the Mac's own.
@MainActor
@Suite("One volume")
struct OneVolumeTests {
    /// While a take holds other sound down, that level is Dictation's, not his (the review of 2026-12-24).
    @Test("Headphones plugged in while a take holds other sound down get the level from before it", arguments: [false, true])
    func heldDown(mutes: Bool) {
        let audio = SetupSoundTests.FakeAudio(), one = OneVolume(audio: audio, launched: true)
        audio.volumes[11] = 0.9
        audio.mutes[11] = false
        one.set(true)
        one.isHeldDown = true
        if mutes { audio.mutes[10] = true } else { audio.volumes[10] = 0.125 }
        audio.changed?(false)
        audio.defaults[.output] = 11
        audio.changed?(true)
        #expect(audio.volumes[11] == 0.5 && audio.mutes[11] == false)

        // Once the sound is back, a move of the slider is his again.
        audio.volumes[11] = 0.3
        one.isHeldDown = false
        (audio.volumes[10], audio.mutes[10], audio.defaults[.output]) = (0.5, false, 10)
        audio.changed?(true)
        #expect(audio.volumes[10] == 0.3)
    }
}
