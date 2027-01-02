import AppKit
import PilotCore
import SwiftUI

/// Where things stand on Voice's screen: a Notes window being typed in, the take over it or in the bar, and the picked take's
/// settings. The scene, the presses over it and the settings card all go by it.
@MainActor
struct VoiceLayout {
    static let bar: CGFloat = 30, edge: CGFloat = 16
    private static let widest: CGFloat = 570
    let setup: DictationOverlay.Setup
    let size: CGSize
    let picked: Bool
    /// How tall the picked take's settings are.
    let card: CGFloat

    init(_ state: VoicePageState, _ setup: DictationOverlay.Setup) {
        (self.setup, size, picked, card) = (setup, state.size, state.picked, state.card)
    }

    private var inText: Bool { setup.inPopup && setup.popup == .cursor }
    private var atFoot: Bool { setup.inPopup && setup.popup != .cursor }

    var scale: CGFloat { min(setup.popup == .tiny ? 1.75 : 1.6, max(0.5, (size.width - Self.edge * 4) / DictationWordsPill.width)) }
    /// The popup as it stands on a real screen.
    private var natural: CGSize {
        switch setup.popup {
        case .cursor: DictationBubble.size
        case .tiny: DictationTinyWave.size
        case .pill: setup.words ? CGSize(width: DictationWordsPill.width, height: DictationWordsPill.height) : DictationPill.size
        }
    }
    /// What is seen of it: the bubble keeps room for a second line, and this take has one.
    var shown: CGRect {
        guard inText else { return take }
        return CGRect(origin: take.origin, size: CGSize(width: take.width, height: take.height * DictationBubble.oneLine / DictationBubble.size.height))
    }
    var corner: CGFloat { setup.popup == .cursor ? 13 * scale : setup.popup == .tiny ? 10 * scale : take.height / 2 }

    var window: CGRect {
        let wide = min(picked ? 620 : 680, size.width - Self.edge * 4), x = ((size.width - wide) / 2).rounded()
        // Only the bar shows the take: its settings hang from the bar, the window under them.
        if picked, !setup.inPopup { return CGRect(x: x, y: cardFrame.maxY + Self.edge, width: wide, height: max(120, size.height - cardFrame.maxY - Self.edge * 3)) }
        let top: CGFloat = picked ? 64 : min(96, size.height * 0.13)
        let foot = picked ? cardFrame.minY - 20 : atFoot ? take.minY - 40 : size.height - 60
        return CGRect(x: x, y: top, width: wide, height: max(120, min(picked && atFoot ? 264 : 340, foot - top)))
    }
    /// The window's words: their left edge, where its title starts, and the lines under it that there is room for.
    var inset: CGPoint { picked ? CGPoint(x: 40, y: 64) : CGPoint(x: 40, y: 74) }
    var lines: Int { picked ? 1 : max(1, min(3, Int((window.height - inset.y - 52 - (inText ? 130 : 46)) / 36))) }
    var caret: CGPoint { CGPoint(x: window.minX + inset.x, y: window.minY + inset.y + 52 + CGFloat(lines) * 36) }

    /// The popup on the screen; zero while only the bar shows the take.
    var take: CGRect {
        guard setup.inPopup else { return .zero }
        let real = natural, size = CGSize(width: real.width * scale, height: real.height * scale)
        if inText {
            let scaled = min(scale, (window.width - 24) / real.width)
            return CGRect(x: caret.x - DictationBubble.inset * scaled, y: caret.y + 34, width: size.width, height: size.height)
        }
        let foot: CGFloat = picked ? 34 : min(104, self.size.height * 0.13)
        return CGRect(x: ((self.size.width - size.width) / 2).rounded(), y: (self.size.height - foot - size.height).rounded(), width: size.width, height: size.height)
    }

    /// The picked take's settings: over the popup, or hanging from the bar.
    var cardFrame: CGRect {
        let wide = min(Self.widest, size.width - Self.edge * 2), x = ((size.width - wide) / 2).rounded()
        if !setup.inPopup { return CGRect(x: x, y: Self.bar + 12, width: wide, height: card) }
        let foot: CGFloat = atFoot ? 34 + natural.height * scale + 22 : 34
        return CGRect(x: x, y: max(Self.bar + 8, size.height - foot - card), width: wide, height: card)
    }
}

/// The screen on Tools › Voice: the wallpaper, a Notes window and the take as it will show, large enough to read, with what
/// changes it beside it once it is pressed.
@MainActor
final class VoiceStage: NSView {
    /// The presses over the screen; the page writes it.
    let panel = DrawnPanel("Your screen")
    let desk = DrawnDesk(radius: 0)
    private let dictation: PilotDictation, state: VoicePageState, engine: Engine
    /// A take that never ends, in no panel of its own.
    private let overlay: DictationOverlay
    private let clip = DrawnPageView.Flipped()
    private var host: PassiveHost?, card: NSHostingView<AnyView>?
    private let sampler = StageTone()
    /// The card changed its height.
    var grew: () -> Void = {}
    var radius: CGFloat = 0 { didSet { if radius != oldValue { clip.layer?.cornerRadius = radius; needsLayout = true } } }

    init(dictation: PilotDictation, state: VoicePageState, engine: Engine) {
        (self.dictation, self.state, self.engine) = (dictation, state, engine)
        overlay = DictationOverlay(after: { _, fire in MainActor.assumeIsolated { fire() }; return Watch {} }, shows: false, setup: { [weak dictation, weak engine] in
            dictation?.setup(topBarOn: engine?.topBar.isOn == true) ?? .init()
        })
        super.init(frame: .zero)
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        clip.layer?.cornerCurve = .continuous
        clip.addSubview(desk)
        addSubview(clip)
        addSubview(panel)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not from a nib") }
    override var isFlipped: Bool { true }

    /// Before the page writes its presses: the take follows its settings, and a picked one's card is made.
    func settle(_ size: CGSize) {
        let setup = dictation.setup(topBarOn: engine.topBar.isOn)
        if setup != overlay.setup || overlay.phase == .hidden { start() }
        if state.size != size { state.size = size }
        if !state.picked {
            card?.removeFromSuperview()
            card = nil
            if state.card != 0 { state.card = 0 }
        } else if card == nil {
            let view = NSHostingView(rootView: AnyView(VoiceTakeCard(dictation: dictation, state: state, overlay: overlay) { [weak self] in
                RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { self?.grew() } }
            }
            .styled(.window).pilotWindowStyles().pilotTheme().environment(engine)))
            addSubview(view)
            card = view
        }
        guard let card else { return }
        let tall = card.fittingSize.height
        if state.card != tall { state.card = tall }
    }

    private func start() {
        overlay.started(microphone: nil, words: true)
        overlay.levels([0.3, 0.7, 0.45, 0.9, 0.55, 0.2, 0.8, 0.5, 1, 0.35, 0.7, 0.25, 0.85, 0.45, 0.6, 0.4, 0.75, 0.3])
        overlay.words("Meet at seven")
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        panel.frame = bounds
        // The clip stands a corner higher than the desk, so only the desk's lower corners are round.
        let desktop = CGRect(x: 0, y: radius, width: bounds.width, height: bounds.height)
        clip.frame = CGRect(x: 0, y: -radius, width: bounds.width, height: bounds.height + radius)
        desk.frame = desktop
        if host == nil {
            let host = PassiveHost(rootView: AnyView(VoiceScene(state: state, overlay: overlay)
                .environment(\.takesKeyboard, false).styled(.topBar).pilotTheme().environment(engine)))
            host.sizingOptions = []
            clip.addSubview(host)
            self.host = host
        }
        host?.frame = desktop
        if let card { card.frame = VoiceLayout(state, overlay.setup).cardFrame }
        if desk.still == nil { sampler.read(bounds.size, strip: Double(VoiceLayout.bar), y: 0) { [weak self] in self?.state.ground = $0 } }
    }

    /// The take, pressed to change it, and the rest of the screen, which lets go of it.
    func presses(_ style: StyleTokens, _ pick: @escaping (Bool) -> Void) -> Piece {
        let setup = overlay.setup, layout = VoiceLayout(state, setup), colors = style.colors, picked = state.picked, inBar = state.barTake
        return Piece(size: state.size) { sheet, at in
            if picked { Piece.space(layout.size.width, layout.size.height).pressed(DrawnSpot(label: "Close the popup's settings", act: { pick(false) })).put(sheet, at) }
            @MainActor func spot(_ box: CGRect, _ corner: CGFloat, _ air: CGFloat, _ label: String) {
                let ring = box.insetBy(dx: -air, dy: -air)
                Piece(size: ring.size) { sheet, at in
                    sheet.ring(CGRect(origin: at, size: ring.size), corner + air, picked ? colors.accent : colors.accentLine, picked ? 2 : 1)
                }
                .pressed(DrawnSpot(label: label, tip: picked ? nil : "Press to change it", on: picked, act: { pick(!picked) }))
                .put(sheet, CGPoint(x: at.x + ring.minX, y: at.y + ring.minY))
            }
            if setup.inPopup { spot(layout.shown, layout.corner, picked ? 5 : 7, "The popup, \(setup.popup.label)") }
            if setup.inBar, !inBar.isEmpty { spot(inBar, 6, 3, "Dictation in the top bar, \(setup.barSide.rawValue)") }
        }
    }
}

/// Pilot's top bar, a note being written and the take over them. Nothing in it is pressed: the stage's panel takes the presses.
private struct VoiceScene: View {
    @Environment(\.style) private var style
    let state: VoicePageState
    let overlay: DictationOverlay
    private nonisolated static let space = "voice-scene"

    var body: some View {
        let layout = VoiceLayout(state, overlay.setup)
        ZStack(alignment: .topLeading) {
            Color.clear
            if overlay.setup.topBarShows { bar }
            note(layout)
            if overlay.setup.inPopup {
                VoiceTakeFace(overlay: overlay, popup: overlay.setup.popup, words: overlay.setup.words, scale: layout.take.width / VoiceTakeFace.size(overlay.setup.popup, overlay.setup.words).width)
                    .offset(x: layout.take.minX, y: layout.take.minY)
            }
        }
        .frame(width: state.size.width, height: state.size.height, alignment: .topLeading)
        .coordinateSpace(.named(Self.space))
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var bar: some View {
        let setup = overlay.setup
        return SampleBar(width: state.size.width, ground: state.ground, side: setup.barSide == .left ? .left : setup.barSide == .centre ? .centre : .right) {
            if setup.inBar, setup.topBarShows { take }
        }
    }

    private var take: some View {
        DictationBarItem(overlay: overlay).fixedSize().frame(height: 24)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { state.barTake = $0 }
    }

    private func note(_ layout: VoiceLayout) -> some View {
        let window = layout.window
        return SampleWindow(app: "Notes", size: window.size) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Plan for Thursday").font(.system(size: 30, weight: .semibold)).frame(height: 38)
                Color.clear.frame(height: 14)
                ForEach(["Finish the outline, then send the draft.", "Book the train to Porto.", "Feed the sourdough."].prefix(layout.lines), id: \.self) {
                    Text($0).font(.system(size: 22)).foregroundStyle(style.color(\.text2)).frame(height: 36)
                }
                RoundedRectangle(cornerRadius: 1).fill(style.color(\.accent)).frame(width: 2, height: 26).padding(.top, 5)
            }
            .offset(x: layout.inset.x, y: layout.inset.y - SampleWindow<EmptyView>.head)
        }
        .offset(x: window.minX, y: window.minY)
    }
}

/// A take as `popup` shows it, at any size: the popups' own views, drawn larger or smaller.
private struct VoiceTakeFace: View {
    let overlay: DictationOverlay
    let popup: PilotDictation.Popup
    let words: Bool
    let scale: CGFloat

    @MainActor static func size(_ popup: PilotDictation.Popup, _ words: Bool) -> CGSize {
        switch popup {
        case .cursor: DictationBubble.size
        case .tiny: DictationTinyWave.size
        case .pill: words ? CGSize(width: DictationWordsPill.width, height: DictationWordsPill.height) : DictationPill.size
        }
    }

    var body: some View {
        let size = Self.size(popup, words)
        Group {
            switch popup {
            case .cursor: DictationBubble(overlay: overlay)
            case .tiny: DictationTinyWave(overlay: overlay).fixedSize()
            case .pill: if words { DictationWordsPill(overlay: overlay) } else { DictationPill(overlay: overlay).fixedSize() }
            }
        }
        .frame(width: size.width, height: size.height)
        .environment(\.spokenScale, max(1, scale))
        .scaleEffect(scale)
        .frame(width: size.width * scale, height: size.height * scale)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The picked take's settings: which popup, where it is in the bar, the words or the waveform alone, and its colour.
private struct VoiceTakeCard: View {
    @Environment(\.style) private var style
    @Bindable var dictation: PilotDictation
    let state: VoicePageState
    let overlay: DictationOverlay
    let grew: () -> Void

    var body: some View {
        let setup = overlay.setup
        VStack(alignment: .leading, spacing: 0) {
            if setup.inPopup {
                name("Popup", VoicePage.Info.popup).frame(height: 40)
                HStack(spacing: 12) { ForEach(PilotDictation.Popup.allCases, id: \.self) { tile($0) } }
                    .landingRing(PilotDictation.popupKey)
                if dictation.popup == .cursor { FinePrint(text: VoicePage.Info.cursor).padding(.top, 8) }
                Color.clear.frame(height: 8)
            }
            if dictation.showIn != .pill {
                row("Position", VoicePage.Info.position, PilotDictation.barSideKey) {
                    Segments(selection: $dictation.barSide, options: [(.left, "Left"), (.centre, "Centre"), (.right, "Right")], label: "Position in the top bar")
                }
            }
            if setup.inBar || dictation.popup == .pill {
                row("While you speak", VoicePage.Info.whileSpeaking, PilotDictation.whileSpeakingKey) {
                    Segments(selection: $dictation.whileSpeaking, options: [(.waveform, "Waveform"), (.words, "Words")], label: "While you speak")
                }
            }
            row("Waveform colour", VoicePage.Info.colour, PilotDictation.waveColourKey) {
                ColourChoicePicker(choice: $dictation.waveColour, theme: Look.shared.theme.accent, label: "Waveform colour", plain: "Plain")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
        .background(style.color(\.panel), in: .rect(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(style.color(\.line2)) }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in grew() }
        .environment(\.landingRing, state.ringed)
    }

    private func name(_ title: String, _ info: String) -> some View {
        HStack(spacing: 6) { Text(title).styleText(\.strong).foregroundStyle(style.color(\.text)); InfoMark(text: info) }
    }

    private func row(_ title: String, _ info: String, _ key: String, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: 12) { name(title, info); Spacer(minLength: 12); control() }.frame(minHeight: 42).landingRing(key)
    }

    private func tile(_ popup: PilotDictation.Popup) -> some View {
        let on = dictation.popup == popup, shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Button { dictation.popup = popup } label: {
            VStack(spacing: 6) {
                picture(popup).frame(height: 92).frame(maxWidth: .infinity).clipShape(shape)
                    .overlay { shape.strokeBorder(style.color(on ? \.accent : \.line2), lineWidth: on ? 2 : 1) }
                Text(popup.label).styleText(on ? \.strong : \.body).foregroundStyle(style.color(on ? \.text : \.text2))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore).accessibilityLabel("Popup: \(popup.label)")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton).accessibilityAction { dictation.popup = popup }
    }

    private func picture(_ popup: PilotDictation.Popup) -> some View {
        ZStack(alignment: .topLeading) {
            style.color(\.well)
            if let desk = state.still ?? DrawnDeskPicture.shared.image {
                Color.clear.overlay { Image(nsImage: desk).resizable().aspectRatio(contentMode: .fill) }.clipped()
            }
            GeometryReader { space in
                let wide = space.size.width, face = VoiceTakeFace.size(popup, true), scale: CGFloat = popup == .pill ? 0.34 : popup == .cursor ? 0.32 : 0.8
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(style.color(\.panel))
                    .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(style.color(\.line2)) }
                    .overlay(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 6) { ForEach([64.0, 40], id: \.self) { Capsule().fill(style.color(\.text3)).frame(width: $0, height: 3) } }.padding(.leading, 10).padding(.top, 15)
                    }
                    .frame(width: wide * 0.72, height: 46).offset(x: wide * 0.14, y: 12)
                VoiceTakeFace(overlay: overlay, popup: popup, words: true, scale: scale)
                    .offset(x: popup == .cursor ? wide * 0.28 : (wide - face.width * scale) / 2, y: popup == .cursor ? 42 : 66)
            }
        }
    }
}
