import AppKit
import Observation
import PilotCore

/// What each dock widget reads (design round 3, Q215), turned into faces by DockFaces: the extensions' bar answers
/// (ExtensionBar, held for the dock so they are asked even when no bar places them), Pilot's timer, the sampler's CPU
/// and memory, the battery readings, and today's Calendar events (DockCalendar). Nothing here asks for a permission.
@MainActor
struct DockWidgetSources {
    let sources: BarSources
    var extensionBar: ExtensionBar = .shared
    var calendar: DockCalendar = .shared
    /// Whether the pomodoro extension, which starts the focus timer, is installed; read from its folder.
    var installed: (String) -> Bool = { DockWidgetSources.isInstalled($0) }

    var options = DockWidgetOptions()
    /// The round 5 widgets' sources (DockExtras).
    var extras: DockExtras = .shared

    /// The readers `widgets` hold while the dock shows them: System stats' the stats it shows (the sampler reads only
    /// those), an extension slot the extensions' loop.
    static func kinds(_ widgets: [DockSlot], stats: [MenuBarStats.Stat] = DockWidgetOptions.defaultStats) -> Set<BarKind> {
        Set(widgets.flatMap { slot -> [BarKind] in
            guard case .widget(let widget) = slot else { return [.extensions] }
            switch widget {
            case .aiUsage, .nowPlaying, .weather, .todo, .github, .markets: return [.extensions]
            case .system: return stats.map(BarKind.init)
            case .battery: return [.battery, .bluetoothBatteries]
            case .nextEvent, .timeline, .clock: return [.clock]
            case .focus: return [.timer]
            case .toggles: return [.wifi, .volume]
            case .stacks, .note, .stopwatch: return []
            }
        })
    }

    /// The extensions whose bar answers `widgets` read: asked for the dock (ExtensionBar.hold).
    static func extensions(_ widgets: [DockSlot]) -> Set<String> {
        Set(widgets.compactMap(\.extensionID))
    }

    /// Whether `slot` ticks by the second now: the stopwatch while it runs. Its view alone redraws on that tick.
    func ticks(_ slot: DockSlot) -> Bool { slot == .widget(.stopwatch) && extras.stopwatch.running }

    /// What `slot` draws now; `now` for a widget that ticks (`ticks`).
    func body(_ slot: DockSlot, now: Date? = nil) -> DockWidgetBody {
        switch slot {
        case .widget(let widget): body(widget, now: now)
        // Drawn from its answer alone: its faces, gauges or text (answered).
        case .extensionItem(let id): answered(id, waiting: DockFace(glyph: .symbol(slot.symbol), label: id, value: "…")) { Self.generic($0, $1) }
        }
    }

    /// What `widget` draws now. Only the widgets that tell the time read the clock, so its tick redraws them alone.
    func body(_ widget: DockWidget, now given: Date? = nil) -> DockWidgetBody {
        var now: Date { given ?? sources.readings.now }
        switch widget {
        case .aiUsage: return answered(widget) { .faces(DockFaces.aiUsage($0)) }
        case .nowPlaying:
            return answered(widget) { answer in
                .faces([DockFaces.nowPlaying(answer) ?? DockFace(glyph: .symbol("music.note"), label: "Now playing", value: "Nothing")])
            }
        case .weather:
            return answered(widget) { answer in
                // Its warn dash: no place found or set (its own Location), so Set up.
                answer.tone == .warn && DockFaces.plain(answer.text) == "–" ? .setUp(.settings(widget.rawValue)) : .faces([DockFaces.weather(answer)])
            }
        case .todo: return answered(widget) { .faces([DockFaces.todo($0)]) }
        case .github: return answered(widget) { .faces([DockFaces.github($0)]) }
        case .markets: return answered(widget) { answer in DockFaces.markets(answer).map(DockWidgetBody.faces) ?? .setUp(.settings(widget.rawValue)) }
        case .focus:
            let timer = sources.timer
            if timer.countdown == nil, let id = widget.extensionID, !installed(id) { return .setUp(.install(id)) }
            return .faces([DockFaces.focus(countdown: timer.countdown, left: timer.left, title: timer.title, paused: timer.isPaused)])
        case .system:
            let sampler = sources.sampler
            return .faces(DockFaces.system(options.stats, values: sampler.latestValues, raw: sampler.latest)
                + DockFaces.topApps(options.topApps, cpu: sampler.busiestCPU, memory: sampler.busiestMemory))
        case .battery:
            let readings = sources.readings
            // Nothing read yet: no Set up before the battery, the draw or the sampler was looked at.
            if readings.battery == nil, readings.watts == nil, sources.sampler.latest == nil { return .faces([waiting(widget)]) }
            return DockFaces.battery(readings.battery, watts: readings.watts, bluetooth: sources.sampler.latest?.slow.bluetooth ?? [],
                                     devices: options.batteryDevices)
                .map { .faces(DockFaces.look($0, options.batteryLook)) } ?? .setUp(.bluetooth)
        case .toggles:
            let sound = sources.readings.sound, output = sound.side(.output)
            let states = DockToggleStates(wifi: sources.readings.wifi?.on, bluetooth: extras.bluetooth, dnd: extras.dnd,
                                          micMuted: sound.side(.input).muted, output: output.devices.first { $0.id == output.current }?.name)
            return .faces(DockFaces.toggles(options.toggles, states))
        case .stacks: return .faces(DockFaces.stacks(options.stacks, extras.files))
        case .clock: return .faces(DockFaces.clocks(now, look: options.clockLook, zones: options.zones, sun: options.sun, place: extras.place))
        case .note: return .faces([DockFaces.note(extras.scratch)])
        case .stopwatch: return .faces([DockFaces.stopwatch(extras.stopwatch, now: now)])
        case .nextEvent, .timeline:
            switch calendar.access {
            case .undetermined: return .setUp(.askCalendar)
            case .denied: return .setUp(.calendarPrivacy)
            case .granted:
                return widget == .nextEvent ? .faces([DockFaces.nextEvent(calendar.events, now: now)]) : .timeline(DockFaces.timeline(calendar.events, now: now))
            }
        }
    }

    /// An extension widget: Set up while its extension is missing or answers with a problem; a quiet face while it is
    /// asked for the first time; else `faces` of its answer.
    private func answered(_ widget: DockWidget, _ faces: (Extension.BarAnswer) -> DockWidgetBody) -> DockWidgetBody {
        answered(widget.extensionID ?? widget.rawValue, waiting: waiting(widget)) { answer, _ in faces(answer) }
    }

    /// An answer carrying faces for the dock (ADR 0010, 2026-11-13) draws them, whichever widget reads it; one without
    /// goes through the widget's own mapping (`faces`), and an extension slot's through its gauges or text.
    private func answered(_ id: String, waiting: DockFace, _ faces: (Extension.BarAnswer, ExtensionBar.Item) -> DockWidgetBody) -> DockWidgetBody {
        guard let item = extensionBar.items.first(where: { $0.id == id }) else {
            return extensionBar.listed ? .setUp(.install(id)) : .faces([waiting])
        }
        if item.problem != nil { return .setUp(.settings(id)) }
        guard let answer = item.answer else { return .faces([waiting]) }
        return answer.faces.isEmpty ? faces(answer, item) : Self.generic(answer, item)
    }

    private static func generic(_ answer: Extension.BarAnswer, _ item: ExtensionBar.Item) -> DockWidgetBody {
        .faces(DockFaces.extensionItem(answer, title: item.title, icon: item.icon))
    }

    private func waiting(_ widget: DockWidget) -> DockFace { DockFace(glyph: .symbol(widget.symbol), label: widget.title, value: "…") }

    /// The installed extensions with a top bar item that no built-in widget reads: the Dock page's From extensions, and
    /// what `pilot add dock-widgets --item extension:<id>` takes. Read from the manifests, so an extension no bar shows
    /// is offered too.
    nonisolated static func barExtensions(in folder: URL = Extension.folder) -> [Extension] {
        Extension.find(in: folder).extensions.filter { $0.bar != nil && !DockWidget.extensionIDs.contains($0.id) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// Whether extension `id` is installed: its folder holds a manifest.
    nonisolated static func isInstalled(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: Extension.folder.appending(path: id).appending(path: "extension.json").path(percentEncoded: false))
    }
}

/// Today's Calendar events for the next event and day timeline widgets, read the way the clock reads them (EventKit,
/// ClockCalendar's store) but never asking: access is only read here, and asked for only by a click on Set up. Followed
/// while a widget shows them: Calendar's changes and the day's turn read again.
@Observable @MainActor
final class DockCalendar {
    static let shared = DockCalendar.sandbox ?? DockCalendar()

    private(set) var access: CalendarAccess = .undetermined
    /// Today's events, all-day ones and holidays among them (the faces leave those out).
    private(set) var events: [ClockEvent] = []
    @ObservationIgnored private let make: @MainActor () -> CalendarStore
    @ObservationIgnored private var store: CalendarStore?
    @ObservationIgnored private var day: Date?
    @ObservationIgnored private var observing = false
    @ObservationIgnored private var following = false
    /// The calls near at the last read (MeetingLink, spec launcher-best T5): the menu's Join row reads them as it opens.
    @ObservationIgnored private(set) var calls: [ClockEvent] = []
    /// Whether events can be read, asked before the store is made: no store is made without access.
    @ObservationIgnored private let readable: @MainActor () async -> Bool

    init(store make: @escaping @MainActor () -> CalendarStore = { EventKitCalendar() },
         readable: @escaping @MainActor () async -> Bool = { await EventKitCalendar.hasFullAccess(to: .event) }) {
        self.make = make
        self.readable = readable
    }

    /// The calls running now or starting within MeetingLink.lead, read off the main thread and never asking (the menu
    /// opens; `pilot menu search`); kept in `calls`.
    @discardableResult
    func readCalls(now: Date) async -> [ClockEvent] {
        if store == nil, !(await readable()) { calls = []; return [] }
        let store = store ?? make()
        self.store = store
        calls = await store.calls(in: DateInterval(start: now, duration: MeetingLink.lead + 1))
        return calls
    }

    /// The sandbox host's stand-in for Calendar (PILOT_SANDBOX_CALENDAR=<events.json>, isolated test runs only), so the
    /// Join row and the Dock's event widgets read a file, never Sven's events.
    private static let sandbox: DockCalendar? = {
        guard let file = CalendarFixture.sandboxFile else { return nil }
        return DockCalendar(store: { CalendarFixture(file: file) }, readable: { true })
    }()

    /// A widget shows: access read (never asked); with it, today's events read, and Calendar's changes followed.
    func follow(now: Date, calendar: Calendar = .autoupdatingCurrent) {
        following = true
        let store = store ?? make()
        self.store = store
        if access != store.access { access = store.access }
        guard access == .granted else { return }
        let today = calendar.startOfDay(for: now)
        guard today != day else { return }
        day = today
        read(store, today)
        if !observing {
            observing = true
            store.observe { [weak self] in
                guard let self, self.following, let store = self.store, let day = self.day else { return }
                self.read(store, day)
            }
        }
    }

    /// Access given elsewhere (the top bar's clock, System Settings) while a widget shows is told by nobody: looked for again
    /// each minute, and then read from a new store, since one made before the access may not see the events.
    func awaitAccess(every wait: Duration = .seconds(60)) async {
        while access != .granted, (try? await Task.sleep(for: wait)) != nil {
            guard following, store?.access == .granted else { continue }
            (store, day) = (nil, nil)
            follow(now: Date())
        }
    }

    /// Whether a widget follows Calendar now: a read for one answer (`pilot dock`) stops what it started, and only that.
    var isFollowing: Bool { following }

    /// No widget shows: changes are no longer read.
    func stop() {
        following = false
        day = nil
    }

    /// Set up's click: macOS's prompt the first time, then today's events.
    func ask() async {
        let store = store ?? make()
        self.store = store
        if store.access == .undetermined { _ = await store.requestAccess() }
        access = store.access
        day = nil
        follow(now: Date())
    }

    private func read(_ store: CalendarStore, _ day: Date) {
        let found = store.events(in: DateInterval(start: day, duration: 86_400))
        if found != events { events = found }
    }
}

/// Calendar as a file for the sandbox host (PILOT_SANDBOX_CALENDAR): `[{"title", "start", "end" (ISO 8601), "allDay"?,
/// "url"?, "location"?, "notes"?, "calendar"?, "reminder"?}]`, read at each ask, its call links found as EventKit's are
/// (MeetingLink); a `"reminder": true` row is a reminder due at its start, in the list `calendar` names, read with an
/// inclusive end as EventKit's due-date predicate reads it. Access is given; nothing is saved.
@MainActor final class CalendarFixture: CalendarStore {
    private struct Event: Decodable {
        var title: String, start: Date, end: Date, allDay: Bool?, url: String?, location: String?, notes: String?, calendar: String?, reminder: Bool?
    }
    /// The sandbox host's file (PILOT_SANDBOX_CALENDAR, an absolute path), isolated test runs only.
    static let sandboxFile: URL? = {
        guard isIsolatedTestRun, let file = ProcessInfo.processInfo.environment["PILOT_SANDBOX_CALENDAR"], file.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: file)
    }()
    private let file: URL
    init(file: URL) { self.file = file }

    var access: CalendarAccess { .granted }
    func requestAccess() async -> Bool { true }
    var newEventsCalendar: String? { nil }
    func add(_ event: QuickEvent) throws {}

    /// The file's events, or its reminders, as the clock reads them.
    private func read(reminders: Bool) -> [ClockEvent] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let found = (try? decoder.decode([Event].self, from: Data(contentsOf: file))) ?? []
        return found.filter { ($0.reminder ?? false) == reminders }.map { e in
            let allDay = e.allDay ?? false
            return ClockEvent(title: e.title, start: e.start, end: e.end, allDay: allDay,
                              call: allDay || reminders ? nil : MeetingLink.find(in: [e.url, e.location, e.notes]),
                              calendarName: e.calendar, location: reminders ? nil : e.location)
        }
    }

    func events(in range: DateInterval) -> [ClockEvent] { read(reminders: false).filter { $0.overlaps(range) } }

    func reminders(in range: DateInterval) async -> [ClockEvent] { read(reminders: true).filter { range.contains($0.start) } }

    func calls(in range: DateInterval) async -> [ClockEvent] { events(in: range).filter { !$0.allDay && $0.call != nil } }
}
