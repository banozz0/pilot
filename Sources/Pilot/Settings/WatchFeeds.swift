import Foundation
import Observation
import PilotCore

/// What feeds `pilot watch` besides a socket `set` (settings-process T2): the main app's own state, followed by
/// observation while at least one client watches that kind, so a change made anywhere (the tap, the menu, a page, a verb)
/// reaches the settings process. Each feed sends only when its value changed; `reading` ticks once a second.
@MainActor
enum WatchFeeds {
    private static var following: Set<ControlWatch.Kind> = []
    private static var last: [ControlWatch.Kind: JSONValue] = [:]
    /// Each follow's turn: a kind dropped and watched again before its old observation fires leaves that one stale.
    private static var turn: [ControlWatch.Kind: Int] = [:]
    private static var ticker: Task<Void, Never>?

    /// Starts or stops each feed as the watched kinds change.
    static func update(_ watched: Set<ControlWatch.Kind>) {
        for kind in [ControlWatch.Kind.status, .look, .workspace] where watched.contains(kind) && following.insert(kind).inserted {
            last[kind] = nil
            turn[kind, default: 0] += 1
            track(kind, turn: turn[kind]!, sends: false)
        }
        following.formIntersection(watched)
        if watched.contains(.reading), ticker == nil {
            ticker = Task { @MainActor in
                while !Task.isCancelled {
                    ControlWatch.shared.emit(.reading, reading())
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        } else if !watched.contains(.reading) {
            ticker?.cancel()
            ticker = nil
        }
    }

    /// Reads every followed kind again: a change its observation cannot see (a reading of the Mac) still goes out.
    static func recheck() {
        for kind in following { send(kind) }
    }

    /// Reads the kind under observation, sends it when it moved, and reads again at its next change: one read a change.
    private static func track(_ kind: ControlWatch.Kind, turn mine: Int, sends: Bool = true) {
        guard following.contains(kind), turn[kind] == mine else { return }
        let now = withObservationTracking { read(kind) } onChange: {
            Task { @MainActor in track(kind, turn: mine) }
        }
        if sends { send(kind, now) } else { last[kind] = now }
    }

    private static func send(_ kind: ControlWatch.Kind, _ now: JSONValue? = nil) {
        let now = now ?? read(kind)
        guard now != last[kind] else { return }
        last[kind] = now
        if case .object(let fields) = now { ControlWatch.shared.emit(kind, fields) }
    }

    /// Each kind's fields, read from the live state the pages bind to.
    private static func read(_ kind: ControlWatch.Kind) -> JSONValue {
        guard let engine = Engine.shared else { return .null }
        switch kind {
        case .status:
            return .object([
                "part": .string("home"), "line": .string(ControlStatus.homeLine(engine)),
                "keyBinds": .bool(engine.pilotSwitch.isOn), "hyper": .bool(engine.hyperSwitch.isOn), "tiling": .bool(engine.tilingSwitch.isOn),
            ])
        case .look:
            let look = Look.shared
            return .object(["theme": .string(look.themeID), "style": .string(look.style.rawValue),
                            "trying": look.trialID.map(JSONValue.string) ?? .null,
                            "transparency": (try? SettingsSchema.live.get("look.transparency")) ?? .null])
        case .workspace:
            let tiler = engine.observers.tiler
            return .object(["focused": tiler.focused.map(JSONValue.string) ?? .null,
                            "occupied": .array(tiler.occupied.map { .string($0.name) })])
        default:
            return .null
        }
    }

    /// The bar's readings for Menu bar's preview: the sampler's last values, or none while it has not read.
    private static func reading() -> [String: JSONValue] {
        guard let values = SystemSampler.shared.latestValues else { return ["sampled": .bool(false)] }
        return ["sampled": .bool(true), "cpu": values.cpu.map(JSONValue.number) ?? .null, "ram": .number(values.ram)]
    }
}
