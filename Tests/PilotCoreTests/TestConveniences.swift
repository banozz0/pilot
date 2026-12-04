import CoreGraphics
import Foundation
@testable import PilotCore

// Members only the tests call, moved out of the app (code audit 2026-12-04, Q479): the tests drive them as before.

extension Activity {
    public static func heat(cpu: Double, memory: UInt64, physicalMemory: UInt64) -> Heat {
        max(heat(cpu: cpu), heat(memory: memory, physicalMemory: physicalMemory))
    }

    public static func heat(cpu: Double) -> Heat { cpu >= 70 ? .hog : cpu >= 20 ? .busy : .calm }

    /// The rows whose name holds `query` (any case) or whose pid is it, else, when none, those a typo of it names
    /// (FuzzyRanker.Filter); an app whose own name does not match keeps only its helpers that do. A blank query keeps
    /// everything.
    public static func filtered(_ rows: [Row], query: String) -> [Row] {
        let filter = FuzzyRanker.Filter(query), q = filter.typed
        guard !q.isEmpty else { return rows }
        return filter.search { test in filtered(rows) { String($0.pid) == q || test([$0.name]) } }
    }

    private static func filtered(_ rows: [Row], by hit: (Row) -> Bool) -> [Row] {
        rows.compactMap { row in
            if hit(row) { return row }
            let children = row.children.filter(hit)
            guard !children.isEmpty else { return nil }
            var kept = row
            kept.children = children
            return kept
        }
    }

    public static func filtered(_ snapshot: Snapshot, query: String) -> Snapshot {
        Snapshot(apps: filtered(snapshot.apps, query: query), background: filtered(snapshot.background, query: query))
    }
}

extension RailLayout {
    /// The list's foot: the area's key, then how to step through its pages when it has more than one; `rows` counts the
    /// rows listed under its pages that ⌃Tab steps through too (Extensions' installed extensions).
    public static func hint(_ area: AppArea, rows: Int = 0) -> String {
        [area.keyHint, area.title].filter { !$0.isEmpty }.joined(separator: " ") + (area.pages.count + rows > 1 ? " · ⌃Tab next page" : "")
    }
}

extension BarSettings {
    /// Moves `kind`'s slot one place along the top bar, `step` -1 left or 1 right: within its side, and past a side's end
    /// into the next side's near end. Nothing goes before Pilot's icon; a reading the Group gathers has no slot to move.
    public mutating func nudge(_ kind: BarKind, by step: Int) { nudge(.kind(kind), by: step) }
}

extension ControlGate.Ask {
    /// The question `pilot add <collection>` asks: an install for packages, web apps and extensions; nil for Pilot's
    /// own lists (aliases, quicklinks, snippets, …), where adding runs nothing.
    public static func add(to collection: String, _ row: String) -> Self? {
        Software.allCases.first { $0.collection == collection }.map { install($0, row) }
    }

    public static func remove(from collection: String, _ row: String) -> Self? {
        Software.allCases.first { $0.collection == collection }.map { remove($0, row) }
    }
}

extension ControlGate.Ask.Software {
    /// The collection that holds it.
    public var collection: String {
        switch self {
        case .package: "packages"
        case .webApp: "webapps"
        case .extension: "extensions"
        }
    }
}

extension Dropdown {
    /// The Workspaces header's keys: the layer key's sign and 1 to the highest tile, at least 4, as Home's tile says.
    public static func workspaceKeys(layerKeys: [LayerKey], count: Int) -> String { "\(layerKeys.symbol) 1–\(max(4, count))" }
}

extension Extension.BarAnswer {
    /// The strongest tone it carries, its own or a gauge's: alert over warn over fine.
    public var loudest: Extension.Tone? {
        ([tone] + gauges.map(\.tone)).compactMap { $0 }.max { $0.rank < $1.rank }
    }
}

extension GhosttyConfigBlock {
    /// `file` without the block and the blank line `splice` put before it: the bytes before the first apply.
    public static func removing(from file: String) throws(Problem) -> String {
        if case .broken = marked.locate(file.components(separatedBy: "\n")) { throw .brokenMarkers }
        return marked.removing(from: file) ?? file
    }
}

extension GhosttyFiles {
    /// Takes Pilot's look out: the block leaves the config and the include is deleted; the backup stays. Returns whether
    /// anything changed.
    @discardableResult
    public func remove() throws -> Bool {
        let configChanged = try InPlaceFile.update(config) { try GhosttyConfigBlock.removing(from: $0) }
        let hadInclude = FileManager.default.fileExists(atPath: include)
        if hadInclude { try FileManager.default.removeItem(atPath: include) }
        return hadInclude || configChanged
    }
}

extension Giphy {
    /// The GIFs (or stickers) of a search's answer; one missing a preview or a file is left out.
    public static func parse(_ data: Data, kind: Kind = .gifs) throws -> [WebGIF] {
        try page(data, kind: kind).gifs
    }
}

extension MarkedBlock {
    /// `file` without the block and the blank line `appending` put before it; nil when there is no block or it is broken.
    public func removing(from file: String) -> String? {
        var lines = file.components(separatedBy: "\n")
        guard case .at(let b, let e) = locate(lines) else { return nil }
        lines.removeSubrange(b...e)
        if b > 0, lines[b - 1].isEmpty, lines[b...].allSatisfy(\.isEmpty) { lines.remove(at: b - 1) }
        return lines.joined(separator: "\n")
    }
}

extension MarkupDocument {
    /// The front capture mark under `point` as drawn (Mark.hit); the editor finds backdrop marks where it shows them.
    public func mark(at point: CGPoint) -> Mark? {
        marks.last { $0.layer == .capture && $0.hit(point) }
    }
}

extension BarDrop {
    /// Where a drop at `x` lands in the macOS menu bar's row of Pilot's items (`slots` as drawn, hidden ones with no
    /// width): before the first drawn slot whose middle is right of it, the caret between the two; past them all, last.
    public static func menuTarget(x: Double, slots: [Slot], dragging: BarKind) -> (index: Int, caret: Double) {
        menuTarget(x: x, slots: slots, dragging: .kind(dragging))
    }
}

extension MenuBarStats.Choices {
    static let statsDefaults = MenuBarStats.fromStats([:])
}

extension MouseKeys.Catch {
    public static func removed(_ button: String) -> String { "Remove: \(button) does its own job again." }
}

extension NoteStore {
    /// Scratch.md as Pilot wrote it before Scratch was kept empty (2026-10-15); still read as an empty Scratch.
    static let scratchText = "# Scratch\n\n"
}

extension PilotStyle {
    /// A saved pick: Current (removed 2026-10-11), Toybox (2026-11-19) and anything unknown read as Instrument.
    public init(saved: String?) { self = saved.flatMap(Self.init(rawValue:)) ?? .instrument }
}

extension PilotTheme {
    /// A tile with no colour of its own (Plain text): on a dark theme the raised colour lifted 16 % toward white, else
    /// the second text.
    public var neutral: UInt32 { dark ? Contrast.hex(Contrast.mix([255, 255, 255], Contrast.rgb(raised), 0.16)) : text2 }
}

extension PlanCLI {
    /// The instruction, which the CLI takes as an argument; the text goes on stdin, never in an argument (`ps` lists
    /// those). codex appends stdin after it as a `<stdin>` block.
    public static func prompt(for job: QuickAI.Job) -> String { prompt(job.prompt) }
}

extension SystemPane {
    public var url: URL { URL(string: "x-apple.systempreferences:\(id)")! }
}

extension StatsOverview {
    /// One part of a ring: a name, its amount and its words.
    public struct Slice: Equatable, Sendable {
        public let name: String
        public let amount: Double
        public init(name: String, amount: Double) { self.name = name; self.amount = amount }
    }

    /// The first `most` items with an amount, then Other for what `total` holds beyond them; nothing past the total, so a
    /// ring never draws more than its whole.
    public static func slices(_ items: [Slice], total: Double, most: Int = 5) -> [Slice] {
        var left = max(0, total)
        var kept: [Slice] = []
        for item in items.filter({ $0.amount > 0 }).prefix(most) where left > 0 {
            let amount = min(item.amount, left)
            kept.append(Slice(name: item.name, amount: amount))
            left -= amount
        }
        // Other only when it is more than a rounding's worth of the whole.
        if left > total * 0.005 { kept.append(Slice(name: "Other", amount: left)) }
        return kept
    }

    /// The average of what was read; nil when nothing was.
    public static func average(_ values: [Double?]) -> Double? {
        let read = values.compactMap(\.self)
        return read.isEmpty ? nil : read.reduce(0, +) / Double(read.count)
    }

    /// A per-minute rate's total: each minute's average rate, a minute long.
    public static func total(perMinute rates: [Double?]) -> Double { rates.reduce(0) { $0 + ($1 ?? 0) * 60 } }

    /// "just now", "4 min ago", "1 h ago": how long since a finding was first seen.
    public static func ago(_ since: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(since) / 60)
        return minutes < 1 ? "just now" : minutes < 60 ? "\(minutes) min ago" : "\(minutes / 60) h ago"
    }
}

extension WorkspaceScroll {
    public static func step(_ e: Event) -> Fire? {
        guard e.isNotch else { return nil }
        let rolledUp = e.inverted ? e.delta < 0 : e.delta > 0
        return rolledUp ? .previous : .next
    }
}

extension ConnectedDisplay {
    /// This display is the one `pin` names, as `named(by:in:)` reads it with this display alone.
    public func matches(_ pin: MonitorPin) -> Bool { Self.named(by: pin, in: [self]) != nil }
}
