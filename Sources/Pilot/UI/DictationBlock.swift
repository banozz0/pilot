import AVFoundation
import PilotCore
import SwiftUI

/// Voice › Dictation (Q144; Q452: Pilot's own alone): since pilot-ui-redesign T18 (S1 B, shot 1b) one row per simple
/// feature: the two binds and the dictation key, the speech model in use, Copy and Pause as one switch each, and the
/// microphone grant. Every speech model (SpeechModelsBlock) is on Voice's More; what shows while you speak
/// (DictationShowsBlock) sits under this block on the front (Sven, 2026-11-23). Each setting's row is tagged with its
/// `pilot` key for the search's landing ring (T6).
struct DictationBlock: View {
    @Environment(Engine.self) private var engine: Engine?
    var dictation: PilotDictation = .shared
    var microphone: MicrophoneGrant = .shared

    static let note = "\(SmallTool.dictation.what) Press a key and speak. "
        + "If you show Status lights in the top bar, its microphone light is on while Pilot listens."

    var body: some View {
        KitBlock(title: "Dictation", symbol: "waveform", note: Self.note) { ExtraSwitch(tool: .dictation) } content: {
            BlockRow(first: true) { HStack(spacing: 6) { Text("Dictate with a press"); InfoMark(text: "Press once to start dictating and again to stop.") }.frame(maxWidth: .infinity, alignment: .leading); BindKey(action: DictationModule.toggleID) }
            BlockRow { HStack(spacing: 6) { Text("Dictate while held"); InfoMark(text: "Pilot listens while you hold the key, and stops when you let go.") }.frame(maxWidth: .infinity, alignment: .leading); BindKey(action: DictationModule.holdID) }
            if let settings = engine?.settings { DictationKeyRows(settings: settings) }
            let models = dictation.models
            // The model in use, or the first to download while none is on this Mac; the others are on More.
            if let shown = models.active ?? models.offered.first {
                SpeechModelFrontRow(model: shown, inUse: models.active === shown).landingRing(SpeechModels.key)
            }
            DictationSwitchRows(pilot: dictation)
            foot(models)
        }
    }

    /// The block's foot: the microphone grant and what dictation does with what you say.
    @ViewBuilder private func foot(_ models: SpeechModels) -> some View {
        MicrophoneRow(microphone: microphone)
        BlockRow {
            FinePrint(text: "Pilot records only while you dictate. \(models.active?.choice.name ?? "The speech model") writes it down on this Mac, "
                      + "and Pilot types it where your cursor is. Nothing leaves your Mac\(dictation.asksAI ? " unless you ask for a rewrite" : ""). The other speech models are on More.").frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The front's speech model: the one in use, or while none is on this Mac the first to download, with its download's
/// progress; Use, Remove and the other models are on More (SpeechModelsBlock).
private struct SpeechModelFrontRow: View {
    @Environment(\.ink) private var ink
    let model: SpeechModel
    let inUse: Bool

    var body: some View {
        let choice = model.choice
        BlockRow {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Speech model")
                    InfoMark(text: "This model writes down what you say, on this Mac. You can download, switch or remove models on More.")
                }
                FinePrint(text: inUse ? "\(choice.name), \(choice.note)" : "\(choice.name), \(choice.size), \(choice.note)")
            }
            .padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
            ModelStateControls(state: model.state, name: choice.name, size: choice.size, download: model.download, cancel: model.cancel) {
                if inUse { Chip(text: "in use") } else { Chip(text: "on this Mac") }
            }
        }
        ModelFailureRow(state: model.state)
    }
}

/// Voice's More: every speech model, each downloaded, used and removed on its own (pilot-ui-redesign T18).
struct SpeechModelsBlock: View {
    var dictation: PilotDictation = .shared

    static let note = "Each runs on this Mac. Download one to use it; the one in use writes down what you say."

    var body: some View {
        let models = dictation.models
        KitBlock(title: AppSection.voiceModels.title, symbol: "cpu", note: Self.note) {
            ForEach(Array(models.offered.enumerated()), id: \.element.choice) { i, model in
                SpeechModelRow(model: model, models: models, first: i == 0)
            }
        }
    }
}

/// Voice's Dictation on screen, under Dictation on its front: what shows while you speak and where, over its preview, and
/// the waveform's colour (Sven, 2026-11-23).
struct DictationShowsBlock: View {
    @Environment(Engine.self) private var engine: Engine?
    var dictation: PilotDictation = .shared

    var body: some View {
        let topBarOn = engine?.topBar.isOn ?? false
        KitBlock(title: AppSection.voiceShows.title, symbol: "rectangle.bottomthird.inset.filled") {
            // What shows while you speak, over the rows that set it (simplify-pages T27).
            DictationPreview(setup: dictation.setup(topBarOn: topBarOn)).padding(.vertical, 10)
            PilotDictationRows(pilot: dictation, topBarOn: topBarOn)
        }
    }
}

/// Voice's Dictation on screen preview (simplify-pages T27, the prototype's pill): a screen in small (MiniDesktop) with a take where
/// the take's own Setup puts it: its popup (the pill or the tiny wave at the foot, or the bubble by a text cursor), a slot in
/// the top bar at Position, or both (the popup alone while the top bar is off, as a take falls back), the words beside a
/// smaller waveform at Words, in the Waveform colour; the popups' own parts and spacing (DictationCircle, DictationWave,
/// DictationPill's), so it looks as it will.
struct DictationPreview: View {
    @Environment(\.ink) private var ink
    @Environment(\.style) private var style
    let setup: DictationOverlay.Setup

    /// A take's levels, as a voice draws them.
    private static let levels: [Double] = [0.3, 0.7, 0.45, 0.9, 0.55, 0.2, 0.8, 0.5, 1, 0.35, 0.7, 0.25, 0.85, 0.45, 0.6, 0.4, 0.75, 0.3]

    var body: some View {
        // The window stands clear of the bar's strip.
        MiniDesktop(windows: ["Notes"], outer: 20, focused: nil)
            .overlay(alignment: .top) { if setup.inBar { bar } }
            .overlay(alignment: setup.popup == .cursor ? .topLeading : .bottom) { if setup.inPopup { popup } }
            .frame(height: 96)
            .animation(Kit.change, value: setup)
    }

    private func wave(_ bars: Int, plain: Color) -> some View {
        DictationWave(levels: Array(Self.levels.prefix(bars)), colour: setup.waveColour(plain: plain)).scaleEffect(0.8)
    }

    @ViewBuilder private var popup: some View {
        switch setup.popup {
        case .pill: pill.padding(.bottom, 8)
        case .cursor: bubble.padding(.leading, 150).padding(.top, 36)
        case .tiny:
            DictationWave(levels: Array(Self.levels.prefix(DictationOverlay.tinyBars)), colour: setup.waveColour(plain: DictationWave.white), tiny: true)
                .frame(width: 58, height: 18).dictationSurface(RoundedRectangle(cornerRadius: 9, style: .continuous), shadow: false).padding(.bottom, 10)
        }
    }

    /// The text cursor at the end of a line, and the bubble under it.
    private var bubble: some View {
        VStack(alignment: .leading, spacing: 4) {
            Capsule().fill(ink.accent).frame(width: 1.5, height: 11).padding(.leading, 9)
            HStack(spacing: 8) {
                Text("Meet at seven").font(ink.ui(10, .medium)).foregroundStyle(.white).lineLimit(1)
                wave(DictationOverlay.bubbleBars, plain: DictationWave.white)
                HStack(spacing: 4) { DictationCircle(symbol: "xmark", light: false, size: 14); DictationCircle(symbol: "checkmark", light: true, size: 14) }
            }
            .padding(.leading, 10).padding(.trailing, 6).frame(height: 26)
            .dictationSurface(RoundedRectangle(cornerRadius: 10, style: .continuous), shadow: false)
        }
    }

    private var pill: some View {
        HStack(spacing: 8) {
            DictationCircle(symbol: "xmark", light: false)
            if setup.words { Text("Meet at seven").font(ink.ui(10, .medium)).foregroundStyle(.white).lineLimit(1) }
            wave(setup.words ? DictationOverlay.wordsBars : DictationOverlay.bars, plain: DictationWave.white)
            DictationCircle(symbol: "checkmark", light: true)
        }
        .padding(.horizontal, 6).frame(height: 30)
        .dictationSurface(Capsule())
    }

    /// Pilot's top bar in small, the take at Position.
    private var bar: some View {
        HStack(spacing: 0) {
            if setup.barSide != .left { Spacer() }
            HStack(spacing: 4) {
                wave(DictationOverlay.topBarBars, plain: BarMetrics.glyphInk(style))
                if setup.words { Text("Meet at seven").font(ink.ui(8.5)).foregroundStyle(ink.text).lineLimit(1) }
            }
            if setup.barSide != .right { Spacer() }
        }
        .padding(.horizontal, 10).frame(height: 16).frame(maxWidth: .infinity).background(ink.surface)
    }
}

/// Pilot's own dictation on Voice's front: what shows while Sven speaks and where, and the waveform's colour.
private struct PilotDictationRows: View {
    @Bindable var pilot: PilotDictation
    /// Pilot's top bar is on: off, Top bar falls back to the popup and the row says so.
    let topBarOn: Bool

    static let whileSpeakingInfo = "Waveform shows how loud your voice is. Words also shows what you say as you say it, "
        + "in a wider pill, or on one line in the top bar when there is space. Those words are a quick preview. The speech model "
        + "writes the final text when you stop."
    static let showInInfo = "The popup floats over your windows, with ✕ and ✓. In the top bar, dictation shows where Position says: "
        + "click it to finish, or press Esc to cancel. Both shows the two at once."
    static let popupInfo = "Pill sits at the bottom of the screen. Beside cursor shows your words right where you are typing. Tiny wave is a "
        + "small waveform at the bottom of the screen, with no words. Point at it to see ✕ and ✓."
    static let cursorNote = "This works in apps that tell Pilot where your text cursor is, like Notes. Ghostex and terminals don't, so there you "
        + "see the pill."
    static let positionInfo = "Left is next to Pilot's mark, and Right is just before the status items. Centre is after the items in the "
        + "middle of the bar, which move aside while it shows."
    static let colourInfo = "Plain is white on the pill, and the colour of the bar's own text in the top bar. Theme is your theme's "
        + "accent colour. Custom is a colour you pick."
    var body: some View {
        let setup = pilot.setup(topBarOn: topBarOn)
        BlockRow {
            HStack(spacing: 6) { Text("Show it in"); InfoMark(text: Self.showInInfo) }.frame(maxWidth: .infinity, alignment: .leading)
            Segments(selection: $pilot.showIn, options: PilotDictation.ShowIn.allCases.map { ($0, $0.label) }, label: "Show it in")
        }
        .landingRing(PilotDictation.showInKey)
        if setup.inPopup {
            BlockRow {
                HStack(spacing: 6) { Text("Popup"); InfoMark(text: Self.popupInfo) }.frame(maxWidth: .infinity, alignment: .leading)
                Segments(selection: $pilot.popup, options: PilotDictation.Popup.allCases.map { ($0, $0.label) }, label: "Popup")
            }
            .landingRing(PilotDictation.popupKey)
            if pilot.popup == .cursor { BlockRow { FinePrint(text: Self.cursorNote).frame(maxWidth: .infinity, alignment: .leading) } }
        }
        if pilot.showIn != .pill {
            BlockRow {
                HStack(spacing: 6) { Text("Position"); InfoMark(text: Self.positionInfo) }.frame(maxWidth: .infinity, alignment: .leading)
                Segments(selection: $pilot.barSide, options: [(TopBarSide.left, "Left"), (.centre, "Centre"), (.right, "Right")],
                         label: "Position in the top bar")
            }
            .landingRing(PilotDictation.barSideKey)
        }
        if pilot.showIn != .pill && !topBarOn {
            BlockRow {
                FinePrint(text: "Pilot's top bar is off, so dictation shows in the popup. Turn the top bar on in Menu bar.")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // Beside cursor always shows words and the tiny wave never does: the row is for the pill and the bar.
        if setup.inBar || pilot.popup == .pill {
            BlockRow {
                HStack(spacing: 6) { Text("While you speak"); InfoMark(text: Self.whileSpeakingInfo) }.frame(maxWidth: .infinity, alignment: .leading)
                Segments(selection: $pilot.whileSpeaking, options: PilotDictation.WhileSpeaking.allCases.map { ($0, $0.label) },
                         label: "While you speak")
            }
            .landingRing(PilotDictation.whileSpeakingKey)
        }
        BlockRow {
            HStack(spacing: 6) { Text("Waveform colour"); InfoMark(text: Self.colourInfo) }.frame(maxWidth: .infinity, alignment: .leading)
            ColourChoicePicker(choice: $pilot.waveColour, theme: Look.shared.theme.accent, label: "Waveform colour", plain: "Plain")
        }
        .landingRing(PilotDictation.waveColourKey)
    }
}

/// Dictation's switches on the front, one row each: whether the words stay on the clipboard, whether a take pauses what is
/// playing, what it does to other sound, and whether his words are cleaned up, fixed by voice and rewritten by an AI when he asks.
struct DictationSwitchRows: View {
    @Bindable var pilot: PilotDictation

    static let copyInfo = "Keeps your words on the clipboard after they are typed. When this is off, your clipboard stays as it was. "
        + "If you switch to another app before Pilot types them, your words are copied either way, so you don't lose them."

    static let pauseMediaInfo = "Pauses your music or video when you start dictating, and plays it again when you stop. It works with the app "
        + "shown under Now Playing in Control Centre. To turn down a game or another browser tab, use Other sound."

    static let cleanUpInfo = "Takes out ums and repeats, and keeps only your correction when you say “2, no wait, 4”. It also writes "
        + "symbols, email addresses and links the way they are typed, starts a new line when you say “new line”, and types what you copied "
        + "where you say “my clipboard”. If it misses an email address, say “at sign” instead of “at”. "
        + "Your exact words stay in Recent takes, on More. English only."

    static let fixByVoiceInfo = "Say “correct what I just said with Tuesday” to change your last take, or “scratch that” to drop it. "
        + "When Pilot can't change it safely, it copies the fixed text instead. English only."

    var body: some View {
        BlockRow {
            Toggle("Copy to clipboard", isOn: $pilot.copiesText).toggleStyle(.pilotSwitchRow(info: Self.copyInfo))
        }
        .landingRing(PilotDictation.copyKey)
        BlockRow {
            Toggle("Pause media while dictating", isOn: $pilot.pausesMedia).toggleStyle(.pilotSwitchRow(info: Self.pauseMediaInfo))
        }
        .landingRing(PilotDictation.pauseMediaKey)
        OtherSoundRow(pilot: pilot)
        BlockRow {
            Toggle("Clean up what I say", isOn: $pilot.cleansUp).toggleStyle(.pilotSwitchRow(info: Self.cleanUpInfo))
        }
        .landingRing(PilotDictation.cleanUpKey)
        BlockRow {
            Toggle("Fix by voice", isOn: $pilot.fixesByVoice).toggleStyle(.pilotSwitchRow(info: Self.fixByVoiceInfo))
        }
        .landingRing(PilotDictation.fixByVoiceKey)
        AskAIRow(pilot: pilot)
    }
}

/// What a take does to the Mac's other sound, and a line when the output in use takes no volume from an app.
struct OtherSoundRow: View {
    @Bindable var pilot: PilotDictation
    /// What the output in use lets an app change; read as the row shows and as the pick changes.
    var output: @MainActor () -> (volume: Bool, mute: Bool) = {
        let audio = CoreAudioSystem()
        guard let id = audio.defaultDevice(.output) else { return (false, false) }
        return (audio.volume(id, .output)?.settable == true, audio.muted(id, .output) != nil)
    }
    @State private var fixed = false

    static let info = "Turns down or mutes everything your Mac plays while you talk, like a game, a video or another browser tab. "
        + "The volume comes back when you stop. It stays as it is while another app is using your microphone, so you never miss "
        + "what someone says in a call. If you change the volume while you talk, your change is kept."
    static let fixedVolume = "Apps can't change the volume of the speakers you're using now, so other sound stays as it is."

    var body: some View {
        BlockRow {
            HStack(spacing: 6) { Text("Other sound"); InfoMark(text: Self.info) }.frame(maxWidth: .infinity, alignment: .leading)
            Segments(selection: $pilot.otherSound, options: PilotDictation.OtherSound.allCases.map { ($0, $0.label) }, label: "Other sound")
        }
        .landingRing(PilotDictation.otherSoundKey)
        .onFirstShown { look() }
        .onChange(of: pilot.otherSound) { look() }
        if fixed { BlockRow { FinePrint(text: Self.fixedVolume).frame(maxWidth: .infinity, alignment: .leading) } }
    }

    private func look() {
        guard pilot.otherSound != .leave else { return fixed = false }
        let can = output()
        fixed = !can.volume && !(pilot.otherSound == .mute && can.mute)
    }
}

/// Rewrite by voice, and who gets his words when he asks: the AI on AI › Setup and its fallback, or that none is set up.
struct AskAIRow: View {
    @Bindable var pilot: PilotDictation
    var ai: AISettings = .shared

    static let info = "Ask an AI to change what you dictated. End with “rewrite what I just said, shorter” or “turn what I just said "
        + "into a prompt”, and Pilot types the AI's text instead of yours. If you press ✕ or Esc, or it fails, your own words are typed.\n\n"
        + "Say it on its own to change your last take, up to ten minutes later. Say “the selected text” to change what you have selected. "
        + "When Pilot can't change it in place, it copies the new text. If you press ✕ or Esc, or it fails, nothing changes.\n\n"
        + "When this is off, these sentences are typed like any others."
    static let noAI = "No AI is set up, so nothing is rewritten. Set one up in AI › Setup."

    static func recipients(_ ai: AISettings) -> String {
        "Only when you ask, your words go to \(ai.recipient(ai.provider))."
            + (ai.fallbackInUse.map { " If it \(AIFallback.when), they go to \(ai.recipient($0))." } ?? "")
    }

    var body: some View {
        BlockRow {
            Toggle("Rewrite by voice", isOn: $pilot.asksAI).toggleStyle(.pilotSwitchRow(info: Self.info))
        }
        .landingRing(PilotDictation.askAIKey)
        .onFirstShown { if ai.provider.command != nil, ai.status(ai.provider) == .checking { Task { await ai.refreshCLI(ai.provider) } } }
        if pilot.asksAI {
            BlockRow { FinePrint(text: AIPage.ready(ai) ? Self.recipients(ai) : Self.noAI).frame(maxWidth: .infinity, alignment: .leading) }
        }
    }
}

/// The one key that alone dictates (Q224): picked from the keys that are no Hyper key, then tapped or held.
private struct DictationKeyRows: View {
    @Bindable var settings: PilotSettings

    static let info = "Tap the key by itself to start dictating and tap it again to stop, or hold it while you talk. "
        + "Pressed with another key or a click it stays a normal modifier, so your Control shortcuts work as before."

    var body: some View {
        let offered = DictationKey.offered(layerKeys: settings.layerKeys)
        BlockRow {
            Text("Dictation key")
            InfoMark(text: Self.info)
            Spacer()
            Picker("Dictation key", selection: $settings.dictationKey) {
                ForEach(offered, id: \.self) { Text($0.label).tag($0) }
                // Picked before it became a Hyper key: shown, but Hyper has it.
                if !offered.contains(settings.dictationKey) { Text("\(settings.dictationKey.label) (a Hyper key now)").tag(settings.dictationKey) }
            }
            .labelsHidden().fixedSize()
        }
        .landingRing(PilotSettings.dictationKeyKey)
        if settings.dictationKey != .off {
            BlockRow {
                Text("Dictation key mode").frame(maxWidth: .infinity, alignment: .leading)
                Segments(selection: $settings.dictationKeyMode, options: DictationKeyMode.allCases.map { ($0, $0.label) },
                         label: "Dictation key mode")
            }
            .landingRing(PilotSettings.dictationKeyModeKey)
        }
    }
}

/// One speech model: its size and what sets it apart before the download, the download's progress, the one-time
/// preparing, then In use or Use, and Remove. A model that replaced another (Parakeet Ultra, 1.0.2, Q719) says while
/// dictation still uses the old one's files, and once it no longer does, offers to remove them: never on its own.
struct SpeechModelRow: View {
    @Environment(\.ink) private var ink
    let model: SpeechModel
    let models: SpeechModels
    /// The first row of its block.
    var first = false

    var body: some View {
        let choice = model.choice, old = choice.replaces.map(models.model)
        BlockRow(first: first) {
            VStack(alignment: .leading, spacing: 2) {
                Text(choice.name)
                FinePrint(text: "\(choice.size), \(choice.note)")
                if let old, models.active === old { FinePrint(text: "Until it is downloaded, dictation uses your \(old.choice.name) files.") }
            }
            .padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
            ModelStateControls(state: model.state, name: choice.name, size: choice.size, download: model.download, cancel: model.cancel) {
                if models.active === model { Chip(text: "in use") }
                else { Button("Use") { models.pick = choice }.buttonStyle(.pilot).accessibilityLabel("Use \(choice.name)") }
                Button("Remove") { models.remove(choice) }.buttonStyle(.pilot).accessibilityLabel("Remove \(choice.name)")
            }
        }
        ModelFailureRow(state: model.state)
        // Measured only while the row shows: a walk of the old folder.
        if let old, old.hasFiles, models.active !== old, let megabytes = SpeechModel.megabytes(old.folder) {
            BlockRow {
                FinePrint(text: "\(old.choice.name), the model \(choice.name) replaced, is still on this Mac.").frame(maxWidth: .infinity, alignment: .leading)
                Button("Remove the old v3 files (\(megabytes) MB)") { models.remove(old.choice) }.buttonStyle(.pilot)
            }
        }
    }
}

/// A downloaded model's controls, as each row ends: Download with its size, the download's progress, the one-time
/// preparing, `ready` once it is on disk, or Try again. Speech models and Read aloud's Kokoro share them.
struct ModelStateControls<Ready: View>: View {
    @Environment(\.ink) private var ink
    let state: SpeechModel.State
    let name: String
    let size: String
    let download: () -> Void
    let cancel: () -> Void
    @ViewBuilder let ready: () -> Ready

    var body: some View {
        switch state {
        case .absent: Button("Download \(size)", action: download).buttonStyle(.pilot).accessibilityLabel("Download \(name)")
        case .downloading(let fraction):
            ProgressView(value: fraction).frame(width: 120).accessibilityLabel("Downloading \(name)")
            Text("\(Int(fraction * 100)) %").font(ink.ui(12)).foregroundStyle(ink.muted).monospacedDigit()
            Button("Cancel", action: cancel).buttonStyle(.pilot)
        case .preparing:
            ProgressView().controlSize(.small)
            Text("Preparing, once").font(ink.ui(12)).foregroundStyle(ink.muted)
            Button("Cancel", action: cancel).buttonStyle(.pilot)
        case .ready: ready()
        case .failed: Button("Try again", action: download).buttonStyle(.pilot)
        }
    }
}

/// Why a model's download failed, on a row of its own under it.
struct ModelFailureRow: View {
    @Environment(\.ink) private var ink
    let state: SpeechModel.State

    var body: some View {
        if case .failed(let reason) = state { BlockRow { FinePrint(text: reason, color: ink.red).frame(maxWidth: .infinity, alignment: .leading) } }
    }
}

/// The microphone grant with its fix: Allow asks macOS once; answered no, Open Settings shows the Privacy pane.
struct MicrophoneRow: View {
    @Environment(\.ink) private var ink
    var microphone: MicrophoneGrant = .shared

    var body: some View {
        BlockRow {
            Text("Microphone")
            InfoMark(text: "Pilot uses it to hear you when you dictate, and to record your voice in a screen recording.")
            Spacer()
            switch microphone.status {
            case .authorized: Chip(text: "granted")
            case .notDetermined: Button("Allow") { Task { await microphone.ask() } }.buttonStyle(.pilot)
            case nil: Chip(text: "…")
            default: Button("Open Settings") { MicrophoneGrant.openSettings() }.buttonStyle(.pilot)
            }
        }
        .onFirstShown { microphone.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in microphone.refresh() }
    }
}
