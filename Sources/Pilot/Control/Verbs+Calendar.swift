import Foundation
import Observation
import os
import PilotCore

private let calendarLog = Logger(subsystem: "dev.banozz.pilot", category: "control")

/// What `pilot calendar` reads (1.4.7, "check my calendar for this week" in Ask AI): Calendar's events and the reminders
/// due in a span, as the clock's popover reads them. It never asks macOS for access and never writes: without access it
/// says not given, and asks nothing more.
///
/// A read asks Allow: Pilot holds the Calendar grant, so an unasked verb would hand any program that reaches pilot.sock
/// what macOS keeps from it (as `clip show` asks). The AI chat's own agent asks once, then is remembered (Sven W208
/// Q543, CalendarAllow): known by its process descending from the chat's turn (AgentRoots), never by PILOT_AGENT alone,
/// which any program can set. Every other caller asks each time. In the chat the question sits on the command's row
/// (AllowPrompt.inline).
@MainActor
final class ControlCalendar {
    var gate = AllowPrompt.gate
    /// Whether events and reminders read, read without asking; no store is made before one does.
    var readable: @MainActor () async -> (events: Bool, reminders: Bool)
    var store: @MainActor () -> CalendarStore
    var calendar: @MainActor () -> Calendar = { .autoupdatingCurrent }
    /// Whether a request's process is the AI chat's agent's.
    var isAgent: @MainActor (pid_t) -> Bool = { AgentRoots.covers($0) }

    init() {
        // A test run never reads EventKit, whatever its terminal is allowed: the sandbox host's file or nothing.
        guard isIsolatedTestRun else {
            readable = {
                async let events = EventKitCalendar.hasFullAccess(to: .event), reminders = EventKitCalendar.hasFullAccess(to: .reminder)
                return await (events, reminders)
            }
            store = { EventKitCalendar() }
            return
        }
        let file = CalendarFixture.sandboxFile
        readable = { (file != nil, file != nil) }
        store = { CalendarFixture(file: file ?? URL(fileURLWithPath: "/dev/null")) }
        // PILOT_SANDBOX_AGENT_ROOT=<file holding a pid>, read at each ask: that process stands in for an AI turn's root.
        if let root = ProcessInfo.processInfo.environment["PILOT_SANDBOX_AGENT_ROOT"], root.hasPrefix("/") {
            isAgent = { pid in
                let given = (try? String(contentsOfFile: root, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                return given.map { AgentRoots.descends(pid, from: [$0]) } ?? false
            }
        }
    }
}

/// The AI chat's remembered calendar Allow (Sven W208 Q543, "Ask once, then remember"): on once Sven allows Pilot AI's
/// first calendar read, off from the AI page's switch or `pilot calendar forget`. Kept in Pilot's own defaults, never a
/// `pilot set` key; on, it still lets through only a request from an AI turn's process. A second verb that remembers its Allow makes this the gate's.
@Observable @MainActor
final class CalendarAllow {
    static let shared = CalendarAllow()
    static let key = "ai.calendarRemembered"
    @ObservationIgnored private let defaults: UserDefaults
    typealias Ask = @MainActor (_ verb: String, _ args: [String]) async throws -> JSONValue
    /// In the settings process, whose defaults are a throwaway suite (ADR 0019), Pilot's own flag: read with `calendar
    /// remembered`, turned off with `calendar forget`, words any caller may send; turned on with `page-press
    /// calendar-remember`, which answers only the settings process Pilot spawned, as Pilot's own window turns it on. Nil in Pilot.
    @ObservationIgnored let mainApp: Ask?

    var remembered: Bool {
        didSet { if mainApp == nil { defaults.set(remembered, forKey: Self.key) } }
    }

    init(defaults: UserDefaults = .pilot(), mainApp: Ask? = PilotFolder.readOnly ? press : nil) {
        (self.defaults, self.mainApp) = (defaults, mainApp)
        remembered = mainApp == nil && defaults.bool(forKey: Self.key)
    }

    private static func press(_ verb: String, _ args: [String]) async throws -> JSONValue { try await MainApp.press(verb, args) }

    /// Pilot's flag, read again in the settings process; Pilot's own is current.
    func read() async {
        guard let mainApp, let answer = try? await mainApp("calendar", ["remembered"]) else { return }
        remembered = answer.fields["remembered"] == .bool(true)
    }

    /// The AI page's switch: in Pilot as set; in the settings process Pilot sets it, and the switch shows Pilot's answer.
    func switched(_ on: Bool) async {
        guard let mainApp else { remembered = on; return }
        guard let answer = try? await (on ? mainApp("page-press", ["calendar-remember"]) : mainApp("calendar", ["forget"])) else { return }
        remembered = answer.fields["remembered"] == .bool(true)
    }
}

extension ControlVerbs {
    func registerCalendar(_ app: ControlCalendar = ControlCalendar()) {
        let spans = CalendarSpan.words.joined(separator: " | ")
        register(ControlVerb("calendar", help: "Reads Calendar's events and the reminders due in a span (today, this week, --from/--to), after Allow (Pilot AI's is remembered); never asks for access, never writes.",
                             usage: "pilot calendar [\(spans)] [--from <day|time|word>] [--to <day|time|word>] | pilot calendar remembered | pilot calendar forget",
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
                                          "asks": .string("a read asks Allow; Pilot AI's chat asks once, then is remembered until the AI page's switch or pilot calendar forget turns it off; pilot calendar remembered answers whether it is on")])
                             }) { call throws(ControlError) in
            let args = call.arguments()
            if args.positional == ["remembered"] {
                return .object(["remembered": .bool(CalendarAllow.shared.remembered)])
            }
            if args.positional == ["forget"] {
                CalendarAllow.shared.remembered = false
                calendarLog.notice("calendar: Pilot AI's remembered Allow forgotten, from the pilot command")
                return .object(["remembered": .bool(false), "line": .string("Pilot AI asks again before reading your calendar")])
            }
            let calendar = app.calendar()
            let span = try CalendarSpan.parse(args.positional.joined(separator: " "), from: args.value("from"), to: args.value("to"),
                                              now: .now, calendar: calendar)
            let (from, to) = (ClockEvent.time(span.start, calendar), ClockEvent.time(span.end, calendar))
            var answer: [String: JSONValue] = ["from": .string(from), "to": .string(to), "timeZone": .string(calendar.timeZone.identifier)]
            let (events, reminders) = await app.readable()
            answer["access"] = .object(["calendar": .string(events ? "given" : "not given"), "reminders": .string(reminders ? "given" : "not given")])
            guard events || reminders else {
                answer["line"] = .string("Calendar access not given: Pilot never asks here; turn it on in Privacy & Security › Calendars")
                return .object(answer)
            }
            let agent = call.agent && call.peer.map { app.isAgent($0.pid) } == true
            if call.agent, !agent { calendarLog.notice("calendar: PILOT_AGENT from pid \(call.peer?.pid ?? 0), no AI turn's process: asks") }
            @MainActor func read() async -> JSONValue {
                let store = app.store()
                let found = events ? store.events(in: span).sorted { $0.start < $1.start } : []
                // Due within the span, its end left out: EventKit's due-date bound takes a reminder due at the end too.
                let due = reminders ? await store.reminders(in: span).filter { $0.start >= span.start && $0.start < span.end }.sorted { $0.start < $1.start } : []
                answer["events"] = .array(found.map { .object($0.row(calendar)) })
                answer["reminders"] = .array(due.map { .object($0.row(calendar, reminder: true)) })
                answer["line"] = .string("\(found.count) event\(found.count == 1 ? "" : "s") and \(due.count) reminder\(due.count == 1 ? "" : "s") from \(from) to \(to)"
                                         + (events ? "" : "; Calendar access not given") + (reminders ? "" : "; Reminders access not given"))
                calendarLog.notice("calendar: \(found.count) events and \(due.count) reminders read, from the pilot command\(agent ? " of Pilot AI" : "")")
                return .object(answer)
            }
            if agent, CalendarAllow.shared.remembered { return await read() }
            let ask = agent
                ? ControlGate.Ask("Let Pilot AI read your calendar", "events and reminders from \(from) to \(to); remembered: Pilot AI's later reads ask nothing until you turn off Read my calendar without asking on the AI page")
                : ControlGate.Ask("Read your calendar", "events and reminders from \(from) to \(to)")
            return try await app.gate.allow(ask, peer: call.peer) { () throws(ControlError) in
                if agent { CalendarAllow.shared.remembered = true }
                return await read()
            }
        })
    }
}
