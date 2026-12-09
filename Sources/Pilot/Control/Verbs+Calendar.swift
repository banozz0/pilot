import Foundation
import os
import PilotCore

private let calendarLog = Logger(subsystem: "dev.banozz.pilot", category: "control")

/// What `pilot calendar` reads (1.4.7, "check my calendar for this week" in Ask AI): Calendar's events and the reminders
/// due in a span, as the clock's popover reads them. It never asks macOS for access and never writes: without access it
/// says not given, and asks nothing more.
///
/// Every read asks Allow, the AI's included: Pilot holds the Calendar grant, so an unasked verb would hand any program
/// that reaches pilot.sock what macOS keeps from it (as `clip show` asks), and PILOT_AGENT is only an environment
/// variable any program can set. In the AI chat the question sits on the command's row (AllowPrompt.inline), so calendar
/// text goes to the AI's provider only after Sven's Allow on a question he asked.
@MainActor
final class ControlCalendar {
    var gate = AllowPrompt.gate
    /// Whether events and reminders read, read without asking; no store is made before one does.
    var readable: @MainActor () async -> (events: Bool, reminders: Bool)
    var store: @MainActor () -> CalendarStore
    var calendar: @MainActor () -> Calendar = { .autoupdatingCurrent }

    init() {
        // A test run never reads EventKit, whatever its terminal is allowed: the sandbox host's file
        // (PILOT_SANDBOX_CALENDAR) or nothing.
        guard isIsolatedTestRun else {
            readable = { (await EventKitCalendar.hasFullAccess(to: .event), await EventKitCalendar.hasFullAccess(to: .reminder)) }
            store = { EventKitCalendar() }
            return
        }
        let file = ProcessInfo.processInfo.environment["PILOT_SANDBOX_CALENDAR"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
        readable = { (file != nil, file != nil) }
        store = { CalendarFixture(file: file ?? URL(fileURLWithPath: "/dev/null")) }
    }
}

extension ControlVerbs {
    func registerCalendar(_ app: ControlCalendar = ControlCalendar()) {
        let spans = CalendarSpan.words.joined(separator: " | ")
        register(ControlVerb("calendar", help: "Reads Calendar's events and the reminders due in a span (today, this week, --from/--to), after Allow; never asks for access, never writes.",
                             usage: "pilot calendar [\(spans)] [--from <day|time|word>] [--to <day|time|word>]",
                             flags: [.init("from", help: "the start: a day (2026-12-14), an ISO 8601 time or a span word's start; today when left out"),
                                     .init("to", help: "the end: a day (read to its end), an ISO 8601 time or a span word's end; 7 days after --from when left out")],
                             schema: {
                                 .object(["spans": .array(CalendarSpan.words.map(JSONValue.string)),
                                          "from": .string("the span's start, local time with its offset"), "to": .string("its end"),
                                          "timeZone": .string("the Mac's time zone"),
                                          "access": .string("calendar and reminders: given or not given; Pilot never asks, Privacy & Security › Calendars gives it"),
                                          "events": .object(["title": .string("its title"), "start": .string("local time, or its first day when allDay"),
                                                             "end": .string("local time, or its last day when allDay"), "allDay": .string("true for an all-day event"),
                                                             "calendar": .string("its calendar's name"), "location": .string("where, when set")]),
                                          "reminders": .object(["title": .string("its title"), "due": .string("local time, or its day when allDay"),
                                                                "allDay": .string("due on a day with no time"), "list": .string("its Reminders list")]),
                                          "asks": .string("every read asks Allow")])
                             }) { call throws(ControlError) in
            let args = call.arguments()
            let calendar = app.calendar()
            let span = try CalendarSpan.parse(args.positional.joined(separator: " "), from: args.value("from"), to: args.value("to"),
                                              now: .now, calendar: calendar)
            let (from, to) = (CalendarItem.time(span.start, calendar), CalendarItem.time(span.end, calendar))
            var answer: [String: JSONValue] = ["from": .string(from), "to": .string(to), "timeZone": .string(calendar.timeZone.identifier)]
            let (events, reminders) = await app.readable()
            answer["access"] = .object(["calendar": .string(events ? "given" : "not given"), "reminders": .string(reminders ? "given" : "not given")])
            guard events || reminders else {
                answer["line"] = .string("Calendar access not given: Pilot never asks here; turn it on in Privacy & Security › Calendars")
                return .object(answer)
            }
            let ask = ControlGate.Ask("Read your calendar", "events and reminders from \(from) to \(to)")
            return try await app.gate.allow(ask, peer: call.peer) { () throws(ControlError) in
                let store = app.store()
                let found = events ? await store.listed(in: span).sorted { $0.start < $1.start } : []
                // Due within the span, its end left out: Reminders' due-date bound takes a reminder due at the end too.
                let due = reminders ? await store.listedReminders(in: span).filter { $0.start >= span.start && $0.start < span.end }.sorted { $0.start < $1.start } : []
                answer["events"] = .array(found.map { .object($0.row(calendar)) })
                answer["reminders"] = .array(due.map { .object($0.row(calendar, reminder: true)) })
                answer["line"] = .string("\(found.count) event\(found.count == 1 ? "" : "s") and \(due.count) reminder\(due.count == 1 ? "" : "s") from \(from) to \(to)"
                                         + (events ? "" : "; Calendar access not given") + (reminders ? "" : "; Reminders access not given"))
                calendarLog.notice("calendar: \(found.count) events and \(due.count) reminders read, from the pilot command")
                return .object(answer)
            }
        })
    }
}
