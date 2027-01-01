import Observation
import PilotCore

/// Captures › Start by voice: "Hey Pilot, mark up" starts Talk and mark up. The microphone stays open in the speech
/// helper (pilot-dictate hark) while the switch is on, the screen is in use and no session runs; off, there is no process
/// at all. The helper reads the words on this Mac, with the speech model picked as it started, and says only that the
/// phrase came.
@Observable @MainActor
final class TalkMarkupVoice: ScreenPausing {
    static let shared = TalkMarkupVoice()
    private(set) var isListening = false
    @ObservationIgnored private let store = CaptureSettingsStore.shared
    @ObservationIgnored private let helper: DictateHelper
    @ObservationIgnored private let session: TalkMarkup
    @ObservationIgnored private var run: DictateRun?
    /// Which helper is the one listening; a line or the end of one let go before it says nothing.
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var inUse = true
    /// The next try, after a while or once a microphone is there.
    @ObservationIgnored private var again: Watch?
    /// Helpers that quit on an error since the listening last stopped as it should.
    @ObservationIgnored private var failures = 0

    init(helper: DictateHelper = BundledDictateHelper(), session: TalkMarkup = .shared) { self.helper = helper; self.session = session }

    /// Follows the switch from now on: once, in the main app.
    func start() {
        withObservationTracking { _ = (store.settings.talkByVoice, SpeechModels.shared.active) } onChange: { [weak self] in
            Task { @MainActor in self?.start() }
        }
        sync()
    }

    func pause() { inUse = false; sync() }
    func resume() { inUse = true; sync() }

    /// Listens, or stops, as things stand now.
    func sync() {
        guard store.settings.talkByVoice, inUse, !session.isLive else {
            again?.cancel()
            again = nil
            turn += 1
            run?.finish()
            run = nil
            failures = 0
            return isListening = false
        }
        if run == nil, again == nil { listen() }
    }

    private func listen() {
        let microphone = MicrophoneGrant.shared
        microphone.refresh()
        if microphone.status == .notDetermined {
            Task {
                await microphone.ask()
                microphone.isGranted ? sync() : off(MicrophoneGrant.offTip, MicrophoneGrant.open)
            }
            return
        }
        guard microphone.isGranted else { return off(MicrophoneGrant.offTip, MicrophoneGrant.open) }
        guard let model = SpeechModels.shared.active else {
            return off("Download a speech model first, in Voice › Dictation", PilotDictation.openVoice)
        }
        turn += 1
        let turn = turn
        var called = false
        run = helper.run(["hark", model.folder.path], heard: { [weak self] line in
            guard let self, turn == self.turn else { return }
            switch line {
            case .listening: isListening = true
            case .phrase: called = true
            default: break
            }
        }, ended: { [weak self] status in
            guard let self, turn == self.turn else { return }
            (run, isListening) = (nil, false)
            if called {
                failures = 0
                session.toggle()
                return sync()
            }
            switch status {
            case 3: off(MicrophoneGrant.offTip, MicrophoneGrant.open)
            case 5: off("macOS has no English speech recognition on this Mac, so Pilot can't listen for “Hey Pilot, mark up”.")
            case 4: again = CoreAudioSystem().watch([]) { [weak self] devices in if devices, MicrophoneGrant.hasInput() { self?.retry() } }
            default:
                failures += status == 0 ? 0 : 1
                if failures == 5 { failures = 0; return off("Pilot can't listen for “Hey Pilot, mark up” right now, so it turned Start by voice off.") }
                // The microphone changed or went: once more.
                again = Watch.after(status == 0 ? 2 : 30) { [weak self] in self?.retry() }
            }
        })
    }

    private func retry() {
        again?.cancel()
        again = nil
        sync()
    }

    /// It cannot listen, so the switch does not say it does.
    private func off(_ why: String, _ action: HUD.TipAction? = nil) {
        store.settings.talkByVoice = false
        HUD.tip(why, seconds: 5, action: action)
    }
}
