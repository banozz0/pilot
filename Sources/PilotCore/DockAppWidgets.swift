import Foundation

/// A widget beside an app's icon in Pilot's dock (icon faces round 2, Sven 2026-12-19: "keep the icons, add widgets next
/// to them", picked per app by right-click; spec Projects/Pilot/specs/dock-widgets.html): the icon stays as it is and a
/// small box or a rectangle of the app's live reading stands beside it. What it reads follows from the app.
public enum DockAppWidgetKind: String, Codable, CaseIterable, Sendable {
    case calendar, music, weather

    public static let calendars: Set<String> = ["com.apple.iCal"]
    public static let players: Set<String> = ["com.apple.Music", "com.spotify.client", "rocks.spotifast.Spotifast"]
    public static let weathers: Set<String> = ["com.apple.weather"]

    /// The widget an app can have: Calendar's, a music player's or Weather's. `playing` is the bundle id of the app the Mac
    /// plays from now, which can have the music widget too.
    public static func of(_ bundleID: String?, playing: String? = nil) -> DockAppWidgetKind? {
        guard let id = bundleID else { return nil }
        if calendars.contains(id) { return .calendar }
        if weathers.contains(id) { return .weather }
        return players.contains(id) || id == playing ? .music : nil
    }
}

/// How big the widget beside an icon is: none, a small box the icon's size, or a rectangle three icon places wide.
public enum DockAppWidgetSize: String, Codable, CaseIterable, Sendable {
    case none, box, rectangle

    /// Its row in the app's Widget submenu.
    public var title: String {
        switch self {
        case .none: "None"
        case .box: "Small box"
        case .rectangle: "Rectangle"
        }
    }

    /// The icon places (an icon and its gap) it adds beside the icon: the row fits, magnifies and drags by places, so a
    /// widget's width never follows its words and the pill keeps its width as a reading changes.
    public var places: Int {
        switch self {
        case .none: 0
        case .box: 1
        case .rectangle: 3
        }
    }

    /// A size as `pilot dock widget` takes it: its raw value or its title, any case.
    public init?(name: String) {
        let word = name.trimmingCharacters(in: .whitespaces).lowercased()
        guard let found = Self.allCases.first(where: { $0.rawValue == word || $0.title.lowercased() == word }) else { return nil }
        self = found
    }
}

/// One app's widget: what it reads and how big it is.
public struct DockAppWidget: Codable, Equatable, Sendable {
    public var kind: DockAppWidgetKind
    public var size: DockAppWidgetSize

    public init(kind: DockAppWidgetKind, size: DockAppWidgetSize) { self.kind = kind; self.size = size }
}

/// The icon row with widgets beside some icons, measured in places: each app takes its icon's place and its widget's.
public enum DockRow {
    /// The places each app takes, its icon's and its widget's (nil for none).
    public static func places(_ widgets: [DockAppWidget?]) -> [Int] { widgets.map { 1 + ($0?.size.places ?? 0) } }

    /// Each icon's centre from the row's left end: places `icon + gap` apart, an icon first in its own places.
    public static func centres(places: [Int], icon: Double, gap: Double) -> [Double] {
        var at = 0, centres: [Double] = []
        for n in places {
            centres.append(Double(at) * (icon + gap) + icon / 2)
            at += n
        }
        return centres
    }

    /// Whether `x` is on the icon at `centre` or a neighbour's place, places `slot` apart.
    public static func isBy(_ x: Double, centre: Double, slot: Double) -> Bool { abs(x - centre) < slot * 1.5 }
}

extension DragGap {
    /// Where a dragged app lands among pieces of `spans` widths, `dx` from its place `from`, held to `reach`: past a
    /// neighbour once its leading edge crosses that neighbour's middle. Even spans land where `place(from:dx:slot:reach:)`
    /// lands them.
    public static func place(from: Int, dx: Double, spans: [Double], reach: ClosedRange<Int>) -> Int {
        guard spans.indices.contains(from) else { return from }
        var starts: [Double] = [], x = 0.0
        for span in spans { starts.append(x); x += span }
        let left = starts[from] + dx, right = left + spans[from]
        var to = from
        if dx > 0 {
            for j in spans.indices where j > from && right >= starts[j] + spans[j] / 2 { to = j }
        } else if dx < 0 {
            for j in spans.indices.reversed() where j < from && left <= starts[j] + spans[j] / 2 { to = j }
        }
        return min(max(to, reach.lowerBound), reach.upperBound)
    }
}

/// The words of a widget beside an icon (the mockups' Q214 B: a small capitals label over a value); `warn` draws the
/// label in the warning's amber, as the next event widget does for an event under way or starting within ten minutes.
public struct DockAppFace: Equatable, Sendable {
    public var label: String
    public var value: String
    public var warn = false

    public init(label: String, value: String, warn: Bool = false) { self.label = label; self.value = value; self.warn = warn }

    /// Calendar's: the next event today, or the date. `events` are today's, nil while Pilot may not read Calendar, which
    /// shows the date alone (never asked here). A box carries the time, a rectangle the event's title.
    public static func calendar(_ events: [ClockEvent]?, now: Date, size: DockAppWidgetSize, calendar: Calendar = .autoupdatingCurrent,
                                locale: Locale = .autoupdatingCurrent) -> DockAppFace {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let clock = { (date: Date) in date.formatted(style.hour(.twoDigits(amPM: .omitted)).minute()) }
        let box = size == .box
        let endOfDay = calendar.startOfDay(for: now).addingTimeInterval(86_400)
        guard let next = DockFaces.timed(events ?? []).first(where: { $0.end > now && $0.start < endOfDay }) else {
            if box { return DockAppFace(label: now.formatted(style.weekday(.abbreviated)), value: String(calendar.component(.day, from: now))) }
            return DockAppFace(label: now.formatted(style.weekday(.wide)), value: events == nil ? now.formatted(style.day().month(.wide)) : "Nothing left today")
        }
        let title = next.title.isEmpty ? "Event" : next.title
        if next.start <= now {
            return box ? DockAppFace(label: "Until", value: clock(next.end), warn: true) : DockAppFace(label: "Now · until \(clock(next.end))", value: title, warn: true)
        }
        let minutes = Int((next.start.timeIntervalSince(now) / 60).rounded(.up)), soon = minutes <= 10
        if minutes < 60 {
            return box ? DockAppFace(label: "In \(minutes)m", value: clock(next.start), warn: soon)
                : DockAppFace(label: "In \(minutes) min · \(clock(next.start))", value: title, warn: soon)
        }
        return box ? DockAppFace(label: "Next", value: clock(next.start)) : DockAppFace(label: "At \(clock(next.start))", value: title)
    }

    /// Weather's, from the weather extension's bar answer: the condition's word over the temperature, and its SF Symbol;
    /// with no answer, or its warn dash (no place found or set), Not set up and no symbol.
    public static func weather(_ answer: Extension.BarAnswer?) -> (face: DockAppFace, symbol: String?) {
        guard let answer, !(answer.tone == .warn && DockFaces.plain(answer.text) == "–") else {
            return (DockAppFace(label: "Weather", value: "Not set up"), nil)
        }
        let face = DockFaces.weather(answer)
        let symbol: String? = if case .symbol(let name, _) = face.glyph { name } else { nil }
        return (DockAppFace(label: face.label, value: face.value), symbol)
    }

    /// A music app's: the track playing in it, its artist over its title; else that it plays nothing.
    public static func music(title: String?, artist: String, app: String) -> DockAppFace {
        guard let title, !title.isEmpty else { return DockAppFace(label: app, value: "Not playing") }
        return DockAppFace(label: artist.isEmpty ? app : artist, value: title)
    }
}
