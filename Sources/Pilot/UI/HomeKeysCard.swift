import AppKit
import PilotCore
import SwiftUI

// Home's Your keys (Sven, Q887 "keys"): the keyboard coloured by how often each key's bind ran, and one bind to try.

/// What Your keys shows: the Hyper binds, how often each ran by any route (its key, a mouse button, a menu), and one that
/// has not been counted yet.
@MainActor
struct HomeKeyUse {
    let binds: HomeBinds
    /// How often each action ran, of all time; nil when that could not be read, and then no key is coloured and none offered.
    let counts: [String: Int]?
    let never: Never?
    private let most: Int

    /// `key` is its cap, as the layout in use prints it.
    struct Never { let code: Int64, key: String, action: String, label: String }

    /// `functionRow`: the board draws it, so the bind to try may be on it.
    init(binds: HomeBinds, counts: [String: Int]?, board: BindsKeyboard.Board, functionRow: Bool, engine: Engine) {
        (self.binds, self.counts) = (binds, counts)
        most = binds.bound.values.compactMap(\.first).map { counts?[$0] ?? 0 }.max() ?? 0
        never = counts.flatMap { Self.never(binds, counts: $0, board: board, functionRow: functionRow, engine: engine) }
    }

    /// A key's step from Rarely to Often, against the bind run most: from 1, 4, 14 and 40 % of its count. Nil for one never
    /// counted, which keeps a plain key's look.
    static let steps = [0.01, 0.04, 0.14, 0.4]
    func step(_ code: Int64) -> Int? {
        guard let action = binds.bound[code]?.first, binds.infos[action] != nil, let count = counts?[action], count > 0 else { return nil }
        let share = Double(count) / Double(max(most, 1))
        return Self.steps.count { share >= $0 }
    }

    /// The modules a bind worth trying comes from first: Captures, Pilot, Apps, System, Windows, Workspaces.
    private static let order = [3, 5, 0, 4, 1, 2]

    /// The bind to try: on a key the board draws, never counted, itself and its tool on; Pilot's own tools before an app of
    /// yours, then in the board's order, so it stays the same until it runs. Not the password bind: a press in a password
    /// field is never counted (PressLog.ran), so it may be in use.
    private static func never(_ binds: HomeBinds, counts: [String: Int], board: BindsKeyboard.Board, functionRow: Bool, engine: Engine) -> Never? {
        let hidden = SmallToolSettings.shared.hidden, layerKeys = engine.settings.layerKeys, store = engine.binds.store
        let unused = board.spots.compactMap { spot -> Never? in
            guard functionRow || !spot.onFunctionRow, !BindsKeyboard.isLayerKey(spot, layerKeys: layerKeys, layer: .hyper),
                  let code = spot.code, let action = binds.bound[code]?.first, let info = binds.infos[action],
                  counts[action, default: 0] == 0, action != HomeProblems.passwordAction, !store.isDisabled(action),
                  SmallTool.hiding(action, hidden: hidden) == nil else { return nil }
            return Never(code: code, key: HomeKeys.caps(Key(keyCode: code), space: "Space", board: board).joined(), action: action, label: info.label)
        }
        func rank(_ never: Never) -> Int {
            AppLink(id: never.action) != nil ? order.count : order.firstIndex(of: binds.module(never.action)) ?? order.count
        }
        return unused.enumerated().min { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }?.element
    }
}

extension HomeKeyUse.Never {
    /// What it does, and its first sentence alone: what the card has room for.
    var what: String { Abilities.what(action, label: label) }
    var firstWords: String { what.range(of: ". ").map { what[..<$0.lowerBound] + "." } ?? what }

    /// The page its kind is set on.
    @MainActor func page(_ binds: HomeBinds) -> AppPage {
        switch binds.infos[action]?.module {
        case "captures": .captures
        case "windows": .tiling
        case "workspaces": .workspaces
        default: .binds
        }
    }
}

/// The five colours from Rarely to Often: the theme's accent laid over the card, stronger each step.
enum HomeHeat {
    static let strength = [0.08, 0.22, 0.44, 0.73, 1]

    static func fill(_ step: Int, _ colors: StyleColors) -> Paint { Paint(colors.accent.rgb, colors.accent.alpha * strength[step]) }
    static func ring(_ colors: StyleColors) -> Paint { Paint(colors.text.rgb, 0.12) }
    /// The text's colour or the one for text on the accent, whichever reads better on the step.
    static func ink(_ step: Int, _ colors: StyleColors) -> Paint {
        let ground = Contrast.hex(Contrast.mix(Contrast.rgb(colors.accent.rgb), Contrast.rgb(colors.panel.rgb), strength[step]))
        return Contrast.ratio(colors.text.rgb, ground) >= Contrast.ratio(colors.onAccent.rgb, ground) ? colors.text : colors.onAccent
    }
}

extension StyleColors {
    /// Home's quiet words and bars: text4 where it reads on a card (on glass it is text3's own), else text3.
    var quiet: Paint { Contrast.ratio(text4.rgb, panel.rgb) >= 3 ? text4 : text3 }
}

/// "Rarely", the five colours, "Often".
struct HomeHeatScale: View {
    @Environment(\.style) private var style

    var body: some View {
        HStack(spacing: 3) {
            Text("Rarely").padding(.trailing, 4)
            ForEach(HomeHeat.strength.indices, id: \.self) { step in
                let shape = RoundedRectangle(cornerRadius: 3, style: .continuous)
                shape.fill(Color(HomeHeat.fill(step, style.colors))).overlay { shape.strokeBorder(Color(HomeHeat.ring(style.colors))) }
                    .frame(width: 14, height: 10)
            }
            Text("Often").padding(.leading, 4)
        }
        .styleText(\.small).foregroundStyle(style.color(\.quiet))
        .accessibilityElement(children: .ignore).accessibilityLabel("Colours from rarely to often run")
    }
}

/// The keyboard's card. In a big window the keys carry their names and their apps' icons; smaller, the legends alone, and
/// the bind to try stands beside them.
struct HomeKeysCard: View {
    @Environment(\.style) private var style
    let use: HomeKeyUse
    let boards: KeyboardCaptions.Boards
    let mode: HomeGrid.Mode

    var body: some View {
        let big = mode == .big
        HomeCard(title: "Your keys", note: use.counts == nil ? nil : "How often each bind ran", heat: use.counts != nil) {
            HStack(alignment: .top, spacing: 26) {
                HomeKeysBoard(use: use, boards: boards, named: big)
                if !big, let never = use.never {
                    HStack(spacing: 24) {
                        InstrumentRule(vertical: true)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(HomeNeverCard.title).styleText(\.caption).foregroundStyle(style.color(\.quiet))
                            HomeNeverCaps(key: never.key).padding(.top, 12).padding(.bottom, 14)
                            HomeNeverWords(never: never)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(width: 190)
                }
            }
            .padding(.horizontal, 16).padding(.top, big ? 0 : 4).padding(.bottom, 16)
        }
    }
}

/// The bind to try as a card of its own (a big window), or as one row that opens its page (a small one).
struct HomeNeverCard: View {
    @Environment(\.style) private var style
    let never: HomeKeyUse.Never
    let page: AppPage
    let row: Bool
    let open: (AppPlace) -> Void

    /// Claims nothing: a press in a password field is never counted, so Pilot cannot say a bind was never pressed.
    static let title = "Worth a try"

    var body: some View {
        if row {
            Button { open(AppPlace(page)) } label: {
                HStack(spacing: 14) {
                    HomeNeverCaps(key: never.key, side: 33)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(never.label).styleText(\.row).foregroundStyle(style.color(\.text))
                        Text(Self.title).styleText(\.caption).foregroundStyle(style.color(\.quiet))
                    }
                    .lineLimit(1)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(style.color(\.text2))
                }
                .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: style.points(58), alignment: .leading)
                .styleSurface(\.card)
                .contentShape(.rect)
            }
            .buttonStyle(FacePress()).help("Open \(page.title)")
        } else {
            HomeCard(title: Self.title, page: page, open: open) {
                HStack(spacing: 18) {
                    HomeNeverCaps(key: never.key)
                    HomeNeverWords(never: never)
                }
                .padding(.horizontal, 16).padding(.bottom, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
    }
}

private struct HomeNeverWords: View {
    @Environment(\.style) private var style
    let never: HomeKeyUse.Never

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(never.label).styleText(\.row).foregroundStyle(style.color(\.text)).lineLimit(2)
            Text(never.firstWords).styleText(\.caption).foregroundStyle(style.color(\.quiet))
                .help(never.what)
        }
    }
}

/// The Hyper key's cap and the bind's own, large.
private struct HomeNeverCaps: View {
    @Environment(Engine.self) private var engine
    @Environment(\.style) private var style
    let key: String
    var side: CGFloat = 44

    var body: some View {
        HStack(spacing: side < 44 ? 4 : 6) {
            cap(engine.settings.layerKeys.symbol, hyper: true)
            cap(key, hyper: false)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("Hyper \(key)")
    }

    private func cap(_ text: String, hyper: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: side * 8 / 44, style: .continuous)
        let size = side * (text.count > 5 ? 11 : 17) / 44  // "Right Control" smaller.
        return Group {
            if let symbol = InstrumentKey.symbols[text] { Image(systemName: symbol).font(.system(size: size)) }
            else { Text(text).font(style.font(\.key, size: size / style.scale)) }
        }
        .foregroundStyle(style.color(hyper ? \.accentText : \.text)).fixedSize()
        .padding(.horizontal, side * 0.25).frame(minWidth: side, minHeight: side)
        .background(style.color(hyper ? \.accentSoft : \.raised), in: shape)
        .overlay { shape.strokeBorder(style.color(hyper ? \.accent : \.line2)) }
    }
}

/// The keyboard, in one Canvas: some eighty keys cost Home's first visit one view.
private struct HomeKeysBoard: View {
    @Environment(Engine.self) private var engine
    @Environment(\.style) private var style
    let use: HomeKeyUse
    let boards: KeyboardCaptions.Boards
    /// The function row, taller keys, each with its bind's name or its app's icon; else the legends alone, in the middle.
    let named: Bool

    private var gap: CGFloat { named ? 5 : 4 }
    private var key: CGFloat { named ? 60 : 34 }
    private var function: CGFloat { 34 }
    private var height: CGFloat { named ? function + 5 * (key + gap) : 5 * key + 4 * gap }

    var body: some View {
        let layerKeys = engine.settings.layerKeys
        let marks = named ? InstrumentBoardFit.Marks(use.binds, boards: boards) : nil
        Canvas { context, size in
            let unit = (size.width + gap) / boards.compact.width
            for spot in boards.compact.spots where named || !spot.onFunctionRow {
                draw(spot, frame(spot, unit: unit), unit: unit, hyper: BindsKeyboard.isLayerKey(spot, layerKeys: layerKeys, layer: .hyper),
                     marks: marks, in: context)
            }
        }
        .frame(maxWidth: .infinity).frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Keyboard").accessibilityValue(told)
    }

    /// The binds run most, for VoiceOver.
    private var told: String {
        let counts = use.counts ?? [:]
        let top = use.binds.bound.compactMap { code, actions in actions.first.map { (code, $0, counts[$0] ?? 0) } }
            .filter { $0.2 > 0 }.sorted { ($1.2, $0.0) < ($0.2, $1.0) }.prefix(3)
        guard !top.isEmpty else { return "\(use.binds.bound.count) keys bound" }
        return "Run most: " + top.map { "\(boards.compact.caption($0.0)), \(use.binds.infos[$0.1]?.label ?? $0.1), \($0.2) times" }.joined(separator: "; ")
    }

    private func frame(_ spot: BindsKeyboard.Spot, unit: CGFloat) -> CGRect {
        let y = named ? (spot.row == 0 ? 0 : function + gap + CGFloat(spot.row - 1) * (key + gap)) : CGFloat(spot.row - 1) * (key + gap)
        let height = spot.row == 0 ? function : spot.isoReturn ? 2 * key + gap : key
        return CGRect(x: spot.x * unit, y: y, width: max(0, spot.width * unit - gap), height: height)
    }

    private func draw(_ spot: BindsKeyboard.Spot, _ rect: CGRect, unit: CGFloat, hyper: Bool, marks: InstrumentBoardFit.Marks?, in context: GraphicsContext) {
        let colors = style.colors, step = spot.code.flatMap(use.step), never = spot.code != nil && spot.code == use.never?.code
        // A bind never counted, or whose count could not be read, is drawn bound, without a colour.
        let bound = spot.code.flatMap { use.binds.bound[$0]?.first }.map { use.binds.infos[$0] != nil } ?? false
        let fill = hyper ? colors.accentSoft : never ? colors.raised : step.map { HomeHeat.fill($0, colors) } ?? (bound ? colors.key : colors.keyFree)
        let ring = hyper ? colors.accent : never ? colors.text : bound ? HomeHeat.ring(colors) : colors.line
        let ink = hyper ? colors.accentText : never ? colors.text : step.map { HomeHeat.ink($0, colors) } ?? (bound ? colors.text : colors.text4)

        let line: CGFloat = never ? 1.5 : 1
        let shape = KeyShape(radius: min(6, style.radii.key), notch: spot.isoReturn ? .init(step: unit * 0.25, upper: key) : nil)
        context.fill(shape.path(in: rect), with: .color(Color(fill)))
        context.stroke(shape.inset(by: line / 2).path(in: rect), with: .color(Color(ring)), lineWidth: line)

        let legend = legend(spot, hyper: hyper, ink: ink, in: context)
        guard let marks else {
            return context.draw(legend, at: CGPoint(x: rect.midX + (spot.isoReturn ? unit * 0.125 : 0), y: spot.isoReturn ? rect.minY + key / 2 : rect.midY))
        }
        if spot.onFunctionRow { return context.draw(legend, at: CGPoint(x: rect.minX + 7, y: rect.midY), anchor: .leading) }
        context.draw(legend, at: CGPoint(x: rect.minX + 6, y: rect.minY + 6), anchor: .topLeading)
        let shows = marks.shows(spot)
        if case .image(let icon)? = shows.glyph {
            let side = InstrumentBoardKey.large
            return context.draw(Image(nsImage: icon), in: CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2 + 4, width: side, height: side))
        }
        let notch = spot.isoReturn ? unit * 0.25 : 0, room = rect.width - 6 - 4 - notch
        guard let name = hyper ? "Hyper" : shows.name,
              let scale = InstrumentBoardFit.wordScale(name, room: room, measure: InstrumentBoardFit.measure(style.type.keyName)) else { return }
        let face = style.font(\.keyName, size: style.type.keyName.size * scale / style.scale)
        let words = context.resolve(Text(name).font(face).foregroundStyle(Color(ink)))
        let least = context.resolve(Text("X").font(face)).measure(in: rect.size)
        let size = words.measure(in: CGSize(width: room, height: least.height * 2 + 1))
        context.draw(words, in: CGRect(x: rect.minX + 6 + notch, y: rect.maxY - 5 - size.height, width: room, height: size.height))
    }

    /// The key's sign, letter or word; a word on a small key a little smaller, so it stays inside.
    private func legend(_ spot: BindsKeyboard.Spot, hyper: Bool, ink: Paint, in context: GraphicsContext) -> GraphicsContext.ResolvedText {
        let sign: String? = switch spot.modifier { case .ctrl: "⌃"; case .alt: "⌥"; case .cmd: "⌘"; default: nil }
        let text = hyper && !named ? "Hyper" : sign ?? BindsKeyboard.printed(spot), full = style.type.key.size / style.scale
        if let symbol = InstrumentKey.symbols[text] {
            return context.resolve(Text(Image(systemName: symbol)).font(.system(size: style.type.key.size, weight: .medium)).foregroundStyle(Color(ink)))
        }
        let size = named || text.count <= 2 ? full : full * (spot.width < 1.3 ? 0.83 : 0.91)
        return context.resolve(Text(text).font(style.font(\.key, size: size)).foregroundStyle(Color(ink)))
    }
}
