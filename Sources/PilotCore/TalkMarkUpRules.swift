import CoreGraphics
import Foundation

/// Talk and mark up's rules (spec talk-and-mark-up): the key held to draw, the shape a drag makes with its number, and
/// where each number goes in the words.
public enum TalkMarkUpRules {
    /// The tools on its row, in the editor's order.
    public static let tools: [MarkTool] = [.arrow, .rect, .ellipse, .pen, .highlighter]

    /// The key held to draw: Control, else Option, else Command, the first that moves no window, draws no zoom box, is no
    /// layer key and no dictation key; Fn when all three are taken.
    public static func drawKey(drag: DragModifier, zoom: DragModifier, layerKeys: [LayerKey], dictation: DictationKey) -> DragModifier {
        let held = Set((layerKeys + [dictation.layerKey].compactMap { $0 }).compactMap(\.modifierMask))
        return [.ctrl, .alt, .cmd].first { key in key != drag && key != zoom && key.mask.map(held.contains) != true } ?? .fn
    }

    /// The mark a drag through `points` makes; nil while it is too short to be one, a click among them.
    public static func kind(_ tool: MarkTool, through points: [CGPoint]) -> Mark.Kind? {
        guard let a = points.first, let b = points.last else { return nil }
        let box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        switch tool {
        case .arrow: return hypot(box.width, box.height) >= 8 ? .arrow(from: a, to: b, curved: false) : nil
        case .rect: return max(box.width, box.height) >= 8 ? .rect(box, filled: false) : nil
        case .ellipse: return max(box.width, box.height) >= 8 ? .ellipse(box, filled: false) : nil
        case .pen, .highlighter:
            let reach = points.reduce(0) { max($0, hypot($1.x - a.x, $1.y - a.y)) }
            return reach < 8 ? nil : tool == .pen ? .pen(points) : .highlight(points)
        default: return nil
        }
    }

    /// Where a mark's number sits: at the tail of an arrow or a stroke, at the top left of a shape, all of it on the display.
    public static func badge(_ kind: Mark.Kind, within size: CGSize, diameter: CGFloat) -> CGPoint {
        let at: CGPoint = switch kind {
        case .arrow(let from, _, _): from
        case .rect(let box, _): box.origin
        case .ellipse(let box, _): CGPoint(x: box.minX + box.width * 0.15, y: box.minY + box.height * 0.15)
        case .pen(let points), .highlight(let points): points.first ?? .zero
        default: .zero
        }
        let r = diameter / 2 + 2
        return CGPoint(x: min(max(at.x, r), max(size.width - r, r)), y: min(max(at.y, r), max(size.height - r, r)))
    }

    /// `text` with each mark's number after the word being said as it was drawn, "make this [1] bigger". `heard`: the live
    /// words up to then, which differ from the text's own where a word was misheard or tidied away.
    public static func numbered(_ text: String, _ marks: [(number: Int, heard: String)]) -> String {
        var ends: [String.Index] = [], words: [String] = []
        for piece in text.split(whereSeparator: \.isWhitespace) {
            // Before the word's own full stop or comma.
            ends.append(piece.lastIndex { $0.isLetter || $0.isNumber }.map(piece.index(after:)) ?? piece.endIndex)
            words.append(plain(piece))
        }
        var out = text
        // From the last back, so an index stays right; two on one word keep their order.
        for (place, numbers) in Dictionary(grouping: marks, by: { place(of: $0.heard.split(whereSeparator: \.isWhitespace).map(plain), in: words) }).sorted(by: { $0.key > $1.key }) {
            let said = numbers.map { "[\($0.number)]" }.joined(separator: " ")
            if words.isEmpty { return said }
            if place == 0 { out = said + " " + out } else { out.insert(contentsOf: " " + said, at: ends[place - 1]) }
        }
        return out
    }

    /// How many of `words` `heard` covers: the start of `words` it takes the fewest changes to turn `heard` into, the
    /// longest of those.
    static func place(of heard: [String], in words: [String]) -> Int {
        var row = Array(0...words.count)
        for (i, word) in heard.enumerated() {
            var before = row[0]
            row[0] = i + 1
            for j in words.indices {
                let changed = before + (words[j] == word ? 0 : 1)
                before = row[j + 1]
                row[j + 1] = min(changed, row[j] + 1, before + 1)
            }
        }
        return row.indices.reversed().min { row[$0] < row[$1] } ?? 0
    }

    private static func plain(_ word: Substring) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }
}
