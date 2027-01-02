import AppKit
import PilotCore
import SwiftUI

/// Tools › Voice, drawn by hand: the screen with a take on it, the keys, the speech model and what it does, the words and the newest takes.
struct DrawnVoiceHost: NSViewRepresentable {
    @Environment(Engine.self) private var engine
    @Environment(AppWindowModel.self) private var model
    @Environment(\.style) private var style
    @Environment(\.pageShown) private var shown
    @Environment(\.lookPreviewStill) private var still
    @Environment(\.blockLanding) private var landing
    let dictation: PilotDictation
    let microphone: MicrophoneGrant
    let state: VoicePageState
    let ringed: String?

    func makeNSView(context: Context) -> DrawnVoiceView { DrawnVoiceView(engine: engine, model: model, dictation: dictation, microphone: microphone, state: state, style: style) }
    func updateNSView(_ view: DrawnVoiceView, context: Context) {
        (view.style, view.shown, view.landing, view.ringed) = (style, shown, landing, ringed)
        view.still(still)
    }
}

final class DrawnVoiceView: DrawnPageView {
    let state: VoicePageState
    private let dictation: PilotDictation, microphone: MicrophoneGrant, ai = AISettings.shared
    private let notice = DrawnPanel("Microphone"), deck = DrawnPanel("Show it in"), keys = DrawnPanel("Dictation key"), speech = DrawnPanel("Speech"), takes = DrawnPanel("Recent takes")
    private let stage: VoiceStage
    /// How tall the newest takes stand: as the words beside them.
    private var low = DictationWordsCard.least

    /// The setting a search result landed on: its card comes in sight, and its row wears the ring.
    var ringed: String? {
        didSet {
            guard ringed != oldValue else { return }
            for panel in [deck, keys, speech] { redo(panel) }
            landed = nil
            if state.ringed != ringed { state.ringed = ringed }
            guard let ringed else { return }
            if Self.ofTheTake.contains(ringed) { pick(true) }
            Task {
                layoutSubtreeIfNeeded()
                if let (card, row) = landed { card.scrollToVisible(row) } else if Self.ofTheTake.contains(ringed) { stage.scrollToVisible(stage.bounds) }
            }
        }
    }
    private var landed: (card: DrawnPanel, row: CGRect)?
    /// The settings the picked take's card holds.
    private static let ofTheTake: Set<String> = [PilotDictation.popupKey, PilotDictation.barSideKey, PilotDictation.whileSpeakingKey, PilotDictation.waveColourKey]

    private static let gap: CGFloat = 18, side = DrawnParts.side, head: CGFloat = 49, line: CGFloat = 40

    init(engine: Engine, model: AppWindowModel, dictation: PilotDictation, microphone: MicrophoneGrant, state: VoicePageState, style: StyleTokens) {
        (self.dictation, self.microphone, self.state) = (dictation, microphone, state)
        stage = VoiceStage(dictation: dictation, state: state, engine: engine)
        super.init(engine: engine, model: model, style: style)
        page.addSubview(stage)
        add(notice, deck, keys, speech, takes, to: page)
        add(stage.panel, to: stage)
        stage.grew = { [weak self] in self?.redoStage() }
        watch(.default, NSApplication.didBecomeActiveNotification) { [weak self] in self?.attend() }
    }

    override var hasBar: Bool { false }
    override var part: String { "voice" }

    func still(_ image: NSImage?) {
        guard state.still !== image else { return }
        state.still = image
        stage.desk.still = image
    }

    /// What may have changed while the page was out of sight.
    override func attend() {
        guard shown, window != nil else { return }
        AfterCommit.observe(repeats: false) { [weak self] in
            guard let self else { return }
            microphone.refresh()
            state.hear(dictation.otherSound)
            dictation.takes.reload()
            let ai = ai
            if ai.provider.command != nil, ai.status(ai.provider) == .checking { Task { await ai.refreshCLI(ai.provider) } }
        }
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); attend() }

    override func take(_ event: NSEvent) -> Bool {
        guard event.keyCode == 53, state.picked else { return false }
        pick(false)
        return true
    }

    private func pick(_ on: Bool) {
        guard state.picked != on else { return }
        state.picked = on
        if on { takeKeys() }
        redoStage()
    }
    private func redoStage() { redo(stage.panel) }

    // MARK: Where things stand

    private var across: Bool { middle.width >= 1000 }
    private var right: CGFloat { across ? max(420, min(489, (middle.width * 0.34).rounded())) : middle.width }
    private var left: CGFloat { across ? middle.width - right - Self.gap : middle.width }
    private var barred: Bool { [.notDetermined, .denied, .restricted].contains(microphone.status) }

    override func writeParts() {
        write(notice) { barred ? noticeCard(middle.width) : .space(0) }
        write(keys) { keysCard(right) }
        let least = across ? 800 - keys.sheet.size.height - Self.gap : 0
        write(speech) { speechCard(right, least: least) }
        let tall = across ? keys.sheet.size.height + Self.gap + speech.sheet.size.height : 640
        write(deck) { deckCard(CGSize(width: left, height: tall)) }
        // What the take goes by, read here so a change of it writes the presses again.
        let stage = stage, size = CGSize(width: left - 2, height: tall - Self.head - 1)
        reads.during({ stage.settle(size) }, changed: { [weak self] in self?.redoStage() })
        write(stage.panel) { [weak self, style] in stage.presses(style) { self?.pick($0) } }
        write(takes) { takesCard(CGSize(width: right, height: low)) }
    }
    private let reads = DrawnReads()

    override var blocks: [DrawnBlock] {
        [.hosted(.voiceWords, left, DictationWordsCard(vocabulary: dictation.vocabulary, models: dictation.models, across: left >= 700))]
    }

    override func stand() -> CGFloat {
        let gap = Self.gap, x = middle.x
        func at(_ panel: DrawnPanel, _ x: CGFloat, _ y: CGFloat) -> CGFloat {
            put(panel, CGRect(origin: CGPoint(x: x, y: y), size: panel.sheet.size))
            return panel.frame.maxY + gap
        }
        let top = barred ? at(notice, x, gap) : gap, beside = across ? x + left + gap : x
        if !barred { put(notice, .zero) }
        let screen = at(deck, x, top)
        put(stage, CGRect(x: x + 1, y: top + Self.head, width: deck.frame.width - 2, height: deck.frame.height - Self.head - 1))
        stage.radius = style.radii.card - 1
        stage.desk.ground = style.colors.well
        stage.needsLayout = true
        let under = at(speech, beside, at(keys, beside, across ? top : screen))
        let words = standBlocks(x: x, y: max(under, screen), width: left), tall = max(DictationWordsCard.least, words - max(under, screen))
        if across, low != tall { low = tall; redo(takes) }
        let end = across ? at(takes, beside, max(under, screen)) : at(takes, x, max(words, max(under, screen)) + gap)
        return max(words + gap, end)
    }

    override func frame(of place: AppSection) -> CGRect? {
        switch place {
        case .voiceDictation: keys.frame.insetBy(dx: 0, dy: -Self.gap)
        case .voiceShows: deck.frame.insetBy(dx: 0, dy: -Self.gap)
        case .voiceReplacements: CGRect(x: 0, y: max(speech.frame.maxY, deck.frame.maxY), width: width, height: low)
        default: nil
        }
    }
    override func arrived(at place: AppSection) { if place == .voiceShows { pick(true) } }

    // MARK: The screen

    private func deckCard(_ size: CGSize) -> Piece {
        let style = style, kit = kit, colors = style.colors, setup = dictation.setup(topBarOn: engine.topBar.isOn), width = size.width, head = Self.head
        let bars = kit.segments(PilotDictation.ShowIn.allCases.map { each in (title: each.label, on: dictation.showIn == each, act: { [dictation] in dictation.showIn = each }) })
        let name = Piece.row([kit.text("Show it in", \.strong, colors.text, heading: true), kit.info(VoicePage.Info.showIn)], gap: 8), start = Piece.row([name, bars], gap: 14)
        let hint = dictation.showIn != .pill && !setup.topBarShows ? VoicePage.Info.topBarOff : "Press the \(setup.inPopup ? "popup" : "waveform in the bar") to change it."
        let room = width - Self.side * 2 - start.size.width - 14
        let line = Piece.row([start, kit.text(hint, \.body, colors.text3, width: room)], gap: 14)
        let hole = CGRect(x: 1, y: head, width: width - 2, height: size.height - head - 1), ring = ringed == PilotDictation.showInKey
        if ring { landed = (deck, CGRect(x: 0, y: 0, width: width, height: head)) }
        return Piece(size: size) { sheet, at in
            kit.card(sheet, CGRect(origin: at, size: size), depth: style.depth.card, fill: colors.panel, radius: style.radii.card, hole: DrawnSheet.footed(hole, style.radii.card - 1))
            let origin = CGPoint(x: at.x + Self.side, y: at.y + (head - line.size.height) / 2)
            if ring { kit.landed(sheet, CGRect(origin: origin, size: start.size)) }
            line.put(sheet, origin)
        }
    }

    private func noticeCard(_ width: CGFloat) -> Piece {
        let style = style, kit = kit, colors = style.colors, asked = microphone.status != .notDetermined
        let words = Piece.row([kit.icon("mic.slash", colors.problem), kit.text("Pilot can't use the microphone, so it can't hear you dictate.", \.body, colors.text), kit.info(VoicePage.Info.microphone)], gap: 10)
        let fix = kit.button(asked ? "Open Settings" : "Allow", label: asked ? "Open the microphone's settings" : "Allow the microphone") { [microphone] in
            if asked { MicrophoneGrant.openSettings() } else { Task { await microphone.ask() } }
        }
        return Piece.ends(words, fix, width: width - Self.side * 2).boxed(side: Self.side, height: 52) { sheet, box in
            kit.card(sheet, box, depth: style.depth.card, fill: colors.panel, radius: style.radii.card)
        }
    }

    // MARK: The keys

    /// Rows from `top`, a heading over some; the ringed one under its ring.
    private struct Line { let piece: Piece, tall: CGFloat; var rings: String? }
    private func put(_ lines: [Line], on panel: DrawnPanel, x: CGFloat, from top: CGFloat, width: CGFloat) -> (foot: CGFloat, draw: (DrawnSheet) -> Void) {
        var y = top, places: [CGFloat] = [], ring: CGRect?
        for line in lines {
            places.append(y)
            if let key = line.rings, key == ringed { ring = CGRect(x: x, y: y + 4, width: width, height: line.tall - 8) }
            y += line.tall
        }
        if let ring { landed = (panel, ring) }
        let kit = kit
        return (y, { sheet in
            if let ring { kit.landed(sheet, ring) }
            for (line, y) in zip(lines, places) { line.piece.put(sheet, CGPoint(x: x, y: y + ((line.tall - line.piece.size.height) / 2).rounded())) }
        })
    }

    private func row(_ title: String, _ info: String, after: [Piece] = [], _ end: Piece, width: CGFloat, rings: String? = nil) -> Line {
        Line(piece: .ends(.row([kit.text(title, \.body, style.colors.text), kit.info(info)] + after, gap: 8), end, width: width), tall: Self.line, rings: rings)
    }
    private func eyebrow(_ title: String) -> Line {
        let words = kit.text(title, \.eyebrow, style.colors.text3, heading: true), room = bounds.width
        return Line(piece: Piece(size: CGSize(width: min(room, words.size.width), height: words.size.height)) { words.put($0, $1) }, tall: 30)
    }

    private func keysCard(_ width: CGFloat) -> Piece {
        let style = style, kit = kit, colors = style.colors, side = Self.side, room = width - side * 2, settings = engine.settings
        let key = settings.dictationKey, offered = DictationKey.offered(layerKeys: settings.layerKeys)
        let name = offered.contains(key) ? key.label : "\(key.label) (a Hyper key now)"
        let menu: (DrawnPanel, CGRect) -> Void = { panel, rect in
            let menu = NSMenu()
            menu.autoenablesItems = false
            for each in offered {
                let item = DrawnMenuItem(each.label) { settings.dictationKey = each }
                item.state = each == settings.dictationKey ? .on : .off
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: CGPoint(x: rect.minX, y: rect.maxY + 4), in: panel)
        }
        let sign = switch key { case .off: "mic.slash"; case .rightControl: "control"; case .rightOption: "option"; case .rightCommand: "command" }
        let word = key == .off ? "off" : key.label.replacingOccurrences(of: "Right ", with: "").lowercased()
        let glyph = kit.symbol(sign, size: 16, weight: .medium, colors.text), legend = kit.text(word, \.body, colors.text2), size = CGSize(width: 112, height: 88)
        let cap = Piece(size: size) { sheet, at in
            let box = CGRect(origin: at, size: size)
            sheet.fill(box, 12, colors.sunken)
            sheet.fill(CGRect(x: box.minX, y: box.minY, width: box.width, height: box.height - 5), 12, colors.raised)
            sheet.ring(box, 12, colors.line3)
            glyph.put(sheet, CGPoint(x: box.maxX - 14 - glyph.size.width, y: box.minY + 12))
            legend.put(sheet, CGPoint(x: box.minX + 12, y: box.maxY - 14 - legend.size.height))
        }
        .pressed(DrawnSpot(id: "dictation.key.cap", label: "Dictation key, \(name)", tip: "Pick another key", act: {}, opens: menu))
        let big = TypeRole(face: .bundled(StyleTokens.geist(600)), size: 16 * style.scale)
        let picked = Piece.row([kit.plain(name, big, colors.text), kit.symbol("chevron.down", size: 9, weight: .semibold, colors.text3)], gap: 8).boxed(side: 6, height: 28) { sheet, box in
            sheet.hover(DrawnSheet.round(box, style.radii.control), colors.raised)
        }
        .pressed(DrawnSpot(id: "dictation.key.name", label: "Dictation key, \(name)", act: {}, opens: menu))
        let mode = kit.segments(DictationKeyMode.allCases.map { each in (title: each.label, on: settings.dictationKeyMode == each, act: { settings.dictationKeyMode = each }) })
        let words = Piece.column([picked] + (key == .off ? [] : [mode.inset(6)]), gap: 8), top = kit.head + 6
        let lines = put([eyebrow("Other keys"),
                         row("Dictate with a press", VoicePage.Info.press, kit.keyEnd(DictationModule.toggleID, engine, name: "Dictate with a press"), width: room, rings: DictationModule.toggleID),
                         row("Dictate while held", VoicePage.Info.held, kit.keyEnd(DictationModule.holdID, engine, name: "Dictate while held"), width: room, rings: DictationModule.holdID)],
                        on: keys, x: side, from: top + size.height + 18, width: room)
        let at = CGPoint(x: side + size.width + 14, y: top + (size.height - words.size.height) / 2)
        let ring: CGRect? = switch ringed {
        case PilotSettings.dictationKeyKey: CGRect(x: side, y: top, width: room, height: size.height)
        case PilotSettings.dictationKeyModeKey where key != .off: CGRect(x: at.x + 6, y: at.y + picked.size.height + 8, width: mode.size.width, height: mode.size.height)
        default: nil
        }
        if let ring { landed = (keys, ring) }
        return kit.headed(CGSize(width: width, height: lines.foot + 12), "mic", "Dictation key", info: VoicePage.Info.key) { sheet in
            if let ring { kit.landed(sheet, ring) }
            cap.put(sheet, CGPoint(x: side, y: top))
            words.put(sheet, at)
            lines.draw(sheet)
        }
    }

    // MARK: The speech model

    private func speechCard(_ width: CGFloat, least: CGFloat) -> Piece {
        let kit = kit, colors = style.colors, side = Self.side, room = width - side * 2, dictation = dictation, models = dictation.models
        func flip(_ title: String, _ info: String, _ key: String, _ value: ReferenceWritableKeyPath<PilotDictation, Bool>, after: [Piece] = []) -> Line {
            row(title, info, after: after, kit.toggle(title, on: dictation[keyPath: value]) { dictation[keyPath: value].toggle() }, width: room, rings: key)
        }
        func note(_ text: String) -> Line {
            let piece = kit.text(text, \.caption, colors.text3, width: room)
            return Line(piece: piece, tall: piece.size.height + 10)
        }
        let change = kit.button(models.active == nil ? "Choose…" : "Change…", label: "Change the speech model") { [state] in state.popup = .models }
        let titled = Piece.column([.row([kit.text("Speech model", \.body, colors.text), kit.info(VoicePage.Info.model)], gap: 8),
                                   kit.text(Self.model(models), \.caption, colors.text3, width: room - change.size.width - 16)], gap: 2)
        let sound = PilotDictation.OtherSound.allCases.map { each in (title: each.label, on: dictation.otherSound == each, act: { [state] in
            dictation.otherSound = each
            state.hear(each)
        }) }
        let ready = AIPage.ready(ai), model = self.model
        var answers: [Piece] = []
        if dictation.asksAI, ready {
            let name = kit.text(ai.provider.name, \.caption, colors.text2), at = name.size
            answers = [.row([Piece(size: at) { sheet, origin in
                name.put(sheet, origin)
                sheet.fill(CGRect(x: origin.x, y: origin.y + at.height, width: at.width, height: 1), 0, colors.line3)
            }.pressed(DrawnSpot(label: "\(ai.provider.name), open AI Setup", tip: "Open AI › Setup", act: { model.go(AppPlace(.aiSetup)) })),
                kit.text("answers.", \.caption, colors.text3)], gap: 4)]
        }
        let groups: [[Line]] = [
            [eyebrow("Sound"), flip("Pause media while dictating", VoicePage.Info.pauseMedia, PilotDictation.pauseMediaKey, \.pausesMedia),
             row("Other sound", VoicePage.Info.otherSound, kit.segments(sound), width: room, rings: PilotDictation.otherSoundKey)] + (state.fixedVolume ? [note(VoicePage.Info.fixedVolume)] : []),
            [eyebrow("After you speak"), flip("Clean up what I say", VoicePage.Info.cleanUp, PilotDictation.cleanUpKey, \.cleansUp), flip("Copy to clipboard", VoicePage.Info.copy, PilotDictation.copyKey, \.copiesText)],
            [eyebrow("By voice"), flip("Fix by voice", VoicePage.Info.fixByVoice, PilotDictation.fixByVoiceKey, \.fixesByVoice),
             flip("Rewrite by voice", dictation.asksAI && ready ? "\(VoicePage.Info.askAI)\n\n\(VoicePage.Info.recipients(ai))" : VoicePage.Info.askAI, PilotDictation.askAIKey, \.asksAI, after: answers)]
                + (dictation.asksAI && !ready ? [note(VoicePage.Info.noAI)] : []),
        ]
        let first = Line(piece: .ends(titled, change, width: room), tall: max(52, titled.size.height + 12), rings: SpeechModels.key)
        let filled = kit.head + first.tall + groups.joined().reduce(0) { $0 + $1.tall } + 14
        // What the screen beside it is taller by goes between the groups.
        let air = max(10, ((least - filled) / CGFloat(groups.count)).rounded(.down))
        var lines = [first]
        for group in groups { lines += [Line(piece: .space(0), tall: air)] + group }
        let all = put(lines, on: speech, x: side, from: kit.head, width: room)
        return kit.headed(CGSize(width: width, height: max(least, all.foot + 14)), "waveform", "Speech") { all.draw($0) }
    }

    /// The model in use and what sets it apart, or how far one is that is on its way.
    private static func model(_ models: SpeechModels) -> String {
        if let active = models.active { return "\(active.choice.name), \(active.choice.note.components(separatedBy: " · ")[0])." }
        for model in models.offered {
            switch model.state {
            case .downloading(let part): return "\(model.choice.name) is downloading, \(Int(part * 100)) %."
            case .preparing: return "\(model.choice.name) is getting ready."
            default: continue
            }
        }
        return "Download one to start dictating."
    }

    // MARK: The newest takes

    private func takesCard(_ size: CGSize) -> Piece {
        let style = style, kit = kit, colors = style.colors, side = Self.side, room = size.width - side * 2, foot = size.height - 14
        let all = kit.button("All takes…", label: "All recent takes") { [state] in state.popup = .takes }
        var y = kit.head + 2, shown: [(piece: Piece, y: CGFloat)] = []
        for take in dictation.takes.takes {
            let said = take.typed.map { $0.isEmpty ? "Nothing was typed" : $0 } ?? take.text
            let piece = Piece.column([kit.text(DictationTakesPopup.line(take, model: false), \.caption, colors.text3),
                                      kit.text(Self.short(said, style.type.body, room), \.body, colors.text, width: room)], gap: 4)
            guard y + piece.size.height <= foot else { break }
            shown.append((piece, y))
            y += piece.size.height + 14
        }
        let empty = shown.isEmpty ? kit.text(VoicePage.Info.noTakes, \.caption, colors.text3, width: room) : nil
        return kit.headed(size, "clock.arrow.circlepath", AppSection.voiceTakes.title, info: VoicePage.Info.takes, [all]) { sheet in
            for (piece, y) in shown { piece.put(sheet, CGPoint(x: side, y: y)) }
            empty?.put(sheet, CGPoint(x: side, y: y + 4))
        }
    }

    /// `text` on at most two lines of `room`.
    private static func short(_ text: String, _ role: TypeRole, _ room: CGFloat) -> String {
        guard DrawnWords.of(text, role, width: room).lines.count > 2 else { return text }
        var words = text.prefix(400).split(separator: " ")
        while words.count > 1, DrawnWords.of(words.joined(separator: " ") + "…", role, width: room).lines.count > 2 { words.removeLast() }
        return words.joined(separator: " ") + "…"
    }
}
