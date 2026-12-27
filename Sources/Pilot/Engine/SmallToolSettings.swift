import Foundation
import Observation
import OSLog
import PilotCore

private let toolsLog = Logger(subsystem: "dev.banozz.pilot", category: "extras")

/// The small tools' switches (spec extras-page; PilotCore's SmallTool): on and off in one place for Tools › Extras,
/// `pilot list|add|remove extras`, an off tool's tip and Launcher › Abilities. A tool that listens is on while its own
/// setting is, so no value is copied; a tool that only opens is on unless `tools.hidden` names it. An absent or unreadable
/// list hides nothing, so a Mac that ran Pilot before keeps every tool it had.
@Observable @MainActor
final class SmallToolSettings {
    static let shared: SmallToolSettings = {
        let tools = SmallToolSettings()
        tools.moved = SmallToolEffects.run
        return tools
    }()
    static let hiddenKey = "tools.hidden", beforeKey = "tools.before"

    /// The tools Pilot does not offer: an id a later build drops is only a stale string.
    private(set) var hidden: Set<SmallTool> {
        didSet {
            defaults.set(hidden.map(\.id).sorted(), forKey: Self.hiddenKey)
            // However it moved: its switch, a key given to it, a tip's Turn on. The settings process holds nothing to stop.
            guard mainApp == nil else { return }
            for tool in hidden.symmetricDifference(oldValue) { moved(tool, !hidden.contains(tool)) }
        }
    }
    /// What a switch with several parts, or a key of its own, had on when it went off, so on brings it back: Dictation's key,
    /// the zoom box's, the cursor's effects.
    @ObservationIgnored private var before: [String: [String]] { didSet { defaults.set(before, forKey: Self.beforeKey) } }

    @ObservationIgnored private let defaults: UserDefaults
    /// The settings process's: a switch goes to the main app as `pilot add|remove extras` (MainApp.route), and what it moved
    /// comes back in the `status` event (SettingsMirror.switchKeys).
    @ObservationIgnored var mainApp = MainApp.route
    /// Stops what a tool left running as it is hidden, and starts it again as it comes back; nothing in a store of a test's own.
    @ObservationIgnored var moved: @MainActor (SmallTool, Bool) -> Void = { _, _ in }
    // The stores the settings kind flips; a test sets its own.
    @ObservationIgnored var look: () -> Look = { .shared }
    @ObservationIgnored var cursor: () -> CursorEffects = { .shared }
    @ObservationIgnored var disk: () -> DMGInstallSwitch = { .shared }
    @ObservationIgnored var pilot: () -> PilotSettings? = { Engine.shared?.settings }
    @ObservationIgnored var abilities: () -> AbilitySettings = { .shared }
    /// Whether an action holds a key or a mouse button.
    @ObservationIgnored var isBound: (String) -> Bool = { id in Engine.shared?.binds.keyed.contains(id) ?? false }

    init(defaults: UserDefaults = .pilot()) {
        self.defaults = defaults
        hidden = Set((defaults.stringArray(forKey: Self.hiddenKey) ?? []).compactMap(SmallTool.init(rawValue:))).filter(\.hides)
        before = defaults.dictionary(forKey: Self.beforeKey) as? [String: [String]] ?? [:]
    }

    func isOn(_ tool: SmallTool) -> Bool {
        switch tool {
        case .shakeToDim: look().defocusShake
        case .cursorEffects: !effects.isEmpty
        case .diskImages: disk().isOn
        case .dictation: !hidden.contains(tool) && ((pilot().map { $0.dictationKey != .off } ?? false) || tool.starters.contains(where: isBound))
        case .zoomBox: pilot().map { $0.zoomModifier != .off } ?? false
        // Nobody who never added lazygit's ability, nor gave it a key, has it: a Mac that did keeps it (AbilitySettings.seed).
        case .rings, .readAloud, .canvas, .terminalDrop, .desktopWidgets, .webApps, .lazygit:
            !hidden.contains(tool) && (!tool.needsAdding || isAdded(tool))
        }
    }

    private func isAdded(_ tool: SmallTool) -> Bool { tool.actions.contains { abilities().added.contains($0) || isBound($0) } }

    /// The hidden tool that owns `action`: Pilot shows that it is off rather than run it.
    func hiding(_ action: String) -> SmallTool? { hidden.isEmpty ? nil : SmallTool.hiding(action, hidden: hidden) }

    func set(_ tool: SmallTool, on: Bool) {
        if let mainApp {
            mainApp(on ? "add" : "remove", on ? ["extras", "--id", tool.id] : ["extras", tool.id])
            // Its settings come back from the main app; the list is kept here at once.
            if tool.hides { if on { hidden.remove(tool) } else { hidden.insert(tool) } }
            return
        }
        guard on != isOn(tool) || (tool.hides && on == hidden.contains(tool)) else { return }
        switch tool {
        case .shakeToDim: look().defocusShake = on
        case .diskImages: disk().isOn = on
        case .cursorEffects: setEffects(on)
        case .dictation: setDictation(on)
        case .zoomBox: setZoomBox(on)
        case .rings, .readAloud, .canvas, .terminalDrop, .desktopWidgets, .webApps, .lazygit:
            if on { hidden.remove(tool) } else { hidden.insert(tool) }
            // Off keeps what was added, so on brings the same ones back; the first time on adds them all.
            if on, tool.needsAdding, !isAdded(tool) { tool.actions.forEach { abilities().add($0) } }
        }
        toolsLog.notice("extras: \(tool.id, privacy: .public) \(on ? "on" : "off", privacy: .public)")
    }

    /// Actions that just got a key, or Dictation its own: a hidden tool one of them starts is offered again, as nobody sets a key
    /// for a tool they want off.
    func keyed(_ actions: some Sequence<String>) {
        for tool in Set(actions.compactMap { id in hiding(id).flatMap { $0.starts(with: id) ? $0 : nil } }) { offer(tool) }
    }

    /// Add on Launcher › Abilities, and `pilot add abilities`: the one ability asked for, its tool on with it.
    func add(ability id: String) {
        // Listed first: a tool turned on with nothing added takes all of its abilities.
        if Abilities.optional[id] != nil { abilities().add(id) }
        if let tool = hiding(id) { set(tool, on: true) }
    }

    /// Takes a tool off the hidden list and leaves its other settings as they are.
    func offer(_ tool: SmallTool) {
        guard hidden.remove(tool) != nil else { return }
        mainApp?("add", ["extras", "--id", tool.id])
        toolsLog.notice("extras: \(tool.id, privacy: .public) on, as it was asked for")
    }

    /// The settings process's copy, read again as Extras shows: a spare started before the list changed holds the old one.
    func refresh() {
        guard mainApp != nil else { return }
        Task {
            guard let rows = (try? await MainApp.press("list", ["extras"], quiet: true))?.items, !rows.isEmpty else { return }
            // The list is Extras' own ten: a hidden tool whose switch is elsewhere (Dictation, on Voice) stays as this copy has it.
            let elsewhere = hidden.subtracting(SmallTool.extras).map(\.id)
            adopt(hidden: elsewhere + rows.compactMap { $0.fields["hidden"] == .bool(true) ? $0.fields["id"]?.string : nil })
        }
    }

    /// The list as the main app holds it, for the settings process's copy.
    func adopt(hidden ids: some Sequence<String>) {
        let now = Set(ids.compactMap(SmallTool.init(rawValue:))).filter(\.hides)
        if now != hidden { hidden = now }
    }

    // MARK: - The ones with several parts or a key of their own

    private var effects: [String] {
        let cursor = cursor()
        return (cursor.trail == .off ? [] : ["trail:\(cursor.trail.rawValue)"]) + (cursor.ring ? ["ring"] : [])
            + (cursor.ripple ? ["ripple"] : []) + (cursor.spotlight ? ["spotlight"] : [])
    }

    /// The first time on takes the halo alone.
    private func setEffects(_ on: Bool) {
        let cursor = cursor()
        if !on { before[SmallTool.cursorEffects.id] = effects }
        let had = on ? before[SmallTool.cursorEffects.id] ?? [] : []
        let trail = had.lazy.compactMap { $0.hasPrefix("trail:") ? CursorTrail(rawValue: String($0.dropFirst(6))) : nil }.first ?? .off
        cursor.trail = trail
        cursor.ripple = had.contains("ripple")
        cursor.spotlight = had.contains("spotlight")
        cursor.ring = had.contains("ring") || (on && trail == .off && !cursor.ripple && !cursor.spotlight)
    }

    /// Off takes the zoom box's key away and remembers it; on brings it back, or takes the first of Option, Control and Command
    /// that nothing else holds. With none free it stays off and says where to pick one.
    private func setZoomBox(_ on: Bool) {
        guard let settings = pilot() else { return }
        guard on else {
            before[SmallTool.zoomBox.id] = [settings.zoomModifier.rawValue]
            settings.zoomModifier = .off
            return
        }
        let had = before[SmallTool.zoomBox.id]?.first.flatMap(DragModifier.init(rawValue:))
        settings.zoomModifier = ZoomBoxKey.first(had, drag: settings.dragModifier, layerKeys: settings.layerKeys)
        if settings.zoomModifier == .off { HUD.tip("Every key the zoom box could use is taken. Pick one for it in \(ZoomBoxKey.place).", seconds: 6) }
    }

    /// Off takes the key away and remembers it; on brings it back, or takes the first on offer when Hyper has it since. A
    /// Mac that only ever used a bind keeps to the bind.
    private func setDictation(_ on: Bool) {
        let settings = pilot()
        guard on else {
            // Off twice keeps what the first one remembered; with only a bind, an older key is forgotten.
            if let settings, isOn(.dictation) { before[SmallTool.dictation.id] = settings.dictationKey == .off ? [] : [settings.dictationKey.rawValue] }
            hidden.insert(.dictation)
            settings?.dictationKey = .off
            return
        }
        hidden.remove(.dictation)
        guard let settings, settings.dictationKey == .off else { return }
        let had = before[SmallTool.dictation.id]?.first.flatMap(DictationKey.init(rawValue:))
        guard had != nil || !SmallTool.dictation.starters.contains(where: isBound) else { return }
        let offered = DictationKey.offered(layerKeys: settings.layerKeys).filter { $0 != .off }
        settings.dictationKey = had.flatMap { offered.contains($0) ? $0 : nil } ?? offered.first ?? .off
    }
}

extension HUD {
    /// An off tool's action ran: it says so and offers the switch. In a password field it names nothing (ADR 0001).
    static func offTip(_ tool: SmallTool, unseen: Bool = false) {
        tip(unseen ? "This tool is off" : "\(tool.name) \(tool.isPlural ? "are" : "is") off", seconds: 8,
            action: TipAction(title: "Turn on") { SmallToolSettings.shared.set(tool, on: true) })
    }
}
