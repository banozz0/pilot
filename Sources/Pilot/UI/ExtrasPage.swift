import PilotCore
import SwiftUI

/// Tools › Extras (Sven's pick A, 2026-12-27): the small tools Pilot is complete without in one list, each with its switch,
/// and the one picked beside it with its settings. The list has the keyboard as the page shows: the arrows pick, Space
/// flips the picked one's switch.
struct ExtrasPage: View {
    @Environment(\.ink) private var ink
    @Environment(\.style) private var style
    /// The tool picked (AppWindowModel.section).
    var section: AppSection?
    var tools: SmallToolSettings = .shared
    var go: (AppPlace) -> Void = { _ in }
    /// A small window: the list without its tiles and its rows closer, so all of them show.
    @State private var small = false
    @FocusState private var focused: Bool
    /// What last worked the list: the picked row wears the keyboard's ring from the first key on until a click. Nothing yet as
    /// the page arrives, so a Space meant to scroll shows the ring first and switches no tool.
    @State private var use = Use.nothing
    private enum Use { case nothing, keys, pointer }

    var body: some View {
        let current = SmallTool.extras.first { $0.place == section } ?? SmallTool.extras[0]
        HStack(spacing: 0) {
            list(current).frame(width: small ? 218 : 252)
            InstrumentRule(vertical: true)
            page(current).id(current).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 760 || $0.size.height < 540 } action: { small = $0 }
        .onPageArrive { focused = true }
        .onPageLeave { use = .nothing }
    }

    private func list(_ current: SmallTool) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    PartHeading(text: "\(SmallTool.extras.count(where: tools.isOn)) of \(SmallTool.extras.count) on").padding(.horizontal, 10).padding(.bottom, 2)
                    ForEach(SmallTool.extras) { row($0, picked: $0 == current).id($0) }
                }
                .padding(.horizontal, 8).padding(.vertical, small ? 10 : 14)
            }
            .focusable().focused($focused).focusEffectDisabled()
            .onMoveCommand { move($0, from: current) }
            // A held Space flips once.
            .onKeyPress(.space, phases: [.down, .repeat]) {
                if $0.phase == .down {
                    if use != .nothing { tools.set(current, on: !tools.isOn(current)) }
                    use = .keys
                }
                return .handled
            }
            .onChange(of: current) { scroll.scrollTo(current) }
            // Tab moves it here too, and only the event says so.
            .onChange(of: focused) { if focused, let event = NSApp.currentEvent, event.type == .keyDown, event.keyCode == 48 { use = .keys } }
        }
    }

    /// Its switch is over the row's right, never inside the row's button: a button in a button's label fires either.
    private func row(_ tool: SmallTool, picked: Bool) -> some View {
        let on = tools.isOn(tool)
        return Button { focused = true; use = .pointer; go(AppPlace(tool.place)) } label: {
            KitRow(selected: picked, height: small ? 32 : 42) {
                if !small { KitTile(symbol: tool.symbol, colour: .neutral, size: 28).opacity(on ? 1 : 0.5) }
                Text(tool.name).font(ink.ui(13, .semibold)).foregroundStyle(on ? ink.text : ink.muted)
                Spacer(minLength: 40)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).focusable(false)
        .overlay { if picked, focused, use == .keys { RoundedRectangle(cornerRadius: style.radii.control, style: .continuous).strokeBorder(ink.accent, lineWidth: ink.pickedStroke).allowsHitTesting(false) } }
        .overlay(alignment: .trailing) { ExtraSwitch(tool: tool, tools: tools).padding(.trailing, 10) }
    }

    private func move(_ direction: MoveCommandDirection, from current: SmallTool) {
        let step = switch direction { case .up: -1; case .down: 1; default: 0 }
        use = .keys
        guard step != 0, let at = SmallTool.extras.firstIndex(of: current), SmallTool.extras.indices.contains(at + step) else { return }
        go(AppPlace(SmallTool.extras[at + step].place))
    }

    @ViewBuilder private func page(_ tool: SmallTool) -> some View {
        switch tool {
        case .readAloud: ReadAloudPage()
        case .canvas: CanvasToolPage()
        case .desktopWidgets: WidgetsPage()
        case .webApps: WebAppsSettingsView()
        case .terminalDrop: TerminalDropPage()
        case .lazygit: LazygitPage()
        case .zoomBox: ZoomBoxPage()
        case .rings: RingsPage(go: go)
        case .shakeToDim: ShakeToDimPage()
        case .diskImages: DiskImagesPage()
        // On Look and on Voice.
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
