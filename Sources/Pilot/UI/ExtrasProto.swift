import PilotCore
import SwiftUI

enum ExtraPlace { case page, detail }
extension EnvironmentValues { @Entry var extraPlace = ExtraPlace.page }

/// The key a tool's row shows, if it has one.
extension SmallTool {
    @MainActor var protoKey: String? {
        switch self {
        case .readAloud: ReadAloud.id
        case .canvas: CanvasLauncher.newID
        case .terminalDrop: TerminalDrop.actionID
        case .lazygit: "apps.lazygit"
        default: nil
        }
    }
}

struct ReadAloudPage: View {
    @State private var sections: (mine: [SpeechVoice.Section], rest: [SpeechVoice.Section]) = ([], [])
    var speech: ReadAloudSettings = .shared
    var body: some View {
        KitPage(intro: SmallTool.readAloud.what) {
            ExtraHead(tool: .readAloud)
            ReadAloudBlock(speech: speech, mine: sections.mine, rest: sections.rest, part: .all)
        }
        .task { let p = Locale.preferredLanguages; sections = SpeechVoice.sections(SpeechVoice.listed(SpeechVoice.shown(speech.voices), preferred: p), preferred: p) }
    }
}

/// B: the list with its switches, and the picked tool beside it.
struct ExtrasSplit: View {
    @Environment(\.ink) private var ink
    let section: AppSection?
    let tools: SmallToolSettings
    let go: (AppPlace) -> Void
    let detail: (AppSection) -> AnyView
    @State private var narrow = false
    var body: some View {
        let current = SmallTool.proto.first { $0.place == section } ?? SmallTool.proto[0]
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    PartHeading(text: "\(SmallTool.proto.filter { tools.isOn($0) }.count) of \(SmallTool.proto.count) on").padding(.horizontal, 10).padding(.bottom, 2)
                    ForEach(SmallTool.proto) { row($0, on: $0 == current) }
                }
                .padding(.horizontal, 8).padding(.top, 14)
            }
            .frame(width: narrow ? 218 : 252)
            ink.line.frame(width: 1)
            detail(current.place).environment(\.extraPlace, .detail).id(current).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 760 } action: { narrow = $0 }
    }
    private func row(_ tool: SmallTool, on: Bool) -> some View {
        let live = tools.isOn(tool)
        return Button { go(AppPlace(tool.place)) } label: {
            KitRow(selected: on) {
                if !narrow { KitTile(symbol: tool.symbol, colour: .neutral, size: 28).opacity(live ? 1 : 0.5) }
                Text(tool.name).font(ink.ui(13, .semibold)).foregroundStyle(live ? ink.text : ink.muted)
                Spacer(minLength: 40)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) { ExtraSwitch(tool: tool, tools: tools).padding(.trailing, 10) }
    }
}

/// A: one calm list.
struct ExtrasList: View {
    @Environment(\.ink) private var ink
    let tools: SmallToolSettings
    let go: (AppPlace) -> Void
    var body: some View {
        KitPage(intro: "Small tools you can switch on. Click one for its settings.") {
            block("On", SmallTool.proto.filter { tools.isOn($0) }).pageWide()
            block("Off", SmallTool.proto.filter { !tools.isOn($0) }).pageWide()
        }
    }
    private func block(_ title: String, _ list: [SmallTool]) -> some View {
        KitBlock(title: title) {
            Text("\(list.count)").font(ink.mono(11.5))
        } content: {
            VStack(spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.element) { i, tool in
                BlockRow(first: i == 0) {
                    HStack(spacing: 12) {
                        KitTile(symbol: tool.symbol, colour: .neutral, size: 32).opacity(tools.isOn(tool) ? 1 : 0.5)
                        TitledText(title: tool.name, detail: tool.what).padding(.vertical, 9)
                        Spacer(minLength: 8)
                        if tools.isOn(tool), let key = tool.protoKey { BindKey(action: key) }
                        ExtraSwitch(tool: tool, tools: tools)
                        Image(systemName: "chevron.right").font(ink.ui(11, .semibold)).foregroundStyle(ink.muted)
                    }
                }
            }
            }
        }
    }
}

/// C: small tiles, the ones on first.
struct ExtrasTiles: View {
    @Environment(\.ink) private var ink
    let tools: SmallToolSettings
    let go: (AppPlace) -> Void
    var body: some View {
        KitPage(intro: "Small tools you can switch on. Click one for its settings.") {
            CardGrid(minimum: 250, spacing: 12, most: 3, stretch: true) {
                ForEach(SmallTool.proto.filter { tools.isOn($0) } + SmallTool.proto.filter { !tools.isOn($0) }) { tile($0) }
            }
            .padding(.top, 16)
        }
    }
    private func tile(_ tool: SmallTool) -> some View {
        let on = tools.isOn(tool), shape = RoundedRectangle(cornerRadius: ink.blockRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                KitTile(symbol: tool.symbol, colour: .neutral, size: 36).opacity(on ? 1 : 0.5)
                Spacer()
                ExtraSwitch(tool: tool, tools: tools)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(tool.name).font(ink.ui(14, .semibold)).foregroundStyle(on ? ink.text : ink.text2)
                Text(tool.what).font(ink.ui(12)).foregroundStyle(ink.muted)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(on ? ink.surface : .clear).clipShape(shape).overlay { shape.strokeBorder(ink.line) }
    }
}
