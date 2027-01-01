import AppKit
import PilotCore
import SwiftUI

/// The notes editor's blocks that span lines (Q114, Sven 2026-10-15): fenced code, tables and toggles, found in the text as typed.
/// Pure, so the live preview's passes and the tests read the same blocks.
enum MarkdownBlocks {
    /// A fenced code block: its fence lines (their words, no line end) and every line from the opening fence to the end
    /// of the closing one, its line end included. An unclosed fence runs to the end of the note.
    struct Fence: Equatable {
        var block: NSRange
        var open: NSRange
        var close: NSRange?
    }

    /// A table: its lines' words (no line ends), the second the `|---|` line under the header; `block` spans them all.
    struct Table: Equatable {
        var block: NSRange
        var rows: [NSRange]
    }

    private static let fenceLine = try! NSRegularExpression(pattern: #"^[ ]{0,3}(```|~~~)"#)
    private static let separator = try! NSRegularExpression(pattern: #"^[ \t]*\|?[ \t]*:?-+:?[ \t]*(\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*$"#)

    /// Each line's words and the line with its end, in order.
    static func lines(_ s: NSString) -> [(words: NSRange, line: NSRange)] {
        var out: [(NSRange, NSRange)] = []
        s.enumerateSubstrings(in: NSRange(location: 0, length: s.length), options: [.byLines, .substringNotRequired]) { _, words, line, _ in
            out.append((words, line))
        }
        return out
    }

    static func fences(_ s: NSString) -> [Fence] {
        var found: [Fence] = []
        var open: (words: NSRange, line: NSRange, mark: String)?
        for (words, line) in lines(s) {
            let text = s.substring(with: words)
            guard let m = fenceLine.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) else { continue }
            let mark = (text as NSString).substring(with: m.range(at: 1))
            if let start = open {
                guard mark == start.mark else { continue }
                found.append(Fence(block: NSRange(location: start.line.location, length: NSMaxRange(line) - start.line.location), open: start.words, close: words))
                open = nil
            } else {
                open = (words, line, mark)
            }
        }
        if let start = open {
            found.append(Fence(block: NSRange(location: start.line.location, length: s.length - start.line.location), open: start.words, close: nil))
        }
        return found
    }

    /// Tables outside `skipping` (code blocks): a line starting with `|`, then a `|---|` line, then any further `|` lines.
    static func tables(_ s: NSString, skipping: [NSRange] = []) -> [Table] {
        let all = lines(s)
        func piped(_ i: Int) -> Bool {
            let words = all[i].words
            guard !skipping.contains(where: { NSIntersectionRange($0, all[i].line).length > 0 }) else { return false }
            return s.substring(with: words).trimmingCharacters(in: .whitespaces).hasPrefix("|")
        }
        func isSeparator(_ i: Int) -> Bool {
            let text = s.substring(with: all[i].words)
            return text.contains("-") && separator.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
        }
        var found: [Table] = []
        var i = 0
        while i < all.count {
            guard i + 1 < all.count, piped(i), piped(i + 1), isSeparator(i + 1) else { i += 1; continue }
            var end = i + 2
            while end < all.count, piped(end), !isSeparator(end) { end += 1 }
            let rows = all[i..<end].map(\.words)
            let block = NSRange(location: all[i].line.location, length: NSMaxRange(all[end - 1].line) - all[i].line.location)
            found.append(Table(block: block, rows: rows))
            i = end
        }
        return found
    }

    /// A toggle (Sven, 2026-11-21): its line `- ▾ Title` (open) or `- ▸ Title` (folded), its `- ▸` mark and whether it is
    /// folded, and the lines it holds: the lines under it indented deeper than it, blank ones between them included, up
    /// to the first line with words at its indent or less; nil when it holds none.
    struct Toggle: Equatable {
        var line: NSRange
        var mark: NSRange
        var folded: Bool
        var children: NSRange?
    }

    /// A toggle's triangles, and its mark (`- ▸`) as a pattern, which MarkdownFormat's line marks build on.
    static let folded = "▸", unfolded = "▾"
    static let toggleSign = #"[-*+][ \t][▸▾]"#
    /// A toggle line: its indent, then its mark (the triangle last), then the space.
    static let toggleLine = try! NSRegularExpression(pattern: #"^([ \t]*)("# + toggleSign + #")[ \t]"#)

    /// A line's indent in columns, a tab to the next of every four, where its words start, and whether it has none.
    static func indent(_ s: NSString, _ line: NSRange) -> (columns: Int, words: Int, blank: Bool) {
        var columns = 0, i = line.location
        while i < NSMaxRange(line), [32, 9].contains(s.character(at: i)) {
            columns = s.character(at: i) == 9 ? (columns / 4 + 1) * 4 : columns + 1
            i += 1
        }
        return (columns, i, i == NSMaxRange(line))
    }

    /// Lines pasted at `p`, made to stay where `p`'s line is: in a toggle's body (its line indented under a toggle line,
    /// at any depth), each line after the first gets that line's indent, a blank one none; on a toggle's own line, the
    /// first joins its title and the rest are its body, indented as Return indents them; anywhere else, as they are.
    /// AppKit's paste puts the lines after the first at no indent, which ended the toggle there.
    static func pasted(_ text: String, in s: NSString, at p: Int) -> String {
        let text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: #"[\r\u{2028}\u{2029}]"#, with: "\n", options: .regularExpression)
        guard text.contains("\n") else { return text }
        let line = s.lineRange(for: NSRange(location: min(p, s.length), length: 0))
        let own = indent(s, line)
        let skipping = fences(s).map(\.block)
        if !skipping.contains(where: { NSIntersectionRange($0, line).length > 0 }),
           let m = toggleLine.firstMatch(in: s as String, range: line) {
            return body(text, lead: s.substring(with: NSRange(location: line.location, length: m.range(at: 2).location - line.location)) + "  ")
        }
        guard own.columns > 0 else { return text }
        var below = own.columns, inToggle = false
        for (words, above) in lines(s).reversed() where NSMaxRange(above) <= line.location {
            let (columns, _, blank) = indent(s, words)
            guard !blank, columns < below else { continue }
            if !skipping.contains(where: { NSIntersectionRange($0, above).length > 0 }),
               toggleLine.firstMatch(in: s as String, range: words) != nil { inToggle = true; break }
            below = columns
            if columns == 0 { break }
        }
        guard inToggle else { return text }
        return body(text, lead: s.substring(with: NSRange(location: line.location, length: own.words - line.location)))
    }

    /// `text`'s lines after the first, each but a blank one led by `lead`.
    private static func body(_ text: String, lead: String) -> String {
        let parts = text.components(separatedBy: "\n")
        return ([parts[0]] + parts.dropFirst().map { $0.allSatisfy(\.isWhitespace) ? $0 : lead + $0 }).joined(separator: "\n")
    }

    /// The toggles outside `skipping` (code blocks), in order; a toggle inside another's lines is listed too.
    static func toggles(_ s: NSString, skipping: [NSRange] = []) -> [Toggle] {
        let all = lines(s)
        var found: [Toggle] = []
        for (n, (words, line)) in all.enumerated() {
            guard !skipping.contains(where: { NSIntersectionRange($0, line).length > 0 }),
                  let m = toggleLine.firstMatch(in: s as String, range: words) else { continue }
            let own = indent(s, words).columns
            var last: Int?
            for next in all[(n + 1)...] {
                let (columns, _, blank) = indent(s, next.words)
                if blank { continue }
                guard columns > own else { break }
                last = NSMaxRange(next.line)
            }
            let children = last.map { NSRange(location: NSMaxRange(line), length: $0 - NSMaxRange(line)) }
            let mark = m.range(at: 2)
            found.append(Toggle(line: line, mark: mark, folded: s.substring(with: NSRange(location: NSMaxRange(mark) - 1, length: 1)) == folded, children: children))
        }
        return found
    }

    /// A list line (Sven, 2026-12-10: nested lists): its indent, its sign (`-`, `*`, `+` or `12.`), where its words start,
    /// the item it sits under (the nearest list line above with less indent and no line at that indent or less between),
    /// how deep it sits in a run of its own kind (a bullet under a bullet, a number under a number) and its place among
    /// the items of its kind right under the same parent. Levels are the Markdown's own indent, so a note keeps them as
    /// plain text and any note written before reads the same.
    struct ListItem: Equatable {
        enum Kind { case bullet, dash, number, check, toggle }
        var line: NSRange
        /// Its indent, sign and the spaces after it; `lead` the indent alone.
        var mark: NSRange
        var lead: NSRange
        var sign: NSRange
        var kind: Kind
        var indent: Int
        /// The column its words start at: where a line nested under it starts.
        var content: Int
        var parent: Int?
        var depth: Int
        var ordinal: Int
    }

    static let listLine = try! NSRegularExpression(pattern: #"^([ \t]*)([-*+]|\d+[.)])[ \t]+"#)
    private static let boxOrTriangle = try! NSRegularExpression(pattern: #"^\[[ xX]\][ \t]|^[▸▾][ \t]"#)

    /// The list lines outside `skipping` (code blocks), in order, each with its parent, depth and place.
    static func listItems(_ s: NSString, skipping: [NSRange] = []) -> [ListItem] {
        var items: [ListItem] = []
        // The open items, deepest last, under a root; each with the kind and count of its last run of children.
        var stack: [(indent: Int, item: Int?, kind: ListItem.Kind?, count: Int)] = [(-1, nil, nil, 0)]
        for (words, line) in lines(s) {
            let (columns, _, blank) = indent(s, words)
            if blank { continue }
            while stack.count > 1, stack[stack.count - 1].indent >= columns { stack.removeLast() }
            let quiet = skipping.contains { NSIntersectionRange($0, line).length > 0 }
            guard !quiet, let m = listLine.firstMatch(in: s as String, range: words) else {
                // Words at this level end the run of items there.
                stack[stack.count - 1].kind = nil
                continue
            }
            let sign = m.range(at: 2), first = s.character(at: sign.location)
            let after = NSRange(location: NSMaxRange(m.range), length: NSMaxRange(words) - NSMaxRange(m.range))
            let kind: ListItem.Kind
            if boxOrTriangle.firstMatch(in: s as String, range: after) != nil, first < 48 || first > 57 {
                kind = s.substring(with: NSRange(location: after.location, length: 1)) == "[" ? .check : .toggle
            } else {
                kind = first == 43 ? .dash : (48...57).contains(first) ? .number : .bullet
            }
            let parent = stack[stack.count - 1]
            let ordinal = parent.kind == kind ? parent.count + 1 : 1
            stack[stack.count - 1].kind = kind
            stack[stack.count - 1].count = ordinal
            let depth = parent.item.map { items[$0].kind == kind ? items[$0].depth + 1 : 0 } ?? 0
            let content = columns + NSMaxRange(m.range) - sign.location
            items.append(ListItem(line: line, mark: m.range, lead: m.range(at: 1), sign: sign, kind: kind, indent: columns, content: content,
                                  parent: parent.item, depth: depth, ordinal: ordinal))
            stack.append((columns, items.count - 1, nil, 0))
        }
        return items
    }

    /// The marker a nested number shows in place of its digits: `a.` one level down, `i.` two down, then digits again;
    /// nil for any other item.
    static func nestedLabel(_ item: ListItem, sign: String) -> String? {
        guard item.kind == .number, item.depth % 3 != 0 else { return nil }
        let close = String(sign.suffix(1))
        return (item.depth % 3 == 1 ? letters(item.ordinal) : roman(item.ordinal)) + close
    }

    /// 1 a, 26 z, 27 aa.
    static func letters(_ n: Int) -> String {
        var n = max(n, 1), out = ""
        while n > 0 { n -= 1; out = String(UnicodeScalar(97 + n % 26)!) + out; n /= 26 }
        return out
    }

    /// 1 i, 4 iv, 9 ix, 14 xiv.
    static func roman(_ n: Int) -> String {
        var n = max(n, 1), out = ""
        for (value, numeral) in [(1000, "m"), (900, "cm"), (500, "d"), (400, "cd"), (100, "c"), (90, "xc"), (50, "l"), (40, "xl"),
                                 (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i")] {
            while n >= value { out += numeral; n -= value }
        }
        return out
    }

    /// Tab (`step` 1) or Shift-Tab (-1) on the list lines `picked` touches (Sven, 2026-12-10): each moves one level in
    /// with its own lines under it (under the item above it at its level, its words' column) or one level out (to its
    /// parent's indent), and the numbered lists round it count again, a nested run from 1. Nil when a picked line is no
    /// list line (a toggle's included), so Tab is the text view's; the edit changes nothing when no line can move.
    static func nest(_ s: NSString, _ picked: NSRange, by step: Int, skipping: [NSRange] = []) -> (range: NSRange, text: String, selection: NSRange)? {
        let items = listItems(s, skipping: skipping)
        let span = s.lineRange(for: picked)
        let targets = items.indices.filter { NSIntersectionRange(items[$0].line, span).length > 0 || items[$0].line.location == span.location }
        let all = lines(s)
        let worded = all.filter { NSIntersectionRange($0.line, span).length > 0 && !indent(s, $0.words).blank }.count
        guard !targets.isEmpty, targets.count == worded, targets.allSatisfy({ items[$0].kind != .toggle }) else { return nil }
        // The list block round the picked lines: up and down to a line of words at the left edge that is no list line.
        func free(_ i: Int) -> Bool {
            let (columns, _, blank) = indent(s, all[i].words)
            return blank || columns > 0 || items.contains { $0.line.location == all[i].line.location }
        }
        guard let first = all.firstIndex(where: { $0.line.location == items[targets[0]].line.location }),
              let last = all.firstIndex(where: { $0.line.location == items[targets[targets.count - 1]].line.location }) else { return nil }
        var top = first, foot = last
        while top > 0, free(top - 1) { top -= 1 }
        while foot + 1 < all.count, free(foot + 1) { foot += 1 }
        // Each line's new indent in columns: a moved item and every line under it shift by the same columns.
        var columns = (top...foot).map { indent(s, all[$0].words).columns }
        var moved = Set<Int>()
        for t in targets {
            let item = items[t]
            guard let at = all.firstIndex(where: { $0.line.location == item.line.location }), !moved.contains(at) else { continue }
            let delta: Int
            if step > 0 {
                guard let sibling = items[..<t].last(where: { $0.parent == item.parent && $0.indent == item.indent }) else { continue }
                delta = sibling.content - item.indent
            } else {
                guard item.indent > 0 else { continue }
                delta = (item.parent.map { items[$0].indent } ?? 0) - item.indent
            }
            // The item's line, then the lines under it: blank or indented deeper than it.
            var i = at
            repeat {
                columns[i - top] = max(columns[i - top] + delta, 0)
                moved.insert(i)
                i += 1
            } while i <= foot && (indent(s, all[i].words).blank || indent(s, all[i].words).columns > item.indent)
        }
        // The block's new text, moved lines with their indent in spaces; the caret's place in its words kept.
        var text = "", starts: [Int] = [], leads: [(old: Int, new: Int)] = []
        let base = all[top].line.location
        for i in top...foot {
            let (_, words, blank) = indent(s, all[i].words)
            let old = words - all[i].line.location
            let lead = moved.contains(i) && !blank ? String(repeating: " ", count: columns[i - top]) : s.substring(with: NSRange(location: all[i].line.location, length: old))
            starts.append((text as NSString).length)
            leads.append((old, (lead as NSString).length))
            text += lead + s.substring(with: NSRange(location: words, length: NSMaxRange(all[i].line) - words))
        }
        let (numbered, shifts) = renumber(text as NSString)
        func place(_ p: Int) -> Int {
            guard let i = (top...foot).last(where: { all[$0].line.location <= p }) else { return p }
            let k = i - top, within = p - all[i].line.location
            let into = within < leads[k].old ? leads[k].new : within - leads[k].old + leads[k].new
            let at = starts[k] + into
            return base + at + shifts.filter { $0.at <= at }.reduce(0) { $0 + $1.by }
        }
        let range = NSRange(location: base, length: NSMaxRange(all[foot].line) - base)
        let start = place(picked.location)
        return (range, numbered, NSRange(location: start, length: max(place(NSMaxRange(picked)) - start, 0)))
    }

    /// The numbered lists in `s` counted again: a top-level run from its first number, a nested run from 1; with where
    /// each number changed length, so a place after it moves.
    static func renumber(_ s: NSString) -> (text: String, shifts: [(at: Int, by: Int)]) {
        let items = listItems(s)
        let out = NSMutableString(string: s as String)
        var shifts: [(at: Int, by: Int)] = [], starts: [Int: Int] = [:]
        for (i, item) in items.enumerated().reversed() where item.kind == .number {
            // The run's first item: the nearest one before with the same parent and ordinal 1.
            let firstOfRun = items[...i].lastIndex { $0.parent == item.parent && $0.kind == .number && $0.ordinal == 1 } ?? i
            let start: Int
            if item.parent != nil { start = 1 } else if let known = starts[firstOfRun] { start = known } else {
                let sign = s.substring(with: items[firstOfRun].sign)
                // A longer number is text: counting on from it would overflow.
                start = Int(sign.dropLast()).flatMap { $0 < 1_000_000_000 ? $0 : nil } ?? 1
                starts[firstOfRun] = start
            }
            let sign = s.substring(with: item.sign)
            let number = "\(start + item.ordinal - 1)" + String(sign.suffix(1))
            guard number != sign else { continue }
            out.replaceCharacters(in: item.sign, with: number)
            shifts.append((NSMaxRange(item.sign), (number as NSString).length - item.sign.length))
        }
        return (out as String, shifts)
    }

    /// A row's cells: each cell's words, trimmed of the spaces round them (empty at the cell's place when it has none).
    /// The pipes at either end bound the row; `\|` is a pipe in the words.
    static func cells(_ s: NSString, row: NSRange) -> [NSRange] {
        var pipes: [Int] = []
        var i = row.location
        while i < NSMaxRange(row) {
            let c = s.character(at: i)
            if c == 92 /* \ */ { i += 2; continue }
            if c == 124 /* | */ { pipes.append(i) }
            i += 1
        }
        let text = s.substring(with: row).trimmingCharacters(in: .whitespaces)
        var bounds = pipes
        if !text.hasPrefix("|") { bounds.insert(row.location - 1, at: 0) }
        if !text.hasSuffix("|") || bounds.count < 2 { bounds.append(NSMaxRange(row)) }
        var cells: [NSRange] = []
        for (a, b) in zip(bounds, bounds.dropFirst()) {
            var start = a + 1, end = b
            while start < end, [32, 9].contains(s.character(at: start)) { start += 1 }
            while end > start, [32, 9].contains(s.character(at: end - 1)) { end -= 1 }
            cells.append(NSRange(location: start, length: end - start))
        }
        return cells
    }
}

/// A sketch a note already holds (pilot-ui-redesign T28): its strokes drawn as paths. ImageIO reads no SVG, so a
/// sketch's link draws through `picture(at:)`.
extension Sketch {
    /// One stroke as a path in the sketch's own points, origin top left (a flipped context): round ends and joins, as
    /// the SVG says.
    static func path(_ stroke: Sketch.Stroke) -> NSBezierPath {
        let path = NSBezierPath()
        path.lineWidth = stroke.width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        for (i, p) in stroke.drawn.enumerated() {
            i == 0 ? path.move(to: NSPoint(x: p.x, y: p.y)) : path.line(to: NSPoint(x: p.x, y: p.y))
        }
        return path
    }

    /// Strokes every line in a flipped context of the sketch's size, a stroke with no ink in `ink`.
    func draw(ink: NSColor) {
        for stroke in strokes {
            // Inks were checked as #rrggbb when the sketch was read.
            let colour = stroke.ink.map { NSColor(Color(hex: Contrast.hex($0))) } ?? ink
            (stroke.tool == .marker ? colour.withAlphaComponent(colour.alphaComponent * Self.markerOpacity) : colour).setStroke()
            Self.path(stroke).stroke()
        }
    }

    /// The sketch a link names as a picture at its own size, drawn when shown: `textColor` is read then, so the ink
    /// follows the note's light or dark look; nil when the file is not a sketch Pilot wrote.
    static func picture(at url: URL, ink: NSColor = .textColor) -> NSImage? {
        guard let sketch = read(at: url) else { return nil }
        return NSImage(size: NSSize(width: sketch.width, height: sketch.height), flipped: true) { _ in
            sketch.draw(ink: ink)
            return true
        }
    }
}

/// On a table's lines while it draws as a grid: where its column lines fall (from the text's left edge, the last its
/// right edge) and each row's characters, the `|---|` line second.
final class MarkdownTableGrid: NSObject {
    let columns: [CGFloat]
    let rows: [NSRange]

    init(columns: [CGFloat], rows: [NSRange]) {
        self.columns = columns
        self.rows = rows
    }
}

/// Which side of its words a hidden mark sits on (`.notesHidden`'s value): an inline span's opening or closing mark, or
/// neither (`plain`: a fence line, a picture's link, a table's pipes, a line's own marks).
enum NotesMarkSide: Int {
    case plain, open, close
}

extension NSAttributedString.Key {
    /// Characters drawn as nothing and taking no room: a mark, on every line (Q285); its value is its NotesMarkSide.
    static let notesHidden = NSAttributedString.Key("PilotNotesHidden")
    /// On a list's `-`, drawn clear: its depth in a run of bullets; a dot (then a ring, then a square) is drawn in its place.
    static let notesBullet = NSAttributedString.Key("PilotNotesBullet")
    /// On a line's own marks from its start (heading, quote, list or check mark): the caret starts its words after them.
    static let notesLineMark = NSAttributedString.Key("PilotNotesLineMark")
    /// On a dashed list's `+`: drawn as a dash in its place (Apple Notes' Dashed List, 2026-11-20).
    static let notesDash = NSAttributedString.Key("PilotNotesDash")
    /// On a quote's lines, their ends included, so a quote's lines read as one callout.
    static let notesQuote = NSAttributedString.Key("PilotNotesQuote")
    /// On a fenced code block's lines: its start, so two blocks one under the other stay two panels.
    static let notesCodeBlock = NSAttributedString.Key("PilotNotesCodeBlock")
    /// On a table drawn as a grid: its MarkdownTableGrid.
    static let notesTable = NSAttributedString.Key("PilotNotesTable")
    /// On a toggle's `- ▸`, drawn clear: whether it is folded; its triangle is drawn in its place.
    static let notesToggle = NSAttributedString.Key("PilotNotesToggle")
    /// On a nested number's digits, drawn clear: the letter or numeral drawn in their place (`a.`, `i.`).
    static let notesNumber = NSAttributedString.Key("PilotNotesNumber")
}
