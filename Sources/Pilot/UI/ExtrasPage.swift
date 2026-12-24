import PilotCore
import SwiftUI

/// Tools › Extras (spec extras-page, Sven's direction A, 2026-12-24): the small tools Pilot is complete without, one card
/// each with a picture, its switch and what it costs while it is on; a card opens the tool's own page, which the sidebar
/// lists under Extras while the tool is on. Dictation and Read aloud open on Voice.
struct ExtrasPage: View {
    /// The tool's page picked, nil for the cards.
    var section: AppSection?
    var tools: SmallToolSettings = .shared
    var go: (AppPlace) -> Void = { _ in }

    static let intro = "Small tools Pilot works fine without. Turn on the ones you want. An off tool runs nothing."

    var body: some View {
        Group {
            switch section {
            case .focusedDim: ShakeToDimPage()
            case .cursorEffects: CursorEffectsPage()
            case .rings: RingsPage(go: go)
            case .canvas: CanvasToolPage()
            case .terminalDrop: TerminalDropPage()
            case .dmgInstall: DiskImagesPage()
            default: cards
            }
        }
        // In the settings process the list is the main app's: read again as the page shows.
        .onPageArrive { tools.refresh() }
    }

    private var cards: some View {
        KitPage(intro: Self.intro) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 14) {
                ForEach(SmallTool.allCases) { tool in ExtraCard(tool: tool, tools: tools) { go(AppPlace(tool.place)) } }
            }
            .padding(.top, 14)
        }
    }
}

/// One tool's card: its picture, name and switch, and what it costs.
private struct ExtraCard: View {
    @Environment(\.ink) private var ink
    let tool: SmallTool
    let tools: SmallToolSettings
    let open: () -> Void

    var body: some View {
        let on = tools.isOn(tool)
        VStack(alignment: .leading, spacing: 8) {
            Button(action: open) {
                Image(systemName: tool.symbol).font(.system(size: 28)).foregroundStyle(ink.text2).frame(maxWidth: .infinity, minHeight: 90).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityLabel("Open \(tool.name)")
            HStack { Text(tool.name).font(ink.ui(13, .medium)); Spacer(); ExtraSwitch(tool: tool, tools: tools) }
            Text(on ? tool.cost : SmallTool.offCost).font(ink.ui(12)).foregroundStyle(ink.muted)
        }
        .padding(12).background(ink.surface, in: .rect(cornerRadius: ink.radius(8)))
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

/// The head of a tool's own page: what it does, its switch and what it costs. The switch wears the landing ring of the
/// setting it flips, so a search for that setting lands on it.
struct ExtraHead: View {
    @Environment(\.ink) private var ink
    let tool: SmallTool
    var tools: SmallToolSettings = .shared

    var body: some View {
        let on = tools.isOn(tool)
        HStack(spacing: 12) {
            TitledText(title: Text(tool.name), detail: on ? tool.cost : SmallTool.offCost).frame(maxWidth: .infinity, alignment: .leading)
            ExtraSwitch(tool: tool, tools: tools)
        }
        .padding(.vertical, 10)
        .modifier(SwitchRing(key: tool.switchKey))
    }

    private struct SwitchRing: ViewModifier {
        let key: String?
        func body(content: Content) -> some View { if let key { content.landingRing(key) } else { content } }
    }
}

/// Shake to dim: the user's own blur and darkness on a small desktop, then every row Tiling's block had.
struct ShakeToDimPage: View {
    var look: Look = .shared

    var body: some View {
        KitLanding {
            KitPage(intro: SmallTool.shakeToDim.what) {
                ExtraHead(tool: .shakeToDim)
                MiniDesktop(windows: ["Ghostty", "Zen", "Notes"], inner: 10, outer: 10,
                            defocus: Defocus.look(strength: look.defocusStrength, dim: look.defocusDim, reduceTransparency: look.reduceTransparency))
                    .frame(height: 260).frame(maxWidth: 460)
                FocusedWindowBlock(look: look, place: .focusedDim)
            }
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
                    .padding(.leading, 20).padding(.trailing, 10).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background { if on { shape.fill(style.color(\.raised)) } }
                    .overlay { if on { shape.strokeBorder(style.color(\.line)) } }
                    .contentShape(shape)
            }
            .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
        }
    }
}
