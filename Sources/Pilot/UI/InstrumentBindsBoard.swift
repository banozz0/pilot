import AppKit
import PilotCore
import SwiftUI

/// Where Instrument's board puts its keys (the mockup's 52 pt keys, 30 pt function row and 5 pt gaps, tighter on a
/// narrow board) and whether its names fit: the 75 % board while every name fits its key whole, on two lines at most (one
/// on the function row), at the key name's size or with a name too long for its key a little smaller (`gentle`); else the
/// board in two halves, its keys twice as wide; where not even that holds a long one-word name (the least window's board),
/// that name shrinks on its key, never under `leastScale`, rather than lose its end. Only the names that need it shrink.
@MainActor
struct InstrumentBoardFit {
    let board: BindsKeyboard.Board
    /// The least a name on this board is drawn at, of its size.
    var scale: CGFloat = 1

    static let key: CGFloat = 52, function: CGFloat = 30, between: CGFloat = 16
    static let gentle: CGFloat = 0.9, leastScale: CGFloat = 0.7

    /// The gap between keys and a key's sides inside its hairline: the mockup's 5, 6 and 5 (`.k`); 4, 4 and 3 on a board
    /// under 600 pt, so its split keys hold their names.
    struct Spacing: Equatable {
        let gap: CGFloat, leading: CGFloat, trailing: CGFloat
        init(width: CGFloat) {
            let wide = width >= 600
            gap = wide ? 5 : 4
            leading = wide ? 6 : 4
            trailing = wide ? 5 : 3
        }
    }
    /// A name's air inside its room, so one that fits by a hair never meets the key's edge.
    static let air: CGFloat = 1

    /// What each key says beyond its legend, the same on the whole board and its halves: an app's icon alone (centred)
    /// on a key a key and a half wide or less, else the glyph at the top right and the name at the foot; on the function
    /// row the glyph, or the name where the key has none.
    struct Marks {
        let names: [Int64: String]
        let glyphs: [Int64: BoardKey.Glyph]
        /// Each key's width on the 75 % board, which says whether it holds an app's icon beside a name.
        let widths: [Int64: Double]

        /// The tab's: each bound key's short name and its picture where no other key shows the same; a key whose bind
        /// Pilot does not know says nothing, drawn free.
        @MainActor init(_ binds: HomeBinds, boards: KeyboardCaptions.Boards) {
            self.init(names: binds.names.filter { binds.infos[binds.bound[$0.key]?.first ?? ""] != nil },
                      glyphs: binds.pictures(on: boards.compact.codes.union(KeyNames.tapped.keys)), compact: boards.compact)
        }

        init(names: [Int64: String], glyphs: [Int64: BoardKey.Glyph], compact: BindsKeyboard.Board) {
            self.names = names
            self.glyphs = glyphs.filter { names[$0.key] != nil }
            widths = Dictionary(compact.spots.compactMap { s in s.code.map { ($0, s.width) } }, uniquingKeysWith: { a, _ in a })
        }

        func shows(_ spot: BindsKeyboard.Spot) -> (name: String?, glyph: BoardKey.Glyph?, centred: Bool) {
            guard let code = spot.code, let name = names[code] else { return (nil, nil, false) }
            let glyph = glyphs[code]
            if case .image? = glyph, (widths[code] ?? 1) <= 1.5 { return (nil, glyph, true) }
            if spot.onFunctionRow, glyph != nil { return (nil, glyph, false) }
            return (name, glyph, false)
        }
    }

    /// The board and whether its names shrink, for keys `width` wide in all.
    /// `whole` keeps the 75 % board, its names at the least scale, where it would split.
    static func best(_ marks: Marks, boards: KeyboardCaptions.Boards, width: CGFloat, measure: (String) -> CGFloat, whole: Bool = false) -> InstrumentBoardFit {
        for board in whole ? [boards.compact] : [boards.compact, boards.split] {
            let rooms = rooms(marks, on: board, width: width)
            if let scale = [1, gentle].first(where: { fits(rooms, measure: measure, scale: $0) }) { return InstrumentBoardFit(board: board, scale: scale) }
        }
        return InstrumentBoardFit(board: whole ? boards.compact : boards.split, scale: leastScale)
    }

    static func fits(_ rooms: [(name: String, room: CGFloat, lines: Int)], measure: (String) -> CGFloat, scale: CGFloat = 1) -> Bool {
        rooms.allSatisfy { (lines($0.name, room: $0.room / scale, measure: measure) ?? .max) <= $0.lines }
    }

    /// Every named key on `board`: its name, the room its key gives it and how many lines it may take.
    static func rooms(_ marks: Marks, on board: BindsKeyboard.Board, width: CGFloat) -> [(name: String, room: CGFloat, lines: Int)] {
        let unit = unit(board, width: width), spacing = Spacing(width: width)
        return board.spots.compactMap { spot in
            marks.shows(spot).name.map {
                ($0, room(spot, frame: frame(spot, unit: unit, gap: spacing.gap), unit: unit, spacing: spacing), spot.onFunctionRow ? 1 : 2)
            }
        }
    }

    /// The room a key `frame` gives its name: its width less its sides and an ISO Return's notch.
    static func room(_ spot: BindsKeyboard.Spot, frame: CGRect, unit: CGFloat, spacing: Spacing) -> CGFloat {
        frame.width - spacing.leading - spacing.trailing - (spot.isoReturn ? unit * 0.25 : 0)
    }

    /// The least a name may be drawn at, and the step its scale takes: a name's size is one of a few, so a window resize
    /// makes no new font (DisplayFaces keeps every size it makes).
    static let leastWords: CGFloat = 0.5, wordStep: CGFloat = 0.05

    /// The scale, at most 1 and on `wordStep`'s grid, at which `name`'s longest word fits `room` whole, so the whole board
    /// shrinks a name rather than break a word (simplify-pages T14, Sven's Q36); nil where even `leastWords` cannot hold it,
    /// and the key shows its legend and glyph alone, its name in its tip.
    static func wordScale(_ name: String, room: CGFloat, measure: (String) -> CGFloat) -> CGFloat? {
        let widest = name.split(separator: " ").map { measure(String($0)) }.max() ?? 0
        guard widest + air > room else { return 1 }
        let scale = ((room - air) / widest / wordStep).rounded(.down) * wordStep
        return scale >= leastWords ? scale : nil
    }

    /// The lines `text` wraps to in `room`, word by word; nil when one word alone is wider than the room.
    static func lines(_ text: String, room: CGFloat, measure: (String) -> CGFloat) -> Int? {
        var lines = 1, line: CGFloat = 0
        let space = measure(" ")
        for word in text.split(separator: " ").map(String.init) {
            let w = measure(word)
            guard w + air <= room else { return nil }
            if line > 0, line + space + w + air > room { lines += 1; line = w } else { line += (line > 0 ? space : 0) + w }
        }
        return lines
    }

    /// A text's width in `role`'s face at its size with its tracking; measured once per text and role.
    static func measure(_ role: TypeRole) -> (String) -> CGFloat {
        let font = StyleTokens.nsFont(role), face = String(describing: role.face)
        return { text in
            let id = Measured(text: text, size: role.size, tracking: role.tracking, face: face)
            if let w = measured[id] { return w }
            let w = (text as NSString).size(withAttributes: [.font: font]).width + CGFloat(role.size * role.tracking) * CGFloat(text.count)
            measured[id] = w
            return w
        }
    }
    private struct Measured: Hashable { let text: String, size: Double, tracking: Double, face: String }
    private static var measured: [Measured: CGFloat] = [:]

    /// The width one key unit takes on `board` drawn `width` wide: the key and the gap after it.
    static func unit(_ board: BindsKeyboard.Board, width: CGFloat) -> CGFloat { max(0, width + Spacing(width: width).gap) / board.width }

    static func frame(_ spot: BindsKeyboard.Spot, unit: CGFloat, gap: CGFloat) -> CGRect {
        let rows = BindsKeyboard.Board.rowsPerHalf
        let row = spot.row % rows, top = CGFloat(spot.row / rows) * (half(gap) + between)
        let y = top + (row == 0 ? 0 : function + gap + CGFloat(row - 1) * (key + gap))
        let height = row == 0 ? function : spot.isoReturn ? 2 * key + gap : key
        return CGRect(x: spot.x * unit, y: y, width: spot.width * unit - gap, height: height)
    }

    /// One half's height: the function row and five rows.
    static func half(_ gap: CGFloat) -> CGFloat { function + 5 * (key + gap) }
    static func height(_ board: BindsKeyboard.Board, gap: CGFloat) -> CGFloat { CGFloat(board.halves) * half(gap) + CGFloat(board.halves - 1) * between }
}

/// One Instrument key: what it is on the tab shown, and with that its fill, ring and ink.
@MainActor enum InstrumentBoardKey {
    enum Kind: Equatable {
        case free, modifier, held, hyper, bound

        /// What `spot` is on `layer`; `bound`: it holds an action Pilot knows (one it does not draws free).
        static func of(_ spot: BindsKeyboard.Spot, bound: Bool, layer: BindsKeyboard.Layer, layerKeys: [LayerKey]) -> Kind {
            if BindsKeyboard.isLayerKey(spot, layerKeys: layerKeys, layer: layer) { return .hyper }
            if BindsKeyboard.isHeld(spot, layer: layer) { return .held }
            return bound ? .bound : spot.code == nil || spot.modifier != nil ? .modifier : .free
        }
        /// Whether a click picks it: right Control only while a bind is on it.
        func picks(_ spot: BindsKeyboard.Spot) -> Bool { spot.code != nil && (spot.modifier == nil || self == .bound) }

        /// `role`, or the ink on the layer key's fill, on a held modifier's and on a module's colour (`group`).
        func ink(_ role: KeyPath<StyleColors, Paint>, group: Int?) -> KeyPath<StyleColors, Paint> {
            switch self {
            case .hyper: \.onAccent
            case .held: \.onHyper
            case .bound where group != nil: role == \.text ? \.onGroup : \.onGroup2
            default: role
            }
        }

        func fill(_ colors: StyleColors, group: Int?) -> Paint {
            switch self {
            case .bound: group.map { colors.groups[$0 % colors.groups.count] } ?? colors.key
            case .hyper: colors.accent
            case .held: colors.hyper
            case .free, .modifier: colors.keyFree
            }
        }

        /// A bound key's ring is its depth's; a free one's the faint hairline; the layer key has none.
        func ring(_ style: StyleTokens) -> Paint? {
            switch self {
            case .bound: style.depth.boardKey.ring
            case .hyper: nil
            case .held: style.colors.accentLine
            case .free, .modifier: style.colors.keyRing
            }
        }
    }

    /// An app icon's side at the top right, and centred on a key it has alone.
    static let small: CGFloat = 17, large: CGFloat = 26
}

/// A key's legend in the key face; a sign the mono face lacks (⌦, the arrows) as its line icon at the face's size.
struct InstrumentLegend: View {
    @Environment(\.style) private var style
    let text: String

    var body: some View {
        if let symbol = InstrumentKey.symbols[text] {
            Image(systemName: symbol).font(.system(size: style.type.key.size, weight: .medium)).accessibilityLabel(text)
        } else {
            Text(text).styleText(\.key)
        }
    }
}
