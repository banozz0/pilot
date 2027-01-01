import Foundation
import Observation
import PilotCore
import Synchronization

/// The bind store on disk (PilotCore's BindStore): `~/Library/Application Support/Pilot/binds.json`, schema version
/// `BindStore.version`. Read at launch and by pilot://reload-binds; written back whenever it differs from what the
/// store holds, so the first launch seeds it and it always lists every bind for a reader outside Pilot (card agent-bo-95422451).
@Observable @MainActor
final class Binds {
    static let url = PilotFolder.support.appending(path: "binds.json")
    /// Pilot ran on this Mac before: every launch's first load writes binds.json, so before that load only an earlier
    /// launch left it. An existing user keeps what they had (abilities, tiling).
    static var ranBefore: Bool { FileManager.default.fileExists(atPath: url.path) }
    /// The file this store reads and writes: Self.url, and in any test run one of its own in the run's folder
    /// (PilotFolder), so no test's binds reach another's (Binds' editor drew whatever Home settles left, 2026-10-10). A
    /// render run too: its tests run in parallel in one moved home, and one test's preset switch broke another's bind.
    let fileURL = isTestRun ? PilotFolder.support.appending(path: "binds-\(UUID().uuidString).json") : Binds.url

    /// Each base's default keys and every registered action, set by the first load.
    private var presets: [BindStore.Base: [String: Key]] = [:]
    private var actions: [String] = []
    private(set) var store = BindStore(defaults: [:]) { didSet { table.set(store) } }
    /// The store as the keyboard tap reads it, off the main thread: a copy after every change.
    @ObservationIgnored let table = BindTable()
    /// Why the file was not read; nil after a clean load. While set, nothing is written, so a hand edit is never lost.
    private(set) var lastError: String?
    /// After every load and change: Engine arms the mouse taps a mouse bind needs.
    @ObservationIgnored var onChange: () -> Void = {}

    /// After a change, not a load: the actions that hold a key now and held none before. A small tool switched off is on again
    /// once one of its own is among them (SmallToolSettings.keyed).
    @ObservationIgnored var onKeyed: (Set<String>) -> Void = { _ in }
    /// The actions on a key or a mouse button.
    private(set) var keyed: Set<String> = []
    private var actionsWithKeys: Set<String> { Set(store.binds.values).union(store.mouseBinds.map(\.bind.action)) }

    /// Actions that changed id, old to new: a bind on the old one moves at load. The layout toggle took a new id when
    /// the scrolling layout replaced its old layout (spec scrolling-layout, 2026-10-12).
    static let retired = ["windows.toggleAccordion": "windows.toggleScrolling"]

    /// The defaults run until an unreadable file is fixed.
    func load(presets: [BindStore.Base: [String: Key]], actions: [String]) {
        self.presets = presets
        self.actions = actions
        load()
    }

    func load() {
        let file = try? Data(contentsOf: fileURL)
        lastError = nil
        // My binds is Sven's layout (SH8): only a file that already holds it lists it, so a new user never sees it.
        let tables = file.map(BindStore.holdsMyBinds) == true ? presets : presets.filter { $0.key != .myBinds }
        do { store = try file.map { data throws(BindStore.LoadError) in try BindStore(json: data, presets: tables, actions: actions) } ?? BindStore(presets: tables, actions: actions) }
        catch {
            store = BindStore(presets: tables, actions: actions)
            // A file is there, so this install ran before: it keeps Classic's keys, never a new install's Easy (T11).
            store.useClassic()
            lastError = "\(fileURL.path) not read: \(error)"
            return log.error("binds: \(self.lastError ?? "", privacy: .public); the defaults run")
        }
        // A new install starts with no mouse binds (Sven, Q251); a file keeps its own.
        logRefused()
        for row in store.orphaned {
            log.notice("binds: \(LinkToken.redact(row.action ?? "nothing"), privacy: .public) on \(row.trigger.label, privacy: .public) left out, its \(row.app, privacy: .public) is gone")
        }
        log.notice("binds: \(self.store.binds.count) loaded from \(self.fileURL.path, privacy: .public), preset \(self.store.preset.id, privacy: .public)")
        backUp(file)
        for (old, new) in Self.retired where store.rename(old, to: new) {
            log.notice("binds: \(LinkToken.redact(old), privacy: .public) is \(LinkToken.redact(new), privacy: .public) now, on \(self.store.trigger(for: new)?.label ?? "no key", privacy: .public)")
        }
        for id in store.moveDisplayKeys() {
            log.notice("binds: \(LinkToken.redact(id), privacy: .public) moved to \(self.store.trigger(for: id)?.label ?? "no key", privacy: .public) (Q195)")
        }
        if let notice = store.notice {
            log.notice("binds: \(notice, privacy: .public)")
            HUD.tip(notice)
        }
        keyed = actionsWithKeys
        // A load never saves in the settings process, file or no file: the main app's store owns it (settings-process T2).
        if PilotFolder.readOnly { onChange() } else { save(over: file) }
    }

    /// The Binds screen and pilot://bind change binds here: each change is written at once, and a refused one leaves
    /// the store and the file as they were, with a log line. `old` is the bind the editor moved to another action, off its
    /// key `on`. An action that already holds a key moves off it, or off `moving` when it has several (W16), and the log
    /// line names the key it freed.
    func set(_ action: String, to key: Key?, moving: Key? = nil, from old: String? = nil, on oldKey: Key? = nil) throws(BindStore.BindError) {
        let freed = key.flatMap { moving ?? BindsPage.moving(store: store, action: action, to: $0) }
        try change { s throws(BindStore.BindError) in try s.set(action, to: key, moving: moving, from: old, on: oldKey) }
        log.notice("binds: \(BindsPage.bindLog(action, on: key, also: self.others(action, key), from: old, freed: freed), privacy: .public)")
    }

    /// A key beside the ones `action` has (W16); `replacing` takes it from the action on it, which keeps its others.
    func add(_ action: String, _ key: Key, from old: String? = nil, on oldKey: Key? = nil, replacing: Bool = false) throws(BindStore.BindError) {
        var other: String?
        try change { s throws(BindStore.BindError) in
            if replacing { other = s.addReplacing(action, key, from: old, on: oldKey) } else { try s.add(action, key, from: old, on: oldKey) }
        }
        log.notice("binds: \(BindsPage.bindLog(action, on: key, also: self.others(action, key), left: other, still: other.flatMap(self.store.trigger(for:)), from: old), privacy: .public)")
    }

    /// Takes one key off `action`; its others stay.
    func remove(_ key: Key, of action: String) {
        guard store.remove(key, of: action) else { return }
        save()
        log.notice("binds: \(key.label, privacy: .public) freed, \(BindsPage.bindLog(action, on: self.store.trigger(for: action)), privacy: .public)")
    }

    /// The keys `action` has besides `key`.
    private func others(_ action: String, _ key: Key?) -> [Key] { key == nil ? [] : store.triggers(for: action).filter { $0 != key } }

    /// Binds Binds › Mouse's learnt trigger to `action`, from `device` for a media key and on the drawn `button` that sends
    /// it, or frees it with nil.
    func setMouse(_ key: Key, to action: String?, device: MouseKeys.Device? = nil, button: Int? = nil) {
        store.setMouse(key, to: action, device: device, button: button)
        save()
        let on = store.mouseBinds.first { $0.trigger == key }?.bind.button.map { " on Mouse \($0)" } ?? ""
        log.notice("binds: \(key.label, privacy: .public)\(on, privacy: .public) \(action.map { "runs \(LinkToken.redact($0))" } ?? "freed", privacy: .public)")
    }

    /// Mouse 4's hold opens This window (Q194), when BindStore.addRingHold finds it free and its click bound.
    func addRingHold() {
        guard store.addRingHold() else { return log.notice("binds: Mouse 4's hold left as it is (no click bind, or a hold already)") }
        save()
        log.notice("binds: Mouse 4's hold opens This window")
    }

    func replace(_ action: String, with key: Key, moving: Key? = nil, from old: String? = nil, on oldKey: Key? = nil) {
        let freed = moving ?? BindsPage.moving(store: store, action: action, to: key)
        let other = store.replace(action, with: key, moving: moving, from: old, on: oldKey)
        save()
        log.notice("binds: \(BindsPage.bindLog(action, on: key, also: self.others(action, key), left: other, still: other.flatMap(self.store.trigger(for:)), from: old, freed: freed), privacy: .public)")
    }

    func reset(_ action: String) throws(BindStore.BindError) {
        try change { s throws(BindStore.BindError) in try s.reset(action) }
        log.notice("binds: \(LinkToken.redact(action), privacy: .public) reset to \(self.store.trigger(for: action)?.label ?? "no key", privacy: .public)")
    }

    /// Settings › Binds' preset picker and pilot://bind?preset=: every key changes to that preset's, app binds stay.
    func use(_ preset: BindStore.Preset) {
        store.use(preset)
        save()
        log.notice("binds: preset \(preset.id, privacy: .public), \(self.store.binds.count) binds")
        logRefused()
    }

    /// New preset (story 149): from scratch or a copy of the active one, which it then replaces.
    func addPreset(named name: String, copying: Bool) {
        let new = store.addPreset(named: name, copying: copying)
        save()
        log.notice("binds: preset \(new.id, privacy: .public) made \(copying ? "as a copy" : "from scratch", privacy: .public), \(self.store.binds.count) binds")
    }

    /// New preset on one base's default keys alone (Ask Pilot's /preset); false when the store has no such base.
    func addPreset(named name: String, base: BindStore.Base) -> Bool {
        guard let new = store.addPreset(named: name, base: base) else { return false }
        save()
        log.notice("binds: preset \(new.id, privacy: .public) made on \(base.rawValue, privacy: .public), \(self.store.binds.count) binds")
        return true
    }

    func renamePreset(_ preset: BindStore.Preset, to name: String) {
        guard store.renamePreset(preset, to: name) else { return }
        save()
        log.notice("binds: preset \(preset.id, privacy: .public) renamed \(self.store.preset(id: preset.id)?.name ?? name, privacy: .public)")
    }

    func deletePreset(_ preset: BindStore.Preset) {
        guard store.deletePreset(preset) else { return }
        save()
        log.notice("binds: preset \(preset.id, privacy: .public) deleted, \(self.store.preset.id, privacy: .public) active")
        logRefused()
    }

    /// Import's Add as preset: the file's active preset becomes a new one, and the active one.
    func importPreset(_ data: Data, name: String) throws(BindStore.LoadError) {
        let new = try store.importPreset(data, name: name)
        save()
        log.notice("binds: preset \(new.id, privacy: .public) imported, \(self.store.binds.count) binds")
        logRefused()
    }

    private func logRefused() {
        for r in store.refused {
            log.error("binds: \(LinkToken.redact(r.action), privacy: .public) on \(r.trigger.label, privacy: .public) refused, \(LinkToken.redact(r.takenBy), privacy: .public) holds it")
        }
    }

    /// Export and import (stories 41 and 58): an import's plan applied, its shell, URL, Shortcuts and picker binds off.
    func apply(_ plan: BindStore.Import) {
        store.apply(plan)
        save()
        log.notice("binds: imported \(plan.added.count + plan.keys.count) new, \(plan.changed.count) changed, \(plan.clashes.count) clashes; switched off: \(LinkToken.redact(plan.switchedOff.joined(separator: ", ")), privacy: .public)")
        logRefused()
    }

    /// A deleted focus preset's bind goes with it.
    func remove(_ action: String) {
        guard store.remove(action) else { return }
        save()
        log.notice("binds: \(LinkToken.redact(action), privacy: .public) removed")
    }

    func enable(_ action: String) {
        store.enable(action)
        save()
        log.notice("binds: \(LinkToken.redact(action), privacy: .public) turned on")
    }

    func resetAll() {
        store.resetAll()
        save()
        log.notice("binds: all reset")
    }

    private func change(_ edit: (inout BindStore) throws(BindStore.BindError) -> Void) throws(BindStore.BindError) {
        do { try edit(&store) } catch {
            if case .triggerTaken(let key, let other) = error {
                log.error("binds: \(key.label, privacy: .public) refused, \(LinkToken.redact(other), privacy: .public) holds it")
            }
            throw error
        }
        save()
    }

    /// An older file read in is kept beside, once, as binds.v1.json or binds.v2.json, before a version 3 write can
    /// replace it (story 149).
    private func backUp(_ file: Data?) {
        guard let file, store.fileVersion < BindStore.version, !PilotFolder.readOnly else { return }
        let backup = fileURL.deletingLastPathComponent().appending(path: "binds.v\(store.fileVersion).json")
        guard !FileManager.default.fileExists(atPath: backup.path) else { return }
        do {
            try file.write(to: backup)
            log.notice("binds: version \(self.store.fileVersion) file kept as \(backup.path, privacy: .public)")
        } catch {
            log.error("binds: \(backup.path, privacy: .public) not written: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// `old` is the file just read: written back only when it differs, beyond an older file's version (story 143).
    private func save(over old: Data? = nil) {
        // After the file: the settings process's own verb then follows its store-write.
        defer {
            let now = actionsWithKeys, new = now.subtracting(keyed)
            keyed = now
            if !new.isEmpty { onKeyed(new) }
        }
        onChange()
        let data = store.json()
        guard store.fileVersion == BindStore.version ? data != old : store.json(version: store.fileVersion) != old else { return }
        guard lastError == nil else { return log.error("binds: not written, \(self.fileURL.path, privacy: .public) could not be read") }
        // In the settings process the main app writes it, and reloads (settings-process T2).
        do {
            try PilotFolder.write(data, to: fileURL)
        } catch {
            log.error("binds: \(self.fileURL.path, privacy: .public) not written: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// The binds as the keyboard tap asks them inside its callback, on the tap thread (EventTapThread): a copy of the store
/// and Key binds' switch, each set on the main thread as it changes.
final class BindTable: Sendable {
    private struct State: Sendable {
        var store = BindStore(defaults: [:])
        var keyBinds = true
    }
    private let state = Mutex(State())
    /// The launcher's action runs with Key binds off (Open question 4 of spec pilot-ui-redesign).
    private let launcher: String

    init(launcher: String = Dropdown.launcherAction) { self.launcher = launcher }

    func set(_ store: BindStore) { state.withLock { $0.store = store } }
    func set(keyBinds on: Bool) { state.withLock { $0.keyBinds = on } }

    /// Whether `key` runs a bind now: it has an action, and Key binds is on or the action is the launcher.
    func runs(_ key: Key) -> Bool {
        state.withLock { state in state.store.action(for: key).map { state.keyBinds || $0 == launcher } ?? false }
    }
}
