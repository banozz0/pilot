import Foundation
import Observation
import PilotCore

/// Keeps the speech models ready, for people who use them (extras-page T1): dictation's model and Read aloud's Kokoro,
/// compiled again in the background after an update or once macOS threw the compile away, a minute after launch and every
/// 10 minutes after. A tool counts as used while its model is on disk and it has a key or a mouse button, or ran in the
/// last week; with none used there is no timer. Turning a tool on, a finished download or a use starts the timer at once,
/// and turning off the last key ends it whatever ran before.
@Observable @MainActor
final class SpeechUpkeep {
    enum Tool: String, CaseIterable {
        case dictation, readAloud

        /// Its row in Tools › Extras, whose switch off ends its upkeep whatever has a key (SmallToolSettings).
        var extra: SmallTool { self == .dictation ? .dictation : .readAloud }

        /// When it last ran, a date and never what was said (extras-page T1).
        var usedKey: String { "\(rawValue).lastUsed" }
    }

    static let week: TimeInterval = 7 * 24 * 3600
    static let every: TimeInterval = 600
    /// Set once the date a tool last ran is kept: an install from before has none yet (`settleDates`).
    private static let datesKey = "speech.keepsLastUsed"

    /// The tools the timer looks after; empty, there is no timer (the starts report's `running`).
    private(set) var looksAfter: Set<Tool> = []
    @ObservationIgnored private var timer: Watch?
    @ObservationIgnored private var started = false
    /// What was on disk and what had a key at the last look: a model come since is a finished download, a key gone a tool
    /// turned off.
    @ObservationIgnored private var onDisk: [Tool: Set<String>] = [:]
    @ObservationIgnored private var keyed: Set<Tool> = []

    @ObservationIgnored private let models: SpeechModels
    @ObservationIgnored private let kokoro: KokoroModel
    @ObservationIgnored private let takes: DictationTakes
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let isOff: @MainActor (Tool) -> Bool
    @ObservationIgnored private let hasKey: @MainActor (Tool) -> Bool
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let repeating: Watch.After

    init(models: SpeechModels = .shared, kokoro: KokoroModel = .shared, takes: DictationTakes = .shared, defaults: UserDefaults = .pilot(),
         isOff: @escaping @MainActor (Tool) -> Bool, hasKey: @escaping @MainActor (Tool) -> Bool, now: @escaping @MainActor () -> Date = { .now },
         repeating: @escaping Watch.After = Watch.repeating) {
        self.models = models
        self.kokoro = kokoro
        self.takes = takes
        self.defaults = defaults
        self.isOff = isOff
        self.hasKey = hasKey
        self.now = now
        self.repeating = repeating
    }

    /// From launch on; before it nothing is kept or armed. The first look is the caller's, a minute later.
    func start() {
        guard !started else { return }
        started = true
        settleDates()
        follow(first: true)
    }

    /// `tool` runs now. It loads its model itself, so nothing is looked at here: a prepare beside it would only hold it up.
    func used(_ tool: Tool) {
        guard started else { return }
        defaults.set(now(), forKey: tool.usedKey)
        arm()
    }

    /// Whether `tool`'s model is kept ready: on disk, the tool not off, and a key or a use in the last week.
    func inUse(_ tool: Tool) -> Bool {
        guard !ready(tool).isEmpty, !isOff(tool) else { return false }
        return hasKey(tool) || (defaults.object(forKey: tool.usedKey) as? Date).map { now().timeIntervalSince($0) < Self.week } == true
    }

    /// Prepares what has gone stale: dictation's model first, and Kokoro at the next look while that one compiles.
    func look() async {
        if looksAfter.contains(.dictation) { await models.prepareIfStale() }
        if looksAfter.contains(.readAloud), models.active?.helperRunning != true { await kokoro.prepareIfStale() }
    }

    private func ready(_ tool: Tool) -> Set<String> {
        switch tool {
        case .dictation: Set(models.all.filter(\.isReady).map(\.choice.rawValue))
        case .readAloud: kokoro.isReady ? ["kokoro"] : []
        }
    }

    /// An install from before the dates: dictation last ran at its newest take, and Read aloud, which kept nothing, gets
    /// the week from here, so this very update never leaves someone who runs either from the menu waiting on a compile.
    private func settleDates() {
        guard !defaults.bool(forKey: Self.datesKey) else { return }
        defaults.set(true, forKey: Self.datesKey)
        if let last = takes.takes.map(\.at).max() { defaults.set(last, forKey: Tool.dictation.usedKey) }
        if kokoro.isReady { defaults.set(now(), forKey: Tool.readAloud.usedKey) }
    }

    /// The models and the keys, from now on: a tool come into use is looked at right away. The `first` call only learns them.
    private func follow(first: Bool = false) {
        let (ready, keys) = withObservationTracking {
            Tool.allCases.forEach { _ = isOff($0) }
            return (Dictionary(uniqueKeysWithValues: Tool.allCases.map { ($0, self.ready($0)) }), Set(Tool.allCases.filter(hasKey)))
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        for tool in Tool.allCases where !first {
            if !ready[tool, default: []].isSubset(of: onDisk[tool, default: []]) { defaults.set(now(), forKey: tool.usedKey) }
            if keyed.contains(tool), !keys.contains(tool) { defaults.removeObject(forKey: tool.usedKey) }
        }
        onDisk = ready
        keyed = keys
        if arm(), !first { Task { await look() } }
    }

    /// The timer as the tools in use say; true when it looks after one more than before.
    @discardableResult
    private func arm() -> Bool {
        let next = Set(Tool.allCases.filter(inUse)), more = !next.isSubset(of: looksAfter)
        guard next != looksAfter else { return false }
        looksAfter = next
        if next.isEmpty {
            timer?.cancel()
            timer = nil
        } else if timer == nil {
            timer = repeating(Self.every) { [weak self] in
                guard let self else { return }
                // A week without a use ends here.
                arm()
                Task { await self.look() }
            }
        }
        speechLog.notice("speech kept ready: \(next.isEmpty ? "nothing, no timer" : next.map(\.rawValue).sorted().joined(separator: ", "), privacy: .public)")
        return more
    }
}
