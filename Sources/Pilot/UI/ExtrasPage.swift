import PilotCore
import SwiftUI

/// Tools › Extras (one page of cards since Sven, 2026-12-29, Q871): the small tools Pilot is complete without, a card each
/// with its switch, and a card's settings in a popup, built while it is open.
struct ExtrasPage: View {
    var tools: SmallToolSettings = .shared
    var go: (AppPlace) -> Void = { _ in }
    /// The tool whose settings are open.
    @State var opened: SmallTool?
    @Environment(\.blockLanding) private var landing

    var body: some View {
        KitPage {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3), spacing: 14) {
                ForEach(SmallTool.extras) { tool in ExtraCard(tool: tool, tools: tools) { opened = tool } }
            }
            .padding(.top, 14).pageWide()
        }
        // Open across a page switch, its page built meanwhile: a web app's or a widget's form in it keeps what is half typed.
        .sheet(item: $opened) { tool in ExtraPopup(tool: tool, tools: tools) { opened = nil; go($0) }.holdsPage().pilotSheet() }
        // A link or a search for a tool, or for a setting of its, opens its popup.
        .onChange(of: landing?.place, initial: true) {
            guard let landing, let tool = SmallTool.extras.first(where: { $0.place == landing.place }) else { return }
            opened = tool
            landing.landed()
        }
    }
}

/// How many are on, beside the page's title (InstrumentToolbar); its own view, so a switch redraws no card.
struct ExtrasCount: View {
    @Environment(\.ink) private var ink
    var tools: SmallToolSettings = .shared
    var body: some View {
        Text("\(SmallTool.extras.count(where: tools.isOn)) of \(SmallTool.extras.count) on").font(ink.ui(12.5)).foregroundStyle(ink.text2)
    }
}

/// One tool: its glyph, its name and what it does; a click opens its settings. Its switch lies over the card, never inside the
/// card's button: a button in a button's label fires either.
private struct ExtraCard: View {
    @Environment(\.ink) private var ink
    @Environment(\.style) private var style
    let tool: SmallTool
    let tools: SmallToolSettings
    let open: () -> Void
    @State private var pointed = false

    var body: some View {
        let on = tools.isOn(tool)
        Button(action: open) {
            VStack(alignment: .leading, spacing: 2) {
                KitTile(symbol: tool.symbol, colour: .neutral, size: 36)
                Spacer(minLength: 14)
                Text(tool.name).font(ink.ui(13.5, .semibold)).foregroundStyle(ink.text)
                Text(tool.what).font(ink.ui(12)).foregroundStyle(ink.text2).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
            }
            .opacity(on ? 1 : 0.55)
            .padding(14).frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
            .blockSurface()
            .overlay { if pointed { RoundedRectangle(cornerRadius: style.radii.card, style: .continuous).strokeBorder(ink.line2) } }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { pointed = $0 }
        .accessibilityLabel("\(tool.name) settings").accessibilityHint(tool.what)
        .overlay(alignment: .topTrailing) { ExtraSwitch(tool: tool, tools: tools).padding(16) }
    }
}

/// A tool's settings over its card: the tool's own page, its head first, and Done (Esc too).
struct ExtraPopup: View {
    @Environment(\.style) private var style
    let tool: SmallTool
    var tools: SmallToolSettings = .shared
    /// Leaves the popup for another place of the window.
    var go: (AppPlace) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 0) {
            KitLanding { settings }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            HStack {
                Spacer()
                PopupDone()
            }
            .padding(.horizontal, style.density.page).padding(.vertical, 14)
        }
        .frame(width: size.width, height: size.height)
    }

    /// As much as the tool's settings need; more of them scrolls.
    private var size: CGSize {
        switch tool {
        case .rings, .webApps, .desktopWidgets: CGSize(width: 980, height: 640)
        case .readAloud: CGSize(width: 640, height: 540)
        case .shakeToDim: CGSize(width: 640, height: 660)
        case .canvas: CGSize(width: 560, height: 390)
        case .zoomBox: CGSize(width: 560, height: 340)
        case .terminalDrop: CGSize(width: 560, height: 310)
        case .finderCut: CGSize(width: 560, height: 285)
        default: CGSize(width: 560, height: 240)
        }
    }

    @ViewBuilder private var settings: some View {
        switch tool {
        case .readAloud: ReadAloudPage()
        case .canvas: CanvasToolPage()
        case .desktopWidgets: WidgetsPage()
        case .webApps: WebAppsSettingsView()
        case .terminalDrop: TerminalDropPage()
        case .zoomBox: ZoomBoxPage()
        case .rings: RingsPage(go: go)
        case .shakeToDim: ShakeToDimPage()
        case .diskImages: DiskImagesPage()
        case .finderCut: FinderCutPage()
        // On Desktop › Cursor and on Voice.
        case .cursorEffects, .dictation: EmptyView()
        }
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

/// The head of a tool's settings: its tile, its name, what it does and its switch. It wears the landing ring of the setting the
/// switch flips, so a search for that setting lands on it.
struct ExtraHead: View {
    @Environment(\.ink) private var ink
    let tool: SmallTool
    var tools: SmallToolSettings = .shared
    /// What its one line leaves out: a second sentence, and an ⓘ.
    var more: String?
    var info: String?

    var body: some View {
        HStack(spacing: 13) {
            KitTile(symbol: tool.symbol, colour: .neutral, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(tool.name).styleText(\.pageTitle).foregroundStyle(ink.text).accessibilityAddTraits(.isHeader)
                IntroLine(info: info) {
                    Text([tool.what, more].compactMap(\.self).joined(separator: " ")).font(ink.ui(12.5)).foregroundStyle(ink.text2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            ExtraSwitch(tool: tool, tools: tools)
        }
        .frame(maxWidth: .infinity).landingRing(tool.switchKey ?? tool.id)
        .padding(.top, 4).pageWide()
    }
}
