import Foundation
import IOKit.pwr_mgt
import Observation
import PilotCore

/// Power assertions: IOKit's is the real one; the tests use a fake, so no test keeps the Mac awake.
@MainActor
protocol PowerAssertions: AnyObject {
    /// An assertion of `type` named `name`; nil when macOS refuses.
    func hold(_ type: String, _ name: String) -> UInt32?
    func release(_ id: UInt32)
}

final class IOPowerAssertions: PowerAssertions {
    func hold(_ type: String, _ name: String) -> UInt32? {
        var id = IOPMAssertionID(0)
        let made = IOPMAssertionCreateWithName(type as CFString,
                                               IOPMAssertionLevel(kIOPMAssertionLevelOn), name as CFString, &id)
        return made == kIOReturnSuccess ? id : nil
    }

    func release(_ id: UInt32) { IOPMAssertionRelease(id) }
}

extension KeepAwake.Length {
    /// The length a word names (until-off, 45m, 8h, 1h30m: Reminders' durations in whole minutes), within `range`; nil
    /// for any other.
    init?(word: String) {
        let word = word.trimmingCharacters(in: .whitespaces)
        if word == "until-off" || word == "∞" { self = .untilOff; return }
        guard let seconds = Reminders.duration(word), seconds.truncatingRemainder(dividingBy: 60) == 0,
              Self.range.contains(Int(seconds / 60)) else { return nil }
        self.init(minutes: Int(seconds / 60))
    }
}

/// Extras › Keep awake (System's until 2026-12-25; card agent-bo-95422801), the menu's Keep awake action and the bar item's menu (GitHub issue 4): the
/// display and the Mac stay awake for a time picked from Keep awake's times, or until turned off. Never restored at
/// launch, so it never starts by itself; macOS drops the assertion when Pilot quits, which ends it too.
@Observable @MainActor
final class KeepAwake {
    /// How long it stays on: whole minutes, or until turned off (nil).
    struct Length: Hashable, Sendable {
        let minutes: Int?

        static let untilOff = Length(minutes: nil)
        static let hour = Length(minutes: 60)
        static let fourHours = Length(minutes: 4 * 60)
        /// A minute to a day: the shortest and longest time it takes.
        static let range = 1...(24 * 60)
        /// The times as they ship, the bar's menu's chips (GitHub issue 4): until off, 15, 30 and 45 minutes, 1, 4 and 8 hours.
        static let standard = [untilOff] + [15, 30, 45, 60, 4 * 60, 8 * 60].map { Length(minutes: $0) }
        /// The most times kept: the bar menu's one row of chips.
        static let most = 8

        var seconds: TimeInterval? { minutes.map { TimeInterval($0 * 60) } }

        /// "Until off", "1 hour", "4 hours", "45 min", "1 h 30 min".
        var title: String {
            guard let minutes else { return "Until off" }
            guard minutes % 60 == 0 else { return SystemStats.duration(minutes: minutes) }
            return minutes == 60 ? "1 hour" : "\(minutes / 60) hours"
        }

        /// "for 1 hour", "until you turn it off": the HUD's and the log's words.
        var phrase: String { minutes == nil ? "until you turn it off" : "for \(title)" }

        /// The bar menu's chip: ∞, or the `--for` word (15m, 1h).
        var chip: String { minutes == nil ? "∞" : word }

        /// `pilot system awake --for`'s word and the times setting's: until-off, 15m, 1h, 90m; whole hours in hours.
        var word: String {
            guard let minutes else { return "until-off" }
            return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes)m"
        }

        /// Until off first, then shortest to longest, each once.
        static func sorted(_ times: some Sequence<Length>) -> [Length] {
            Set(times).sorted { ($0.minutes ?? -1) < ($1.minutes ?? -1) }
        }

        /// The times a typed list names (`keepAwake.times`), each word a time.
        static func times(_ words: [String]) throws(ControlError) -> [Length] {
            try words.map { word throws(ControlError) in
                guard let length = Length(word: word) else { throw ControlError(.badValue, refused(word)) }
                return length
            }
        }

        /// `times` sorted, each once, when there are 1 to `most` of them.
        static func checked(_ times: [Length]) throws(ControlError) -> [Length] {
            let sorted = sorted(times)
            guard (1...most).contains(sorted.count) else { throw ControlError(.badValue, "keep 1 to \(most) times") }
            return sorted
        }

        /// Why `word` is no time, as the verb, the setting and the page's field say it.
        static func refused(_ word: String) -> String { "\(word) is not a time: until-off, or 1m to 24h such as 15m, 45m, 1h30m, 8h" }
    }

    static let shared = KeepAwake()
    /// What `pmset -g assertions` lists while it is on.
    static let assertionName = "Pilot keep-awake"
    /// Keeps the display, and so the Mac, from sleeping while idle.
    static let assertionType = kIOPMAssertionTypePreventUserIdleDisplaySleep as String

    private(set) var isOn = false
    /// When it ends; nil while off or on until turned off.
    private(set) var until: Date?
    /// The length the switch and the menu action turn it on for.
    private(set) var length = Length.hour
    private(set) var problem: String?
    /// The times the bar menu and its page offer (`keepAwake.times`): until off first, then shortest to longest.
    private(set) var times: [Length]
    static let timesKey = "keepAwake.times"
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let power: PowerAssertions
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let after: Watch.After
    @ObservationIgnored private var assertion: UInt32?
    @ObservationIgnored private var timer: Watch?

    init(power: PowerAssertions = IOPowerAssertions(), now: @escaping () -> Date = Date.init, after: @escaping Watch.After = Watch.after,
         defaults: UserDefaults = .pilot()) {
        self.power = power
        self.now = now
        self.after = after
        self.defaults = defaults
        times = defaults.stringArray(forKey: Self.timesKey).flatMap { try? Length.checked(Length.times($0)) } ?? Length.standard
    }

    /// Keep awake's times, sorted and saved; refused unless there are 1 to `Length.most`. In the settings process the save
    /// reaches Pilot as `set keepAwake.times` (SettingsForwarder).
    func setTimes(_ new: [Length]) throws(ControlError) {
        let checked = try Length.checked(new)
        guard checked != times else { return }
        times = checked
        defaults.set(checked.map(\.word), forKey: Self.timesKey)
    }

    /// The switch's side, for a Toggle: on for `length`, or off.
    var switchedOn: Bool {
        get { isOn }
        set { newValue ? turnOn(length) : turnOff() }
    }

    /// On for `length` from now; already on, the new length counts from now. The switch's own length is `select`'s, so
    /// lock when idle's until-off (card agent-bo-95422972) leaves it alone.
    func turnOn(_ length: Length) {
        // The settings process's switch: the assertion is Pilot's (`system awake`), this copy shows it.
        if PilotFolder.readOnly { return inPilot(["on", "--for", length.word]) }
        // Off in Extras: the top bar's item and the dropdown's switch say so as its key does.
        guard !SmallToolSettings.shared.hidden.contains(.keepAwake) else { return HUD.offTip(.keepAwake) }
        guard let id = assertion ?? power.hold(Self.assertionType, Self.assertionName) else {
            problem = "macOS refused to keep the Mac awake"
            return slog.error("keep awake refused")
        }
        assertion = id
        problem = nil
        isOn = true
        timer?.cancel()
        if let seconds = length.seconds {
            until = now() + seconds
            timer = after(seconds) { [weak self] in self?.turnOff() }
        } else {
            until = nil
            timer = nil
        }
        slog.notice("keep awake on \(length.phrase, privacy: .public)")
    }

    func turnOff() {
        if PilotFolder.readOnly { return inPilot(["off"]) }
        timer?.cancel()
        timer = nil
        if let assertion { power.release(assertion) }
        assertion = nil
        if isOn { slog.notice("keep awake off") }
        (isOn, until) = (false, nil)
    }

    func toggle() { isOn ? turnOff() : turnOn(length) }

    /// A length picked: the switch's from now on; while on, or with `turnOn` (the bar menu's chips), on for it from now.
    func select(_ length: Length, turnOn on: Bool = false) {
        self.length = length
        if PilotFolder.readOnly, !on { return inPilot(["--for", length.word]) }
        if on || isOn { turnOn(length) }
    }

    /// `pilot system awake <words>` in Pilot (bare, it only reads), its answer taken here.
    func inPilot(_ words: [String] = []) {
        Task { @MainActor in
            guard let answer = try? await MainApp.press("system", ["awake"] + words).fields else { return }
            adopt(answer)
        }
    }

    /// Whether it is on, until when, for how long and why not: `pilot system awake`'s answer and the status feed's `awake`.
    var fields: [String: JSONValue] {
        var fields: [String: JSONValue] = ["on": .bool(isOn), "for": .string(length.word)]
        fields["until"] = until.map { .string($0.ISO8601Format()) }
        fields["problem"] = problem.map(JSONValue.string)
        return fields
    }

    /// Pilot's own state, shown by the settings process: it also ends by its timer, a key, the bar and its switch in Extras.
    func adopt(_ fields: [String: JSONValue]) {
        isOn = fields["on"] == .bool(true)
        until = fields["until"]?.string.flatMap { try? Date($0, strategy: .iso8601) }
        if let picked = fields["for"]?.string.flatMap(Length.init(word:)) { length = picked }
        problem = fields["problem"]?.string
    }

    /// Its page's line: "On until 15:42 · 47 min left", "On until you turn it off", "Off: the Mac sleeps as usual".
    func state(at now: Date) -> String {
        guard isOn else { return "Off: the Mac sleeps as usual" }
        guard let until else { return "On \(Length.untilOff.phrase)" }
        // Whole minutes, rounded up, so the last minute reads 1 min rather than 0.
        let left = Duration.seconds((max(0, until.timeIntervalSince(now)) / 60).rounded(.up) * 60)
        return "On until \(until.formatted(date: .omitted, time: .shortened)) · \(left.formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))) left"
    }

    /// Omarchy's Super+Ctrl+I idle-lock switch (card agent-bo-95422972): lock when idle is on while keep-awake is off,
    /// and off holds keep-awake until turned off. macOS's own "require password" setting is left alone: changing it
    /// asks for an admin password. Returns the tip to show.
    func toggleIdleLock() -> String {
        if isOn {
            turnOff()
            return "Lock when idle on"
        }
        turnOn(.untilOff)
        return "Lock when idle off: the screen stays awake until you turn it back on"
    }
}
