import Foundation

/// One reminder: what to show and when (card agent-bo-95422935).
public struct Reminder: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let text: String
    public let due: Date
}

/// The pending reminders, soonest first.
public struct ReminderList: Codable, Equatable, Sendable {
    public private(set) var upcoming: [Reminder] = []

    public init() {}

    @discardableResult
    public mutating func add(_ text: String, in seconds: TimeInterval, now: Date) -> Reminder {
        let r = Reminder(id: UUID(), text: text, due: now.addingTimeInterval(seconds))
        upcoming.append(r)
        upcoming.sort { $0.due < $1.due }
        return r
    }

    public mutating func cancel(_ id: UUID) { upcoming.removeAll { $0.id == id } }

    /// The reminders due at `now`, taken off the list.
    public mutating func due(at now: Date) -> [Reminder] {
        let due = upcoming.prefix { $0.due <= now }
        upcoming.removeFirst(due.count)
        return Array(due)
    }
}

/// ~/Library/Application Support/Pilot/reminders.json, so a reminder outlives a restart.
public struct ReminderStore: Sendable {
    public static let standard = ReminderStore(url: PilotFolder.support.appending(path: "reminders.json"))
    public let url: URL

    public init(url: URL) { self.url = url }

    /// An empty list when there is no file yet.
    public func load() throws -> ReminderList { try JSONFile(url: url).load(or: ReminderList()) }

    public func save(_ list: ReminderList) throws { try JSONFile(url: url).save(list) }
}

/// Quick reminders (card agent-bo-95422935; Omarchy's Super+Ctrl+R): "20m stretch", "remind me in 96 days", "remind me
/// to call mum in 2 weeks" or "in 3 days call mum" typed at the menu's root sets one (Sven, 2026-12-09); Trigger ›
/// Reminders lists them.
public enum Reminders {
    /// What a reminder row does on Return: set one (at the root) or cancel one (Trigger › Reminders).
    public enum Pick: Hashable, Sendable { case set(seconds: TimeInterval, text: String), cancel(UUID) }

    /// At most a year ahead: a pending one is saved on every change and comes back at launch, fired late if it fell due
    /// while Pilot was off (ReminderScheduler).
    public static let longest: TimeInterval = 366 * 86400

    /// The title of one set with no words ("remind me in 96 days"); words typed after the time name it.
    public static let untitled = "Reminder"

    /// "1h30m", "20m", "90s", "3d", "96days" in seconds, any case; nil for anything else. `pilot log --last` reads its span with it too.
    public static func duration(_ token: String) -> TimeInterval? { compact(token.lowercased()) }

    /// A wait and nothing else, as `pilot add reminders --in` takes it: "20m", "1h30m", "10 min", "3d", "2 weeks", "a week";
    /// nil past `longest`.
    public static func wait(_ text: String) -> TimeInterval? {
        let words = text.split(separator: " ").map(String.init)
        guard let found = lead(words), found.used == words.count, found.seconds > 0, found.seconds <= longest else { return nil }
        return found.seconds
    }

    /// The query starts "remind me": the reminder answers before a sum or a web address would.
    public static func asks(_ query: String) -> Bool {
        let words = query.split(separator: " ").prefix(2).map { $0.lowercased() }
        return words == ["remind", "me"]
    }

    /// A wait then words ("20m stretch", "10 min break"), also after "remind me (in)" or "in" ("remind me in 2 weeks to
    /// renew the domain", "in 3 days call mum"), or "remind me to <words> in <wait>". A leading "to" is dropped. Days,
    /// weeks, "a week" and a wait past a day need "remind me" or "in" first, so a search such as "7 days to die" or "3d
    /// printer" stays a search. Only after "remind me" may the words be left out: the title is then `untitled`.
    public static func parse(_ query: String) -> (seconds: TimeInterval, text: String)? {
        var words = query.split(separator: " ").map(String.init)
        let asked = asks(query)
        if asked { words.removeFirst(2) }
        let led = words.first?.lowercased() == "in"
        if led { words.removeFirst() }
        let wait: (seconds: TimeInterval, used: Int, long: Bool)
        var text: ArraySlice<String>
        if let found = lead(words) {
            (wait, text) = (found, words.dropFirst(found.used))
        } else if asked, let at = words.lastIndex(where: { $0.lowercased() == "in" }),
                  let found = lead(Array(words[(at + 1)...])), at + 1 + found.used == words.count {
            (wait, text) = (found, words[..<at])
        } else { return nil }
        if text.first?.lowercased() == "to" { text = text.dropFirst() }
        let seconds = wait.seconds
        guard seconds > 0, seconds <= longest, asked || led || (!wait.long && seconds <= 86400) else { return nil }
        guard !text.isEmpty else { return asked ? (seconds, untitled) : nil }
        return (seconds, text.joined(separator: " "))
    }

    /// "remind me tomorrow at 9 to call mum", "remind me on friday": a day or time as QuickEvent reads it (NSDataDetector),
    /// after "remind me" only, so a search never turns into one. A day with no time is 9:00 that day.
    static func dated(_ query: String, now: Date) -> (seconds: TimeInterval, text: String)? {
        guard asks(query) else { return nil }
        let rest = query.split(separator: " ").dropFirst(2).joined(separator: " ")
        guard let event = QuickEvent.parse(rest) else { return nil }
        let due = event.allDay ? Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: event.start) ?? event.start : event.start
        // Up, so the row reads the time typed (09:00, never 08:59).
        let seconds = due.timeIntervalSince(now).rounded(.up)
        guard seconds > 0, seconds <= longest else { return nil }
        // QuickEvent gives the whole text back as the title when no words were left ("at noon" as "At 12pm"): a title
        // that still reads as a day or time is no title.
        var title = QuickEvent.parse(event.title) == nil ? event.title : ""
        if title.lowercased().hasPrefix("to ") { title = String(title.dropFirst(3)) }
        return (seconds, title.isEmpty ? untitled : title)
    }

    /// A wait at the start of `words`: one token ("20m", "1h30m", "96days") or a number and a unit ("10 min", "2 weeks",
    /// "a week"), with how many words it took and whether it is `long`: in days or weeks, or "a"/"an".
    private static func lead(_ words: [String]) -> (seconds: TimeInterval, used: Int, long: Bool)? {
        guard let first = words.first?.lowercased() else { return nil }
        if let s = compact(first) { return (s, 1, first.contains(/\d(?:d|days?|w|wks?|weeks?)(?=\d|$)/)) }
        let one = first == "a" || first == "an"
        if words.count >= 2, let n = one ? 1 : Double(first), let unit = unitSeconds[words[1].lowercased()] {
            return (n * unit, 2, one || unit >= 86400)
        }
        return nil
    }

    private static let unitSeconds: [String: TimeInterval] = [
        "s": 1, "sec": 1, "secs": 1, "second": 1, "seconds": 1, "m": 60, "min": 60, "mins": 60, "minute": 60, "minutes": 60,
        "h": 3600, "hr": 3600, "hrs": 3600, "hour": 3600, "hours": 3600, "d": 86400, "day": 86400, "days": 86400,
        "w": 604_800, "wk": 604_800, "wks": 604_800, "week": 604_800, "weeks": 604_800,
    ]

    /// "96days", "2weeks": a number glued to one unit; else "1w2d", "1h30m", "20m", "90s": every part a number and a
    /// unit, nothing else.
    private static func compact(_ token: String) -> TimeInterval? {
        if let glued = token.wholeMatch(of: /(\d+(?:\.\d+)?)([a-z]+)/), let n = Double(glued.1), let unit = unitSeconds[String(glued.2)] {
            return n * unit
        }
        guard let match = token.wholeMatch(of: /(?:(\d+)w)?(?:(\d+)d)?(?:(\d+)h)?(?:(\d+)(?:min|m))?(?:(\d+)s)?/),
              token.contains(where: \.isNumber) else { return nil }
        let parts = [match.1, match.2, match.3, match.4, match.5].map { $0.flatMap { Double($0) } ?? 0 }
        return zip(parts, [604_800, 86400, 3600, 60, 1]).reduce(0) { $0 + $1.0 * $1.1 }
    }

    /// The root's answer row for what was typed, if it is a reminder: when it fires, with the day past today.
    public static func entries(for query: String, now: Date) -> [MenuEntry] {
        let typed = parse(query), found = typed ?? dated(query, now: now)
        guard let (seconds, text) = found else { return [] }
        let due = now.addingTimeInterval(seconds)
        let sameDay = Calendar.current.isDate(due, inSameDayAs: now)
        // A wait reads as typed ("in 96 days"); a day or time as its day ("tomorrow, 09:00").
        let title = typed != nil ? "in \(span(seconds))" : when(due, now: now)
        let name = text == untitled ? "type words after it to name it · " : ""
        return [MenuEntry(title: "Remind me \(title): \(text)", target: .reminder(.set(seconds: seconds, text: text)),
                          detail: "\(sameDay ? "at " : "")\(when(due, now: now)) · \(name)Return sets it", isAnswer: true)]
    }

    /// Trigger › Reminders: each pending one, Return cancels it.
    public static func rows(_ list: ReminderList, now: Date) -> [MenuEntry] {
        list.upcoming.map { r in
            let left = r.due.timeIntervalSince(now)
            let at = left < 60 ? "in under a minute"
                : Calendar.current.isDate(r.due, inSameDayAs: now) ? "in \(span((left / 60).rounded(.up) * 60))" : when(r.due, now: now)
            return MenuEntry(title: r.text, target: .reminder(.cancel(r.id)), home: .reminders, detail: "\(at) · Return cancels",
                             inSearch: false)
        }
    }

    /// When one is due as the rows and the late tip say it: the time today, else the day too ("tomorrow, 09:00",
    /// "Mon 15 Mar 2027, 21:50", the year only when it is not this one's).
    public static func when(_ due: Date, now: Date) -> String {
        let time = due.formatted(date: .omitted, time: .shortened), calendar = Calendar.current
        guard !calendar.isDate(due, inSameDayAs: now) else { return time }
        let name = ClockMonth.dayName(due, now: now, timeZone: .autoupdatingCurrent, locale: .autoupdatingCurrent)
        let day = name == "Tomorrow" ? "tomorrow" : name
        let year = calendar.component(.year, from: due) == calendar.component(.year, from: now) ? "" : " \(calendar.component(.year, from: due))"
        return "\(day)\(year), \(time)"
    }

    /// "20 min", "1 h 30 min", "1 min 30 s", "96 days", "1 day 2 h".
    static func span(_ seconds: TimeInterval) -> String {
        let s = Int(seconds), days = s / 86400
        let parts = [(s % 86400 / 3600, "h"), (s % 3600 / 60, "min"), (s % 60, "s")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        return ((days > 0 ? ["\(days) day\(days == 1 ? "" : "s")"] : []) + parts).joined(separator: " ")
    }
}

/// The menu's root answers in one provider, so none replaces another: a question for Claude ("ask …", QuickAI), a line
/// for Scratch ("note …", Notes) or a calendar event ("event …", QuickEvent), else a sum or a conversion (Calculator), else money, a time zone or a date
/// (CalculatorWorld), else a colour (ColourAnswer), else a reminder, so "10 min in s" is never also "Remind me in 10 min: in s".
public enum RootAnswers {
    /// A question for Claude ("ask …"), a line for Scratch ("note …") or an event ("event …") alone; else a quicklink's keyword and words first
    /// (card agent-bo-95423030), then a script's title and arguments (card agent-bo-95423048), then an extension command's
    /// keyword and words ("todo buy milk"), then a sum (after "calc " too, T40), a web address (Q405), a colour or
    /// CalculatorWorld's answer, else a reminder (first after "remind me").
    public static func entries(for query: String, now: Date, links: [Quicklink] = [], scripts: [ScriptCommand] = [],
                               extensions: [Extension] = [], zone: TimeZone = .current,
                               rates: RateState? = nil) -> [MenuEntry] {
        let alone = QuickAI.entries(for: query) + Notes.entries(for: query) + QuickEvent.entries(for: query, timeZone: zone)
        if !alone.isEmpty { return alone }
        var sums = Calculator.entries(for: calc(query) ?? query)
        if sums.isEmpty { sums = WebSearch.entries(for: query) }
        if sums.isEmpty { sums = ColourAnswer.entries(for: query) }
        if sums.isEmpty { sums = CalculatorWorld.entries(for: query, now: now, zone: zone, rates: rates) }
        // "remind me …" asks for a reminder by name: it answers before a sum or a web address in its words.
        let reminder = sums.isEmpty || Reminders.asks(query) ? Reminders.entries(for: query, now: now) : []
        return Quicklink.answers(for: query, in: links) + ScriptCommand.answers(for: query, in: scripts)
            + Extension.answers(for: query, in: extensions)
            + (reminder.isEmpty ? sums : reminder)
    }

    /// The sum after "calc " ("calc 12*7", T40); nil for any other query, which a bare sum still answers.
    static func calc(_ query: String) -> String? { Aliases.words(after: "calc", in: String(query.drop(while: \.isWhitespace))) }

    /// A query that asks for an inline answer by its first word, "tr hello" or "calc 12*7" (T40): its answer is the menu's
    /// whole list, the translation before the rest, with no Ask AI or search rows.
    public static func asksInline(_ query: String) -> Bool { Translate.text(after: query)?.isEmpty == false || calc(query) != nil }
}
