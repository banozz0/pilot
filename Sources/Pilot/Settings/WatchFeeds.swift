import AppKit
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
    /// The bar's stats held while `reading` is watched, so the main app's sampler reads them as a shown bar would.
    private static var heldStats: Set<BarKind> = []
    /// The extensions' items held while they are watched: listed though none is on a bar, and only the placed ones asked.
    private static var heldItems: Set<BarKind> = []
    private static var previewing: Task<Void, Never>?
    private static var facing: Task<Void, Never>?
    /// A wallpaper notice's send waits for the main thread's next turn (update).
    private static var wallpaperDue = false

    /// Starts or stops each feed as the watched kinds change.
    static func update(_ watched: Set<ControlWatch.Kind>) {
        for kind in [ControlWatch.Kind.status, .look, .workspace, .wallpaper, .chat, .progress, .extensions, .store] where watched.contains(kind) && following.insert(kind).inserted {
            last[kind] = nil
            turn[kind, default: 0] += 1
            track(kind, turn: turn[kind]!, sends: false)
        }
        following.formIntersection(watched)
        Engine.shared?.barSources.readings.hold(watched.contains(.extensions) ? [.extensions] : [], replacing: &heldItems)
        // A wallpaper Pilot sets (an apply, a step, a pick) is no observable change: its notice sends the feed. An apply
        // sets the shared folders and each screen in turn, a notice each: the feed reads them once, after the run's last
        // (speed spec T4: a press on two screens read every screen three times and sent three events).
        if watched.contains(.wallpaper), wallpaperChanges == nil {
            wallpaperChanges = NotificationCenter.default.addObserver(forName: WallpaperSwitch.changed, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    guard !wallpaperDue else { return }
                    wallpaperDue = true
                    DispatchQueue.main.async { MainActor.assumeIsolated { wallpaperDue = false; send(.wallpaper) } }
                }
            }
        } else if !watched.contains(.wallpaper), let observer = wallpaperChanges {
            NotificationCenter.default.removeObserver(observer)
            wallpaperChanges = nil
        }
        if watched.contains(.preview), previewing == nil {
            previewing = Task { @MainActor in await followPlacements() }
        } else if !watched.contains(.preview) {
            previewing?.cancel()
            previewing = nil
        }
        // The dock's widgets a second, as its clocks and timers run: sent as they change, and every fifth for a window just opened.
        if watched.contains(.dock), facing == nil {
            facing = Task { @MainActor in
                var last: DockShownFaces.Shown?, turn = 0
                while !Task.isCancelled, let engine = Engine.shared {
                    let now = DockShownFaces.read(engine)
                    if now != last || turn % 5 == 0 { ControlWatch.shared.emit(.dock, DockShownFaces.fields(now)) }
                    (last, turn) = (now, turn + 1)
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        } else if !watched.contains(.dock) {
            facing?.cancel()
            facing = nil
        }
        if watched.contains(.reading), ticker == nil {
            Engine.shared?.barSources.readings.hold(Set(BarKind.allCases.filter { $0.group == .readings }), replacing: &heldStats)
            ticker = Task { @MainActor in
                while !Task.isCancelled {
                    ControlWatch.shared.emit(.reading, reading())
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        } else if !watched.contains(.reading), ticker != nil {
            ticker?.cancel()
            ticker = nil
            Engine.shared?.barSources.readings.hold([], replacing: &heldStats)
        }
    }

    /// A followed kind's last fields, for a new watcher: an event each.
    static func now(_ kind: ControlWatch.Kind) -> [[String: JSONValue]] {
        // The bar, the dock and the lists may have changed between the window's copy of the settings and its watch.
        if kind == .store {
            let bar = BarItemsStore.shared.loadError == nil ? try? JSONEncoder().encode(BarItemsStore.shared.settings) : nil
            let dock = (Engine.shared?.dock).flatMap { try? JSONEncoder().encode($0.stored) }
            return [bar.map { StoreSync.fields(BarItemsStore.key, $0) }, dock.map { StoreSync.fields(DockController.settingsKey, $0) }].compactMap(\.self)
                + StoreSync.listsNow().map { ["name": .string($0), "data": $1] }
        }
        guard case .object(let fields)? = last[kind] else { return [] }
        return [fields]
    }

    /// Reads every followed kind again: a change its observation cannot see (a reading of the Mac) still goes out.
    static func recheck() {
        SpeedCounts.add("watch feeds rechecked", following.count)  // speed spec T1's R16
        for kind in following { send(kind) }
    }

    /// Reads the kind under observation, sends it when it moved, and reads again at its next change: one read a change.
    private static func track(_ kind: ControlWatch.Kind, turn mine: Int, sends: Bool = true) {
        guard following.contains(kind), turn[kind] == mine else { return }
        let now = withObservationTracking { read(kind) } onChange: {
            Task { @MainActor in
                // A streaming answer changes many times a second: the chat goes at most every 100 ms, its last state
                // always, read once the wait is over.
                if kind == .chat { try? await Task.sleep(for: .milliseconds(100)) }
                track(kind, turn: mine)
            }
        }
        if sends { send(kind, now) } else { last[kind] = now }
    }

    private static func send(_ kind: ControlWatch.Kind, _ now: JSONValue? = nil) {
        let now = now ?? read(kind)
        guard now != last[kind] else { return }
        let was = last[kind]
        last[kind] = now
        // The lists: an event for each that changed.
        if kind == .store, case .object(let lists) = now {
            for (name, data) in lists where was?.fields[name] != data { ControlWatch.shared.emit(.store, ["name": .string(name), "data": data]) }
            return
        }
        if case .object(let fields) = now { ControlWatch.shared.emit(kind, fields) }
    }

    /// Each kind's fields, read from the live state the pages bind to.
    private static func read(_ kind: ControlWatch.Kind) -> JSONValue {
        if kind == .wallpaper { return wallpaper() }
        if kind == .chat { return .object(AIChatPanel.shared.model.feed) }
        if kind == .extensions { return .object(ExtensionBar.shared.fields) }
        // The bar, the dock and the files tell their own changes (StoreSync); these are the lists.
        if kind == .store { return .object(StoreSync.listsNow()) }
        // A theme Get's "n of m" as the main app's tile says it, a change a file, so the window's tile says it too (speed
        // spec T12). Engine-free, so a sandbox host sends it.
        if kind == .progress { return .object(["themes": .object(ThemeCatalogueModel.shared.busy.mapValues(JSONValue.string))]) }
        guard let engine = Engine.shared else { return .null }
        switch kind {
        case .status:
            return .object([
                "part": .string("home"), "line": .string(ControlStatus.homeLine(engine)),
                "keyBinds": .bool(engine.pilotSwitch.isOn), "hyper": .bool(engine.hyperSwitch.isOn), "tiling": .bool(engine.tilingSwitch.isOn),
                // What needs Sven, each with its fix, so the settings process's Home draws the button its line names.
                "problems": .array(engine.homeProblems.map(ControlStatus.problem)),
                // The switches Home's tiles and the tab bar show, which the tap and the menu flip with no `setting` event, and
                // what the extras' switches move (SettingsMirror.switchKeys).
                "switches": .object(Dictionary(uniqueKeysWithValues: SettingsMirror.switchKeys.compactMap { key in
                    (try? SettingsSchema.live.get(key)).map { (key, $0) }
                })),
                "hiddenExtras": .array(SmallToolSettings.shared.hidden.map(\.id).sorted().map(JSONValue.string)),
                // The optional abilities added, which Launcher › Abilities lists.
                "addedAbilities": .array(AbilitySettings.shared.added.sorted().map(JSONValue.string)),
                "awake": .object(KeepAwake.shared.fields),
            ])
        case .look:
            let look = Look.shared
            return .object(["theme": .string(look.themeID), "pack": look.packID.map(JSONValue.string) ?? .null, "style": .string(look.style.rawValue),
                            "transparency": (try? SettingsSchema.live.get("look.transparency")) ?? .null])
        case .workspace:
            let tiler = engine.observers.tiler
            return .object(["focused": tiler.focused.map(JSONValue.string) ?? .null,
                            "occupied": .array(tiler.occupied.map { .string($0.name) })])
        default:
            return .null
        }
    }

    /// The wallpapers as the theme system reads them (a fixture host's from its file): the shared folders and each screen's
    /// image, so the settings process's Look reads its preview and Wallpaper rows again after an apply, a step or a pick
    /// (look-wallpaper, Sven 2026-12-02: the child heard no wallpaper change, its `changed` notice is the main app's).
    /// Engine-free, so a theme fixture host sends it too.
    private static func wallpaper() -> JSONValue {
        guard let state = try? ThemeCoordinator.wallpaperNow() else { return .null }
        return .object(["sources": .array(state.sources.map(JSONValue.string)),
                        "displays": .object(Dictionary(state.displays.map { ($0.id, $0.image.map(JSONValue.string) ?? .null) }) { a, _ in a })])
    }
    private static var wallpaperChanges: NSObjectProtocol?

    /// The bar's readings for Menu bar's preview: the sampler's last values, or none while it has not read.
    private static func reading() -> [String: JSONValue] {
        guard let v = SystemSampler.shared.latestValues else { return ["sampled": .bool(false)] }
        func n(_ x: Double?) -> JSONValue { x.map(JSONValue.number) ?? .null }
        return ["sampled": .bool(true), "cpu": n(v.cpu), "ram": .number(v.ram), "gpu": n(v.gpu), "down": n(v.down), "up": n(v.up),
                "diskRead": n(v.diskRead), "diskWrite": n(v.diskWrite), "heat": n(v.heat), "fan": n(v.fan)]
    }

    /// What theme `id`'s tile says in the main app, from the last `progress` event the settings process's mirror kept.
    static func progress(_ id: String) -> String? {
        SettingsMirror.shared.latest[ControlWatch.Kind.progress.rawValue]?.fields["themes"]?.fields[id]?.string
    }

    /// Values from a `reading` event, as the settings process's sampler adopts them.
    static func values(_ fields: [String: JSONValue]) -> SystemStats.Values? {
        guard fields["sampled"] == .bool(true), case .number(let ram)? = fields["ram"] else { return nil }
        func n(_ key: String) -> Double? { if case .number(let x)? = fields[key] { x } else { nil } }
        return SystemStats.Values(cpu: n("cpu"), ram: ram, gpu: n("gpu"), down: n("down"), up: n("up"), cores: nil,
                                  diskRead: n("diskRead"), diskWrite: n("diskWrite"), heat: n("heat"), fan: n("fan"))
    }

    /// Every placement's picture, sent once now and again whenever the desk's placements change.
    private static func followPlacements() async {
        while !Task.isCancelled {
            let changed = AsyncStream<Void> { done in
                withObservationTracking { _ = WidgetDesk.shared.placements } onChange: { done.yield(); done.finish() }
            }
            await previews()
            for await _ in changed { break }
        }
    }

    /// One `preview` event a placement, as the Widgets page draws its card: a PNG under the line cap, else a file in
    /// Pilot's caches named in the event, else why there is none.
    private static func previews() async {
        let store = WidgetStore.live
        // A widget placed twice is drawn once a pass.
        var drawn: [String: Data?] = [:]
        for placement in store.placements() where !Task.isCancelled {
            var fields: [String: JSONValue] = ["placement": .string(placement.id), "widget": .string(placement.widget)]
            let widget = store.widget(placement.widget) ?? ReadyWidgets.widget(placement.widget)
            if drawn[placement.widget] == nil {
                var shot: NSImage?
                if let widget { shot = await WidgetPreviews.shot(widget, store: store) }
                drawn[placement.widget] = shot?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                    .flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            }
            if let png = drawn[placement.widget] ?? nil {
                if png.count < 900_000 {
                    fields["png"] = .string(png.base64EncodedString())
                } else {
                    let file = PilotFolder.caches.appending(path: "Previews/\(placement.id).png")
                    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if (try? png.write(to: file, options: .atomic)) != nil { fields["file"] = .string(file.path(percentEncoded: false)) }
                }
                fields["bytes"] = .number(Double(png.count))
            } else {
                fields["none"] = .string(widget == nil ? "no such widget" : "this widget draws no picture of its own")
            }
            ControlWatch.shared.emit(.preview, fields)
        }
    }
}
