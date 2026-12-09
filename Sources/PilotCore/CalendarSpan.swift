import Foundation

/// The span `pilot calendar` reads (1.4.7, "check my calendar for this week"): a word (today, this week…), or `--from`
/// and `--to`, each a word, a day (2026-12-14) or an ISO 8601 time. Weeks start on the calendar's first weekday, as the
/// clock's month does; a `--to` day reads to that day's end.
public enum CalendarSpan {
    public static let words = ["today", "tomorrow", "yesterday", "this week", "next week", "last week", "this month", "next month"]
    /// The longest span read, so an answer stays short enough for the AI's tool to show whole.
    public static let longest: TimeInterval = 62 * 86_400

    /// The span `typed` words or `from` and `to` name; today when none is given.
    public static func parse(_ typed: String, from: String?, to: String?, now: Date, calendar: Calendar) throws(ControlError) -> DateInterval {
        if !typed.isEmpty, from != nil || to != nil {
            throw ControlError(.badRequest, "give a span word or --from/--to, not both")
        }
        let span: DateInterval
        if from == nil, to == nil {
            span = try word(typed.isEmpty ? "today" : typed, now: now, calendar: calendar)
        } else {
            let start = try from.map { w throws(ControlError) in try point(w, now: now, calendar: calendar).start } ?? calendar.startOfDay(for: now)
            let end = try to.map { w throws(ControlError) in try point(w, now: now, calendar: calendar).end }
                ?? calendar.date(byAdding: .day, value: 7, to: start) ?? start
            guard end > start else { throw ControlError(.badValue, "--to must come after --from") }
            span = DateInterval(start: start, end: end)
        }
        guard span.duration <= longest else {
            throw ControlError(.outOfRange, "at most \(Int(longest / 86_400)) days at a time; read a longer span in parts")
        }
        return span
    }

    /// A word's span, or a day's (its whole day), or a time's (that moment, as a start or an end).
    static func point(_ text: String, now: Date, calendar: Calendar) throws(ControlError) -> DateInterval {
        if let span = try? word(text, now: now, calendar: calendar) { return span }
        let day = DateFormatter()
        day.calendar = calendar
        day.timeZone = calendar.timeZone
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        if let start = day.date(from: text) {
            return DateInterval(start: start, end: calendar.date(byAdding: .day, value: 1, to: start) ?? start)
        }
        if let time = ISO8601DateFormatter().date(from: text) { return DateInterval(start: time, end: time) }
        throw ControlError(.badValue, "\(text) is no day (2026-12-14), ISO 8601 time or span word: \(words.joined(separator: ", "))")
    }

    /// One of `words`, "week" and "month" being this one's.
    static func word(_ text: String, now: Date, calendar: Calendar) throws(ControlError) -> DateInterval {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        func shifted(_ unit: Calendar.Component, _ by: Int) -> DateInterval? {
            calendar.date(byAdding: unit, value: by, to: now).flatMap { calendar.dateInterval(of: unit, for: $0) }
        }
        let found: DateInterval? = switch words {
        case "today": shifted(.day, 0)
        case "tomorrow": shifted(.day, 1)
        case "yesterday": shifted(.day, -1)
        case "this week", "week": shifted(.weekOfYear, 0)
        case "next week": shifted(.weekOfYear, 1)
        case "last week": shifted(.weekOfYear, -1)
        case "this month", "month": shifted(.month, 0)
        case "next month": shifted(.month, 1)
        default: nil
        }
        guard let found else { throw ControlError(.badValue, "no span \(text); give one of: \(Self.words.joined(separator: ", ")), or --from/--to") }
        return found
    }
}

/// An event or a reminder as `pilot calendar` lists it: its title, when, and where it lives; read only.
public struct CalendarItem: Equatable, Sendable {
    public var title: String
    public var start: Date
    /// A reminder's is its start.
    public var end: Date
    public var allDay: Bool
    /// Its calendar's, or its Reminders list's, name.
    public var calendar: String?
    public var location: String?

    public init(title: String, start: Date, end: Date, allDay: Bool = false, calendar: String? = nil, location: String? = nil) {
        self.title = title; self.start = start; self.end = end; self.allDay = allDay; self.calendar = calendar; self.location = location
    }

    /// Its row: local times with their offset, so a 00:30 event reads on its own day; an all-day item's days only, its
    /// last day inclusive. A reminder has a `due`, never an end.
    public func row(_ calendar: Calendar, reminder: Bool = false) -> [String: JSONValue] {
        var row: [String: JSONValue] = ["title": .string(title)]
        if allDay {
            let last = max(start, calendar.startOfDay(for: end.addingTimeInterval(-1)))
            row[reminder ? "due" : "start"] = .string(Self.day(start, calendar))
            if !reminder { row["end"] = .string(Self.day(last, calendar)) }
            row["allDay"] = .bool(true)
        } else {
            row[reminder ? "due" : "start"] = .string(Self.time(start, calendar))
            if !reminder { row["end"] = .string(Self.time(end, calendar)) }
        }
        row[reminder ? "list" : "calendar"] = self.calendar.map(JSONValue.string)
        row["location"] = location.flatMap { $0.isEmpty ? nil : .string($0) }
        return row
    }

    public static func time(_ date: Date, _ calendar: Calendar) -> String {
        let format = ISO8601DateFormatter()
        format.timeZone = calendar.timeZone
        return format.string(from: date)
    }

    static func day(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
