import PilotCore
import SwiftUI

/// Tools › Extras (spec extras-page, Sven's direction A, 2026-12-24): the small tools Pilot is complete without, one card
/// each with a picture, its switch and what it costs while it is on; a card opens the tool's own page, which the sidebar
/// lists under Extras while the tool is on. Dictation and Read aloud open on Voice.
struct ExtrasPage: View {
    enum Style { case cards, rows, detail, tiles }
    static var look = Style.detail
    /// The tool's page picked, nil for the cards.
    var section: AppSection?
    var tools: SmallToolSettings = .shared
    var go: (AppPlace) -> Void = { _ in }

    static let intro = "Small tools Pilot works fine without. Turn on the ones you want. A tool that is off runs nothing."

    var body: some View {
        switch Self.look {
        case .detail: ExtrasSplit(section: section, tools: tools, go: go) { AnyView(tool($0)) }
        case .rows where section == nil: ExtrasList(tools: tools, go: go)
        case .tiles where section == nil: ExtrasTiles(tools: tools, go: go)
        default: tool(section)
        }
    }
    private func tool(_ section: AppSection?) -> some View {
        Group {
            switch section {
            case .readAloud: ReadAloudPage()
            case .focusedDim: ShakeToDimPage()
            case .cursorEffects: CursorEffectsPage()
            case .rings: RingsPage(go: go)
            case .canvas: CanvasToolPage()
            case .terminalDrop: TerminalDropPage()
            case .dmgInstall: DiskImagesPage()
            case .keepAwake: KeepAwakePage()
            case .zoomBox: ZoomBoxPage()
            case .cleaning: KeyboardLockPage()
            case .widgets: WidgetsPage()
            case .webApps: WebAppsSettingsView()
            case .folders: FolderDesignsView()
            case .bitwarden: BitwardenPage()
            case .lazygit: LazygitPage()
            default: cards
            }
        }
        // In the settings process the list is the main app's: read again as the page shows.
        .onPageArrive { tools.refresh() }
    }

    private var cards: some View { KitPage(intro: Self.intro) { ExtraCards(tools: tools, go: go) } }
}

/// The cards, two to four across. The arrows move between them, Space flips a card's switch and Return opens it: the
/// first card has the keyboard as the page shows, its ring drawn from the first key on until the next click, and coming
/// back it is the card opened.
private struct ExtraCards: View {
    let tools: SmallToolSettings
    let go: (AppPlace) -> Void
    @State private var columns = 4
    @State private var last = SmallTool.allCases[0]
    /// The keyboard is in use here, so the ring shows.
    @State private var keyed = false
    @FocusState private var focused: SmallTool?

    private static let gap: CGFloat = 14, least: CGFloat = 240
    private static func columns(_ width: CGFloat) -> Int { min(4, max(1, Int((width + gap) / (least + gap)))) }

    var body: some View {
        // Never lazy: the keyboard can go to a card below the window's foot.
        CardGrid(minimum: Self.least, spacing: Self.gap, most: 4) {
            ForEach(SmallTool.allCases) { tool in
                ExtraCard(tool: tool, tools: tools, ringed: keyed && focused == tool) { open(tool) }
                    .focusable().focused($focused, equals: tool).focusEffectDisabled()
                    // A held Space flips once.
                    .onKeyPress(.space, phases: [.down, .repeat]) {
                        if $0.phase == .down { keyed = true; tools.set(tool, on: !tools.isOn(tool)) }
                        return .handled
                    }
                    .onKeyPress(.return) { open(tool); return .handled }
            }
        }
        .onMoveCommand(perform: move)
        // Tab moves it too, and only the event says so.
        .onChange(of: focused) { if let event = NSApp.currentEvent, event.type == .keyDown, event.keyCode == 48 { keyed = true } }
        .simultaneousGesture(TapGesture().onEnded { keyed = false })
        .onGeometryChange(for: Int.self) { Self.columns($0.size.width) } action: { columns = $0 }
        .padding(.top, 14)
        .onPageArrive { focused = last }
        .onPageLeave { keyed = false }
    }

    private func open(_ tool: SmallTool) {
        last = tool
        go(AppPlace(tool.place))
    }

    private func move(_ direction: MoveCommandDirection) {
        guard let focused, let at = SmallTool.allCases.firstIndex(of: focused) else { return }
        let step = switch direction { case .left: -1; case .right: 1; case .up: -columns; case .down: columns; @unknown default: 0 }
        keyed = true
        if SmallTool.allCases.indices.contains(at + step) { self.focused = SmallTool.allCases[at + step] }
    }
}

/// One tool's card: its picture, which moves while pointed at, its name and what it costs, and its switch. A press anywhere
/// else on it opens the tool's page.
private struct ExtraCard: View {
    @Environment(\.ink) private var ink
    let tool: SmallTool
    let tools: SmallToolSettings
    let ringed: Bool
    let open: () -> Void
    @State private var over = false

    var body: some View {
        let on = tools.isOn(tool), cost = on ? tool.cost : SmallTool.offCost, top = ink.points(44), foot = ink.points(80)
        let shape = RoundedRectangle(cornerRadius: ink.blockRadius, style: .continuous)
        Button(action: open) {
            VStack(spacing: 0) {
                PlayedPicture(tool: tool, on: on, over: over)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tool.name).font(ink.ui(13, .medium)).foregroundStyle(ink.text).padding(.trailing, 42)
                    Text(tool.what).font(ink.ui(12)).foregroundStyle(ink.text2)
                    Text(cost).font(ink.ui(11)).foregroundStyle(ink.muted)
                }
                .lineLimit(1).padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: foot, alignment: .leading)
            }
            .background(ink.surface).clipShape(shape)
            .overlay { shape.strokeBorder(over ? ink.line3 : ink.line) }
            .contentShape(shape)
        }
        .buttonStyle(.plain).focusable(false).accessibilityLabel("Open \(tool.name)").accessibilityValue("\(tool.what) \(cost)")
        // Beside the name, so the line under it has the card's width.
        .overlay(alignment: .bottomTrailing) { ExtraSwitch(tool: tool, tools: tools).frame(height: top).padding(.trailing, 14).padding(.bottom, foot - top) }
        .overlay { if ringed { shape.inset(by: -3).strokeBorder(ink.accent, lineWidth: ink.pickedStroke).allowsHitTesting(false) } }
        .modifier(PointedAt(over: $over))
    }
}

/// Whether the pointer is on a picture. A page hidden or a window gone under the pointer never tells it that it left.
private struct PointedAt: ViewModifier {
    @Environment(AppWindowModel.self) private var model: AppWindowModel?
    @Binding var over: Bool
    func body(content: Content) -> some View {
        content.onHover { over = $0 }.onPageLeave { over = false }.onChange(of: model?.onScreen) { over = false }
    }
}

/// A tool's switch, bare.
struct ExtraSwitch: View {
    let tool: SmallTool
    var tools: SmallToolSettings = .shared

    var body: some View {
        Toggle(tool.name, isOn: Binding(get: { tools.isOn(tool) }, set: { tools.set(tool, on: $0) })).toggleStyle(.pilotSwitch).labelsHidden()
    }
}

/// The head of a tool's own page, under the toolbar that names it: back to the cards, the tool's picture, whether it is on
/// and what that costs, and its switch. It wears the landing ring of the setting the switch flips, so a search for that
/// setting lands on it.
struct ExtraHead: View {
    @Environment(\.ink) private var ink
    @Environment(AppWindowModel.self) private var model: AppWindowModel?
    let tool: SmallTool
    var tools: SmallToolSettings = .shared
    /// The card's picture; not where the page draws a larger one.
    var picture = true
    @State private var over = false

    @Environment(\.extraPlace) private var place
    var body: some View {
        if place == .detail {
            HStack(spacing: 13) {
                KitTile(symbol: tool.symbol, colour: .neutral, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tool.name).styleText(\.pageTitle).foregroundStyle(ink.text)
                    Text(tool.what).font(ink.ui(12.5)).foregroundStyle(ink.text2)
                }
                Spacer(minLength: 8)
                ExtraSwitch(tool: tool, tools: tools)
            }
            .padding(.top, 4)
        } else if !SmallTool.proto.contains(tool) || (tool == .canvas && AppArea.protoCanvas) {
            if tool == .rings {
                let shape = RoundedRectangle(cornerRadius: ink.blockRadius, style: .continuous)
                HStack { Text("Rings").font(ink.ui(13, .medium)); Spacer(); ExtraSwitch(tool: tool, tools: tools) }
                    .padding(.horizontal, 14).frame(minHeight: 44).background(ink.surface).clipShape(shape).overlay { shape.strokeBorder(ink.line) }.padding(.vertical, 14)
            }
        } else { full }
    }
    @ViewBuilder private var full: some View {
        let on = tools.isOn(tool), shape = RoundedRectangle(cornerRadius: ink.blockRadius, style: .continuous)
        HStack(spacing: 14) {
            Button { model?.go(AppPlace(.extras)) } label: { Label("Extras", systemImage: "chevron.left") }
                .buttonStyle(.pilot).accessibilityLabel("Back to Extras").padding(.leading, picture ? 0 : 14)
            if picture {
                PlayedPicture(tool: tool, on: on, over: over).frame(width: 142)
                    .overlay(alignment: .leading) { edge }.overlay(alignment: .trailing) { edge }
                    .modifier(PointedAt(over: $over))
            }
            TitledText(title: on ? "On" : "Off", detail: on ? tool.cost : SmallTool.offCost).frame(maxWidth: .infinity, alignment: .leading)
            ExtraSwitch(tool: tool, tools: tools)
        }
        .padding(.leading, picture ? 14 : 0).padding(.trailing, 14).frame(minHeight: 56)
        .background(ink.surface).clipShape(shape).overlay { shape.strokeBorder(ink.line) }
        .landingRing(tool.switchKey ?? tool.id)
        .padding(.top, 14)
    }

    private var edge: some View { Rectangle().fill(ink.line).frame(width: 1) }
}

/// Shake to dim: the user's own blur and darkness on a large desktop, then every row Tiling's block had.
struct ShakeToDimPage: View {
    var look: Look = .shared
    var tools: SmallToolSettings = .shared

    var body: some View {
        KitLanding {
            KitPage(intro: "\(SmallTool.shakeToDim.what) Shake the mouse to start, and again to bring them back.") {
                ExtraHead(tool: .shakeToDim, tools: tools, picture: false)
                ShakeStage(look: look)
                FocusedWindowBlock(look: look, place: .focusedDim)
            }
        }
    }
}

/// The large desktop on Shake to dim's page: dimmed as the rows under it say, it plays while pointed at, or once through on
/// a press. The pointer makes as many swings in as many seconds as a real shake is set to take.
struct ShakeStage: View {
    @Environment(\.ink) private var ink
    @Environment(\.accessibilityReduceMotion) private var still
    let look: Look
    /// A render's second; the page's is 0.
    var at = 0.0
    @State private var over = false
    /// The press playing now, 0 for none.
    @State private var press = 0
    /// Room for its full height; lower in a narrow window, so the rows it follows stay in view under it.
    @State private var wide = true

    var body: some View {
        Button { if !still { press += 1 } } label: {
            Played(on: over || press > 0) { t in
                let play = ShakePlay(at: at + t, swings: look.defocusShakeSwings, within: look.defocusShakeWithin)
                Desk(dimmed: play.dim > 0.5, look: Defocus.look(strength: look.defocusStrength, dim: look.defocusDim, reduceTransparency: look.reduceTransparency))
                    .overlay {
                        GeometryReader { g in
                            PointerShape().fill(.white).stroke(.black, lineWidth: 1.5).frame(width: 20, height: 30)
                                .offset(x: g.size.width * (0.28 + 0.09 * play.swing), y: g.size.height * 0.5)
                        }
                    }
            }
            .frame(height: wide ? 290 : 190)
            .onGeometryChange(for: Bool.self) { $0.size.width >= 760 } action: { wide = $0 }
        }
        .buttonStyle(.plain).accessibilityLabel("Play the preview").accessibilityHidden(still)
        .modifier(PointedAt(over: $over))
        .onChange(of: over) { if !over { press = 0 } }
        .onPageLeave { press = 0 }
        .task(id: press) {
            guard press > 0 else { return }
            try? await Task.sleep(for: .seconds(ShakePlay.loop(look.defocusShakeWithin)))
            if !Task.isCancelled { press = 0 }
        }
        .padding(.top, 14)
    }

    /// Drawn again only when the dimming turns or a row changes, never per frame of the pointer.
    private struct Desk: View {
        @Environment(\.ink) private var ink
        let dimmed: Bool
        let look: Defocus.Look?
        var body: some View {
            MiniDesktop(windows: ["Ghostty", "Zen", "Notes"], inner: 14, outer: 18, border: 2, defocus: dimmed ? look : nil, large: true)
        }
    }
}

/// The tools that are on, under Extras in the sidebar, and the one open; Dictation and Read aloud are Voice's row.
struct ExtrasRows: View {
    @Environment(\.style) private var style
    let model: AppWindowModel
    let section: AppSection?
    var tools: SmallToolSettings = .shared

    var body: some View {
        ForEach(SmallTool.allCases.filter { $0.place.isToolPage && (tools.isOn($0) || $0.place == section) }) { tool in
            let on = tool.place == section, shape = RoundedRectangle(cornerRadius: style.radii.control + 1, style: .continuous)
            Button { model.go(AppPlace(tool.place)) } label: {
                Text(tool.name).styleText(\.body).foregroundStyle(style.color(on ? \.text : \.text3)).lineLimit(1)
                    .padding(.leading, 20).padding(.trailing, 2).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background { if on { shape.fill(style.color(\.raised)) } }
                    .overlay { if on { shape.strokeBorder(style.color(\.line)) } }
                    .contentShape(shape)
            }
            .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
        }
    }
}
