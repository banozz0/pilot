import AppKit
import PilotCore
import SwiftUI

/// What Tools › Voice asks for and shows on its own.
@MainActor @Observable
final class VoicePageState {
    enum Popup: String, Identifiable {
        case models, takes
        var id: String { rawValue }
        /// The one a link or a search for `place` opens.
        init?(_ place: AppSection) {
            switch place {
            case .voiceModels: self = .models
            case .voiceTakes: self = .takes
            default: return nil
            }
        }
    }
    var popup: Popup?
    /// The take on the page's screen is picked: its settings show beside it.
    var picked = false
    /// The setting a search landed on.
    var ringed: String?
    /// The screen's size on the page, how tall the picked take's settings are, and where the take is in its bar.
    var size = CGSize.zero
    var card: CGFloat = 0
    var barTake = CGRect.zero
    /// The wallpaper along the screen's bar, for its ink.
    var ground: WallpaperStrip.Grid?
    /// A render's wallpaper.
    var still: NSImage?
    /// The output in use takes no volume from an app, so Other sound does nothing to it.
    private(set) var fixedVolume = false

    /// What the output in use lets an app change.
    static func output() -> (volume: Bool, mute: Bool) {
        let audio = CoreAudioSystem()
        guard let id = audio.defaultDevice(.output) else { return (false, false) }
        return (audio.volume(id, .output)?.settable == true, audio.muted(id, .output) != nil)
    }

    func hear(_ pick: PilotDictation.OtherSound, output: @MainActor () -> (volume: Bool, mute: Bool) = VoicePageState.output) {
        guard pick != .leave else { return fixedVolume = false }
        let can = output()
        fixedVolume = !can.volume && !(pick == .mute && can.mute)
    }
}

/// Tools › Voice (2026-10-16, Sven could not find Dictation on Open with; one page since his pick of 2027-01-02, W141): a screen with
/// a take on it as it will show, pressed to change it; beside it the keys, and the speech model with what it does; under them the
/// words, the replacements and the newest takes. Every speech model and every take are in popups.
struct VoicePage: View {
    @Environment(\.blockLanding) private var landing
    @Environment(\.landingRing) private var ring
    var dictation: PilotDictation = .shared
    var microphone: MicrophoneGrant = .shared
    @State private var state = VoicePageState()

    enum Info {
        static let press = "Press once to start dictating and again to stop."
        static let held = "Pilot listens while you hold the key, and stops when you let go."
        static let key = "Tap the key by itself to start dictating and tap it again to stop, or hold it while you talk. "
            + "Pressed with another key or a click it stays a normal modifier, so your Control shortcuts work as before."
        static let model = "This model writes down what you say, on this Mac. Press Change to download, switch or remove models."
        static let microphone = "Pilot uses it to hear you when you dictate, and to record your voice in a screen recording."
        static let copy = "Keeps your words on the clipboard after they are typed. When this is off, your clipboard stays as it was. "
            + "If you switch to another app before Pilot types them, your words are copied either way, so you don't lose them."
        static let pauseMedia = "Pauses your music or video when you start dictating, and plays it again when you stop. It works with the app "
            + "shown under Now Playing in Control Centre. To turn down a game or another browser tab, use Other sound."
        static let cleanUp = "Takes out ums and repeats, and keeps only your correction when you say “2, no wait, 4”. It also writes "
            + "symbols, email addresses and links the way they are typed, starts a new line when you say “new line”, and types what you copied "
            + "where you say “my clipboard”. If it misses an email address, say “at sign” instead of “at”. "
            + "Your exact words stay in Recent takes. English only."
        static let fixByVoice = "Say “correct what I just said with Tuesday” to change your last take, or “scratch that” to drop it. "
            + "When Pilot can't change it safely, it copies the fixed text instead. English only."
        static let otherSound = "Turns down or mutes everything your Mac plays while you talk, like a game, a video or another browser tab. "
            + "The volume comes back when you stop. It stays as it is while another app is using your microphone, so you never miss "
            + "what someone says in a call. If you change the volume while you talk, your change is kept."
        static let fixedVolume = "Apps can't change the volume of the speakers you're using now, so other sound stays as it is."
        static let askAI = "Ask an AI to change what you dictated. End with “rewrite what I just said, shorter” or “turn what I just said "
            + "into a prompt”, and Pilot types the AI's text instead of yours. If you press ✕ or Esc, or it fails, your own words are typed.\n\n"
            + "Say it on its own to change your last take, up to ten minutes later. Say “the selected text” to change what you have selected. "
            + "When Pilot can't change it in place, it copies the new text. If you press ✕ or Esc, or it fails, nothing changes.\n\n"
            + "When this is off, these sentences are typed like any others."
        static let noAI = "No AI is set up, so nothing is rewritten. Set one up in AI › Setup."
        static let showIn = "The popup floats over your windows, with ✕ and ✓. In the top bar, dictation shows where Position says: "
            + "click it to finish, or press Esc to cancel. Both shows the two at once."
        static let topBarOff = "Pilot's top bar is off, so the popup shows instead. Turn it on in Menu bar."
        static let whileSpeaking = "Waveform shows how loud your voice is. Words also shows what you say as you say it, "
            + "in a wider pill, or on one line in the top bar when there is space. Those words are a quick preview. The speech model "
            + "writes the final text when you stop."
        static let popup = "Pill sits at the bottom of the screen. Beside cursor shows your words right where you are typing. Tiny wave is a "
            + "small waveform at the bottom of the screen, with no words. Point at it to see ✕ and ✓."
        static let cursor = "This works in apps that tell Pilot where your text cursor is, like Notes. Ghostex and terminals don't, so there you see the pill."
        static let position = "Left is next to Pilot's mark, and Right is just before the status items. Centre is after the items in the "
            + "middle of the bar, which move aside while it shows."
        static let colour = "Plain is white on the pill, and the colour of the bar's own text in the top bar. Theme is your theme's "
            + "accent colour. Custom is a colour you pick."
        static let words = "Names, brands and your own words, which Whisper then spells your way. Parakeet doesn't read this list, so add a replacement instead."
        static let replacements = "When dictation hears the words on the left, it writes the ones on the right. This works with every speech model."
        static let takes = "The last \(DictationTake.kept) things you dictated, kept as text on this Mac. Press a wrong word to fix it."
        static let noTakes = "Nothing here yet. What you dictate shows up here."
        static let asSpoken = "Swaps your last take for the exact words you said, while it is still where Pilot typed it."
        static let pasteLast = "Types your last take once more, where your cursor is."

        @MainActor static func recipients(_ ai: AISettings) -> String {
            "Only when you ask, your words go to \(ai.recipient(ai.provider))."
                + (ai.fallbackInUse.map { " If it \(AIFallback.when), they go to \(ai.recipient($0))." } ?? "")
        }
        /// What dictation is, and what it does with what you say.
        @MainActor static func dictation(_ dictation: PilotDictation) -> String {
            "\(SmallTool.dictation.what) Press a key and speak. If you show Status lights in the top bar, its microphone light is on while Pilot listens.\n\n"
                + "Pilot records only while you dictate. \(dictation.models.active?.choice.name ?? "The speech model") writes it down on this Mac, "
                + "and Pilot types it where your cursor is. Nothing leaves your Mac\(dictation.asksAI ? " unless you ask for a rewrite" : "")."
        }
    }

    var body: some View {
        DrawnVoiceHost(dictation: dictation, microphone: microphone, state: state, ringed: ring)
            .pageBar {
                HStack(spacing: 8) {
                    Text("Dictation").styleText(\.body)
                    InfoMark(text: Info.dictation(dictation), width: 320)
                    ExtraSwitch(tool: .dictation)
                }
            }
            .sheet(item: $state.popup) { popup in
                Group {
                    switch popup {
                    case .models: SpeechModelsPopup(models: dictation.models)
                    case .takes: DictationTakesPopup(takes: dictation.takes, vocabulary: dictation.vocabulary, models: dictation.models)
                    }
                }
                .environment(\.blockRowRule, false).pilotSheet()
            }
            .onChange(of: landing?.place, initial: true) {
                guard let landing, let popup = landing.place.flatMap(VoicePageState.Popup.init) else { return }
                state.popup = popup
                landing.landed()
            }
            .onPageLeave { (state.popup, state.picked) = (nil, false) }
    }
}

/// Read aloud's key, speed and whether it pauses media (Q282), Kokoro's download (Q264), then its voice as a list (Sven
/// Q219, Q238): Automatic first, Kokoro's voices once downloaded, then per language the installed Premium and Enhanced
/// voices and the Enhanced voices still to download, ▶ on each to hear it, each voice once, the Mac's own languages first
/// and the rest behind More languages, English's other accents and Kokoro's lower-graded voices behind their own More,
/// Sven's Personal Voice behind macOS's ask (hidden where the Mac has none, Q220), and the way to the free Premium voices,
/// which only System Settings downloads.
struct ReadAloudBlock: View {
    @Environment(\.ink) private var ink
    @Bindable var speech: ReadAloudSettings
    var kokoro: KokoroModel = .shared
    /// The Mac's own languages' voices and the Personal Voice; the rest, behind More languages (SpeechVoice.sections).
    let mine: [SpeechVoice.Section]
    let rest: [SpeechVoice.Section]
    @State private var previewing: String?
    @State private var unfolded = false
    /// The voices, closed until opened (Sven, 2026-11-11, after 2276: the long list behind a toggle).
    @State private var voicesOpen = false
    /// The sections whose More is open, by heading.
    @State private var opened: Set<String> = []
    static let kokoroInfo = "These voices are made by a neural network on this Mac, and they sound much more natural than Apple's. Nothing you "
        + "read leaves your Mac. Once downloaded, Automatic reads English in Kokoro's best voice. Apple's voices read other languages, "
        + "and English too if Kokoro can't."

    static let pauseMediaInfo = "Pauses your music or video when the reading starts, and plays it again when it ends or you stop it. "
        + "It works with the app shown under Now Playing in Control Centre."

    /// Accessibility › Spoken Content, where System voice › Manage Voices downloads Premium and Enhanced voices.
    static let moreVoices = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent")!

    var body: some View {
        let others = rest.reduce(0) { $0 + $1.voices.count }
        KitBlock {
            BlockRow(first: true) {
                HStack(spacing: 6) { Text("Read selected text aloud"); InfoMark(text: "Reads out the text you have selected, in any app.") }.frame(maxWidth: .infinity, alignment: .leading)
                BindKey(action: ReadAloud.id)
            }
            BlockRow {
                HStack(spacing: 6) { Text("Speed"); InfoMark(text: "How fast the voice reads, for every voice you pick.") }.frame(maxWidth: .infinity, alignment: .leading)
                KitSlider(value: $speech.rate, range: ReadAloudSettings.rates, step: 0.05, label: "Read aloud speed")
            }
            .landingRing(ReadAloudSettings.rateKey)
            SwitchRow(title: "Pause media while reading aloud", info: Self.pauseMediaInfo, key: ReadAloudSettings.mediaKey, isOn: $speech.pausesMedia)
            KokoroRow(model: kokoro)
            voicesToggle.landingRing(ReadAloudSettings.voiceKey)
            if voicesOpen { voices(others) }
            betterVoices
        }
        // Kokoro's ▶ lines are made while the voices show, never at idle.
        .onPageArrive { if voicesOpen { kokoro.renderSamples(true) } }
        .onChange(of: voicesOpen) { kokoro.renderSamples(voicesOpen) }
        .onPageLeave {
            kokoro.renderSamples(false)
            if previewing != nil { ReadAloud.shared.stop() }
        }
    }

    private var betterVoices: some View {
        BlockRow {
            Image(systemName: "arrow.down.circle").foregroundStyle(ink.muted).frame(width: 18).accessibilityHidden(true)
            TitledText(title: Text("Get better voices"), detail: "Premium and Enhanced voices are free downloads in System Settings › Accessibility › Spoken Content")
                .padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
            Button { NSWorkspace.shared.open(Self.moreVoices) } label: { Chip(text: "Open", symbol: "arrow.up.right") }
                .buttonStyle(.kitPress).help("Opens System Settings › Accessibility › Spoken Content")
        }
    }

    /// The toggle over the voices, the one picked beside it.
    private var voicesToggle: some View {
        disclosure("Voices", open: voicesOpen, trailing: pickedVoice) { withAnimation(Kit.change) { voicesOpen.toggle() } }
    }

    /// The voice picked, by its name: Automatic, or one of the listed.
    private var pickedVoice: String {
        guard !speech.voiceID.isEmpty else { return "Automatic" }
        let all = (mine + rest).lazy.flatMap { $0.voices + $0.more }
        return all.first { $0.id == speech.voiceID }?.shortName ?? speech.voiceID
    }

    /// Automatic, each language's voices, the other languages behind their own More, and the Personal Voice.
    @ViewBuilder private func voices(_ others: Int) -> some View {
            BlockRow {
                pick("") {
                    TitledText(title: Text("Automatic"), detail: kokoro.isReady ? "Uses Kokoro for English, or else the best voice for the language of the text"
                               : "Uses the best voice for the language of the text").padding(.vertical, 4)
                }
            }
            languages(mine)
            if others > 0 {
                more("languages", count: others, open: unfolded) { unfolded.toggle() }
                if unfolded { languages(rest) }
            }
            if speech.personal != .unsupported { personal }
    }

    /// Each language's heading, then its voices.
    @ViewBuilder private func languages(_ sections: [SpeechVoice.Section]) -> some View {
        ForEach(sections, id: \.heading) { section in
            BlockRow {
                Text(section.heading.isEmpty ? "YOURS" : section.heading.uppercased()).font(ink.ui(11, .semibold)).foregroundStyle(ink.muted)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(section.voices, id: \.id) { voice in row(voice) }
            if !section.more.isEmpty {
                let open = opened.contains(section.heading)
                more(section.heading == SpeechVoice.kokoroHeading ? "Kokoro voices" : "accents", count: section.more.count, open: open) {
                    if open { opened.remove(section.heading) } else { opened.insert(section.heading) }
                }
                if open { ForEach(section.more, id: \.id) { voice in row(voice) } }
            }
        }
    }

    /// A disclosure row: More <what> (n voices), Fewer <what> once open.
    private func more(_ what: String, count: Int, open: Bool, toggle: @escaping () -> Void) -> some View {
        disclosure(open ? "Fewer \(what)" : "More \(what) (\(count) \(count == 1 ? "voice" : "voices"))", open: open, toggle: toggle)
    }

    /// A row that opens or closes what is under it: its chevron and words, and `trailing` at the far edge.
    private func disclosure(_ title: String, open: Bool, trailing: String? = nil, toggle: @escaping () -> Void) -> some View {
        BlockRow {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold))
                    Text(title)
                }
                .foregroundStyle(ink.link).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(open ? .isSelected : [])
            Spacer()
            if let trailing { Text(trailing).foregroundStyle(ink.muted).lineLimit(1) }
        }
    }

    @ViewBuilder private func row(_ voice: SpeechVoice) -> some View {
        if voice.isBest { installed(voice) } else { download(voice) }
    }

    /// A voice still to download: its Enhanced version is in System Settings, which alone downloads voices; ▶ plays the
    /// compact copy macOS already has.
    private func download(_ voice: SpeechVoice) -> some View {
        BlockRow {
            Image(systemName: "arrow.down.circle").foregroundStyle(ink.muted).frame(width: 18).accessibilityHidden(true)
            Text(voice.shortName).foregroundStyle(ink.muted)
            Chip(text: "Enhanced")
            Text(voice.place).foregroundStyle(ink.muted).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Button { NSWorkspace.shared.open(Self.moreVoices) } label: { Chip(text: "Get", symbol: "arrow.up.right") }
                .buttonStyle(.kitPress).help("Download \(voice.shortName) (Enhanced) in System Settings › Accessibility › Spoken Content")
            hear(voice)
        }
    }

    private func installed(_ voice: SpeechVoice) -> some View {
        BlockRow {
            pick(voice.id) {
                Text(voice.shortName)
                if let tier = voice.tier { Chip(text: tier) }
                Text(voice.place).foregroundStyle(ink.muted).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
            hear(voice)
        }
    }

    /// ▶ on every voice row: a line in that voice; again, or another ▶, stops it.
    private func hear(_ voice: SpeechVoice) -> some View {
        let playing = previewing == voice.id
        return Button {
            if playing { return ReadAloud.shared.stop() }
            ReadAloud.shared.preview(voice) { if previewing == voice.id { previewing = nil } }
            previewing = voice.id
        } label: {
            Image(systemName: playing ? "stop.circle.fill" : "play.circle").font(.system(size: 18))
                .foregroundStyle(playing ? ink.accentInk : ink.muted).contentShape(.rect)
        }
        .buttonStyle(.plain).help(playing ? "Stop" : "Hear \(voice.shortName)").accessibilityLabel(playing ? "Stop" : "Hear \(voice.shortName)")
    }

    /// A row that picks `id` (empty: Automatic) when clicked, its tick lit while picked.
    private func pick(_ id: String, @ViewBuilder label: () -> some View) -> some View {
        let on = speech.voiceID == id
        return Button { speech.voiceID = id } label: {
            HStack(spacing: 10) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? ink.accentInk : ink.muted).frame(width: 18)
                label()
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }

    private var personal: some View {
        BlockRow {
            Image(systemName: "person.wave.2").foregroundStyle(ink.muted).frame(width: 18).accessibilityHidden(true)
            let detail = switch speech.personal {
            case .denied: "Not allowed. You can change this in System Settings › Privacy & Security › Personal Voice"
            case .allowed: "Allowed. Once you make one in Accessibility › Personal Voice, it shows in the list under Yours"
            default: "macOS asks you once before Pilot can read in your voice"
            }
            TitledText(title: Text("Your Personal Voice"), detail: detail).padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
            if speech.personal == .notAsked {
                Button { speech.askPersonal() } label: { Chip(text: "Allow") }.buttonStyle(.kitPress)
            }
        }
    }
}

/// Kokoro's model (Q264): its size and credit before the download, the download's progress, the one-time preparing, then
/// on this Mac with Remove, as Voice › Dictation's speech models.
struct KokoroRow: View {
    @Environment(\.ink) private var ink
    let model: KokoroModel

    var body: some View {
        BlockRow {
            Image(systemName: "waveform").foregroundStyle(ink.muted).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) { Text("Kokoro neural voices"); InfoMark(text: ReadAloudBlock.kokoroInfo) }
                FinePrint(text: "\(KokoroModel.note) · \(KokoroModel.size)")
            }
            .padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
            ModelStateControls(state: model.state, name: "Kokoro", size: KokoroModel.size, download: model.download, cancel: model.cancel) {
                Chip(text: "on this Mac")
                Button("Remove") { model.remove() }.buttonStyle(.pilot).accessibilityLabel("Remove Kokoro")
            }
        }
        ModelFailureRow(state: model.state)
    }
}
