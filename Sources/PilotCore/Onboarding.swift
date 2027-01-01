/// First-run onboarding (stories 1, 2, 40, 94, 103 and 104; SPEC.md, Onboarding; Onboarding 1.1, variant C, Q841-Q843):
/// Hyper picks the key, Access ticks itself once Accessibility is allowed, Set up runs everything or what was picked by
/// hand (SetupScript for the helpers), and Try it ticks on the first hold and the first Hyper+Space. Pure: the app fills
/// `Status`; `Row` also serves `pilot status --part onboarding` and Settings › Permissions.
public enum Onboarding {
    /// Every layer key, Caps Lock suggested (P68: Control, Option and right Command too).
    public static let hyperChoices = LayerKey.allCases

    /// Apple's vendor ids, USB and Bluetooth: no Apple keyboard, a MacBook's own included, has a right Control key.
    static let appleVendors: Set<Int> = [0x05AC, 0x004C]

    /// The choices this Mac's keyboards have (Sven, 2026-11-19: no key the Mac lacks): right Control only while a
    /// keyboard Apple did not make is attached (`vendors`, from the IO registry), or when none could be read. The key in
    /// use always stays, so it can be switched off; one from Choose your Hyper comes last.
    public static func hyperChoices(keyboards vendors: Set<Int>, current: [LayerKey]) -> [LayerKey] {
        let rightControl = vendors.isEmpty || vendors.contains { !appleVendors.contains($0) } || current.contains(.rightControl)
        return LayerKey.listed(with: current).filter { $0 != .rightControl || rightControl }
    }

    /// A choice's line under its name: what Caps Lock keeps, or what a modifier no longer does (LayerKey.note).
    public static func hyperDetail(_ key: LayerKey) -> String {
        key == .capsLock ? "suggested · Shift+Caps Lock still types capitals" : key.note
    }

    /// The everyday shortcuts each modifier side takes over, a fixed pick of what Mac users press most: Command's Return,
    /// T, Q and C; Control's terminal keys (interrupt, history search, suspend); Option's word jumps.
    static func everyday(_ key: LayerKey) -> (modifier: String, keys: [String]) {
        switch key {
        case .capsLock, .custom: ("", [])
        case .leftCommand, .rightCommand: ("Cmd", ["Return", "T", "Q", "C"])
        case .leftControl, .rightControl: ("Ctrl", ["C", "R", "Z"])
        case .leftOption, .rightOption: ("Option", ["←", "→"])
        }
    }

    /// What picking `key` as Hyper breaks, its row's tooltip beside a small alert icon (Sven, 2026-11-18 and 2026-11-19);
    /// nil for Caps Lock and a
    /// key from Choose your Hyper.
    /// The picked side is Hyper alone and the tap swallows every key while Hyper is held (HyperTap), so each everyday
    /// shortcut on that side runs the Hyper bind on its key, named by `bound` (its label; nil when none: it does
    /// nothing). A tester's terminals opening by themselves may be Cmd+Return and Cmd+T on a Command side.
    public static func hyperBreaks(_ key: LayerKey, bound: (Key) -> String?) -> String? {
        let (modifier, keys) = everyday(key)
        guard !keys.isEmpty else { return nil }
        let runs = keys.map { name in "\(modifier)+\(name) \(bound(Key(name)).map { "→ \($0)" } ?? "does nothing")" }
        return "As Hyper: " + runs.joined(separator: " · ")
    }

    public struct Status: Equatable, Sendable {
        public var accessibility = false, systemEvents = false
        /// The file index's grant (card agent-bo-95422768).
        public var fullDiskAccess = false
        /// Pilot's own dictation's grant (story 194).
        public var microphone = false
        /// The grants features ask at their first use, shown on Permissions too (Sven, 2026-10-28, Q4).
        public var screenRecording = false, inputMonitoring = false
        public var bluetooth = false, location = false, calendars = false, reminders = false
        public var clashes = 0

        public init(accessibility: Bool = false, systemEvents: Bool = false, clashes: Int = 0) {
            self.accessibility = accessibility; self.systemEvents = systemEvents; self.clashes = clashes
        }
    }

    /// How much Pilot needs a row: Settings › Permissions' groups, in this order (Sven, 2026-10-28, Q4); Access names the
    /// recommended and optional ones for later (Onboarding 1.1).
    public enum Need: CaseIterable, Sendable {
        case required, recommended, optional, whenUsed
    }

    /// Permissions' rows: every grant Pilot can use (Sven, 2026-10-28: "make sure that we have all permissions shown in
    /// the onboarding"), and the clashing shortcuts.
    public enum Row: CaseIterable, Sendable {
        case accessibility, systemEvents, fullDiskAccess, conflicts, microphone, screenRecording, inputMonitoring
        case bluetooth, location, calendars, reminders

        public var need: Need {
            switch self {
            case .accessibility: .required
            case .systemEvents, .fullDiskAccess, .conflicts: .recommended
            case .microphone, .screenRecording, .inputMonitoring: .optional
            case .bluetooth, .location, .calendars, .reminders: .whenUsed
            }
        }

        public static func rows(_ need: Need) -> [Row] { allCases.filter { $0.need == need } }

        public var title: String {
            switch self {
            case .accessibility: "Allow Pilot to use \(AccessPage.current.name)"
            case .systemEvents: "Allow Pilot to control System Events"
            case .fullDiskAccess: "Allow Pilot Full Disk Access"
            case .conflicts: "Turn off clashing macOS shortcuts"
            case .microphone: "Allow Pilot to use the microphone"
            case .screenRecording: "Allow Pilot to record the screen"
            case .inputMonitoring: "Allow Pilot Input Monitoring"
            case .bluetooth: "Allow Pilot to use Bluetooth"
            case .location: "Allow Pilot to use your location"
            case .calendars: "Allow Pilot to read your calendars"
            case .reminders: "Allow Pilot to read your reminders"
            }
        }

        public func detail(_ s: Status) -> String {
            switch self {
            case .accessibility: "so Pilot can see your shortcuts and move windows"
            case .systemEvents: "for dark mode, sleep and log out. If you skip it, macOS asks the first time you use one"
            case .fullDiskAccess: "so the menu finds your files, also in Desktop, Documents and Downloads. Without it the menu shows no files"
            case .conflicts:
                "\(s.clashes) macOS shortcut\(s.clashes == 1 ? "" : "s") would clash with Pilot's keys. Pilot turns off any that do. "
                    + "You can see them and turn them back on any time in \(AppPlace(.conflicts).path)."
            case .microphone: "for dictation. Skip it if you never dictate"
            case .screenRecording: "for screenshots, scrolling captures, recordings and exact menu bar items. If you skip it, your first capture asks"
            case .inputMonitoring: "so Pilot can tell the media keys of a mouse from those of your keyboard, in \(AppPlace(.mouse).path)"
            case .bluetooth: "so Pilot can turn Bluetooth on and off, in System › Bluetooth and the top bar"
            case .location: "so you see the name of your Wi-Fi network in System › Wi-Fi, which macOS hides without it"
            case .calendars: "so you see your events when you click the clock, and can add quick events"
            case .reminders: "so reminders with a due day show beside your events when you click the clock"
            }
        }
    }

    public static func isDone(_ row: Row, _ s: Status) -> Bool {
        switch row {
        case .accessibility: s.accessibility
        case .systemEvents: s.systemEvents
        case .fullDiskAccess: s.fullDiskAccess
        case .conflicts: s.clashes == 0
        case .microphone: s.microphone
        case .screenRecording: s.screenRecording
        case .inputMonitoring: s.inputMonitoring
        case .bluetooth: s.bluetooth
        case .location: s.location
        case .calendars: s.calendars
        case .reminders: s.reminders
        }
    }

    /// Continue unlocks on Accessibility alone, the one grant Pilot needs to run (ADR 0005); every other row can be left
    /// for Settings or for the feature's first use (card agent-bo-95423043).
    public static func canContinue(_ s: Status) -> Bool { s.accessibility }

    /// Try it's two prompts, each ticked by the engine: a hold of the layer key, then Hyper+Space opening the menu. Only
    /// opens after Try it starts count, so the Install confirm step's panel during Set up never ticks it.
    public struct TryIt: Equatable, Sendable {
        public var held = false
        public private(set) var menuOpened = false
        private let menuOpensAtStart: Int

        public init(menuOpens: Int) { menuOpensAtStart = menuOpens }

        public mutating func see(menuOpens: Int) { if menuOpens > menuOpensAtStart { menuOpened = true } }
    }

    /// AEDeterminePermissionToAutomateTarget's answer for System Events: 0 is allowed; procNotFound (-600) comes whenever
    /// System Events is not running, whatever the grant, and it quits itself when idle, so the row keeps `last`.
    public static func systemEvents(answer: Int32, last: Bool) -> Bool { answer == -600 ? last : answer == 0 }
}

extension Onboarding {
    /// Set up B's Keys step (pilot-ui-redesign T12; Q264, Sven 2026-11-19): the three built-in presets onboarding offers,
    /// in the drawing's order, Easy first. Classic and a user's own presets are never offered.
    public enum Keys: String, CaseIterable, Sendable {
        case easy, complex, scratch

        public var preset: BindStore.Preset {
            switch self {
            case .easy: .easy
            case .complex: .complex
            case .scratch: .scratch
            }
        }

        /// The step's pick as it shows: the active preset when it is one of the three (Easy on a new install); nil,
        /// keep the keys you have, for Classic or a preset of your own, so Run setup again never moves an install's keys.
        public static func pick(active id: String) -> Keys? { Keys(rawValue: id) }
    }
}

extension Onboarding.Row {
    /// A grant's name on Access's "Later, from Settings" panel (Onboarding 1.1, T54).
    public var short: String {
        switch self {
        case .accessibility: AccessPage.current.name
        case .systemEvents: "System Events"
        case .fullDiskAccess: "Full Disk Access"
        case .conflicts: "clashing shortcuts"
        case .microphone: "Microphone"
        case .screenRecording: "Screen Recording at first capture"
        case .inputMonitoring: "Input Monitoring"
        case .bluetooth: "Bluetooth"
        case .location: "Location"
        case .calendars: "Calendars"
        case .reminders: "Reminders"
        }
    }
}

/// Set up's one Terminal run for the helpers (Onboarding 1.1, T54): Homebrew's installer when it is missing, then each
/// formula on its own, so one failure never stops the rest; npm and cargo, which bring Node and Rust, come last. Each step
/// writes its state to `status` as it goes ("mole installing", "mole done", "mole failed exit 1"), which Pilot reads to
/// show each helper's line; "end" closes the run, "closed" means the window went before it finished, "stopped" that
/// Ctrl-C stopped it. Homebrew's
/// installer asks for the Mac's password itself, there.
public enum SetupScript {
    public struct Step: Equatable, Sendable {
        /// The item's id, as the status lines name it.
        public let id: String
        /// What installs it, run as written.
        public let command: String
        /// The command that is on the Mac once it installed (`brew`, `mo`, `cwebp`).
        public let check: String
        /// Run after it installs: Install's record of a package Pilot installed.
        public let hook: String?
        /// What the window prints before it runs; the command itself when nil. Homebrew's installer is a `$(curl …)`,
        /// which would print the whole fetched script.
        public let label: String?

        public init(id: String, command: String, check: String, hook: String? = nil, label: String? = nil) {
            self.id = id; self.command = command; self.check = check; self.hook = hook; self.label = label
        }
    }

    /// The script, as a zsh file that deletes itself once it starts. A step whose command is missing after an exit 0
    /// fails all the same (Homebrew's installer exits 0 when curl fetched nothing); a formula fails without a run while
    /// brew is missing.
    public static func script(_ steps: [Step], status: String) -> String {
        let q = VisibleRun.quoted
        let lines = steps.map { "step \(q($0.id)) \(q($0.check)) \(q($0.hook ?? "")) \(q($0.label ?? $0.command)) \($0.command)" }
        return """
        #!/bin/zsh
        rm -f -- "$0"
        export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
        f=\(q(status))
        : > "$f"
        trap 'print -r -- closed >> "$f"; exit 129' HUP TERM
        trap 'print -r -- stopped >> "$f"; exit 130' INT
        failed=0
        step() {
          local id=$1 check=$2 hook=$3 label=$4; shift 4
          if [[ $id != homebrew ]] && ! command -v brew > /dev/null; then
            print -r -- "$id failed nobrew" >> "$f"; failed=1; return
          fi
          print -r -- "$id installing" >> "$f"
          print; print -r -- "$ $label"
          "$@"
          local s=$?
          if (( s != 0 )); then print -r -- "$id failed exit $s" >> "$f"; failed=1; return; fi
          if ! command -v "$check" > /dev/null; then print -r -- "$id failed missing" >> "$f"; failed=1; return; fi
          print -r -- "$id done" >> "$f"
          [[ -n $hook ]] && eval "$hook"
          return 0
        }
        \(lines.joined(separator: "\n"))
        print -r -- end >> "$f"
        exit $failed
        """
    }

    /// One helper's state as the run left it.
    public enum Outcome: Equatable, Sendable {
        case installing, done
        /// Why, in plain words.
        case failed(String)
    }

    /// The status file read: each id's last state, and whether the run ended or its window closed first. A step not
    /// named yet is waiting; once the window closed, a step still installing or waiting failed with that reason.
    public static func read(_ text: String, ids: [String]) -> (outcomes: [String: Outcome], finished: Bool) {
        var outcomes: [String: Outcome] = [:]
        var ended = false, closed = false, stopped = false
        for line in text.split(separator: "\n") {
            let words = line.split(separator: " ", maxSplits: 2).map(String.init)
            switch words.first {
            case "end": ended = true
            case "closed": closed = true
            case "stopped": stopped = true
            case let id? where words.count >= 2:
                switch words[1] {
                case "installing": outcomes[id] = .installing
                case "done": outcomes[id] = .done
                case "failed": outcomes[id] = .failed(reason(words.count > 2 ? words[2] : ""))
                default: break
                }
            default: break
            }
        }
        if (closed || stopped) && !ended {
            let why = stopped ? "you stopped it with Ctrl-C before it finished" : "the Terminal window closed before it finished"
            for id in ids where outcomes[id] == nil || outcomes[id] == .installing { outcomes[id] = .failed(why) }
        }
        return (outcomes, ended || closed || stopped)
    }

    private static func reason(_ code: String) -> String {
        if code == "nobrew" { return "needs Homebrew, which did not install" }
        if code == "missing" { return "the install finished, but its command is not on this Mac" }
        if code.hasPrefix("exit ") { return "stopped with \(code). The Terminal window says why" }
        return "stopped. The Terminal window says why"
    }
}
