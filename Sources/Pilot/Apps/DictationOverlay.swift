import AppKit
import PilotCore
import SwiftUI

/// What shows while Pilot dictates (Q239, Sven 2026-10-17): a small dark pill at
/// the bottom centre of the screen, ✕ to cancel, the microphone's live waveform, ✓ to finish; above it a toast naming the
/// microphone as a take starts, and after a cancel one offering its words back. Mode lights' microphone light still
/// follows Pilot's listening. The panel never becomes key, so the app Sven speaks to keeps the keyboard and the paste.
/// With Dictation › While you speak on Words, the pill is wider and shows the words so far, the newest in view, beside a
/// smaller waveform; a pass's new words come in one by one, the ones it kept staying put. Dictation › Show it in puts the
/// waveform in Pilot's top bar instead of the pill, or in both (DictationBarItem); the toasts stay at the foot of the screen.
/// Dictation › Popup swaps the pill for his words beside the text cursor (DictationBubble) or a small wave (DictationTinyWave).
@Observable @MainActor
final class DictationOverlay: DictationShowing {
    static let shared = DictationOverlay(caret: DictationCaret.live, setup: { PilotDictation.shared.setup() })

    /// Where a take shows and the waveform's colour, read as each take starts (Sven, 2026-11-01).
    struct Setup: Equatable {
        var showIn = PilotDictation.ShowIn.pill
        var popup = PilotDictation.Popup.pill
        /// While you speak is Words: what the pill and the bar go by. Beside cursor always shows words, the tiny wave none.
        var words = true
        /// Where in the top bar: Dictation › Position.
        var barSide = TopBarSide.left
        /// nil is Plain: white on the pill, the bar's own ink in the bar.
        var colour: ColourChoice?
        /// Pilot's top bar is on; off, a take meant for it shows in the pill.
        var topBarShows = false

        var inBar: Bool { showIn != .pill && topBarShows }
        var inPopup: Bool { showIn != .topBar || !topBarShows }
        /// The words so far show somewhere, so the helper writes them down.
        var showsWords: Bool { inBar && words || inPopup && (popup == .cursor || popup == .pill && words) }

        /// The waveform's colour: Plain draws `plain` (the pill's white, the bar's ink), Theme the theme's signal colour,
        /// Custom the one picked. A take and Voice's preview both draw it.
        @MainActor func waveColour(plain: Color) -> Color {
            colour.map { Color(Paint($0.resolved(Look.shared.theme.accent))) } ?? plain
        }
    }

    enum Phase: Equatable { case hidden, listening, writing }
    enum Toast: Equatable {
        /// "Using <microphone>", as a take starts.
        case microphone(String)
        /// A cancelled take's words, which Undo types.
        case recover(String)
    }

    /// The bars the waveform draws, newest on the right; the words pill, the bubble and the tiny wave draw the last of them.
    static let bars = 18, wordsBars = 8, bubbleBars = 5, tinyBars = 12
    /// The top bar's waveform: the last 12 readings, so it takes little of the bar.
    static let topBarBars = 12
    static let microphoneSeconds: TimeInterval = 2, recoverSeconds: TimeInterval = 6

    private(set) var phase = Phase.hidden
    private(set) var levels = [Double](repeating: 0, count: bars)
    private(set) var toast: Toast?
    /// This take's pill shows words, and the words so far.
    private(set) var showsWords = false
    /// The words so far, and how many of them show yet.
    private(set) var live = SpokenWords()
    /// The AI works on the words, "Rewriting with Claude…": shown in the waveform's place, ✕ alone beside it.
    private(set) var work: String?
    /// What ✕ does now.
    private(set) var cancelLabel = DictationOverlay.cancels
    private static let cancels = "Cancel dictation"
    /// This take's: the pill, the top bar, and the waveform's colour.
    private(set) var setup = Setup()
    /// The popup this take shows now; nil with none, and while the app in front is asked where its text cursor is.
    private(set) var popup: PilotDictation.Popup?
    /// Beside cursor's place.
    private(set) var bubble: DictationCaret.Place?
    /// The popup at the foot of the screen, or the top bar, shows this take. The bars read only `inBar`, the setup first:
    /// with Show it in on the popup alone they never read the phase, so a take never redraws them.
    var atFoot: Bool { popup == .pill || popup == .tiny }
    var inBar: Bool { setup.inBar && phase != .hidden }
    var spoken: [SpokenWord] { live.all }
    var revealed: Int { live.shown }
    var words: String { spoken.map(\.text).joined(separator: " ") }
    var shown: ArraySlice<SpokenWord> { live.inView }

    @ObservationIgnored private(set) var cancel: @MainActor () -> Void = {}
    @ObservationIgnored private(set) var finish: @MainActor () -> Void = {}
    @ObservationIgnored private var recover: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored private let after: Watch.After
    @ObservationIgnored private var toastTimer: Watch?
    @ObservationIgnored private var revealTimer: Watch?
    @ObservationIgnored private let now: () -> Date
    /// When the last words so far came, and the usual time between two: what the next pass's words are spread over.
    @ObservationIgnored private var lastPass: Date?
    @ObservationIgnored private var passGap: TimeInterval?
    /// False in the renders: the model changes, no panel opens.
    @ObservationIgnored private let shows: Bool
    @ObservationIgnored private let readSetup: @MainActor () -> Setup
    /// Beside cursor's place by the front app's text cursor.
    @ObservationIgnored private let caret: @MainActor () async -> DictationCaret.Place?
    @ObservationIgnored private var caretTimer: Watch?
    /// Which take asked for the place: a late answer never moves the next one's popup.
    @ObservationIgnored private var takeCount = 0
    @ObservationIgnored private var panel: NSPanel?
    /// Beside cursor's own: the toasts stay at the foot of the screen.
    @ObservationIgnored private var bubblePanel: NSPanel?
    /// The bottom centre the panel grows up from, picked as it opens.
    @ObservationIgnored private var anchor = CGPoint.zero

    init(after: @escaping Watch.After = Watch.after, now: @escaping () -> Date = Date.init, shows: Bool = true,
         caret: @escaping @MainActor () async -> DictationCaret.Place? = { nil }, setup: @escaping @MainActor () -> Setup = { Setup() }) {
        self.after = after
        self.now = now
        self.shows = shows
        self.caret = caret
        readSetup = setup
    }

    func bind(cancel: @escaping @MainActor () -> Void, finish: @escaping @MainActor () -> Void, recover: @escaping @MainActor (String) -> Void) {
        self.cancel = cancel; self.finish = finish; self.recover = recover
    }

    func started(microphone: String?, words: Bool) {
        let read = readSetup()
        if read != setup { setup = read }
        phase = .listening
        (work, cancelLabel) = (nil, Self.cancels)
        levels = Array(repeating: 0, count: Self.bars)
        showsWords = words
        clearWords()
        pickPopup()
        // A cancelled take's words still on offer stay: the next take never takes Undo away.
        if let microphone, !isRecovering { say(.microphone(microphone), for: Self.microphoneSeconds) }
        refresh()
    }

    /// The popup this take shows. Beside cursor asks the app in front once where its text cursor is; with no answer in time,
    /// or none a cursor could have, the pill shows, with the words.
    private func pickPopup() {
        takeCount += 1
        caretTimer?.cancel()
        (popup, bubble) = (setup.inPopup && setup.popup != .cursor ? setup.popup : nil, nil)
        guard setup.inPopup, setup.popup == .cursor else { return }
        let take = takeCount
        caretTimer = after(DictationCaret.limit) { [weak self] in self?.place(nil, take: take) }
        Task { [weak self, caret] in
            let place = await caret()
            self?.place(place, take: take)
        }
    }

    private func place(_ place: DictationCaret.Place?, take: Int) {
        guard take == takeCount, popup == nil, phase != .hidden else { return }
        caretTimer?.cancel()
        (popup, bubble) = (place == nil ? .pill : .cursor, place)
        refresh()
    }

    private var isRecovering: Bool { if case .recover = toast { true } else { false } }

    func levels(_ new: [Double]) {
        guard phase == .listening else { return }
        levels = Array((levels + new).suffix(Self.bars))
    }

    /// The model's latest words so far (SpokenWords matches them with those on screen); the new ones past those in view
    /// come in one by one. The newest word's full stop waits for a word after it: the model ends every pass with one, and
    /// takes most of them back.
    func words(_ new: String) {
        guard phase != .hidden, showsWords else { return }
        let time = now()
        if let lastPass {
            let gap = min(2, time.timeIntervalSince(lastPass))
            passGap = passGap.map { 0.7 * $0 + 0.3 * gap } ?? gap
        }
        lastPass = time
        var words = new.split(whereSeparator: \.isWhitespace).map(String.init)
        if phase == .listening, var newest = words.last {
            while newest.count > 1, let end = newest.last, ".,?!".contains(end) { newest.removeLast() }
            words[words.count - 1] = newest
        }
        let font = Self.wordFont
        var next = live
        next.take(words) { (($0 as NSString).size(withAttributes: [.font: font]).width * 2).rounded(.up) / 2 }
        if phase == .writing { next.showAll() }
        if next != live { live = next }
        revealNext()
    }

    /// The face the popups draw words in (Ink.ui at 13 pt, medium), which their lines are measured by.
    private static var wordFont: NSFont { DisplayFaces.font(StyleTokens.geist(500), size: 13) }

    /// Shows the next word still hidden, then the one after a beat later: a pass's new words spread over most of the time
    /// until the next pass is due, so they flow rather than land in a lump and wait. Whisper turbo's own passes come about
    /// 2 s apart, Parakeet's a quarter of a second.
    private func revealNext() {
        guard revealTimer == nil, live.shown < live.all.count else { return }
        withAnimation(.easeOut(duration: 0.18)) { live.showNext() }
        let waiting = live.all.count - live.shown
        guard waiting > 0 else { return }
        revealTimer = after(Self.revealStep(waiting: waiting, passGap: passGap)) { [weak self] in
            self?.revealTimer = nil
            self?.revealNext()
        }
    }

    /// At most 0.15 s between two words, so a word never trails what he says by much; before a second pass, the words take
    /// under half a second in all.
    static func revealStep(waiting: Int, passGap: TimeInterval?) -> TimeInterval {
        max(0.03, min(0.15, 0.6 * (passGap ?? 0.65) / Double(waiting)))
    }

    private func clearWords() {
        revealTimer?.cancel()
        revealTimer = nil
        if live != SpokenWords() { live = SpokenWords() }
        lastPass = nil
        passGap = nil
    }

    func writing() {
        guard phase != .hidden else { return }
        phase = .writing
        // The take is over: what the model has heard shows at once.
        revealTimer?.cancel()
        revealTimer = nil
        live.showAll()
    }

    func working(_ line: String, stop: String) {
        guard phase != .hidden else { return }
        writing()
        (work, cancelLabel) = (line, stop)
    }

    func ended() {
        phase = .hidden
        (work, cancelLabel) = (nil, Self.cancels)
        (popup, bubble) = (nil, nil)
        caretTimer?.cancel()
        clearWords()
        if case .microphone = toast { closeToast() }
        refresh()
    }

    func recoverable(_ text: String) {
        say(.recover(text), for: Self.recoverSeconds)
        refresh()
    }

    /// The toast's Undo: the words go back in, and the toast closes; closed any other way, they are gone.
    func undo() {
        guard case .recover(let text) = toast else { return }
        closeToast()
        recover(text)
    }

    func closeToast() {
        toastTimer?.cancel()
        toastTimer = nil
        toast = nil
        refresh()
    }

    private func say(_ toast: Toast, for seconds: TimeInterval) {
        toastTimer?.cancel()
        self.toast = toast
        toastTimer = after(seconds) { [weak self] in
            guard let self, self.toast == toast else { return }
            withAnimation(.easeOut(duration: 0.3)) { self.toast = nil }
            refresh()
        }
    }

    // MARK: The panel

    /// Open while there is a popup at the foot or a toast to show, closed otherwise: a take shown in the top bar alone or
    /// beside the text cursor opens it for its toasts only.
    private func refresh() {
        guard shows else { return }
        refreshBubble()
        if !atFoot && toast == nil {
            panel?.orderOut(nil)
            panel = nil
            return
        }
        guard panel == nil else { return }
        let host = NSHostingView(rootView: DictationOverlayView(overlay: self)
            .onGeometryChange(for: CGSize.self, of: \.size) { [weak self] in self?.refit($0) }
            .pilotTheme())
        host.frame.size = host.fittingSize
        let panel = Self.makePanel(host)
        let screen = (Screens.focusedScreen ?? NSScreen.main)?.visibleFrame ?? .zero
        anchor = CGPoint(x: screen.midX, y: screen.minY + 10)
        self.panel = panel
        refit(host.frame.size)
        panel.orderFrontRegardless()
    }

    /// The bubble at its place while this take shows beside the text cursor. Its panel never moves or grows.
    private func refreshBubble() {
        guard popup == .cursor, let bubble else {
            bubblePanel?.orderOut(nil)
            bubblePanel = nil
            return
        }
        guard bubblePanel == nil else { return }
        let host = NSHostingView(rootView: DictationBubble(overlay: self).pilotTheme())
        host.frame.size = bubble.frame.size
        let panel = Self.makePanel(host)
        panel.setFrame(bubble.frame, display: true)
        bubblePanel = panel
        panel.orderFrontRegardless()
    }

    /// Borderless, so it never becomes key: ✓ leaves the keyboard with the app the words go to (as the recording control
    /// bar's RecordingPanel).
    private static func makePanel(_ host: NSView) -> NSPanel {
        let panel = NSPanel(contentRect: host.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = HUD.level
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = host
        return panel
    }

    /// The panel at its content's size, growing up from the bottom centre, so the pill stays put as a toast comes and goes.
    private func refit(_ size: CGSize) {
        guard let panel, size.width > 0, size.height > 0 else { return }
        panel.setFrame(CGRect(x: (anchor.x - size.width / 2).rounded(), y: anchor.y, width: size.width.rounded(.up), height: size.height.rounded(.up)),
                       display: true)
    }
}

/// The toast over the pill, both bottom-aligned in the panel; a soft shadow needs the margin round them.
struct DictationOverlayView: View {
    let overlay: DictationOverlay

    var body: some View {
        VStack(spacing: 8) {
            switch overlay.toast {
            case .microphone(let name)?: DictationToast { Text("Using \(name)").lineLimit(1) }
            case .recover?: DictationRecoverToast(overlay: overlay)
            case nil: EmptyView()
            }
            if overlay.popup == .tiny {
                // What the AI is doing, and how to stop it, takes the pill's room.
                if overlay.work == nil { DictationTinyWave(overlay: overlay) } else { DictationPill(overlay: overlay) }
            } else if overlay.popup == .pill {
                if overlay.showsWords { DictationWordsPill(overlay: overlay) } else { DictationPill(overlay: overlay) }
            }
        }
        .padding(12)
        .fixedSize()
    }
}

/// ✕, the waveform, ✓: dark whatever Pilot's style, so it reads on any wallpaper or window.
struct DictationPill: View {
    @Environment(\.ink) private var ink
    let overlay: DictationOverlay

    /// With its waveform, as Voice's picture stands it.
    static let size = CGSize(width: 143, height: 30)

    var body: some View {
        let writing = overlay.phase == .writing
        HStack(spacing: 8) {
            DictationCancel(overlay: overlay)
            if let work = overlay.work {
                Text(work).font(ink.ui(13, .medium)).foregroundStyle(.white).lineLimit(1).padding(.trailing, 8)
            } else {
                DictationLiveWave(overlay: overlay, bars: DictationOverlay.bars).opacity(writing ? 0.35 : 1)
                DictationFinish(overlay: overlay)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .frame(height: 30)
        .dictationSurface(Capsule())
    }
}

/// The pill at Words (Sven, 2026-10-17: "the current that we have, just make it bigger and show the text"): ✕, the words
/// so far, a small waveform, ✓. The words wrap in full and a two-line window shows their last lines, the older ones
/// fading off the top (SwiftUI's head truncation on two lines cut the second line's middle instead). Each word is a view of
/// its own (Sven on Build 62: "streaming text rather than text appearing in chunks"; SpokenWordsView), so a new one rises
/// in and the rest stay still. A fixed size, so the panel never moves as the words grow.
struct DictationWordsPill: View {
    let overlay: DictationOverlay

    static let width: CGFloat = 380, height: CGFloat = 48
    /// What ✕, the waveform and ✓ leave for the words.
    static let wordsWidth: CGFloat = 260

    var body: some View {
        let writing = overlay.phase == .writing
        HStack(spacing: 10) {
            DictationCancel(overlay: overlay)
            DictationSpoken(overlay: overlay, width: Self.wordsWidth)
            if overlay.work == nil {
                DictationLiveWave(overlay: overlay, bars: DictationOverlay.wordsBars).opacity(writing ? 0.35 : 1)
                DictationFinish(overlay: overlay)
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, 9).padding(.trailing, 11)
        .frame(width: Self.width, height: Self.height)
        .dictationSurface(Capsule())
    }
}

/// ✕, as every popup has it.
struct DictationCancel: View {
    let overlay: DictationOverlay
    var size: CGFloat = 18, solid = false

    var body: some View {
        Button { overlay.cancel() } label: { DictationCircle(symbol: "xmark", light: false, size: size, solid: solid) }
            .accessibilityLabel(overlay.cancelLabel)
    }
}

/// ✓, as every popup has it: quiet once the take is over.
struct DictationFinish: View {
    let overlay: DictationOverlay
    var size: CGFloat = 18

    var body: some View {
        let writing = overlay.phase == .writing
        Button { overlay.finish() } label: { DictationCircle(symbol: "checkmark", light: true, size: size) }
            .disabled(writing).opacity(writing ? 0.35 : 1)
            .accessibilityLabel("Finish dictation")
    }
}

/// The words so far in a popup, "Listening…" before the first, or what the AI is doing: one line, or the last two.
struct DictationSpoken: View {
    @Environment(\.ink) private var ink
    @Environment(\.spokenScale) private var scale
    let overlay: DictationOverlay
    let width: CGFloat

    /// Two lines of 13 pt words.
    static let lines: CGFloat = 32

    var body: some View {
        if scale > 1 {
            // Written large and drawn back to size, so the popup drawn larger shows it sharp.
            Color.clear.frame(height: Self.lines / 2).overlay(alignment: .leading) {
                Text(overlay.live.inView.map(\.text).joined(separator: " ")).font(ink.ui(13 * scale, .medium)).foregroundStyle(.white).fixedSize()
                    .scaleEffect(1 / scale, anchor: .leading)
            }
        } else { spoken }
    }

    private var spoken: some View {
        Group {
            if let work = overlay.work { Text(work).foregroundStyle(.white) }
            else if overlay.revealed == 0 { Text("Listening…").foregroundStyle(.white.opacity(0.5)) }
            else { SpokenWordsView(words: overlay.live, width: width).foregroundStyle(.white.opacity(overlay.phase == .writing ? 0.6 : 1)) }
        }
        .font(ink.ui(13, .medium)).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, maxHeight: Self.lines, alignment: .bottomLeading)
        .fixedSize(horizontal: false, vertical: true)
        .clipped()
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.25)], startPoint: .top, endPoint: .bottom))
    }
}

extension EnvironmentValues {
    /// How much larger a popup with one line in it is drawn (Settings › Voice); 1 for a real one.
    @Entry var spokenScale: CGFloat = 1
}

/// Dictation › Popup on Beside cursor: his words by the text cursor, the first straight below it, a small waveform, ✕ and
/// ✓. One line tall, then two; it grows away from the cursor's line and never moves, and ✕ and ✓ stay where they are.
struct DictationBubble: View {
    let overlay: DictationOverlay

    static let size = CGSize(width: 316, height: 50), wordsWidth: CGFloat = 218
    /// How much of it one line of words fills.
    static let oneLine: CGFloat = 34
    /// The words' distance from the left edge, which the bubble stands left of the cursor by.
    static let inset: CGFloat = 12

    var body: some View {
        let writing = overlay.phase == .writing, above = overlay.bubble?.above == true
        HStack(alignment: above ? .bottom : .top, spacing: 0) {
            DictationSpoken(overlay: overlay, width: Self.wordsWidth).padding(.leading, Self.inset).padding(.vertical, 9)
            HStack(spacing: 5) {
                if overlay.work == nil {
                    DictationLiveWave(overlay: overlay, bars: DictationOverlay.bubbleBars).opacity(writing ? 0.35 : 1).padding(.trailing, 3)
                }
                DictationCancel(overlay: overlay)
                if overlay.work == nil { DictationFinish(overlay: overlay) }
            }
            .padding(.leading, 7.5).padding(.trailing, 9).padding(.vertical, 8)
        }
        .buttonStyle(.plain)
        .dictationSurface(RoundedRectangle(cornerRadius: 13, style: .continuous), shadow: false)
        .frame(width: Self.size.width, height: Self.size.height, alignment: above ? .bottom : .top)
    }
}

/// Dictation › Popup on Tiny wave: the waveform alone, ✕ and ✓ beside it while the pointer is there. Until then the wave
/// alone takes the pointer, so the two it hides never stop a click on what is under them.
struct DictationTinyWave: View {
    let overlay: DictationOverlay
    @State private var pointed: Bool

    static let size = CGSize(width: 66, height: 20)
    private static let gap: CGFloat = 4

    init(overlay: DictationOverlay, pointed: Bool = false) {
        self.overlay = overlay
        _pointed = State(initialValue: pointed)
    }

    var body: some View {
        let writing = overlay.phase == .writing
        HStack(spacing: Self.gap) {
            DictationCancel(overlay: overlay, size: Self.size.height, solid: true).opacity(pointed ? 1 : 0).allowsHitTesting(pointed)
            DictationLiveWave(overlay: overlay, bars: DictationOverlay.tinyBars, tiny: true).opacity(writing ? 0.35 : 1)
                .frame(width: Self.size.width, height: Self.size.height)
                .dictationSurface(RoundedRectangle(cornerRadius: 10, style: .continuous), shadow: false)
            DictationFinish(overlay: overlay, size: Self.size.height).opacity(pointed ? 1 : 0).allowsHitTesting(pointed)
        }
        .buttonStyle(.plain)
        .contentShape(Reach(inset: pointed ? 0 : Self.size.height + Self.gap))
        .onHover { over in withAnimation(.easeOut(duration: 0.16)) { pointed = over } }
    }

    /// What takes the pointer: the wave, or the row with its buttons.
    private struct Reach: Shape {
        let inset: CGFloat
        func path(in rect: CGRect) -> Path { Path(rect.insetBy(dx: inset, dy: 0)) }
    }
}

/// A waveform of the last `bars` readings, reading the levels itself: ten readings a second redraw it alone, never the
/// words or the bar around it. Its size is fixed, so a reading never lays out what holds it.
struct DictationLiveWave: View {
    let overlay: DictationOverlay
    let bars: Int
    /// Plain's colour: the pill's white, the bar's ink.
    var plain = DictationWave.white
    var tiny = false

    var body: some View {
        DictationWave(levels: Array(overlay.levels.suffix(bars)), colour: overlay.waveColour(plain: plain), tiny: tiny)
            .frame(width: CGFloat(bars) * (DictationWave.bar(tiny) + 2) - 2, height: 18)
    }
}

/// The take in Pilot's top bar (Dictation › Show it in), just after Pilot's mark: the waveform, and at Words the newest
/// words on one line beside it while the bar has room (it folds to the waveform alone first). A click finishes the take as
/// the pill's ✓ does; Esc still cancels it.
struct DictationBarItem: View {
    @Environment(\.style) private var style
    let overlay: DictationOverlay

    static let wordsWidth: CGFloat = 170

    var body: some View {
        let writing = overlay.phase == .writing
        Button { overlay.finish() } label: {
            HStack(spacing: 0) {
                DictationLiveWave(overlay: overlay, bars: DictationOverlay.topBarBars, plain: BarMetrics.glyphInk(style))
                if (overlay.showsWords && overlay.setup.words) || overlay.work != nil {
                    // The words while the bar has room, else nothing: one waveform either way.
                    ViewThatFits(in: .horizontal) {
                        DictationBarWords(overlay: overlay).frame(width: Self.wordsWidth, alignment: .leading).padding(.leading, 8)
                        Color.clear.frame(width: 0)
                    }
                }
            }
            .opacity(writing && overlay.work == nil ? 0.35 : 1)
            .padding(.horizontal, 4)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(writing)
        .help(overlay.work.map { "\($0) Esc: \(overlay.cancelLabel)" } ?? "Pilot is listening. Click to finish, or press Esc to cancel.")
        .accessibilityLabel(overlay.work ?? "Finish dictation")
    }
}

/// The top bar's words: one line, the newest in view, the oldest cut at the front.
struct DictationBarWords: View {
    @Environment(\.style) private var style
    let overlay: DictationOverlay

    var body: some View {
        let shown = overlay.work ?? overlay.shown.map(\.text).joined(separator: " ")
        Text(shown.isEmpty ? "Listening…" : shown)
            .foregroundStyle(shown.isEmpty ? style.color(\.text3) : style.color(\.text))
            .lineLimit(1).truncationMode(.head)
            // Each word that comes in is a reveal step under an animation: unanimated here, or the bar redraws at the
            // display's rate while Sven speaks.
            .transaction { $0.animation = nil }
    }
}

/// The pill's round buttons: ✕ quiet, ✓ white.
struct DictationCircle: View {
    let symbol: String
    let light: Bool
    var size: CGFloat = 18
    /// ✕ on a dark ground of its own, off the pill.
    var solid = false

    var body: some View {
        Image(systemName: symbol).font(.system(size: 8, weight: .heavy)).foregroundStyle(light ? .black : .white)
            .frame(width: size, height: size).background(Circle().fill(solid ? Color(white: 0.12) : .white.opacity(light ? 1 : 0.2)))
            .overlay { if solid { Circle().strokeBorder(.white.opacity(0.16), lineWidth: 1) } }
    }
}

extension DictationOverlay {
    func waveColour(plain: Color) -> Color { setup.waveColour(plain: plain) }
}

/// The microphone's last readings as bars of dots: a dot each while it is quiet.
struct DictationWave: View {
    static let white = Color.white.opacity(0.92)
    let levels: [Double]
    let colour: Color
    /// The tiny wave's thinner, lower bars.
    var tiny = false

    static func bar(_ tiny: Bool) -> CGFloat { tiny ? 2 : 2.5 }

    var body: some View {
        let bar = Self.bar(tiny), tall: CGFloat = tiny ? 12 : 15.5
        HStack(spacing: 2) {
            ForEach(levels.indices, id: \.self) { i in
                Capsule().fill(colour).frame(width: bar, height: bar + (tall - bar) * levels[i])
            }
        }
        // Unanimated: ten readings a second already move, and an animation would redraw at the display's rate.
        .frame(height: 18)
        .accessibilityHidden(true)
    }
}

/// A dark toast, one line of white words.
struct DictationToast<Content: View>: View {
    @Environment(\.ink) private var ink
    @ViewBuilder let content: Content

    var body: some View {
        content
            .font(ink.ui(13, .medium)).foregroundStyle(.white)
            .padding(.horizontal, 14).frame(height: 32)
            .dictationSurface(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// After a cancel: the words can come back with Undo, typed into the app in front.
struct DictationRecoverToast: View {
    @Environment(\.ink) private var ink
    let overlay: DictationOverlay

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow).font(.system(size: 12))
                Text("You can get your cancelled words back").font(ink.ui(13, .semibold)).foregroundStyle(.white)
                Spacer(minLength: 12)
                Button { overlay.closeToast() } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.8))
                        .frame(width: 22, height: 22).overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
                }
                .accessibilityLabel("Close")
            }
            Text("Press Undo to type what you said where your cursor is now.").font(ink.ui(12)).foregroundStyle(.white.opacity(0.6))
            HStack {
                Spacer()
                Button { overlay.undo() } label: {
                    Text("Undo").font(ink.ui(13, .semibold)).foregroundStyle(.black)
                        .padding(.horizontal, 12).frame(height: 26).background(Capsule().fill(.white.opacity(0.92)))
                }
            }
        }
        .buttonStyle(.plain)
        .padding(14)
        .frame(width: 380)
        .dictationSurface(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

extension View {
    /// The overlay's dark face: near-black, a hairline edge, a soft shadow drawn with the shape alone, so what changes
    /// inside never redraws it.
    func dictationSurface(_ shape: some InsettableShape, shadow: Bool = true) -> some View {
        background(shape.fill(.black.opacity(0.88)).shadow(color: .black.opacity(shadow ? 0.3 : 0), radius: 6, y: 2))
            .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 1))
    }
}
