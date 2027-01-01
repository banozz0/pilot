import AppKit
import Observation
import PilotCore
import Synchronization
import Darwin

/// The only theme mutation route. Commit and recovery run on the MainActor; `busy` keeps a second mutation out across every
/// wait (the Allow, macOS's mode, Ghostex, a commit's file writes off the main thread).
@Observable @MainActor
final class ThemeCoordinator {
    fileprivate static var live: ThemeCoordinator?
    /// The sandbox host takes PILOT_SANDBOX_THEMES=<a throwaway folder with no link in its path> for the theme system, and
    /// as the built-in packs a test bundle lacks its `factory` folder when there is one, else the repo's Packaging/ThemePacks;
    /// that folder is resolved as the app's own bundled packs are (`bundledPacks`).
    nonisolated private static let sandbox: (support: URL, factory: String)? = {
        #if DEBUG
        guard isIsolatedTestRun, let folder = ProcessInfo.processInfo.environment["PILOT_SANDBOX_THEMES"], folder.hasPrefix("/") else { return nil }
        let own = folder + "/factory"
        let factory = FileManager.default.fileExists(atPath: own) ? own
            : URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Packaging/ThemePacks").standardizedFileURL.path
        return (URL(filePath: folder, directoryHint: .isDirectory), bundledPacks(factory))
        #else
        return nil
        #endif
    }()
    /// The app's own ThemePacks folder in the spelling the pack store reads: links resolved, as Foundation spells it, so a
    /// Pilot.app run from /private/tmp, under App Translocation or behind a linked folder lists its packs. Only this
    /// folder, which comes from the bundle's location and not from a person, is resolved; every folder a person
    /// hands the store still has to be link-free as given.
    nonisolated static func bundledPacks(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
    nonisolated private static var support: URL { sandbox?.support ?? PilotFolder.support.appending(path: "ThemeSystem") }

    /// Supported Ghostty destination, locally bound and shown in every plan. Portable data cannot replace it.
    static func production() throws -> ThemeCoordinator {
        if let live { return live }
        try makeFolders()
        let state = support.appending(path: "state")
        let owner = ThemeCoordinator(store: packStore,
            binding: ThemeBinding(root: isTestRun ? support.appending(path: "test-ghostty").path : NSHomeDirectory() + "/.config/ghostty", config: "config", generated: "pilot-theme.conf"),
            stateRoot: state.path, effects: .init(kind: "files and wallpaper", refresh: { "open a new window or reload the app to see it" },
                                                appearance: { Look.shared.packChanged($0) }, ghostty: { isTestRun ? nil : await GhosttyBridge.reloadNow() },
                                                btop: { isTestRun ? 0 : ThemeCoordinator.reloadBtop() },
                                                vesktopOpen: { !isTestRun && !ThemeCoordinator.processes(named: "vesktop").isEmpty }), reload: { intent in
                try await Task.detached {
                    try intent.launch { command in
                        let process = Process(); process.executableURL = URL(fileURLWithPath: command.executable); process.arguments = command.arguments
                        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
                        process.standardInput = FileHandle.nullDevice; process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
                        try process.run(); process.waitUntilExit()
                        guard process.terminationStatus == 0 else { throw ThemeFailure("reload helper exited \(process.terminationStatus)") }
                        return "reloaded"
                    }
                }.value
            },
            native: .init(read: {
                try BarItemsStore.shared.requireWritable()
                var value = Look.shared.nativeAppearance
                value.bar = .init(BarItemsStore.shared.settings.preset)
                value.cursor = CursorSets.shared.colours.rawValue
                value.dark = MacAppearance.isDark(); value.auto = MacAppearance.isAuto() ? true : nil
                return value
            }, write: { value in
                try BarItemsStore.shared.requireWritable()
                Look.shared.applyNative(value)
                if let bar = value.bar, BarItemsStore.shared.settings.preset != bar.configuration {
                    BarItemsStore.shared.settings.preset = bar.configuration
                }
                if let colours = CursorColours.saved(value.cursor), CursorSets.shared.colours != colours { CursorSets.shared.colours = colours }
            }, baseline: { Look.shared.nativeBaseline }, mode: { try await MacAppearance.switchTo(dark: $0) }), gate: AllowPrompt.gate, style: { Look.shared.style.rawValue }, wallpaper: WallpaperSwitch.themeEffects(),
            detect: isTestRun ? nil : { ThemeCoordinator.detectApps(home: NSHomeDirectory()) },  // A test host never reaches real configs.
            cursorIsSystem: { CursorSets.shared.set == .macOS },
            ghostexColours: isTestRun ? nil : GhostexColours.effects(), appsHome: isTestRun ? nil : NSHomeDirectory())
        owner.wallpaperFolders = { WallpaperSettings.shared.themeOverride }
        owner.cycleFolders = { WallpaperSettings.shared.themeSources($0) }
        owner.lastPictures = { WallpaperSettings.shared.lastPictures($0) }
        owner.showPressed = { pack in if let pack { Look.shared.tryOn(id: pack.id, pack: pack) } else { Look.shared.endTrial() } }
        if !isTestRun {
            owner.coverWallpapers = { WallpaperCover.show($0) }
            owner.uncoverWallpapers = { generation, applied in applied ? WallpaperCover.release(generation) : WallpaperCover.end(generation) }
        }
        owner.forgetFavourite = { WallpaperSettings.shared.forgetThemeFavourite($0) }
        owner.shipped = Shipped(wallpapers: ShippedWallpapers(root: support.appending(path: "wallpapers").path, source: CatalogueSource.live), index: {
            let model = ExtensionCatalogueModel.shared
            await model.open()
            if case .failed(let why) = model.load { throw ThemeFailure(why) }
            guard let index = model.index else { throw ThemeFailure("the catalogue did not read") }
            return index
        })
        // A journal recovery refuses (logged) leaves the theme system up: each plan tries it again and says what holds it.
        // Only the main app recovers: the settings process's Ghostex, wallpaper and mode rollbacks would race the main app's.
        if !PilotFolder.readOnly { _ = try? owner.recoverAtLaunch() }
        live = owner
        return owner
    }

    /// The theme system's packs and state folders, made by the main app at launch (and again by `production`): the settings
    /// process makes no folder, and its Themes reads both, so on a fresh install they were missing there and Apply
    /// theme stayed grey (Sven, 2026-12-06). Two folders, no reads: the rest of `production` waits for a theme's first use.
    static func makeFolders() throws { try makeFolders(in: support) }
    static func makeFolders(in support: URL) throws {
        for name in ["packs", "state"] { try PilotFolder.makeFolder(support.appending(path: name)) }
    }

    /// The wallpapers now through the coordinator's own effect (a fixture host's file, nil for a fixture without one), else
    /// the screens' own before production's is made.
    static func wallpaperNow() throws -> ThemeWallpaperState? {
        if let live { return try live.wallpaper?.read() }
        return try WallpaperSwitch.themeEffects().read()
    }

    /// The installed and bundled packs, as production's coordinator reads them.
    private static var packStore: ThemePackStore {
        let packs = support.appending(path: "packs").path
        return ThemePackStore(root: packs, writableRoot: packs, factoryRoot: sandbox?.factory ?? Bundle.main.resourceURL.map { bundledPacks($0.appending(path: "ThemePacks").path) })
    }

    /// A saved palette as Look wears it now: an applied pack of a retired theme that no longer ships or is installed is its
    /// successor's stock palette (ThemePackStore.retiredSuccessor); anything else as it is.
    static func successor(_ palette: ThemeNativePalette) -> ThemeNativePalette {
        guard case .pack(let pack) = palette, let next = packStore.retiredSuccessor(pack.id) else { return palette }
        return .stock(next)
    }

    /// The pack worn, as its record says: read only, so any thread may ask.
    nonisolated static func persistedPack() throws -> ThemePack? {
        let path = support.appending(path: "state/ownership.json")
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        let ledger = try ThemeLedger.decode(Data(contentsOf: path))
        guard ledger.schema == 1, (ledger.claims.isEmpty && (ledger.wallpapers ?? []).isEmpty && ledger.appearance == nil) == (ledger.selected == nil) else { throw ThemeFailure("corrupt ownership ledger") }
        if let selected = ledger.selected { _ = try ThemePack.decode(ThemeDigest.encoded(selected)) }
        return ledger.selected
    }

    /// Whether Ghostty follows themes, as its switch was left: a designed theme's pick colours it outside the ledger.
    static func ghosttyFollows() -> Bool {
        let saved = (try? Data(contentsOf: support.appending(path: "state/bindings.json"))).flatMap { try? JSONDecoder().decode(LocalSelection.self, from: $0) }
        return saved?.ghosttyOff != true && saved?.pilotOnly != true
    }

    static func legacyAllowed() -> Bool {
        if FileManager.default.fileExists(atPath: support.appending(path: "state/pending.json").path) { return false }
        do { return try persistedPack() == nil }
        catch { return false }
    }

    struct Effects {
        let kind: String
        let refresh: () throws -> String
        let appearance: (ThemePack?) -> Void
        /// Ghostty › Reload Configuration once its files changed: true pressed, false no such item, nil not running.
        var ghostty: () async -> Bool? = { nil }
        /// SIGUSR2 to the person's running btop once its files changed: how many took it.
        var btop: () async -> Int = { 0 }
        /// Whether Vesktop is open. It reads its enabled themes only when it starts (Vencord's src/main/settings.ts).
        var vesktopOpen: () async -> Bool = { false }
    }
    /// A real adapter and a recording adapter use this same seam. No singleton/default desktop dependency.
    struct WallpaperEffects {
        let read: () throws -> ThemeWallpaperState
        let write: (ThemeWallpaperMutation) throws -> Void
        /// The screen's own name, for what a person reads. Nil falls back to "Display 1".
        var name: (String) -> String? = { _ in nil }
        /// One target as `read()` gives it, reading that screen alone (none for `.sources`); nil reads them all. Each
        /// desktop read is a main-thread round trip to macOS's wallpaper agent, 4.5 ms (theme-wallpaper-speed, Sven
        /// 2026-12-11: the wallpaper lagged the apps), and a write checked its one target by reading every screen twice.
        var target: ((ThemeWallpaperTarget) throws -> ThemeWallpaperValue)?

        func value(_ target: ThemeWallpaperTarget) throws -> ThemeWallpaperValue {
            try self.target?(target) ?? read().value(target)
        }
    }
    /// Ghostex's interface colours. `read` is nil when it is closed; no test host gets the real one.
    struct GhostexEffects: Sendable {
        let installed: @Sendable () -> Bool
        /// Ghostex's colours, nil while it is closed, and a setting written: each a child process awaited off the main thread,
        /// so Preview, Apply, Restore and recovery never hold the Hyper tap on Ghostex; a switch's run whole off it (writeGhostex, speed spec T7).
        let read: @Sendable () async throws -> [String: String]?
        let write: @Sendable (String, String) async throws -> Void
    }
    struct NativeEffects {
        let read: () throws -> ThemeNativeAppearance
        let write: (ThemeNativeAppearance) throws -> Void
        let baseline: (() throws -> ThemeNativeAppearance)?
        /// macOS's Light or Dark mode, awaited off the main thread; `write` never sets it.
        var mode: ((Bool) async throws -> Void)? = nil
        init(read: @escaping () throws -> ThemeNativeAppearance, write: @escaping (ThemeNativeAppearance) throws -> Void, baseline: (() throws -> ThemeNativeAppearance)? = nil,
             mode: ((Bool) async throws -> Void)? = nil) {
            self.read = read; self.write = write; self.baseline = baseline; self.mode = mode
        }
    }
    /// Production Process and fixture recording vary only here; no portable or recovery executor.
    let reload: (ThemeReloadIntent) async throws -> String
    let native: NativeEffects?
    let wallpaper: WallpaperEffects?
    let store: ThemePackStore
    let binding: ThemeBinding
    let stateRoot: String
    let effects: Effects
    let gate: ControlGate
    let style: () -> String
    let context: () throws -> String
    let fault: (String) throws -> Void
    /// The same faults where a step runs off the main thread (a switch's Ghostex chain, speed spec T7).
    let faultOffMain: @Sendable (String) throws -> Void
    struct LocalSelection: Codable, Equatable {
        var zed: ThemeBinding?
        var zedOptOut = false
        var obsidian: [ThemeBinding]?
        var obsidianOptOut: Bool?
        var custom: [ThemeMappingBinding]?
        /// Detected vaults switched off: roots to skip, never a read or write target.
        var obsidianOff: [String]?
        /// Detected destinations an Apply wrote. Their claims stay authorized if detection stops finding them.
        var adoptedZed: ThemeBinding?
        var adoptedObsidian: [ThemeBinding]?
        /// Folders an Apply created. Removed once empty and nothing Pilot owns is in them.
        var madeFolders: [String]?
        /// Only an earlier build set this, when Ghostex's terminal still followed themes. Kept so Restore can take that out.
        var ghostex: ThemeBinding?
        /// The "Ghostex follows" switch: its window and sidebar colour. Not the old terminal switch.
        var ghostexInterfaceOff: Bool?
        var adoptedApps: [ThemeAppBinding]?
        var appsOff: [ThemeAppKind]?
        /// Ghostty's own switch (Sven 2027-01-01); nil follows, as it always did.
        var ghosttyOff: Bool?
        /// Look's "Themes recolour other apps" off (Sven, 2026-11-17): a theme changes Pilot's own look and no other app's
        /// files. Nil recolours them, so a bindings file from before reads as it did.
        var pilotOnly: Bool?
        /// Worked out per plan, like `ghostex`; never saved on its own.
        var apps: [ThemeAppBinding]?
    }
    private let initialSelection: LocalSelection
    /// Production only, or a fixture's own home. Nil keeps explicit bindings the only destinations.
    private let detect: (() -> DetectedApps)?
    /// True while Desktop › Cursor is macOS's own pointer, which colours cannot change.
    private let cursorIsSystem: () -> Bool
    let ghostexColours: GhostexEffects?
    /// Where apps' own configs may be links; nil in a test host.
    private let appsHome: String?
    private let fixtureRoot: String?
    private var fixtureEditor: ThemeDraftSession?
    /// Where a shipped pack's pictures come from (ShippedWallpapers, Sven Q119): the catalogue's copy, fetched by a plan
    /// of that pack; nil in tests and fixtures, which never reach the network.
    struct Shipped {
        let wallpapers: ShippedWallpapers
        let index: @MainActor () async throws -> ExtensionCatalogue.Index
    }
    var shipped: Shipped?
    /// A press's pack shown in Pilot's own window at once, nil to take it off (perf-round, Sven on combined-5: applying a
    /// theme could be smoother; Pilot recoloured only after every app's config was written, 0.6 s into a debug press).
    /// Look tries it on in the app; nothing in tests and fixtures.
    var showPressed: @MainActor (ThemePack?) -> Void = { _ in }
    /// How long a press waits for its window to draw the theme before the plan's checks and writes: a frame.
    static let pressedFrame = Duration.milliseconds(17)
    /// A switch's new pictures by display UUID, painted by Pilot until macOS shows its own (WallpaperCover): at a press's
    /// pick (speed spec T6), else at the commit's journal. It answers the cover's generation, which `uncoverWallpapers`
    /// releases once the screens are set to those pictures (`applied`, gone once macOS shows them) or takes off at once.
    /// Nothing in tests; a fixture records them where a proof asks (`coverLog`).
    var coverWallpapers: @MainActor ([(display: String, path: String)]) -> Int = { _ in 0 }
    var uncoverWallpapers: @MainActor (_ generation: Int, _ applied: Bool) -> Void = { _, _ in }

    /// One switch's wallpaper cover: the pictures it paints and, while it is up and still the switch's to end, its
    /// generation. A press holds it from its pick to its end; the commit releases it.
    @MainActor final class Cover {
        var pictures: [(display: String, path: String)] = []
        var generation: Int?
    }

    /// The cover painted last: a cover's ask takes the one before it down, so only this one is still up.
    private var paintedLast: Int?

    /// Paints `pictures` as `cover`'s, in place of any cover up now.
    private func paint(_ pictures: [(display: String, path: String)], as cover: Cover) {
        cover.pictures = pictures
        guard !pictures.isEmpty else { return }
        cover.generation = coverWallpapers(pictures)
        paintedLast = cover.generation
    }

    /// A switch's cover off, once: `applied` releases it to go once macOS shows its pictures, else it goes now.
    private func uncover(_ cover: Cover, applied: Bool) {
        guard let generation = cover.generation else { return }
        cover.generation = nil
        uncoverWallpapers(generation, applied)
    }
    /// Wallpapers' My folder: the folders an apply sets in place of the pack's pictures, nil while The theme's is picked
    /// (WallpaperSettings.themeOverride); nil in tests and fixtures.
    var wallpaperFolders: @MainActor () -> [String]? = { nil }
    /// Makes the shared collection those folders while no theme owns it, so Next steps through them; nothing in tests and
    /// fixtures.
    var cycleFolders: @MainActor ([String]) -> Void = { _ in }
    /// The last pictures the screen with a display UUID showed, My folder's and a theme's (WallpaperSettings.lastPictures);
    /// none in fixtures.
    var lastPictures: @MainActor (String) -> [String] = { _ in [] }
    /// A deleted pack's id out of the theme favourites (WallpaperSettings.themeFavourites); none in tests and fixtures
    /// but the Carousel's recording host, which passes its own.
    var forgetFavourite: @MainActor (String) -> Void = { _ in }
    /// What the ledger and recovery may name: stored bindings plus the detected destinations an Apply took on.
    private func selection(_ bindings: LocalSelection? = nil) throws -> LocalSelection {
        var local = try bindings ?? stored()
        if local.zed == nil { local.zed = local.adoptedZed }
        local.apps = local.adoptedApps
        if let adopted = local.adoptedObsidian { local.obsidian = Self.merged(local.obsidian ?? [], adding: adopted) }
        return local
    }
    private static func merged(_ vaults: [ThemeBinding], adding more: [ThemeBinding]) -> [ThemeBinding] {
        vaults + more.filter { vault in !vaults.contains { $0.root == vault.root } }
    }
    private func stored() throws -> LocalSelection {
        let bytes = try state("bindings").bytes
        let local = try bytes.map { try JSONDecoder().decode(LocalSelection.self, from: $0) } ?? initialSelection
        if let bytes { try ThemeLedger.validateFields(bytes, field: "custom", encoded: local.custom.map { try ThemeDigest.encoded($0) }) }
        try validateCustom(local)
        if let zed = local.zed {
            guard zed.config == "settings.json", zed.generated == "themes/pilot-theme.json", zed.root.hasPrefix("/"),
                  URL(fileURLWithPath: zed.root).standardizedFileURL.path == zed.root,
                  fixtureRoot.map({ zed.root.hasPrefix($0 + "/") }) ?? true else { throw ThemeFailure("unsafe local Zed binding") }
        }
        let vaults = local.obsidian ?? []
        guard Set(vaults.map(\.root)).count == vaults.count else { throw ThemeFailure("duplicate Obsidian vault bindings") }
        for vault in vaults {
            let configDir = String(vault.config.dropLast("/appearance.json".count))
            guard try ObsidianThemeAdapter.binding(root: vault.root, configDir: configDir) == vault,
                  fixtureRoot.map({ vault.root.hasPrefix($0 + "/") }) ?? true else { throw ThemeFailure("unsafe local Obsidian binding") }
        }
        return local
    }
    private func validateCustom(_ local: LocalSelection) throws {
        let bindings = local.custom ?? []
        guard Set(bindings.map(\.id)).count == bindings.count else { throw ThemeFailure("duplicate custom local binding identity") }
        let protected = [binding.root, stateRoot, store.root, store.writableRoot] + [store.factoryRoot, local.zed?.root].compactMap { $0 } + (local.obsidian ?? []).map(\.root) + bindings.map(\.app)
        var targets: [ThemeSnapshot] = []
        for item in bindings {
            try item.validate()
            guard fixtureRoot.map({ item.root.hasPrefix($0 + "/") && item.app.hasPrefix($0 + "/") }) ?? true,
                  URL(fileURLWithPath: item.app).resolvingSymlinksInPath().path == item.app else { throw ThemeFailure("unsafe custom app binding") }
            _ = try ThemeFiles.read(root: item.app, path: "Contents/Info.plist")
            let target = try ThemeFiles.read(root: item.root, path: item.path)
            guard try !protected.contains(where: { try Self.pathContains($0, target.resolved, missing: true) }) else { throw ThemeFailure("custom destination aliases protected built-in/store/state/app resource") }
            for other in targets where other.root != target.root || other.path != target.path {
                guard try !Self.pathContains(other.resolved, target.resolved, missing: true),
                      try !Self.pathContains(target.resolved, other.resolved, missing: true) else { throw ThemeFailure("custom destination aliases another binding") }
            }
            targets.append(target)
        }
    }

    /// A bind while a theme is applied (Sven, 2026-11-17: themes follow everything): the new destination takes that theme
    /// at once, through the same plan and apply as any other (its own Allow), so its parts are backed up and owned and
    /// Restore and No theme undo them. A bind that would drop a destination the theme still owns waits for Restore
    /// (keepsOwned), since the ledger may only name bound destinations. A failed or refused apply keeps the binding.
    private func applyingTheme(after bound: JSONValue, peer: ControlPeer?) async -> JSONValue {
        guard case .object(var result) = bound, let id = try? ledger().1.selected?.id else { return bound }
        do {
            let planned = try await plan(id)
            result["applied"] = planned.mutations.isEmpty ? .string("\(id) has nothing for it") : try await apply(planned.id, peer: peer)
        } catch { result["applied"] = .string("bound; theme not applied: \(error)") }
        return .object(result)
    }
    /// The applied theme's claims must all stay bound under `next`, else ledger() would refuse every later verb.
    private func keepsOwned(_ next: LocalSelection) throws {
        let record = try ledger().1
        guard record.selected != nil else { return }
        do { try validate(record, bindings: next) }
        catch { throw ThemeFailure("Restore your look first. The theme you are using has already changed a place that would stop following themes") }
    }

    func bindCustom(_ item: ThemeMappingBinding, peer: ControlPeer?) async throws(ControlError) -> JSONValue {
        await applyingTheme(after: try await chooseCustom(item, peer: peer), peer: peer)
    }
    func bindZed(_ root: String?, optOut: Bool, peer: ControlPeer?) async throws(ControlError) -> JSONValue {
        let bound = try await chooseZed(root, optOut: optOut, peer: peer)
        return optOut ? bound : await applyingTheme(after: bound, peer: peer)
    }
    func bindObsidian(_ root: String?, configDir: String?, optOut: Bool, peer: ControlPeer?) async throws(ControlError) -> JSONValue {
        let bound = try await chooseObsidian(root, configDir: configDir, optOut: optOut, peer: peer)
        return optOut ? bound : await applyingTheme(after: bound, peer: peer)
    }

    /// Select local authority separately from editing/importing portable templates. Never executes reload.
    private func chooseCustom(_ item: ThemeMappingBinding, peer: ControlPeer?) async throws(ControlError) -> JSONValue {
        guard !busy else { throw ControlError(.badValue, "theme mutation already waiting/running") }
        busy = true; defer { busy = false }
        do {
            guard try state("pending").bytes == nil else { throw ThemeFailure("Pilot has not finished undoing an earlier theme change. Apply or restore a theme first, then try this again") }
            var next = try stored()
            next.custom = (next.custom ?? []).filter { $0.id != item.id } + [item]
            try validateCustom(next); try keepsOwned(next)
            let before = try state("bindings"), ownership = try state("ownership"), pending = try state("pending")
            let target = try ThemeFiles.read(root: item.root, path: item.path), revision = try context(), chosen = next
            return try await gate.allow(.init("Select custom theme destination", "\(item.id): \(item.root)/\(item.path); app \(item.app). This only saves your choice. No file is changed and nothing is run."), peer: peer) { () throws(ControlError) in
                do {
                    guard try self.state("bindings") == before, try self.state("ownership") == ownership, try self.state("pending") == pending,
                          try self.context() == revision, try ThemeFiles.read(root: item.root, path: item.path) == target else { throw ThemeFailure("stale custom binding after Allow") }
                    try self.validateCustom(chosen)
                    _ = try ThemeFiles.write(ThemeDigest.encoded(chosen), over: before)
                    self.plans.removeAll()
                    return .object(["status": .string("custom destination locally selected; no app files or programs changed")])
                } catch { throw ControlError(.badValue, String(describing: error)) }
            }
        } catch let error as ControlError { throw error }
        catch { throw ControlError(.badValue, String(describing: error)) }
    }

    var zedSelection: LocalSelection { get throws { try selection() } }

    /// The CLI's explicit route, beside what detection finds; packs cannot invoke it.
    private func chooseZed(_ root: String?, optOut: Bool, peer: ControlPeer?) async throws(ControlError) -> JSONValue {
        guard !busy else { throw ControlError(.badValue, "theme mutation already waiting/running") }
        busy = true; defer { busy = false }
        do {
            guard try state("pending").bytes == nil else { throw ThemeFailure("Pilot has not finished undoing an earlier theme change. Apply or restore a theme first, then try this again") }
            if let root {
                guard root.hasPrefix("/"), URL(fileURLWithPath: root).standardizedFileURL.path == root,
                      !root.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                      fixtureRoot.map({ root.hasPrefix($0 + "/") }) ?? true else { throw ThemeFailure("unsafe explicit Zed root") }
                _ = try ThemeFiles.read(root: root, path: "settings.json")
                _ = try ThemeFiles.read(root: root, path: "themes/pilot-theme.json")
            }
            let before = try state("bindings"), ownership = try state("ownership"), pending = try state("pending")
            var next = try stored()
            next.zed = root.map { ThemeBinding(root: $0, config: "settings.json", generated: "themes/pilot-theme.json") }; next.zedOptOut = optOut
            try validateCustom(next); try keepsOwned(next)
            let chosen = next
            return try await gate.allow(.init("Select Zed theme destination", root ?? (optOut ? "Zed opted out" : "Zed not selected")), peer: peer) { () throws(ControlError) in
                do {
                    guard try self.state("bindings") == before, try self.state("ownership") == ownership, try self.state("pending") == pending else { throw ThemeFailure("stale binding selection") }
                    try self.validateCustom(chosen)
                    _ = try ThemeFiles.write(ThemeDigest.encoded(chosen), over: before)
                    self.plans.removeAll()
                    return .object(["status": .string(optOut ? "Zed opted out; no Zed reads/writes" : "Zed locally selected; installation unknown")])
                } catch { throw ControlError(.badValue, String(describing: error)) }
            }
        } catch let error as ControlError { throw error }
        catch { throw ControlError(.badValue, String(describing: error)) }
    }
    /// Explicitly chosen vault + configured folder, with no registry/discovery or portable authority.
    private func chooseObsidian(_ root: String?, configDir: String?, optOut: Bool, peer: ControlPeer?) async throws(ControlError) -> JSONValue {
        guard !busy else { throw ControlError(.badValue, "theme mutation already waiting/running") }
        busy = true; defer { busy = false }
        do {
            guard try state("pending").bytes == nil else { throw ThemeFailure("Pilot has not finished undoing an earlier theme change. Apply or restore a theme first, then try this again") }
            var next = try stored()
            var observed: [ThemeSnapshot] = []
            if optOut {
                // An opted-out root is only an identifier to remove; it is never a filesystem target.
                next.obsidian = root.map { root in (next.obsidian ?? []).filter { $0.root != root } } ?? []
                if let root, detect != nil { next.obsidianOff = ((next.obsidianOff ?? []).filter { $0 != root } + [root]).sorted() }
                else { next.obsidianOptOut = true }
            } else {
                guard let root, let configDir, fixtureRoot.map({ root.hasPrefix($0 + "/") }) ?? true else { throw ThemeFailure("unsafe explicit Obsidian root") }
                let vault = try ObsidianThemeAdapter.binding(root: root, configDir: configDir)
                observed = try [vault.generated, vault.config].map { try ThemeFiles.read(root: root, path: $0) }
                var vaults = next.obsidian ?? []; vaults.removeAll { $0.root == root }; vaults.append(vault)
                next.obsidian = vaults
                next.obsidianOff = next.obsidianOff?.filter { $0 != root }  // Else a detecting plan still skips it.
            }
            let before = try state("bindings"), ownership = try state("ownership"), pending = try state("pending")
            try validateCustom(next); try keepsOwned(next)
            let chosen = next, snapshots = observed, revision = try context()
            return try await gate.allow(.init("Select Obsidian theme vaults", optOut ? "Stop following in \(root ?? "all selected vaults")" : "\(root!) / \(configDir!); pilot-theme.css and individual snippet membership"), peer: peer) { () throws(ControlError) in
                do {
                    guard try self.state("bindings") == before, try self.state("ownership") == ownership, try self.state("pending") == pending else { throw ThemeFailure("stale binding selection") }
                    guard try self.context() == revision else { throw ThemeFailure("stale binding context after Allow") }
                    for target in snapshots {
                        guard try ThemeFiles.read(root: target.root, path: target.path) == target else { throw ThemeFailure("stale binding target after Allow") }
                    }
                    try self.validateCustom(chosen)
                    _ = try ThemeFiles.write(ThemeDigest.encoded(chosen), over: before)
                    self.plans.removeAll()
                    return .object(["status": .string(optOut ? "Obsidian vault opted out; no target reads/writes" : "Obsidian vault locally selected; installation unknown")])
                } catch { throw ControlError(.badValue, String(describing: error)) }
            }
        } catch let error as ControlError { throw error }
        catch { throw ControlError(.badValue, String(describing: error)) }
    }
    /// SIGUSR2 to each process named btop this user owns: btop re-reads btop.conf and its theme on it (its source, v1.4.8;
    /// Omarchy's omarchy-restart-btop does the same), so an open one follows without Ctrl+R. Another user's btop, a root one
    /// included, is never listed. Returns how many took the signal.
    nonisolated static func reloadBtop() -> Int {
        processes(named: "btop").filter { kill($0, SIGUSR2) == 0 }.count
    }
    /// This user's processes by their exact name (an app's main executable, never its helpers).
    nonisolated static func processes(named wanted: String) -> [pid_t] {
        let uid = getuid(), width = MemoryLayout<pid_t>.size
        let size = proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0)
        guard size > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(size) / width + 16)
        let bytes = proc_listpids(UInt32(PROC_UID_ONLY), uid, &pids, Int32(pids.count * width))
        guard bytes > 0 else { return [] }
        return pids.prefix(Int(bytes) / width).filter { pid in
            var name = [CChar](repeating: 0, count: 256)
            return pid > 0 && proc_name(pid, &name, UInt32(name.count)) > 0 && String(cString: name) == wanted
        }
    }
    struct DetectedApps: Equatable {
        var zed: ThemeBinding?
        var vaults: [ThemeBinding] = []
        var apps: [ThemeAppBinding] = []
        var ghostty = false, obsidian = false
    }
    private nonisolated static func folder(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
    }
    /// The apps installed now (ThemeInstalls), with Zed's config folder and Obsidian's listed vaults. The list is data only, never
    /// written; anything unreadable means no vaults. `within` keeps a fixture's detection inside its own folder: its home's
    /// Applications and the bin in `within`, never the Mac's. Pilot's own terminal reads Ghostty's settings, so with its pack
    /// there Ghostty counts without the app.
    nonisolated static func detectApps(home: String, within: String? = nil) -> DetectedApps {
        let installs = within == nil
            ? ThemeInstalls(applications: ["/Applications", home + "/Applications", "/Applications/Setapp"],
                            commands: ThemeInstalls.commandFolders(home: home, path: ProcessInfo.processInfo.environment["PATH"])) { id in
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { !$0.path.contains("/.Trash/") && folder($0.path) } ?? false
            }
            : ThemeInstalls(applications: [home + "/Applications"], commands: [within! + "/bin"])
        let zed = home + "/.config/zed", ghostty = folder(home + "/.config/ghostty")
        let terminal = within == nil ? TerminalPack.folder : URL(filePath: home + "/Library/Application Support/Pilot/Terminal")
        var found = DetectedApps(apps: ThemeApps.detect(home: home, installs: installs),
                                 ghostty: installs.has(ThemeInstalls.ghostty, elsewhere: ghostty) || ghostty && TerminalPack.isInUse(in: terminal),
                                 obsidian: installs.has(ThemeInstalls.obsidian, elsewhere: folder(home + "/Library/Application Support/obsidian")))
        if folder(zed), installs.has(ThemeInstalls.zed, elsewhere: true) { found.zed = ThemeBinding(root: zed, config: "settings.json", generated: "themes/pilot-theme.json") }
        guard found.obsidian, let bytes = (try? ThemeFiles.read(root: home + "/Library/Application Support/obsidian", path: "obsidian.json"))?.bytes, bytes.count < 4_000_000,
              let listed = (try? JSONSerialization.jsonObject(with: bytes) as? [String: Any])?["vaults"] as? [String: Any] else { return found }
        for root in Set(listed.values.compactMap({ ($0 as? [String: Any])?["path"] as? String })).sorted() where within.map({ root.hasPrefix($0 + "/") }) ?? true {
            guard let vault = try? ObsidianThemeAdapter.binding(root: root, configDir: ".obsidian"), folder(root + "/.obsidian") else { continue }
            found.vaults.append(vault)
        }
        return found
    }

    /// A destination's file as planned. A detected app's generated file may wait on a folder Apply will make.
    private func observe(_ root: String, _ path: String) throws -> ThemeSnapshot {
        if detect != nil, path == "themes/pilot-theme.json" || path.hasSuffix("/snippets/pilot-theme.css")
                            || appsHome.map({ ThemeApps.roots(home: $0).contains { $0.caseInsensitiveCompare(root) == .orderedSame } }) == true,
           let absent = ThemeFiles.inMissingFolder(root: root, path: path) { return absent }
        return try destination(root, path)
    }
    /// Ghostty's config alone may be a link out of its folder, as dotfiles users have it: the block goes in the real file and
    /// the link stays. Decided here from the fixed binding, never from a journal, and never for any other destination.
    private func linked(_ root: String, _ path: String) -> Bool {
        root == binding.root && path == binding.config || appsHome.map { ThemeApps.linkable(root: root, path: path, home: $0) } == true
    }
    private func destination(_ root: String, _ path: String) throws -> ThemeSnapshot {
        try ThemeFiles.read(root: root, path: path, linkedLeaf: linked(root, path))
    }
    /// A recorded anchor against what is there now, device numbers aside: a restart renumbers the volume
    /// (ThemeFiles.withoutDevices). Only Ghostty's linked config has an older form to accept.
    private func anchored(_ recorded: String, _ current: ThemeSnapshot) -> Bool {
        let now = ThemeFiles.withoutDevices(current.anchor)
        return ThemeFiles.withoutDevices(recorded) == now
            || linked(current.root, current.path) && current.linkedOut && ThemeFiles.withoutDevices(ThemeFiles.withoutLinkIdentity(recorded)) == now
    }
    private func replace(_ bytes: Data?, over target: ThemeSnapshot) throws -> ThemeSnapshot {
        try ThemeFiles.write(bytes, over: target, linkedLeaf: linked(target.root, target.path))
    }

    /// Throws why a detected Zed that Pilot does not own yet cannot take this pack.
    private func checkDetected(zed: ThemeBinding, _ pack: ThemePack) throws {
        let settings = try ThemeFiles.read(root: zed.root, path: zed.config)
        guard try observe(zed.root, zed.generated).bytes == nil else { throw ThemeFailure("a pilot-theme.json from somewhere else is already there") }
        _ = try ZedThemeAdapter.selectors(pack, settings: settings.bytes, absentFollows: true)
    }
    private func checkDetected(app: ThemeAppBinding, _ pack: ThemePack) throws {
        _ = try ThemeApps.prepare(pack, app: app, snapshots: app.paths.map { try observe(app.root, $0) }, claims: [])
    }
    private func checkDetected(vault: ThemeBinding) throws {
        let asset = try observe(vault.root, vault.generated), settings = try ThemeFiles.read(root: vault.root, path: vault.config)
        try ObsidianThemeAdapter.validateExisting(asset.bytes)
        _ = try ThemeJSONC(settings.bytes ?? Data("{}".utf8)).owned(ObsidianThemeAdapter.membershipPath)
    }

    /// What follows now: stored choices, what Pilot still owns, then each detected app not switched off. An app that is
    /// not there adds nothing; one that cannot take this pack is skipped with a warning and never stops the plan.
    /// Pilot only (`pilotOnly`) reads as no pack here: no app is checked for it, and the caller's plan gives none of them it.
    /// `left`: the folders of apps a theme coloured that are not installed now. A theme leaves them and its claims there as
    /// they are (Sven 2027-01-01); only Restore, with no pack, puts the person's own settings back in them.
    private func effective(for pack: ThemePack?) throws -> (local: LocalSelection, notes: [String], left: Set<String>, ghostty: Bool) {
        let saved = try stored(), applying = pack != nil, pack = saved.pilotOnly == true ? nil : pack
        guard let detect else { return (saved, [], [], true) }
        let claims = try ledger().1.claims, found = detect()
        var owned = Set(claims.map(\.root)).subtracting(goneRoots(saved, claims: claims)), left: Set<String> = []
        var local = saved, notes: [String] = []
        if applying {
            func leave(_ name: String, _ roots: [String]) {
                let here = roots.filter(owned.contains)
                guard !here.isEmpty else { return }
                left.formUnion(here); notes.append("\(name) is not installed now, so Pilot leaves its settings as they are. Restore puts your own back")
            }
            if saved.zed == nil, found.zed == nil { leave("Zed", [saved.adoptedZed?.root].compactMap(\.self)) }
            if !found.obsidian { leave("Obsidian", (saved.adoptedObsidian ?? []).map(\.root).filter { root in !(saved.obsidian ?? []).contains { $0.root == root } }) }
            if !found.ghostty { leave("Ghostty", [binding.root]) }
            for app in saved.adoptedApps ?? [] where !found.apps.contains(where: { $0.kind == app.kind }) { leave(app.kind.name, [app.root]) }
            owned.subtract(left)
        }
        func usable(_ name: String, adapter: String, _ check: () throws -> Void) -> Bool {
            guard pack?.adapters[adapter] != nil else { return true }
            do { try check(); return true } catch { notes.append("\(name) skipped: \(error)"); return false }
        }
        if local.zed == nil {
            if let adopted = saved.adoptedZed, owned.contains(adopted.root) { local.zed = adopted }
            else if !saved.zedOptOut, let zed = found.zed, usable("Zed", adapter: "zed", { try checkDetected(zed: zed, pack!) }) { local.zed = zed }
        }
        local.ghostex = saved.ghostex.flatMap { owned.contains($0.root) ? $0 : nil }
        var vaults = Self.merged(saved.obsidian ?? [], adding: (saved.adoptedObsidian ?? []).filter { owned.contains($0.root) })
        if saved.obsidianOptOut != true {
            for vault in found.vaults where !(saved.obsidianOff ?? []).contains(vault.root) && !vaults.contains(where: { $0.root == vault.root })
                && usable("Obsidian vault \(vault.root)", adapter: "obsidian", { try checkDetected(vault: vault) }) {
                vaults.append(vault)
            }
        }
        local.obsidian = vaults.sorted { $0.root < $1.root }
        var apps = (saved.adoptedApps ?? []).filter { owned.contains($0.root) }
        for app in found.apps where !(saved.appsOff ?? []).contains(app.kind) && !apps.contains(where: { $0.root == app.root }) {
            guard let pack else { apps.append(app); continue }
            do { try checkDetected(app: app, pack); apps.append(app) } catch { notes.append("\(app.kind.name) skipped: \(error)") }
        }
        local.apps = apps
        return (local, notes, left, found.ghostty)
    }

    /// Detected destinations Pilot owns whose folder is gone (deleted, moved, a drive unplugged). There is nothing left to
    /// restore, so their claims drop with a warning and no write. A folder that exists but fails its checks still refuses.
    private func goneRoots(_ saved: LocalSelection, claims: [ThemeClaim]) -> Set<String> {
        guard detect != nil else { return [] }
        let known = [saved.adoptedZed?.root, saved.ghostex?.root, binding.root].compactMap { $0 } + (saved.adoptedObsidian ?? []).map(\.root) + (saved.adoptedApps ?? []).map(\.root)
        return Set(known.filter { root in
            var info = stat()
            return claims.contains { $0.root == root } && lstat(root, &info) != 0 && errno == ENOENT
        })
    }

    /// Inside Apply's Allow, before anything is written: makes the folders the plan waited on, and re-reads those files.
    private func makingFolders(_ plan: ThemePlan) throws -> ThemePlan {
        var made = false
        for change in uniqueResources(plan.mutations) where change.target.anchor == ThemeFiles.folderMissing {
            // Two files may wait on one folder: the first made it already, so none is missing for the second.
            guard let folders = ThemeFiles.missingFolders(change.target.resolved) else { throw ThemeFailure("cannot create the folder for \(change.target.resolved)") }
            for folder in folders {
                guard mkdir(folder, 0o755) == 0 else { throw ThemeFailure("cannot create \(folder)") }
                // One at a time, so a later failure cannot leave a folder nobody remembers making.
                var next = try stored()
                next.madeFolders = Array(Set((next.madeFolders ?? []) + [folder])).sorted()
                _ = try ThemeFiles.write(ThemeDigest.encoded(next), over: state("bindings"))
                made = true
            }
        }
        guard made else { return plan }
        func real(_ target: ThemeSnapshot) throws -> ThemeSnapshot {
            target.anchor == ThemeFiles.folderMissing ? try ThemeFiles.read(root: target.root, path: target.path) : target
        }
        var ready = plan
        ready.observations = try plan.observations.map(real)
        ready.mutations = try plan.mutations.map { change in
            var change = change
            change.target = try real(change.target)
            return change
        }
        return ready
    }

    /// Folders Apply made go once they are empty and nothing Pilot owns is in them. Never one Pilot did not make.
    private func removeMadeFolders() {
        guard let saved = try? stored(), let made = saved.madeFolders, let claims = try? ledger().1.claims, let file = try? state("bindings") else { return }
        // Innermost first, so a folder Apply made inside another it made goes before its parent is tried.
        let kept = made.sorted { $0.count > $1.count }.filter { folder in
            claims.contains { ($0.root + "/" + $0.path).hasPrefix(folder + "/") } || (rmdir(folder) != 0 && errno != ENOENT)
        }
        guard kept.count != made.count else { return }
        var next = saved
        next.madeFolders = kept.isEmpty ? nil : kept
        if let bytes = try? ThemeDigest.encoded(next) { _ = try? ThemeFiles.write(bytes, over: file) }
    }

    /// Inside Apply's Allow, before the journal: the detected destinations this plan writes become bound.
    private func adoptDetected(_ plan: ThemePlan) throws {
        guard detect != nil else { return }
        let file = try state("bindings"), saved = try stored()
        var next = saved
        let written = Set(plan.mutations.map(\.target.root)), explicit = saved.obsidian ?? []
        if saved.zed == nil, let zed = plan.zed, written.contains(zed.root) { next.adoptedZed = zed }
        let adopted = plan.obsidian.filter { vault in written.contains(vault.root) && !explicit.contains { $0.root == vault.root } }
        let vaults = Self.merged(adopted, adding: saved.adoptedObsidian ?? []).sorted { $0.root < $1.root }
        next.adoptedObsidian = vaults.isEmpty ? nil : vaults
        let apps = plan.apps.filter { written.contains($0.root) } + (saved.adoptedApps ?? []).filter { app in !plan.apps.contains { $0.root == app.root && written.contains($0.root) } }
        next.adoptedApps = apps.isEmpty ? nil : apps
        if next != saved { _ = try ThemeFiles.write(ThemeDigest.encoded(next), over: file) }
    }

    struct AppFollowing: Encodable {
        struct Vault: Encodable { let root: String; let on: Bool }
        let zedFound, zedOn, obsidianOn, ghosttyFound, ghosttyOn, ghostexFound, ghostexOn: Bool
        /// Off is Pilot only: the per-app switches below it then change nothing until it is on again.
        let othersOn: Bool
        let vaults: [Vault]
        struct App: Encodable { let kind: String; let name: String; let on: Bool }
        let apps: [App]
    }
    enum AppSwitch { case others, zed, obsidian, ghostty, ghostex, vault(String), app(ThemeAppKind) }
    static let pilotOnly = "Other apps skipped: Pilot only is on, so this theme changes Pilot's own look and no other app's files. To have them follow, turn on “Themes recolour other apps” on the Themes page"

    func appFollowing() throws -> AppFollowing {
        let saved = try stored(), found = detect?() ?? DetectedApps(ghostty: Self.folder(binding.root))
        return AppFollowing(zedFound: found.zed != nil, zedOn: !saved.zedOptOut, obsidianOn: saved.obsidianOptOut != true,
                            ghosttyFound: found.ghostty, ghosttyOn: saved.ghosttyOff != true, ghostexFound: ghostexColours?.installed() ?? false, ghostexOn: saved.ghostexInterfaceOff != true,
                            othersOn: saved.pilotOnly != true, vaults: found.vaults.map { .init(root: $0.root, on: !(saved.obsidianOff ?? []).contains($0.root)) },
                            apps: found.apps.map { .init(kind: $0.kind.rawValue, name: $0.kind.name, on: !(saved.appsOff ?? []).contains($0.kind)) })
    }
    /// A personal switch like Zed follows: it only shapes the next plan, whose Apply asks Allow.
    func stageFollows(_ app: AppSwitch, on: Bool) async throws -> AppFollowing {
        // The settings process's switch: the main app stages it (`theme follow`), and this reads its state back.
        if PilotFolder.readOnly {
            let target: [String] = switch app {
            case .others: ["apps"]
            case .zed: ["zed"]
            case .obsidian: ["obsidian"]
            case .ghostty: ["ghostty"]
            case .ghostex: ["ghostex"]
            case .app(let kind): [kind.rawValue]
            case .vault(let root): ["vault", root]
            }
            try await MainApp.press("theme", ["follow"] + target + [on ? "on" : "off"])
            return try appFollowing()
        }
        guard !busy, try state("pending").bytes == nil else { throw ThemeFailure("theme mutation or recovery in progress") }
        var next = try stored()
        switch app {
        case .others: next.pilotOnly = on ? nil : true
        case .zed: next.zedOptOut = !on
        case .obsidian: next.obsidianOptOut = !on
        case .ghostty: next.ghosttyOff = on ? nil : true
        case .ghostex: next.ghostexInterfaceOff = on ? nil : true
        case .app(let kind):
            let off = (next.appsOff ?? []).filter { $0 != kind } + (on ? [] : [kind])
            next.appsOff = off.isEmpty ? nil : off
        case .vault(let root):
            guard root.hasPrefix("/") else { throw ThemeFailure("absolute vault root required") }
            let off = (next.obsidianOff ?? []).filter { $0 != root } + (on ? [] : [root])
            next.obsidianOff = off.isEmpty ? nil : off.sorted()
        }
        _ = try ThemeFiles.write(ThemeDigest.encoded(next), over: state("bindings"))
        plans.removeAll()
        return try appFollowing()
    }

    private var plans: [String: (ThemePlan, String, ThemeAppearanceOwnership?, ThemeAppearanceMutation?)] = [:]
    private var busy = false
    /// What a recovery pass left for finishDue: macOS's mode to switch back to, and Ghostex settings to put back.
    private var modeDue: Bool?
    private var ghostexDue: [ThemeSettingMutation]?
    /// One switch's turn. A press waits for the one before it instead of being refused, and marks it, so it sends Ghostex
    /// nothing again; the newest press alone goes next.
    private final class Turn: Sendable {
        private let newer = Mutex(false)
        var superseded: Bool { newer.withLock { $0 } }
        func supersede() { newer.withLock { $0 = true } }
    }
    private var turn: Turn?
    private var presses = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// Thrown for a press a newer one passed over; the newer one's own tip says what happened.
    static let passedOver = ControlError(.badValue, "a newer theme was picked")
    private func takeTurn() async throws(ControlError) {
        presses += 1
        let mine = presses
        while mine == presses, let turn {
            turn.supersede()
            await withCheckedContinuation { waiting.append($0) }
        }
        guard mine == presses else { throw Self.passedOver }
        turn = Turn()
    }
    private func endTurn() {
        turn = nil
        let next = waiting; waiting = []
        for press in next { press.resume() }
    }
    static func isPassedOver(_ error: Error) -> Bool { (error as? ControlError)?.message == passedOver.message }

    /// How long Ghostex has to save what it did not confirm before one read settles whose each setting is.
    var ghostexSettles = Duration.seconds(60)
    private(set) var settling: Task<Void, Never>?
    /// After every switch, and at launch: while the ledger holds a value Ghostex never confirmed, one read once its time is
    /// up. A later switch's end starts the time again.
    private func settleLater() {
        settling?.cancel(); settling = nil
        guard !PilotFolder.readOnly, let claims = try? ledger().1.ghostexSettings, claims.contains(where: \.unsettled) else { return }
        settling = Task { [ghostexSettles] in
            guard (try? await Task.sleep(for: ghostexSettles)) != nil else { return }
            await settleGhostex()
        }
    }
    /// A closed or busy Ghostex leaves the ledger as it is, for the next switch or launch; so does a switch that came first.
    private func settleGhostex() async {
        guard let before = try? ledger().0, let read = try? await ghostexColours?.read(), !Task.isCancelled,
              turn == nil, !busy, let (file, record) = try? ledger(), file == before, (try? state("pending"))?.bytes == nil else { return }
        var next = record
        next.ghostexSettings = record.ghostexSettings?.compactMap { claim in read[claim.key].map(claim.settled) ?? claim }
        if next.ghostexSettings?.isEmpty == true { next.ghostexSettings = nil }
        guard next != record, let bytes = try? ThemeDigest.encoded(next) else { return }
        turn = Turn(); busy = true
        defer { busy = false; endTurn() }
        do { _ = try await Self.offMain { try ThemeFiles.write(bytes, over: file) } }
        catch { looklog.notice("theme: Ghostex's late values not settled: \(String(describing: error), privacy: .public)") }
    }

    var message = ""

    func appearanceChange(_ plan: ThemePlan) -> ThemeAppearanceMutation? { plans[plan.id]?.3 }

    init(store: ThemePackStore, binding: ThemeBinding, stateRoot: String, effects: Effects, reload: @escaping (ThemeReloadIntent) async throws -> String = { _ in throw ThemeFailure("reload effect unavailable") }, native: NativeEffects? = nil, gate: ControlGate,
         style: @escaping () -> String, context: @escaping () throws -> String = { "local" },
         fault: @escaping (String) throws -> Void = { _ in }, faultOffMain: @escaping @Sendable (String) throws -> Void = { _ in }, zed: ThemeBinding? = nil, zedOptOut: Bool = false, fixtureRoot: String? = nil, obsidian: [ThemeBinding] = [], obsidianOptOut: Bool = false, custom: [ThemeMappingBinding] = [], wallpaper: WallpaperEffects? = nil, detect: (() -> DetectedApps)? = nil, cursorIsSystem: @escaping () -> Bool = { false }, ghostexColours: GhostexEffects? = nil, appsHome: String? = nil) {
        self.appsHome = appsHome; self.cursorIsSystem = cursorIsSystem; self.detect = detect; self.native = native; self.reload = reload
        // Every Ghostex read counted, each a child process (speed spec T5).
        self.ghostexColours = ghostexColours.map { effects in
            GhostexEffects(installed: effects.installed, read: { SpeedCounts.add("Ghostex reads"); return try await effects.read() }, write: effects.write)
        }
        // Every read of the desktop's pictures counted, whoever reads (speed spec T1's R12): a whole read, and one screen's.
        self.wallpaper = wallpaper.map { effects in
            WallpaperEffects(read: { SpeedCounts.add("wallpaper reads"); return try effects.read() }, write: effects.write, name: effects.name,
                             target: effects.target.map { target in { SpeedCounts.add("wallpaper reads"); return try target($0) } })
        }
        self.store = store; self.binding = binding; self.stateRoot = stateRoot; self.effects = effects
        self.gate = gate; self.style = style; self.context = context; self.fault = fault; self.faultOffMain = faultOffMain
        self.initialSelection = LocalSelection(zed: zed, zedOptOut: zedOptOut, obsidian: obsidian, obsidianOptOut: obsidianOptOut, custom: custom.isEmpty ? nil : custom); self.fixtureRoot = fixtureRoot
    }

    private func state(_ name: String) throws -> ThemeSnapshot { try ThemeFiles.read(root: stateRoot, path: name + ".json") }
    /// The last ledger bytes decoded and what they decoded to (speed spec T2): a press read the same file seven times. The
    /// file is still read fresh at every call and validate() still runs on each; only decoding the same bytes again goes.
    private var decoded: (bytes: Data, record: ThemeLedger)?
    private func ledger() throws -> (ThemeSnapshot, ThemeLedger) {
        let observed = try state("ownership")
        guard let bytes = observed.bytes else { return (observed, ThemeLedger()) }
        let record: ThemeLedger
        if let decoded, decoded.bytes == bytes { record = decoded.record } else {
            SpeedCounts.add("ledger decodes")  // speed spec T1's R12
            record = try ThemeLedger.decode(bytes)
            decoded = (bytes, record)
        }
        try validate(record)
        return (observed, record)
    }

    /// `bindings`: checks against those in place of the stored ones (keepsOwned).
    private func validate(_ record: ThemeLedger, bindings: LocalSelection? = nil) throws {
        let local = try selection(bindings)
        guard record.schema == 1, record.claims.allSatisfy({ $0.codec == 1 && validSelector($0.selector, root: $0.root, path: $0.path, local: local) }),
              Set(record.claims.map(\.identity)).count == record.claims.count,
              (record.claims.isEmpty && (record.wallpapers ?? []).isEmpty && record.appearance == nil) == (record.selected == nil) else { throw ThemeFailure("corrupt ownership ledger") }
        try validateWallpapers(record.wallpapers ?? [])
        guard Set((record.ghostexSettings ?? []).map(\.key)).count == (record.ghostexSettings ?? []).count,
              (record.ghostexSettings ?? []).allSatisfy({ GhostexInterface.valid(key: $0.key, values: [$0.original, $0.last] + ($0.sent ?? [])) }) else { throw ThemeFailure("corrupt Ghostex ownership") }
        if let appearance = record.appearance {
            guard native != nil, record.selected != nil else { throw ThemeFailure("unbound native appearance ownership") }
            try appearance.original.validate(); try appearance.last.validate()
            guard appearance.paletteOwned == appearance.following.palette, appearance.materialOwned == appearance.following.material,
                  (appearance.barOwned == true) == (appearance.following.bar == true),
                  appearance.cursorOwned != true || (appearance.following.cursor != false && appearance.original.cursor != nil && appearance.last.cursor == CursorColours.theme.rawValue),
                  appearance.modeOwned != true || (appearance.following.mode != false && appearance.original.dark != nil && appearance.last.dark == record.selected?.dark),
                  appearance.barOwned != true || (appearance.original.bar != nil && appearance.last.bar?.configuration == record.selected?.barPreset?.configuration && record.selected?.barPreset != nil),
                  !appearance.paletteOwned || appearance.last.palette == .pack(record.selected!),
                  !appearance.materialOwned || appearance.last.material == record.selected?.material else { throw ThemeFailure("inconsistent native component ownership") }
        }
        let ghostty = record.claims.filter { $0.root == binding.root && [binding.config, binding.generated].contains($0.path) }
        // Ownership may be partial: a part the person changed since was let go and the rest stays Pilot's.
        guard Set(ghostty.map(\.path)).count == ghostty.count else { throw ThemeFailure("duplicate Ghostty ownership") }
        var remaining = record.claims.filter { !ghostty.contains($0) }
        for destination in [local.zed, local.ghostex].compactMap({ $0 }) + (local.obsidian ?? []) {
            let claims = remaining.filter { $0.root == destination.root && [destination.config, destination.generated].contains($0.path) }
            guard Set(claims.map(\.identity)).count == claims.count else { throw ThemeFailure("duplicate app ownership") }
            remaining.removeAll { claims.contains($0) }
        }
        for app in local.apps ?? [] {
            let claims = remaining.filter { $0.root == app.root && app.paths.contains($0.path) }
            guard Set(claims.map(\.identity)).count == claims.count else { throw ThemeFailure("duplicate app ownership") }
            remaining.removeAll { claims.contains($0) }
        }
        for item in local.custom ?? [] {
            let claims = remaining.filter { $0.bindingID == item.id && $0.root == item.root && $0.path == item.path }
            guard claims.allSatisfy({ claim in
                guard let mapping = record.selected?.customMappings?.first(where: { $0.id == item.id }) else { return false }
                return customSelector(claim.selector, matches: mapping)
            }) else { throw ThemeFailure("custom ownership selector changed") }
            remaining.removeAll { claims.contains($0) }
        }
        guard remaining.isEmpty else { throw ThemeFailure("unbound ownership") }
        try validateOverlaps(record.claims.map { ($0.root, $0.path, $0.selector) })
        if let selected = record.selected { _ = try ThemePack.decode(ThemeDigest.encoded(selected)) }
    }

    private func validSelector(_ selector: ThemeSelector, root: String, path: String, local: LocalSelection? = nil) -> Bool {
        func ghosttyOwned(_ destination: ThemeBinding) -> Bool {
            switch selector {
            case .file: return path == destination.generated
            case .block(let begin, let end, let prefix):
                return path == destination.config && begin == GhosttyThemeAdapter.begin && end == GhosttyThemeAdapter.end && (0...2).contains(prefix)
            case .jsonValue, .jsonMembership, .blockAfter: return false
            }
        }
        if root == binding.root, ghosttyOwned(binding) { return true }
        guard let local = try? local ?? selection() else { return false }
        if let zed = local.zed, root == zed.root {
            switch selector {
            case .file: if path == zed.generated { return true }
            case .jsonValue(let keys): if path == zed.config && [["theme"], ["theme", "dark"], ["theme", "light"]].contains(keys) { return true }
            default: break
            }
        }
        if let ghostex = local.ghostex, root == ghostex.root, ghosttyOwned(ghostex) { return true }
        for app in local.apps ?? [] where root == app.root && ThemeApps.valid(selector, path: path, app: app) { return true }
        for vault in local.obsidian ?? [] where root == vault.root {
            switch selector {
            case .file: if path == vault.generated { return true }
            case .jsonMembership(let keys, let element, _):
                if path == vault.config && keys == ObsidianThemeAdapter.membershipPath && element == ObsidianThemeAdapter.element { return true }
            default: break
            }
        }
        return (local.custom ?? []).contains { item in
            guard root == item.root, path == item.path else { return false }
            // Exact template selector is additionally checked against selected pack in validate(record).
            switch selector {
            case .file: return true
            case .jsonValue(let keys): return !keys.isEmpty && keys.allSatisfy { !$0.isEmpty && !$0.utf8.contains(0) }
            case .block(let begin, let end, let prefix): return !begin.isEmpty && !end.isEmpty && begin != end && (0...1).contains(prefix)
            default: return false
            }
        }
    }

    private func customSelector(_ selector: ThemeSelector, matches mapping: ThemeMapping) -> Bool {
        if case .block(_, _, let prefix) = selector { return selector == mapping.selector(prefix: prefix) }
        return selector == mapping.selector()
    }

    private func validateOverlaps(_ claims: [(String, String, ThemeSelector)]) throws {
        for (index, claim) in claims.enumerated() {
            for other in claims.dropFirst(index + 1) where claim.0 == other.0 && claim.1 == other.1 {
                guard !claim.2.overlaps(other.2) else { throw ThemeFailure("overlapping ownership selectors") }
            }
        }
    }

    var ownsGhostty: Bool {
        // Corrupt/unreadable/pending state must also block legacy writers, never unlock them.
        do { return try state("pending").bytes != nil || ledger().1.selected != nil }
        catch { return true }
    }

    func selected() throws -> ThemePack? { try ledger().1.selected }
    func wallpaperClaims() throws -> [ThemeWallpaperClaim] { try ledger().1.wallpapers ?? [] }

    /// Every part a theme carries follows it and Restore default undoes it (Sven Q108); macOS's mode is the one choice
    /// left. A staged file from before, with a part kept personal, loads as following.
    func following() throws -> ThemeFollowing {
        var value = ThemeFollowing(); value.material = true; value.bar = true
        value.mode = try staged().mode
        return value
    }
    private func staged() throws -> ThemeFollowing {
        guard let data = try state("components").bytes else { return .init() }
        let value = try JSONDecoder().decode(ThemeFollowing.self, from: data)
        try ThemeLedger.validateFields(data, encoded: ThemeDigest.encoded(value))
        return value
    }

    /// Only stages Look's Follow light and dark; the next immutable plan observes these bytes, no effects occur here.
    func stageMode(follow: Bool) async throws -> ThemeFollowing {
        if PilotFolder.readOnly {
            try await MainApp.press("theme", ["follow", "mode", follow ? "pack" : "personal"])
            return try following()
        }
        guard !busy else { throw ThemeFailure("theme mutation already waiting/running") }
        var value = try staged(); value.mode = follow
        _ = try ThemeFiles.write(ThemeDigest.encoded(value), over: state("components"))
        return try following()
    }

    /// Old schema-1 owns a pack palette already, while Look retained its pre-pack stock ID.
    /// Only local composition supplies that baseline; migration never adopts the applied pack as its original.
    private func appearanceOwnership(_ record: ThemeLedger, current: ThemeNativeAppearance?) throws -> ThemeAppearanceOwnership? {
        if let value = record.appearance { return value }
        guard let pack = record.selected, let current else { return nil }
        guard current.palette == .pack(pack), let baseline = try native?.baseline?() else { throw ThemeFailure("legacy native baseline unavailable or later personal palette; Restore recovery retained") }
        try baseline.validate()
        return .init(original: baseline, last: current, following: .init(), paletteOwned: true, materialOwned: false)
    }

    private func appearancePlan(_ pack: ThemePack?, old owned: ThemeAppearanceOwnership?, following: ThemeFollowing) throws -> (ThemeAppearanceOwnership?, ThemeAppearanceMutation?, [String]) {
        guard let native else { return (nil, nil, []) }  // No Look here: nothing of it to take.
        let current = try native.read(); try current.validate()
        // A part the person changed since is theirs: let go, so Restore leaves it and Apply takes it as the new original.
        let kept = owned?.changed(in: current) ?? []
        let old = owned?.releasing(kept)
        guard pack != nil || old != nil else { return (nil, nil, kept) }
        var original = old?.original ?? current, after = current
        let ownsPalette = pack != nil && following.palette, ownsMaterial = pack?.material != nil && following.material
        if ownsPalette {
            if old?.paletteOwned != true { original.palette = current.palette }
            after.palette = .pack(pack!)
        } else if old?.paletteOwned == true { after.palette = original.palette.current }  // A retired original comes back as its successor.
        if ownsMaterial, let material = pack?.material {
            if old?.materialOwned != true { original.material = current.material }
            after.material = material
        } else if old?.materialOwned == true { after.material = original.material }
        let ownsBar = pack?.barPreset != nil && current.bar != nil && following.bar == true
        if ownsBar, let preset = pack?.barPreset {
            if old?.barOwned != true { original.bar = current.bar }
            after.bar = .init(preset.configuration)
        } else if old?.barOwned == true { after.bar = original.bar }
        // macOS's own pointer takes no colours, so a theme claims nothing there (review blocker 4).
        let ownsCursor = pack != nil && following.cursor != false && current.cursor != nil && !cursorIsSystem()
        if ownsCursor {
            if old?.cursorOwned != true { original.cursor = current.cursor }
            after.cursor = CursorColours.theme.rawValue
        } else if old?.cursorOwned == true { after.cursor = original.cursor }
        let ownsMode = pack != nil && following.mode != false && current.dark != nil && current.auto != true  // Auto stays Auto.
        if ownsMode {
            if old?.modeOwned != true { original.dark = current.dark }
            after.dark = pack!.dark
        } else if old?.modeOwned == true { after.dark = original.dark }
        guard after.palette.compatible(with: style()) else { throw ThemeFailure("original/personal palette incompatible with current style; choose its compatible style before Restore") }
        // What the theme took, so the ledger's following matches what it owns.
        var took = following; took.material = ownsMaterial; took.bar = ownsBar ? true : nil
        let next = pack.map { _ in ThemeAppearanceOwnership(original: original, last: after, following: took, paletteOwned: ownsPalette, materialOwned: ownsMaterial, barOwned: ownsBar ? true : nil, cursorOwned: ownsCursor ? true : nil, modeOwned: ownsMode ? true : nil) }
        return (next, .init(before: current, after: after, palette: ownsPalette || old?.paletteOwned == true, material: ownsMaterial || old?.materialOwned == true, bar: ownsBar || old?.barOwned == true ? true : nil, cursor: ownsCursor || old?.cursorOwned == true ? true : nil, mode: ownsMode || old?.modeOwned == true ? true : nil), kept)
    }

    private func validateAppearanceJournal(_ journal: ThemeJournal) throws {
        let before = try journal.beforeLedger.map(ThemeLedger.decode) ?? ThemeLedger()
        guard let bytes = journal.afterLedger else { throw ThemeFailure("missing recovery ledger") }
        let after = try ThemeLedger.decode(bytes)
        guard let change = journal.appearance else {
            guard before.appearance == after.appearance else { throw ThemeFailure("unjournaled native ownership change") }; return
        }
        guard native != nil else { throw ThemeFailure("unbound native recovery") }
        try change.before.validate(); try change.after.validate()
        // Parts the person changed since were let go by the plan, exactly as appearancePlan masks them.
        let keptLook = journal.keptLook ?? []
        guard keptLook.allSatisfy(ThemeAppearanceOwnership.parts.contains) else { throw ThemeFailure("inconsistent kept native journal") }
        let oldAppearance = try appearanceOwnership(before, current: change.before)?.releasing(keptLook)
        if let old = oldAppearance {
            guard (!old.paletteOwned || old.last.palette == change.before.palette),
                  (!old.materialOwned || old.last.material == change.before.material),
                  (old.barOwned != true || old.last.bar == change.before.bar),
                  (old.cursorOwned != true || old.last.cursor == change.before.cursor),
                  (old.modeOwned != true || old.last.dark == change.before.dark) else { throw ThemeFailure("inconsistent native pre-state") }
        }
        if let old = oldAppearance {
            // Releasing one component has the same original-state invariant as full Restore.
            guard old.barOwned != true || after.appearance?.barOwned == true || change.after.bar == old.original.bar,
                  old.cursorOwned != true || after.appearance?.cursorOwned == true || change.after.cursor == old.original.cursor,
                  old.modeOwned != true || after.appearance?.modeOwned == true || change.after.dark == old.original.dark,
                  !old.paletteOwned || after.appearance?.paletteOwned == true || change.after.palette == old.original.palette.current,
                  !old.materialOwned || after.appearance?.materialOwned == true || change.after.material == old.original.material else { throw ThemeFailure("inconsistent native release") }
        }
        if let next = after.appearance {
            guard next.last == change.after,
                  change.palette == (next.paletteOwned || oldAppearance?.paletteOwned == true),
                  change.material == (next.materialOwned || oldAppearance?.materialOwned == true),
                  (change.bar == true) == (next.barOwned == true || oldAppearance?.barOwned == true),
                  (change.cursor == true) == (next.cursorOwned == true || oldAppearance?.cursorOwned == true),
                  next.cursorOwned != true || next.original.cursor == (oldAppearance?.cursorOwned == true ? oldAppearance!.original.cursor : change.before.cursor),
                  (change.mode == true) == (next.modeOwned == true || oldAppearance?.modeOwned == true),
                  next.modeOwned != true || next.original.dark == (oldAppearance?.modeOwned == true ? oldAppearance!.original.dark : change.before.dark),
                  next.barOwned != true || next.original.bar == (oldAppearance?.barOwned == true ? oldAppearance!.original.bar : change.before.bar),
                  !next.paletteOwned || next.original.palette == (oldAppearance?.paletteOwned == true ? oldAppearance!.original.palette : change.before.palette),
                  !next.materialOwned || next.original.material == (oldAppearance?.materialOwned == true ? oldAppearance!.original.material : change.before.material) else { throw ThemeFailure("inconsistent native original/last") }
        } else {
            guard let old = oldAppearance, change.palette == old.paletteOwned, change.material == old.materialOwned,
                  (change.bar == true) == (old.barOwned == true),
                  (change.cursor == true) == (old.cursorOwned == true),
                  (change.mode == true) == (old.modeOwned == true) else { throw ThemeFailure("inconsistent native release") }
        }
        guard change.palette || change.before.palette == change.after.palette,
              change.material || change.before.material == change.after.material,
              change.bar == true || change.before.bar == change.after.bar,
              change.cursor == true || change.before.cursor == change.after.cursor,
              change.mode == true || change.before.dark == change.after.dark else { throw ThemeFailure("unowned native mutation") }
    }

    /// Local read/write destinations are never taken from portable data, including in the private host.
    func editorPath(_ path: String, output: Bool = false) throws {
        guard path.hasPrefix("/"), !path.utf8.contains(0), URL(fileURLWithPath: path).standardizedFileURL.path == path,
              fixtureRoot.map({ path.hasPrefix($0 + "/") }) ?? true else { throw ThemeFailure("explicit local editor path required") }
        if output {
            let local = try selection()
            let protected = [stateRoot, store.root, store.writableRoot, binding.root] + [store.factoryRoot, local.zed?.root].compactMap { $0 } + (local.obsidian ?? []).map(\.root) + (local.custom ?? []).map(\.root)
            guard try !protected.contains(where: { try Self.pathContains($0, path, missing: true) }) else { throw ThemeFailure("export overlaps protected store/state/app destination") }
        }
    }

    func export(_ id: String, to path: String) throws {
        try editorPath(path, output: true)
        try store.export(id, to: path, fault: { stage in
            try fault(stage)
            try editorPath(path, output: true)
        })
    }

    /// Isolated CLI drives the same native operation state/handler; no view or production discovery.
    func fixtureDraft(_ words: [String]) async throws -> JSONValue {
        guard let fixtureRoot, native != nil, wallpaper != nil else { throw ThemeFailure("explicit recording editor fixture required") }
        if fixtureEditor == nil { fixtureEditor = ThemeDraftSession() }
        let editor = fixtureEditor!
        switch words.first {
        case "open" where words.count == 2: editor.draft = try store.draft(words[1])
        case "title" where words.count == 2: editor.draft?.pack.title = words[1]
        case "identity" where words.count == 2: editor.draft?.pack.id = words[1]
        case "cancel" where words.count == 1: editor.draft = nil
        case "close" where words.count == 1: editor.invalidate()
        case "attach" where words.count == 3:
            try editorPath(words[1])
            guard ThemePack.validID(words[2]) else { throw ThemeFailure("invalid fixture barrier identity") }
            let path = words[1], barrier = fixtureRoot + "/attach-" + words[2]
            await editor.attach([path], ifCurrent: editor.generation, read: { paths, draft in
                try Data().write(to: URL(fileURLWithPath: barrier + "-asked"))
                for _ in 0..<1000 {
                    if FileManager.default.fileExists(atPath: barrier + "-go") {
                        return try await Task.detached { try ThemePackStore.attaching(paths, to: draft) }.value
                    }
                    try await Task.sleep(for: .milliseconds(10))
                }
                throw ThemeFailure("fixture attachment barrier timed out")
            })
        case "status" where words.count == 1: break
        default: throw ThemeFailure("unknown fixture editor operation")
        }
        return .object(["draft": try editor.draft.map { try JSONDecoder().decode(JSONValue.self, from: ThemeDigest.encoded($0)) } ?? .null,
                        "loading": .bool(editor.loading), "error": .string(editor.error)])
    }

    @discardableResult func saveDraft(_ draft: ThemePackStore.Draft, replacing revision: String? = nil) async throws -> ThemePackStore.Loaded {
        // The settings process's Save and Import: the draft goes to the main app as a portable file (`theme import`), whose
        // pictures may be past a request line's size, and the pack is read back from its folder.
        if PilotFolder.readOnly {
            let folder = FileManager.default.temporaryDirectory.appending(path: "pilot-theme-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appending(path: "\(draft.pack.id).json").path(percentEncoded: false)
            try ThemeDigest.encoded(draft).write(to: URL(filePath: file))
            try await MainApp.press("theme", ["import", file] + (revision.map { [$0] } ?? []))
            return try store.load(draft.pack.id)
        }
        guard !busy else { throw ThemeFailure("theme mutation already waiting/running") }
        busy = true; defer { busy = false }
        if revision != nil, try store.draft(draft.pack.id).files.filter({ $0.key != "PROVENANCE.md" }) != draft.files.filter({ $0.key != "PROVENANCE.md" }) {
            if try wallpaperUses(store.load(draft.pack.id).folder) {
                let previous = try store.draft(draft.pack.id)
                guard previous.files.filter({ $0.key != "PROVENANCE.md" }) == draft.files.filter({ $0.key != "PROVENANCE.md" }) else {
                    throw ThemeFailure("These wallpapers are on screen now, or Restore needs them. Duplicate the theme first and change the copy, or Restore and pick another wallpaper. Your changes were not saved, and your look has not changed.")
                }
            }
        }
        // No plan is regenerated here. Existing plans detect changed exact content before/after Allow.
        return try store.save(draft, replacing: revision, fault: fault)
    }

    /// Whether the wallpaper on screen, or one Restore puts back, is in this folder. A missing reference is located by the
    /// nearest folder still there, so one gone from inside this folder counts and one gone from elsewhere (a deleted
    /// wallpaper folder the screens still name) does not; a broken or unreadable one counts as in use, as nothing proves
    /// its bytes are safe to replace.
    private func wallpaperUses(_ folder: String) throws -> Bool {
        var paths: [String] = []
        for claim in try ledger().1.wallpapers ?? [] {
            for value in [claim.original, claim.last] {
                switch value { case .sources(let values): paths += values; case .image(let path): if let path { paths.append(path) } }
            }
        }
        func strings(_ value: JSONValue) -> [String] {
            switch value {
            case .string(let value): [value]
            case .array(let values): values.flatMap(strings)
            case .object(let values): values.values.flatMap(strings)
            default: []
            }
        }
        if let current = try wallpaper?.read() {
            try current.validate()
            paths += current.sources + current.displays.compactMap(\.image) + current.preferences.values.flatMap(strings)
        }
        return paths.filter { $0.hasPrefix("/") }.contains { path in
            (try? Self.pathContains(folder, path, missing: true) || Self.pathContains(path, folder, missing: true)) ?? true
        }
    }

    /// Deletes a pack a person made or imported; one of Pilot's own is hidden instead (`hide`), and true says so. The
    /// applied pack, and one holding a wallpaper on screen or one Restore puts back, stay: Restore needs nothing else from
    /// a pack's folder, as the ledger keeps every colour it sets (ThemeLedger.selected, ThemeNativePalette.pack).
    @discardableResult
    func delete(_ id: String) async throws -> Bool {
        // The settings process's, after the page's own confirm: the main app deletes or hides it (`theme delete`).
        if PilotFolder.readOnly { return try await MainApp.press("theme", ["delete", id]).fields["hidden"] == .bool(true) }
        guard !busy else { throw ThemeFailure("theme mutation already waiting/running") }
        busy = true; defer { busy = false }
        if store.isPilots(id) { try hide(id); return true }
        guard let loaded = try? store.load(id) else { throw ThemeFailure("No theme pack is named \(id); pilot theme list-all shows them.") }
        guard try ledger().1.selected?.id != id else { throw ThemeFailure("\(loaded.pack.title) is the theme you are using now. Apply another theme or Restore default first, then delete it.") }
        guard try !wallpaperUses(loaded.folder) else {
            throw ThemeFailure("\(loaded.pack.title) has a wallpaper that is on screen now, or that Restore needs. Pick another wallpaper or Restore default first, then delete it.")
        }
        try store.delete(id)
        forgetFavourite(id)
        return false
    }

    /// One of Pilot's own themes out of sight (Sven on build 2445): off Look's cards and the lists (Look.hiddenThemes),
    /// its pack left in the app for `restore`. Never the theme in use, worn or applied, nor the last theme shown.
    private func hide(_ id: String) throws {
        let look = Look.shared, name = PilotTheme.named(id)?.name ?? id
        guard !look.hiddenThemes.contains(id) else { throw ThemeFailure("\(name) is removed already; pilot theme get \(id) brings it back.") }
        guard !inUse(id) else { throw ThemeFailure("\(name) is the theme you are using now. Apply another theme or Restore default first, then remove it.") }
        // The packs you made are read only when no other of Pilot's own still shows.
        let others = look.shownThemes().filter { $0.id != id }.count
        guard try others > 0 || store.list().contains(where: { !store.isPilots($0.id) }) else {
            throw ThemeFailure("\(name) is your last theme, and you need at least one.")
        }
        look.hiddenThemes.insert(id)
    }

    /// Brings back one of Pilot's own themes `hide` took out; false when it was not hidden.
    @discardableResult
    func restore(_ id: String) -> Bool { Look.shared.hiddenThemes.remove(id) != nil }

    /// Whether `id` is the theme in use. A ledger that does not read counts as yes.
    private func inUse(_ id: String) -> Bool {
        do { return Self.inUse(id, applied: try appliedTheme().id) } catch { return true }
    }

    /// The one rule for the theme in use, Remove's and Themes › Catalogue's In use: the pack applied, else Pilot's own theme
    /// Look wears. Look's `themeID` stays the pre-pack baseline Restore brings back while a pack is applied, so it is no
    /// theme in use then (Sven, 2026-11-27: Dracula and Isle both read In use after Isle was applied).
    static func inUse(_ id: String, applied: String?) -> Bool { (applied ?? Look.shared.themeID) == id }

    /// Compare filesystem identities along resolved ancestry, including aliases of any ancestor.
    /// Only export may project absent suffixes, using the actual volume's case policy.
    private static func pathContains(_ ancestor: String, _ descendant: String, missing: Bool = false) throws -> Bool {
        func locate(_ path: String) throws -> (String, [String]) {
            guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw ThemeFailure("ambiguous local reference") }
            var current = path, suffix: [String] = []
            while true {
                if let resolved = realpath(current, nil) {
                    defer { free(resolved) }
                    return (String(cString: resolved), suffix)
                }
                let failure = errno
                var info = stat()
                guard missing, failure == ENOENT, lstat(current, &info) != 0, errno == ENOENT, current != "/" else { throw ThemeFailure("broken/unreadable local reference") }
                let url = URL(fileURLWithPath: current)
                suffix.insert(url.lastPathComponent, at: 0); current = url.deletingLastPathComponent().path
            }
        }
        func identity(_ path: String) throws -> String {
            var info = stat()
            guard stat(path, &info) == 0 else { throw ThemeFailure("local reference changed") }
            return "\(info.st_dev):\(info.st_ino)"
        }
        let a = try locate(ancestor), d = try locate(descendant), expected = try identity(a.0)
        if !a.1.isEmpty {
            guard try identity(d.0) == expected, a.1.count <= d.1.count else { return false }
            let sensitive = pathconf(a.0, _PC_CASE_SENSITIVE)
            guard sensitive == 0 || sensitive == 1 else { throw ThemeFailure("unknown filesystem name policy") }
            return zip(a.1, d.1).allSatisfy { pair in sensitive == 1 ? pair.0 == pair.1 : pair.0.compare(pair.1, options: .caseInsensitive) == .orderedSame }
        }
        var current = d.0
        while true {
            if try identity(current) == expected { return true }
            if current == "/" { return false }
            current = URL(fileURLWithPath: current).deletingLastPathComponent().path
        }
    }

    func duplicate(_ source: String, id: String, title: String) async throws -> ThemePackStore.Loaded {
        var draft = try store.draft(source); draft.pack.id = id; draft.pack.title = title
        return try await saveDraft(draft)
    }

    /// Theme from wallpaper (spec launcher-best T15): a draft pack in the colours of the first of `paths`, carrying every
    /// one as its wallpapers, to save through `saveDraft`; nothing is applied. Named after the first picture unless `title`
    /// is given, its id `wallpaper-<title>` unless `id` is, so making one of the same name again replaces it (`revision`,
    /// nil for a new one). Pilot's own themes are never the target. The pictures are read off the main thread.
    func wallpaperDraft(_ paths: [String], id: String? = nil, title: String? = nil) async throws -> (draft: ThemePackStore.Draft, revision: String?) {
        guard let first = paths.first else { throw ThemeFailure("give a picture") }
        for path in paths { try editorPath(path) }
        let title = title ?? URL(fileURLWithPath: first).deletingPathExtension().lastPathComponent, id = id ?? WallpaperPalette.id(for: title)
        guard ThemePack.validID(id), !store.isPilots(id) else { throw ThemeFailure("\(id): give a new id of lower-case letters, digits and dashes, not one of Pilot's own themes") }
        // Every picture is copied into the pack as its wallpapers, the first first, so Apply puts them on screen.
        let draft = try await Task.detached {
            try ThemePackStore.attaching(paths, to: ThemePackStore.Draft(pack: WallpaperPalette.pack(first, id: id, title: title)))
        }.value
        return (draft, try? store.load(id).revision)
    }

    /// Reopen durable ownership before the existing scheduler's first effect after restart.
    static func prepareWallpaperCycle() throws {
        guard live != nil || ["ownership.json", "pending.json"].contains(where: {
            FileManager.default.fileExists(atPath: support.appending(path: "state/" + $0).path)
        }) else { return }
        let owner = try production()
        guard !owner.busy, try owner.state("pending").bytes == nil else { throw ThemeFailure("theme mutation/recovery in progress") }
    }

    /// The existing scheduler supplies the effect; its managed assignments use the same durable recovery journal.
    /// `chosen`: a person's own pick for that screen, from any folder (Browse all, a dropped picture), so it is never refused
    /// as a step is: one outside the theme's collection is what Restore puts back, and Next steps on from it.
    static func cycleWallpaper(display: String?, before: String?, after: String, chosen: Bool = false, show: () throws -> Bool) -> Bool {
        do {
            try prepareWallpaperCycle()
            guard let owner = live, let display else { return try show() }
            return try owner.advanceCycle(display: display, before: before, after: after, chosen: chosen, show: show)
        } catch { looklog.error("wallpaper cycle incomplete: \(String(describing: error), privacy: .public)"); return false }
    }

    func advanceCycle(display: String, before: String?, after: String, chosen: Bool = false, show: () throws -> Bool) throws -> Bool {
        guard !busy, try state("pending").bytes == nil else { throw ThemeFailure("theme mutation/recovery in progress") }
        let (file, old) = try ledger()
        let claims = old.wallpapers ?? []
        guard let index = claims.firstIndex(where: { $0.target == .display(display) }) else { return try show() }
        let observed = try wallpaper?.read()
        let themes = Self.stillTheme(claims[index], now: .image(before), among: claims)
        var listed = false
        if let collection = claims.first(where: { $0.target == .sources }), case .sources(let images) = collection.last {
            listed = try WallpaperCycle.holds(images, after) && observed?.value(.sources) == collection.last
        }
        guard chosen || themes && listed, try observed?.value(.display(display)) == .image(before) else {
            throw ThemeFailure("wallpaper cycle ownership conflict; later choice preserved")
        }
        let original: ThemeWallpaperValue = !listed ? .image(after) : themes || before == nil ? claims[index].original : .image(before)
        var next = old
        next.epoch += 1
        next.wallpapers![index] = .init(target: .display(display), original: original, last: .image(after), identity: claims[index].identity)
        let bytes = try ThemeDigest.encoded(next)
        let change = ThemeWallpaperMutation(target: .display(display), before: .image(before), after: .image(after))
        let journal = ThemeJournal(schema: 1, beforeLedger: file.bytes, afterLedger: bytes, mutations: [], wallpapers: [change])
        try fault("cycle-journal")
        _ = try ThemeFiles.write(ThemeDigest.encoded(journal), over: state("pending"))
        do {
            try fault("cycle-effect")
            guard try wallpaper?.read() == observed else { throw ThemeFailure("stale wallpaper cycle before effect") }
            guard try show(), try wallpaper?.value(.display(display)) == .image(after) else { throw ThemeFailure("cycle assignment not verified") }
            try fault("cycle-after-effect")
            _ = try ThemeFiles.write(bytes, over: file)
            try fault("cycle-after-ledger")
            _ = try ThemeFiles.write(nil, over: state("pending"))
            return true
        } catch {
            _ = try recover()
            if try ledger().0.bytes == bytes, try wallpaper?.value(.display(display)) == .image(after) { return true }
            throw error
        }
    }

    /// My folder without a theme apply (Sven 2026-11-15). While no theme owns the shared collection, the collection is My
    /// folder. While one does and still lists the folders' files one by one (an apply before build 2528 set it so), it
    /// becomes the folders themselves: only a collection wholly inside them, and only while every claimed screen still
    /// shows one of its images, so the theme keeps owning what it owned. `atLaunch` only that: a list no theme owns is as the
    /// person left it, and only their pick replaces it, with no theme in use: a theme's press sets the list itself
    /// and keeps the old one for Restore. The screens stay as they are either way. Journaled as a cycle step is. True when a
    /// theme's collection changed.
    @discardableResult func adoptWallpaperFolders(atLaunch: Bool = false) throws -> Bool {
        guard let folders = wallpaperFolders(), !busy, try state("pending").bytes == nil else { return false }
        let (file, old) = try ledger()
        guard let claims = old.wallpapers, let index = claims.firstIndex(where: { $0.target == .sources }) else {
            if !atLaunch, old.selected == nil { cycleFolders(folders) }
            return false
        }
        guard try following().wallpapers, case .sources(let images) = claims[index].last, !images.isEmpty, images != folders,
              images.allSatisfy({ WallpaperCycle.holds(folders, $0) }) && claims.allSatisfy({ claim in
                  guard case .display = claim.target, case .image(let path?) = claim.last else { return true }
                  return WallpaperCycle.holds(folders, path)
              }),
              let observed = try wallpaper?.read(), try observed.value(.sources) == claims[index].last else { return false }
        return try rewriteSources(.sources(folders), at: index, file: file, old: old)
    }

    /// A theme's collection listing pictures its pack has since renamed lists the pack's pictures now, so a step's pick
    /// is in the collection the ledger owns (wallpaper-paths, build 3402: a press planned Wisteria from the copy fetched
    /// before, the catalogue read after the switch replaced that copy, and Next found none); one listing part of a shipped
    /// pack's copy, its rest landed behind its first pictures since, lists all of it (speed spec T34). Only while the
    /// collection shows as the theme set it; the screens stay as they are. Journaled as a cycle step is. True when it changed.
    @discardableResult func healStalePictures() throws -> Bool {
        guard !busy, try state("pending").bytes == nil else { return false }
        let (file, old) = try ledger()
        guard let claims = old.wallpapers, let index = claims.firstIndex(where: { $0.target == .sources }),
              case .sources(let images) = claims[index].last else { return false }
        let resolved = WallpaperCycle.resolvingStalePictures(images)
        let pictures = shipped?.wallpapers.completing(resolved) ?? resolved
        guard pictures != images, let observed = try wallpaper?.read(), try observed.value(.sources) == claims[index].last else { return false }
        return try rewriteSources(.sources(pictures), at: index, file: file, old: old)
    }

    /// A theme was applied on this Mac once: without a ledger nothing reads one.
    private static var hasLedger: Bool { FileManager.default.fileExists(atPath: support.appending(path: "state/ownership.json").path) }

    /// At launch, before a step and after a shipped pack's pictures are fetched again: `healStalePictures` in Pilot itself.
    static func healOwnedStalePictures() {
        guard !PilotFolder.readOnly, hasLedger,
              // Only a gone picture can heal: a person's gone folder would decode the ledger at every press for nothing.
              WallpaperSettings.shared.sources.contains(where: { WallpaperCycle.isImage(URL(filePath: $0)) && !FileManager.default.fileExists(atPath: $0) }) else { return }
        do { try production().healLogged() } catch { looklog.error("wallpaper pictures not listed again: \(String(describing: error), privacy: .public)") }
    }

    /// A catalogue index the main app read: each shipped theme's copy it has changed since that copy was fetched is fetched
    /// again whole, off the main thread (Sven Q777, 2026-12-21: before, only the theme's Apply did, so the Carousel's Themes
    /// view kept the pictures the catalogue had dropped). Never the applied theme's copy, nor one a screen shows a picture
    /// of: Apply refreshes those, as it did. One refresh at a time.
    static func refreshShippedCopies(_ index: ExtensionCatalogue.Index) {
        guard !PilotFolder.readOnly, !refreshingCopies, let owner = try? production(), let wallpapers = owner.shipped?.wallpapers else { return }
        let base = wallpapers.root + "/"
        var keep = Set(((try? owner.wallpaper?.read())?.displays ?? []).compactMap { display -> String? in
            guard let path = display.image, path.hasPrefix(base) else { return nil }
            return path.dropFirst(base.count).split(separator: "/").first.map(String.init)
        })
        if let applied = try? owner.appliedTheme().id { keep.insert(applied) }
        let store = owner.store
        refreshingCopies = true
        Task.detached(priority: .utility) {
            let done = await wallpapers.refresh(wallpapers.stale(in: index, keep: keep)) { try? store.load($0) }
            await MainActor.run {
                refreshingCopies = false
                if !done.isEmpty { looklog.notice("theme: the catalogue's pictures fetched again for \(done.joined(separator: ", "), privacy: .public)") }
            }
        }
    }
    private static var refreshingCopies = false

    /// After an Apply that listed part of a shipped pack's copy whose rest landed while it ran or since its plan (speed spec
    /// T34): the collection lists all of it once the switch is done, off its path.
    private func listWholeCopies(_ plan: ThemePlan) {
        guard let wallpapers = shipped?.wallpapers,
              let listed = plan.wallpapers.lazy.compactMap({ change -> [String]? in
                  guard change.target == .sources, case .sources(let paths) = change.after else { return nil }
                  return paths
              }).first,
              wallpapers.completing(listed) != listed else { return }
        Task { healLogged() }
    }

    /// `healStalePictures`, logged: after a press's catalogue read on this coordinator (the fixture's too), and in Pilot.
    private func healLogged() {
        do { if try healStalePictures() { looklog.notice("wallpaper: a theme's renamed pictures listed again") } }
        catch { looklog.error("wallpaper pictures not listed again: \(String(describing: error), privacy: .public)") }
    }

    /// The theme's collection claim at `index` becomes `after`, journaled as a cycle step is; the screens stay as they are.
    private func rewriteSources(_ after: ThemeWallpaperValue, at index: Int, file: ThemeSnapshot, old: ThemeLedger) throws -> Bool {
        var claims = old.wallpapers ?? []
        let change = ThemeWallpaperMutation(target: .sources, before: claims[index].last, after: after)
        claims[index] = .init(target: .sources, original: claims[index].original, last: after)
        var next = old
        next.epoch += 1
        next.wallpapers = claims
        let bytes = try ThemeDigest.encoded(next)
        let journal = ThemeJournal(schema: 1, beforeLedger: file.bytes, afterLedger: bytes, mutations: [], wallpapers: [change])
        _ = try ThemeFiles.write(ThemeDigest.encoded(journal), over: state("pending"))
        do {
            try writeWallpaper(change)
            _ = try ThemeFiles.write(bytes, over: file)
            _ = try ThemeFiles.write(nil, over: state("pending"))
            return true
        } catch {
            _ = try recover()
            if try ledger().0.bytes == bytes, try wallpaper?.value(.sources) == change.after { return true }
            throw error
        }
    }

    /// At launch and after a set of My folder or its pick: the collection becomes the folders, a theme's by its ledger. A Mac
    /// no theme was ever applied on has no ledger, so none is read there. At launch nothing a person saved is merged, moved or
    /// removed: folders picked on the old page stay in their lists and keep cycling.
    static func adoptMyFolders(atLaunch: Bool = false) {
        guard !PilotFolder.readOnly, let folders = WallpaperSettings.shared.themeOverride else { return }
        guard hasLedger else {
            if !atLaunch { WallpaperSettings.shared.themeSources(folders) }
            return
        }
        do { try production().adoptWallpaperFolders(atLaunch: atLaunch) }
        catch { looklog.error("wallpaper folders not adopted: \(String(describing: error), privacy: .public)") }
    }

    /// The fixture's pick: `path` as My folder (nil picks The theme's), then what a set of it does.
    func fixtureFolder(_ path: String?) throws -> Bool {
        guard let fixtureRoot else { throw ThemeFailure("fixture host required") }
        guard path.map({ $0.hasPrefix(fixtureRoot + "/") }) ?? true else { throw ThemeFailure("fixture folder outside root") }
        wallpaperFolders = { path.map { [$0] } }
        return try adoptWallpaperFolders()
    }

    /// The main-thread proof (coordinator's brief): "child" waits on a real child process the way production waits on
    /// osascript and Ghostex, "block" holds the main thread the way a synchronous wait would. Nothing else waits.
    nonisolated static func fixtureWait(_ how: String?) async throws {
        if how == "child" { _ = try await ChildProcess.run("/bin/sleep", ["1.5"], timeout: .seconds(5)) }
    }
    nonisolated static func fixtureBlock(_ how: String?) {
        guard how == "block" else { return }
        let child = Process(), done = DispatchSemaphore(value: 0)
        child.executableURL = URL(fileURLWithPath: "/bin/sleep"); child.arguments = ["1.5"]; child.terminationHandler = { _ in done.signal() }
        if (try? child.run()) != nil { done.wait() }
    }

    /// Private-host proof of the scheduler seam; production composition has no fixture root or recording state.
    func fixtureCycle(display: String, selection: String) async throws -> JSONValue {
        guard let fixtureRoot, let wallpaper else { throw ThemeFailure("explicit recording fixture cycle required") }
        let observed = try wallpaper.read()
        guard let target = observed.displays.first(where: { $0.id == display }),
              case .image(let before) = try observed.value(.display(display)) else { throw ThemeFailure("explicit recording fixture display required") }
        let after: String
        let stepping = ["next", "previous"].contains(selection)
        if stepping {
            let urls = observed.sources.map { URL(fileURLWithPath: $0) }
            let order = observed.preferences["order"]?.string.flatMap(WallpaperCycle.Order.init) ?? .name
            let seed = observed.preferences["seed"]?.string.flatMap(UInt64.init) ?? 0
            let fit = observed.preferences["fitShape"] == .bool(true)
            let pick = try await Task.detached {
                guard urls.allSatisfy({ $0.resolvingSymlinksInPath().path.hasPrefix(fixtureRoot + "/") }) else { throw ThemeFailure("fixture cycle source escapes root") }
                let images = WallpaperSettings.imageLists([urls], order: order, seed: seed)[urls] ?? []
                guard images.allSatisfy({ $0.resolvingSymlinksInPath().path.hasPrefix(fixtureRoot + "/") }) else { throw ThemeFailure("fixture cycle image escapes root") }
                return WallpaperCycle.step(images, shape: ImageShapes().shape, screen: target.portrait ? .portrait : .landscape,
                    fit: fit, current: before.map { URL(fileURLWithPath: $0) }, forward: selection == "next")
            }.value
            guard let pick else { throw ThemeFailure("no fixture cycle images") }
            after = pick.url.path
        } else { after = selection } // Retained explicit fault/recovery probes, never used as selection-policy proof.
        guard after.hasPrefix(fixtureRoot + "/"), stepping || observed.sources.contains(after) else { throw ThemeFailure("fixture cycle outside collection") }
        if FileManager.default.fileExists(atPath: fixtureRoot + "/cycle.hold") {
            try Data().write(to: URL(fileURLWithPath: fixtureRoot + "/cycle.ready"))
            for _ in 0..<250 {
                if !FileManager.default.fileExists(atPath: fixtureRoot + "/cycle.hold") { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard !FileManager.default.fileExists(atPath: fixtureRoot + "/cycle.hold") else { throw ThemeFailure("fixture cycle selection timed out") }
        }
        guard try wallpaper.read() == observed else { throw ThemeFailure("stale fixture cycle selection") }
        let applied = try advanceCycle(display: display, before: before, after: after) {
            try self.writeWallpaper(.init(target: .display(display), before: .image(before), after: .image(after)))
            return true
        }
        return .object(["assignment": .string(applied ? "verified" : "unchanged"), "image": .string(after), "effects": .string(effects.kind)])
    }

    /// The Carousel's pick on the private recording host (spec desktop-controls T8): the ledger seam a step and
    /// WallpaperSwitch.pick use, with the recording effect, never NSWorkspace and never an Allow.
    func fixtureCarouselPick(display: String, image: String) throws -> Bool {
        guard fixtureRoot != nil, let wallpaper, case .image(let before) = try wallpaper.value(.display(display)) else {
            throw ThemeFailure("explicit recording fixture display required")
        }
        return try advanceCycle(display: display, before: before, after: image) {
            try self.writeWallpaper(.init(target: .display(display), before: .image(before), after: .image(image)))
            return true
        }
    }

    /// Exercises the native picker's actual resolver and segment selection without constructing a view or live Look.
    func fixtureColour(_ raw: String) throws -> JSONValue {
        guard fixtureRoot != nil, wallpaper != nil, let choice = ColourChoice(rawValue: raw) else { throw ThemeFailure("explicit recording fixture colour required") }
        let resolved: PilotTheme?
        if let native {
            switch try native.read().palette {
            case .pack(let pack): resolved = pack.appearance(keeping: .standard)
            case .stock(let id): resolved = PilotTheme.named(id)
            }
        } else { resolved = try selected()?.appearance(keeping: .standard) }
        let theme = ColourChoicePicker.effectTheme("lagoon", resolved: resolved)
        let custom = ColourChoicePicker.selecting(true, choice: choice, theme: theme)
        let renderer = CursorEffectColours.of("lagoon", colour: choice, resolved: resolved)
        return .object(["custom": custom.map { .string($0.rawValue) } ?? .null,
                        "renderer": .string(ColourAnswer.hex(renderer.effectRGB)), "theme": .string(ColourAnswer.hex(theme))])
    }

    private func protectedLegacy(ghostty: Bool, files: Bool) throws -> ThemeSnapshot? {
        if !ghostty {
            guard files else { return nil }
            // Any file target must still protect an existing legacy include, even when
            // Ghostty is not requested. Only an absent unrelated root is optional.
            var info = stat()
            if lstat(binding.root, &info) != 0 {
                guard errno == ENOENT else { throw ThemeFailure("cannot inspect protected Ghostty root") }
                return nil
            }
        }
        return try ThemeFiles.read(root: binding.root, path: "pilot.conf")
    }

    private func checkDestinations(_ targets: [ThemeSnapshot], legacy: ThemeSnapshot?) throws {
        for target in targets {
            guard !([stateRoot, store.root, store.writableRoot] + [store.factoryRoot].compactMap { $0 }).contains(where: { target.resolved.hasPrefix($0 + "/") }) else { throw ThemeFailure("target overlaps theme state/pack inputs") }
        }
        let resources = targets + (legacy.map { [$0] } ?? [])
        for (i, resource) in resources.enumerated() {
            for other in resources.dropFirst(i + 1) {
                if resource.root == other.root && resource.path == other.path { continue }
                guard resource.resolved != other.resolved,
                      resource.inode == nil || resource.inode != other.inode else { throw ThemeFailure("overlapping bound/protected legacy destinations") }
            }
        }
    }

    private func resource(_ snapshot: ThemeSnapshot) -> String { ThemeResource.identity(snapshot.root, snapshot.path) }
    private func same(_ claim: ThemeClaim, _ target: ThemeSnapshot, _ selector: ThemeSelector) -> Bool {
        claim.root == target.root && claim.path == target.path && claim.selector == selector
    }
    private func restoration(_ claim: ThemeClaim, _ current: ThemeSnapshot) throws -> ThemeMutation {
        var bytes = try ThemeRegions.replacing(claim.selector, in: current.bytes, with: claim.original)
        if claim.originalFileAbsent {
            if case .block = claim.selector, bytes?.isEmpty == true { bytes = nil }
            if case .jsonMembership = claim.selector, bytes == Data("{}".utf8) { bytes = nil }
            if case .jsonValue = claim.selector, ThemeRegions.emptyObject(bytes) { bytes = nil }
        }
        return ThemeMutation(target: current, selector: claim.selector, before: claim.last, after: claim.original, replacement: bytes, release: true, bindingID: claim.bindingID)
    }

    /// An effect's target: its display must be connected now, so this reads the screens. A claim on a screen that's gone
    /// grants nothing and is let go at the next plan, so the ledger and the journal check only the values
    /// (`validWallpaperValues`), reading no screen (speed spec T2: every ledger read read them all once a claim, 32 reads a
    /// press); the plan reads and validates them once for itself.
    /// The desktop as read now, checked, for the caller's own checks of `target` (one read, speed spec T7).
    private func validateWallpaper(_ target: ThemeWallpaperTarget, _ values: [ThemeWallpaperValue]) throws -> ThemeWallpaperState {
        guard let wallpaper else { throw ThemeFailure("wallpaper ownership has no local effect binding") }
        let state = try wallpaper.read(); try state.validate()
        // Only locally observed display IDs grant destinations, including during journal recovery.
        if case .display(let id) = target, !state.displays.contains(where: { $0.id == id }) { throw ThemeFailure("unbound wallpaper display") }
        try validWallpaperValues(target, values)
        return state
    }
    private func validWallpaperValues(_ target: ThemeWallpaperTarget, _ values: [ThemeWallpaperValue]) throws {
        guard wallpaper != nil else { throw ThemeFailure("wallpaper ownership has no local effect binding") }
        for value in values {
            switch (target, value) {
            case (.sources, .sources(let paths)):
                guard paths.allSatisfy({ $0.hasPrefix("/") && !$0.utf8.contains(0) }) else { throw ThemeFailure("corrupt wallpaper sources") }
            case (.display, .image(let path)):
                guard path?.hasPrefix("/") == true, !path!.utf8.contains(0) else { throw ThemeFailure("unsupported/corrupt wallpaper baseline") }
            default: throw ThemeFailure("wallpaper target/value mismatch")
            }
        }
    }

    private func validateWallpapers(_ claims: [ThemeWallpaperClaim]) throws {
        for (index, claim) in claims.enumerated() {
            guard !claims.dropFirst(index + 1).contains(where: { $0.target == claim.target }) else { throw ThemeFailure("duplicate wallpaper ownership") }
            try validWallpaperValues(claim.target, [claim.original, claim.last])
        }
    }

    /// Whether a claimed wallpaper is still the theme's: as Pilot last set it, a screen moved on to another of the
    /// theme's own images (the cycle, a gallery pick or a workspace switch), or a collection of only the theme's images
    /// in another order. The images are the ledger's, not the live collection, which may be the person's own by now.
    /// Wallpaper claims on the screens now (SavedDisplay): a claim follows its display's identity when macOS hands it a
    /// new UUID, as at Sven's restarts of 2026-11-16. One kept before identities whose UUID names no screen now goes to
    /// the main one (the first), as a widget does, unless another claim is there. Each keeps its screen's identity.
    nonisolated static func rekeyed(_ claims: [ThemeWallpaperClaim], on displays: [ThemeWallpaperState.Display]) -> [ThemeWallpaperClaim] {
        let live = displays.map { LiveDisplay(uuid: $0.id, identity: $0.identity) }
        var taken = Set(claims.compactMap { claim -> String? in
            if case .display(let id) = claim.target, live.contains(where: { $0.uuid == id }) { id } else { nil }
        })
        return claims.map { claim in
            guard case .display(let id) = claim.target else { return claim }
            var index = LiveDisplay.index(uuid: id, identity: claim.identity, in: live)
            if index == nil, claim.identity == nil, let main = live.first?.uuid, !taken.contains(main) { index = 0 }
            guard let index, let uuid = live[index].uuid else { return claim }
            if uuid != id { guard !taken.contains(uuid) else { return claim }; taken.insert(uuid) }
            return .init(target: .display(uuid), original: claim.original, last: claim.last, identity: live[index].identity ?? claim.identity)
        }
    }

    private static func stillTheme(_ claim: ThemeWallpaperClaim, now: ThemeWallpaperValue, among claims: [ThemeWallpaperClaim]) -> Bool {
        if now == claim.last { return true }
        guard case .sources(let images)? = claims.first(where: { $0.target == .sources })?.last else { return false }
        switch (claim.target, now) {
        case (.display, .image(let path?)): return WallpaperCycle.holds(images, path)
        case (.sources, .sources(let paths)): return !paths.isEmpty && paths.allSatisfy { WallpaperCycle.holds(images, $0) }
        default: return false
        }
    }

    /// `keep`: a shipped pack whose pictures are not here (ShippedWallpapers) leaves every screen as it is: the claims
    /// still the theme's are held as the ledger has them, with no mutation, so Restore still puts each original back.
    private func wallpaperPlan(_ loaded: ThemePackStore.Loaded?, record: ThemeLedger, state: ThemeWallpaperState?, keep: Bool = false, collection: [String]? = nil) throws -> (changes: [ThemeWallpaperMutation], kept: [ThemeWallpaperTarget], held: [ThemeWallpaperClaim]) {
        let claims = record.wallpapers ?? []
        guard let state else {
            guard claims.isEmpty else { throw ThemeFailure("missing wallpaper state/effect binding") }; return ([], [], [])
        }
        // What the person changed since (another image, their own collection, a pin) lets its claim go, so one changed
        // screen never stops the rest. An Apply still sets the theme there, all but a pinned screen (Sven, 2026-11-17:
        // a theme applies to everything), with the person's choice as what Restore puts back; a Restore leaves it.
        var owned: [ThemeWallpaperClaim] = [], kept: [ThemeWallpaperTarget] = []
        for claim in claims {
            // A pinned screen is the person's; one no longer connected can't be set or put back, so its claim goes too.
            if case .display(let id) = claim.target, state.displays.first(where: { $0.id == id })?.pinned != false { kept.append(claim.target); continue }
            let now = try state.value(claim.target)
            if Self.stillTheme(claim, now: now, among: claims) { owned.append(.init(target: claim.target, original: claim.original, last: now)) }
            else { kept.append(claim.target) }
        }
        var changes: [ThemeWallpaperMutation] = []
        if let loaded, !loaded.images.isEmpty {
            changes.append(.init(target: .sources, before: .sources(state.sources), after: .sources(collection ?? loaded.images)))
            for pick in picks(loaded.images, loaded.portraits, on: state) {
                changes.append(.init(target: .display(pick.display), before: .image(pick.before), after: .image(pick.path)))
            }
        }
        // Zero images releases previous wallpaper ownership, or leaves an unmanaged wallpaper unchanged.
        if keep { return (changes, kept, claims.filter { claim in owned.contains { $0.target == claim.target } }) }
        for claim in owned where !changes.contains(where: { $0.target == claim.target }) {
            // A screen whose picture to put back is gone keeps what it shows, and its claim goes with the rest.
            if case .image(let path?) = claim.original, !FileManager.default.fileExists(atPath: path) { kept.append(claim.target); continue }
            changes.append(.init(target: claim.target, before: claim.last, after: claim.original, release: true))
        }
        return (changes, kept, [])
    }

    /// Each unpinned screen showing a picture, with the one `loaded` gives it: one pick for the plan's wallpaper changes and
    /// a press's cover (speed spec T6). The picture it shows stays while it is one of them, else the last it had of them comes
    /// back, so The theme's and back to My folder lands on the same one, and a theme change on My folder moves nothing.
    private func picks(_ pictures: [String], _ portraits: Set<String>, on state: ThemeWallpaperState) -> [(display: String, before: String?, path: String)] {
        let (order, seed, fit) = Self.ordering(state)
        let images = WallpaperCycle.ordered(pictures.map { URL(fileURLWithPath: $0) }, order: order, seed: seed)
        return state.displays.compactMap { display in
            guard !display.pinned, display.image != nil else { return nil }
            let shape: WallpaperCycle.Shape = display.portrait ? .portrait : .landscape
            let kept = ([display.image].compactMap(\.self) + lastPictures(display.id)).map { URL(fileURLWithPath: $0) }
            let pick = WallpaperCycle.settle(images, shape: { portraits.contains($0.path) ? .portrait : .landscape }, screen: shape, fit: fit, kept: kept)
            return pick.map { (display.id, display.image, $0.path) }
        }
    }

    /// How `picks` orders a pack's pictures, and whether it fits each screen's shape, from the desktop's preferences.
    private static func ordering(_ state: ThemeWallpaperState) -> (order: WallpaperCycle.Order, seed: UInt64, fit: Bool) {
        (state.preferences["order"]?.string.flatMap(WallpaperCycle.Order.init) ?? .name, state.preferences["seed"]?.string.flatMap(UInt64.init) ?? 0,
         state.preferences["fitShape"] == .bool(true))
    }

    /// The pictures `picks` will take from `theme`'s copy landing in `folder`, fetched before its rest (speed spec T34):
    /// one per screen shape it sets when shapes are fitted, else the first, in its order.
    private static func firstPictures(_ theme: ExtensionCatalogue.Theme, on state: ThemeWallpaperState?, in folder: URL) -> Set<String> {
        guard let state else { return theme.firstPictures(for: [], in: folder) }
        let (order, seed, fit) = ordering(state)
        let shapes = fit ? Set(state.displays.filter { !$0.pinned && $0.image != nil }.map { $0.portrait ? WallpaperCycle.Shape.portrait : .landscape }) : []
        return theme.firstPictures(for: shapes, order: order, seed: seed, in: folder)
    }

    /// Only the pictures on disk now: a shipped pack's copy is replaced by a newer catalogue copy after a switch, so a path
    /// read earlier may be gone (Sven's 3370: "The file doesn't exist").
    private static func onDisk(_ images: [String]) -> [String] { images.filter { FileManager.default.fileExists(atPath: $0) } }

    private func writeWallpaper(_ change: ThemeWallpaperMutation) throws {
        let state = try validateWallpaper(change.target, [change.before, change.after])
        guard let wallpaper, try state.value(change.target) == change.before else { throw ThemeFailure("stale wallpaper before effect") }
        try wallpaper.write(change)
        guard try wallpaper.value(change.target) == change.after else { throw ThemeFailure("wallpaper effect not verified") }
    }

    private func recoverWallpapers(_ mutations: [ThemeWallpaperMutation], committed: Bool) -> [JSONValue] {
        var rows: [JSONValue] = []
        for (index, change) in mutations.enumerated().reversed() {
            do {
                guard !mutations.dropFirst(index + 1).contains(where: { $0.target == change.target }) else { throw ThemeFailure("duplicate wallpaper recovery target") }
                let current = try validateWallpaper(change.target, [change.before, change.after]).value(change.target)
                // A picture set since that is neither is the person's: kept, and it never holds the journal (Sven, build 3362).
                let outcome: String
                if current != change.after && (committed || current != change.before) { outcome = Self.laterEditKept }
                else if committed { outcome = "not attempted; it stays as applied" }
                else if current == change.before { outcome = "not needed; it is as it was" }
                else {
                    try fault("wallpaper-rollback:\(index)")
                    try writeWallpaper(.init(target: change.target, before: change.after, after: change.before))
                    outcome = "attempted; verified"
                }
                rows.append(.object(["wallpaper": .string(String(describing: change.target)), "rollback": .string(outcome)]))
            } catch { rows.append(Self.left("wallpaper", String(describing: change.target), error)) }
        }
        return rows
    }

    /// What a person reads about a plan: every file and setting by name, every skipped app with why, and nothing internal.
    struct ThemeReview {
        let entries: [ThemeAllowText.Entry]
        let skipped, details, short, next, kept: [String]
        var changes: [String] { entries.map(\.line) }
    }
    /// Shown in Preview, not asked in Allow: nothing about the cursor changes.
    static let modeSkipped = "macOS mode skipped: Appearance is set to Auto, so it stays as it is. To have it follow, pick Light or Dark in System Settings › Appearance"
    static let cursorSkipped = "Cursor skipped: macOS's own pointer stays, so it takes no theme colours. To have it follow, pick a design in Desktop › Cursor"
    /// What a plan leaves as the person changed it, in Preview's words or, `done`, the result's.
    func keptWords(_ plan: ThemePlan, done: Bool, appearance: ThemeAppearanceMutation? = nil) -> [String] {
        var lines: [String] = []
        let names = ["palette": "Pilot colours", "material": "glass", "bar": "top bar layout", "cursor": "cursor colours", "mode": "Light or Dark mode"]
        for part in plan.keptLook {
            let name = names[part] ?? part
            let retaken = plan.packID != nil && [appearance?.palette, appearance?.material, appearance?.bar, appearance?.cursor, appearance?.mode][ThemeAppearanceOwnership.parts.firstIndex(of: part)!] == true
            if retaken { lines.append(done ? "The \(name) you chose after the theme took this theme. Restore puts yours back." : "The \(name) you chose after the theme take this theme. Restore puts yours back.") }
            else { lines.append(done ? "Kept the \(name) you chose after the theme." : "The \(name) you chose after the theme stay as they are.") }
        }
        let connected = Set(plan.wallpaperState?.displays.map(\.id) ?? [])
        let gone = plan.keptWallpapers.filter { if case .display(let id) = $0 { !connected.contains(id) } else { false } }
        if !gone.isEmpty {
            let place = gone.count == 1 ? "a screen that's" : "\(gone.count) screens that are"
            lines.append(done ? "Let go of the wallpaper on \(place) no longer connected." : "Pilot lets go of the wallpaper on \(place) no longer connected, because it can't set it or put it back there.")
        }
        let kept = plan.keptWallpapers.filter { !gone.contains($0) }
        let again = kept.filter { target in plan.wallpapers.contains { $0.target == target && !$0.release } }
        if again.contains(.sources) { lines.append(done ? "Your own wallpaper collection took this theme. Restore puts yours back." : "You changed your own wallpaper collection after the theme, and it takes this theme now. Restore puts yours back.") }
        else if kept.contains(.sources) { lines.append(done ? "Kept your own wallpaper collection." : "Your own wallpaper collection stays, because you changed it after the theme.") }
        let retaken = again.filter { $0 != .sources }.count, screens = kept.filter { $0 != .sources }.count - retaken
        if retaken > 0 {
            let place = retaken == 1 ? "one screen" : "\(retaken) screens"
            lines.append(done ? "Your wallpaper on \(place) took this theme. Restore puts yours back." : "You changed your wallpaper on \(place) after the theme, and it takes this theme now. Restore puts yours back.")
        }
        if screens > 0 {
            let place = screens == 1 ? "one screen" : "\(screens) screens"
            lines.append(done ? "Kept your wallpaper on \(place)." : "Your wallpaper on \(place) stays, because you changed it after the theme.")
        }
        return lines
    }
    func review(_ plan: ThemePlan, appearance: ThemeAppearanceMutation?) -> ThemeReview {
        var entries: [ThemeAllowText.Entry] = [], short: [String] = [], next: [String] = []
        if let appearance {
            let parts = [appearance.palette ? "colours" : nil, appearance.material ? "glass" : nil, appearance.bar == true ? "top bar layout" : nil, appearance.cursor == true ? "cursor colours" : nil].compactMap { $0 }
            if !parts.isEmpty { entries.append(.init(name: "Pilot: " + parts.joined(separator: ", "))); short.append("Pilot") }
            if appearance.mode == true, appearance.before.dark != appearance.after.dark, let dark = appearance.after.dark {
                entries.append(.init(name: "macOS: \(dark ? "Dark" : "Light") mode")); short.append("macOS \(dark ? "Dark" : "Light") mode")
            }
        }
        var unnamed = 0
        for change in plan.wallpapers {
            switch change.target {
            case .sources:
                if case .sources(let paths) = change.after { entries.append(.init(name: "Wallpaper collection: \(plan.wallpaperImages ?? paths.count) images")) }
            case .display(let id):
                unnamed += 1
                entries.append(.init(name: "Wallpaper on \(wallpaper?.name(id) ?? "Display \(unnamed)")", screen: true))
            }
        }
        if !plan.wallpapers.isEmpty { short.append("wallpaper") }
        var roots: [String] = []
        for change in plan.mutations where !roots.contains(change.target.root) { roots.append(change.target.root) }
        for root in roots {
            let files = plan.mutations.filter { $0.target.root == root }
            let (name, followUp) = app(root, in: plan)
            if let followUp, !next.contains(followUp) { next.append(followUp) }
            var seen: [String] = []
            for file in files where !seen.contains(file.target.resolved) { seen.append(file.target.resolved) }
            entries.append(.init(name: name, paths: seen, linked: files.contains { $0.target.linkedOut }))
            short.append(name)
        }
        if !plan.ghostex.isEmpty {
            let colour = plan.ghostex.first { $0.key == "customSidebarTitlebarBackgroundTintColor" }?.after
            let settings = plan.ghostex.compactMap { GhostexInterface.names[$0.key] }.joined(separator: ", ")
            // Named by the ground Ghostex draws, not the tint it is given, which no palette holds.
            let to = plan.selection.flatMap { pack in colour == (try? GhostexInterface.tint(pack)) ? pack.palette["background"].map { " to \($0)" } : nil } ?? ""
            entries.append(.init(name: "Ghostex window and sidebar\(to)", note: ": \(settings). Terminal colours stay Ghostex's own"))
            short.append("Ghostex")
        }
        let skipped = plan.warnings.filter { $0.contains(" skipped") }
        return .init(entries: entries, skipped: skipped, details: plan.warnings.filter { !skipped.contains($0) }, short: short, next: next,
                     kept: keptWords(plan, done: false, appearance: appearance))
    }
    /// The app a plan's written folder belongs to, as Allow, the result and the `theme switch:` line name it, and what a
    /// person does to see the theme there.
    private func app(_ root: String, in plan: ThemePlan) -> (name: String, followUp: String?) {
        if root == binding.root { return ("Ghostty", nil) }  // Apply and Restore reload it themselves; the result says if they couldn't.
        if root == plan.zed?.root { return ("Zed", nil) }
        if plan.obsidian.contains(where: { $0.root == root }) { return ("Obsidian vault " + vaultLabel(root, among: plan.obsidian.map(\.root)), ObsidianThemeAdapter.followUp(plan.mutations, root: root)) }
        if let app = plan.apps.first(where: { $0.root == root }) { return (app.kind.name, app.kind.followUp) }
        if let id = plan.mutations.first(where: { $0.target.root == root })?.bindingID { return ("Custom app " + id, nil) }
        return ("Ghostex terminal", nil)
    }
    /// What a person reads when a file Pilot owns is not among the plan's destinations (its app's binding changed). The
    /// only file a plan refuses: one that moved or was changed outside Pilot is written like any other.
    private func changedSince(_ claim: ThemeClaim) -> String {
        "conflict: \(claim.root)/\(claim.path) changed since the theme was applied, so Pilot left it alone"
    }

    /// Whether a theme is on the apps now, which is when Restore has something to do.
    func appliedTheme() throws -> (id: String?, any: Bool) {
        let record = try ledger().1
        return (record.selected.map { store.retiredSuccessor($0.id) ?? $0.id }, !record.claims.isEmpty || !(record.wallpapers ?? []).isEmpty || record.appearance != nil || !(record.ghostexSettings ?? []).isEmpty)
    }

    /// A vault's folder name, or with its parent when another vault has the same folder name.
    nonisolated static func vaultLabel(_ root: String, among roots: [String]) -> String {
        let url = URL(fileURLWithPath: root), name = url.lastPathComponent
        guard roots.filter({ URL(fileURLWithPath: $0).lastPathComponent == name }).count > 1 else { return name }
        return "\(name) (in \(url.deletingLastPathComponent().lastPathComponent))"
    }
    private func vaultLabel(_ root: String, among roots: [String]) -> String { Self.vaultLabel(root, among: roots) }

    /// What this plan does in Ghostex. A value changed since Pilot set it stays that person's, whatever the plan is.
    private func ghostexPlan(_ pack: ThemePack?, record: ThemeLedger, off: Bool, state ghostexState: [String: String]?, warnings: inout [String]) throws -> (state: [String: String]?, changes: [ThemeSettingMutation], claims: [ThemeSettingClaim]) {
        let claims = record.ghostexSettings ?? []
        guard let ghostexColours else { return (nil, [], claims) }
        let wanted = off ? nil : try pack.map(GhostexInterface.values)
        guard ghostexColours.installed() else {
            if !claims.isEmpty { warnings.append("Ghostex is no longer installed, so Pilot forgets its colours") }
            else if wanted != nil { warnings.append("Ghostex skipped: not installed") }
            return (nil, [], [])
        }
        guard let state = ghostexState else {
            if !claims.isEmpty { warnings.append("Ghostex skipped: it is closed, so its colour stays for now. Open it, then Apply or Restore again") }
            else if wanted != nil { warnings.append("Ghostex skipped: it is not running") }
            return (nil, [], claims)
        }
        var changes: [ThemeSettingMutation] = [], next: [ThemeSettingClaim] = [], kept: [String] = [], retaken: [String] = []
        for key in GhostexInterface.keys {
            guard let current = state[key] else { continue }
            var claim = claims.first { $0.key == key }
            // Changed since Pilot set it: an Apply sets it anyway, with the person's value as what Restore puts back (Sven,
            // 2026-11-17: a theme applies to everything); a Restore leaves it theirs.
            if let changed = claim, !changed.owns(current) {
                guard wanted?[key] != nil else { kept.append(key); continue }
                retaken.append(key); claim = nil
            }
            if let after = wanted?[key] {
                // What an older switch sent may still be saved, over this one's.
                next.append(.init(key: key, original: claim?.original ?? current, last: after, sent: claims.first { $0.key == key }?.sent))
                if after != current { changes.append(.init(key: key, before: current, after: after)) }
            } else if let claim, current != claim.original {
                changes.append(.init(key: key, before: current, after: claim.original))
            }
        }
        if !kept.isEmpty { warnings.append("Ghostex: \(kept.compactMap { GhostexInterface.names[$0] }.joined(separator: ", ")) changed since Pilot set it, so it stays yours") }
        if !retaken.isEmpty { warnings.append("Ghostex: \(retaken.compactMap { GhostexInterface.names[$0] }.joined(separator: ", ")) changed since Pilot set it, and takes this theme now. Restore puts yours back") }
        if wanted != nil, !changes.isEmpty {
            warnings += ["Ghostex: a terminal background set to Theme follows this colour"]
        }
        return (state, changes, next)
    }

    /// Recovery never waits on Ghostex: a rollback it owes is left for finishDue, which awaits it off the main thread and
    /// hands its rows back here as `settled`.
    private func recoverGhostex(_ mutations: [ThemeSettingMutation], committed: Bool, settled: [JSONValue]?) -> [JSONValue] {
        guard !mutations.isEmpty else { return [] }
        guard !committed else { return [.object(["ghostex": .string("not attempted; committed")])] }
        if let settled { return settled }
        guard ghostexColours != nil else { return [.object(["ghostex": .string("skipped: Ghostex not running")])] }
        ghostexDue = mutations
        return [.object(["ghostex": .string("rollback waits on Ghostex, off the main thread"), "holds": .bool(true)])]
    }
    private func rollbackGhostex(_ mutations: [ThemeSettingMutation], _ writes: inout GhostexWrites) async -> [JSONValue] {
        var rows: [JSONValue] = []
        do {
            // Closed or gone: nothing can be set, and nothing recorded says Pilot owns these, so there is nothing to hold on to.
            guard var state = try await writes.ghostex.read() else { return [.object(["ghostex": .string("skipped: Ghostex not running")])] }
            for (index, change) in GhostexInterface.ordered(mutations).reversed() {
                if state[change.key] == change.before { rows.append(.object(["ghostex": .string(change.key), "rollback": .string("not needed")])); continue }
                // Neither: set since, by the person or Ghostex itself. Theirs stays (Sven's Gruvbox switch, build 3282, left the
                // dark tint at Ghostex's default, and holding the journal for it refused every later Apply).
                guard state[change.key] == change.after || writes.late(change.key, state[change.key]) else { rows.append(.object(["ghostex": .string(change.key), "rollback": .string(Self.laterEditKept)])); continue }
                try fault("ghostex-rollback:\(index)")
                try await writes.set(.init(key: change.key, before: change.after, after: change.before))
                guard let after = try await writes.ghostex.read(), after[change.key] == change.before else { throw ThemeFailure("Ghostex rollback not verified") }
                state = after
                rows.append(.object(["ghostex": .string(change.key), "rollback": .string(Self.putBack)]))
            }
            return rows
        } catch { return rows + [Self.left("ghostex", "Ghostex", error)] }
    }

    private func validateWallpaperJournal(_ journal: ThemeJournal) throws {
        let mutations = journal.wallpapers ?? []
        let before = try journal.beforeLedger.map(ThemeLedger.decode) ?? ThemeLedger()
        guard let bytes = journal.afterLedger else { throw ThemeFailure("missing recovery after-ledger") }
        let after = try ThemeLedger.decode(bytes)
        let claims = before.wallpapers ?? [], kept = journal.keptWallpapers ?? []
        for (index, change) in mutations.enumerated() {
            guard !mutations.dropFirst(index + 1).contains(where: { $0.target == change.target }) else { throw ThemeFailure("duplicate wallpaper journal target") }
            // A display unplugged since is that row's alone: recoverWallpapers keeps it as the person's and the rest of the
            // journal still recovers (Sven's 3367: "unbound wallpaper display" refused every Apply).
            try validWallpaperValues(change.target, [change.before, change.after])
            // A kept target an Apply sets again starts a new claim: its original is the person's choice it replaces.
            let old = kept.contains(change.target) ? nil : claims.first { $0.target == change.target }, new = after.wallpapers?.first { $0.target == change.target }
            if change.release {
                guard let old, new == nil, Self.stillTheme(old, now: change.before, among: claims), change.after == old.original else { throw ThemeFailure("inconsistent wallpaper release journal") }
            } else {
                guard let new, new.last == change.after, new.original == (old?.original ?? change.before),
                      old == nil || Self.stillTheme(old!, now: change.before, among: claims) else { throw ThemeFailure("inconsistent wallpaper ownership journal") }
            }
        }
        // A kept claim goes: it was owned before, and nothing is written for it and nothing owns it after, unless an Apply
        // sets it again (checked above as a new claim).
        for (index, target) in kept.enumerated() {
            let again = mutations.contains { $0.target == target && !$0.release }
            guard !kept.dropFirst(index + 1).contains(target), claims.contains(where: { $0.target == target }),
                  again || (!mutations.contains(where: { $0.target == target }) && after.wallpapers?.contains(where: { $0.target == target }) != true) else { throw ThemeFailure("inconsistent kept wallpaper journal") }
        }
        for claim in claims + (after.wallpapers ?? []) {
            if !mutations.contains(where: { $0.target == claim.target }) && !kept.contains(claim.target) {
                guard before.wallpapers?.first(where: { $0.target == claim.target }) == after.wallpapers?.first(where: { $0.target == claim.target }) else { throw ThemeFailure("unjournaled wallpaper ownership change") }
            }
        }
    }

    /// `catalogue` false (a press): a shipped pack that has its pictures plans from that copy at once, and press() reads
    /// the catalogue for it after the switch (`shippedDue`); only a pack with no copy yet waits for the download.
    /// `clock`: a press's, marked at each step inside "planned" (speed spec T1), so its parts sum to it.
    func plan(_ id: String?, catalogue: Bool = true, clock: ThemeSwitchClock? = nil, cover: Cover? = nil) async throws -> ThemePlan {
        try await settlePending()
        clock?.mark("settled", .step)
        // Ghostex answers through a child process, awaited with the pictures below, so the rest plans in one main-actor turn;
        // none starts for a plan Ghostex has no part in.
        let ghostexRead = try ghostexMatters(id) ? Task { try await ghostexColours?.read() } : nil
        // Wallpapers on My folder: the folders' pictures, read off the main thread (it runs the tap), in
        // place of the pack's, so a shipped pack's are never fetched. Else a press plans a shipped pack from the copy it
        // has, read with the pack, and a plan for Preview fetches it first.
        let followed = try id != nil && following().wallpapers
        let folders = followed ? wallpaperFolders() : nil
        async let loading = loadedOffMain(id, pictured: folders == nil && !catalogue)
        var mine: (paths: [String], images: [String], portraits: Set<String>)?
        if let folders {
            let pictures = try await Task.detached(priority: .userInitiated) { try ThemePackStore.folderPictures(folders) }.value
            mine = (folders, pictures.images, pictures.portraits)
        }
        // A press paints each screen's new picture now, before the plan's checks (speed spec T6), from the pictures' listing: a
        // pack's first load in a run decodes every one it has, and the screens waited for all of them (W50). The plan reads
        // the same desktop state, once. A pack the load refuses ends the press, which takes the pictures off. A switch already
        // running keeps its cover: this press is refused at its apply, or paints at its journal.
        func readDesktop() throws -> ThemeWallpaperState? { let state = try wallpaper?.read(); try state?.validate(); return state }
        var desktop = try cover == nil ? nil : readDesktop()
        if let cover, let id, followed, !busy {
            let listed = mine == nil ? await listedOffMain(id) : nil
            if !busy, let images = mine?.images ?? listed?.images { paintPicks(images, mine?.portraits ?? listed?.portraits ?? [], on: desktop, as: cover, clock: clock) }
        }
        var pack = await loading
        clock?.mark("pack loaded", .step)
        var note: String?
        if folders == nil, let loaded = pack, ShippedWallpapers.wants(loaded) {
            if catalogue || loaded.images.isEmpty {
                (note, pack) = await fetchShipped(loaded)
                // A download may take a while: the desktop as it is now, and its pictures, which no listing had.
                if let cover {
                    desktop = try readDesktop()
                    uncover(cover, applied: false)  // One painted from a copy that did not load shows other pictures.
                    if let pack, !busy { paintPicks(pack.images, pack.portraits, on: desktop, as: cover, clock: clock) }
                }
            } else { shippedDue = loaded }
        }
        clock?.mark("pictures", .step)
        if cover != nil { try fault("covered") }
        let ghostex = try await ghostexRead?.value
        clock?.mark("Ghostex read", .step)
        clock?.mark("plan start", .step)
        defer { clock?.mark("plan end", .step) }
        return try plan(id, pack, ghostex: ghostex, shippedNote: note, folder: mine, desktop: desktop)
    }

    /// The cover for a press: each screen's pick from `images`, where it changes the picture there.
    private func paintPicks(_ images: [String], _ portraits: Set<String>, on state: ThemeWallpaperState?, as cover: Cover, clock: ThemeSwitchClock?) {
        guard let state, state.preferences["cycling"] != .bool(true) else { return }
        paint(picks(Self.onDisk(images), portraits, on: state).filter { $0.before != $0.path }.map { ($0.display, $0.path) }, as: cover)
        if cover.generation != nil { clock?.mark("cover asked", .step) }
    }

    /// A shipped pack a press planned from its fetched copy, its catalogue read once the switch is done.
    private var shippedDue: ThemePackStore.Loaded?

    /// Whether a plan for `id` depends on what Ghostex holds now: a pack it takes, or something Pilot set there to keep or
    /// put back. Its read, a child process, starts only then (speed spec T5), for the plan and for Apply's check after it.
    /// ghostexPlan's own test, from what it is planned from: a pack that reaches other apps, not switched off, or a claim.
    private func ghostexMatters(_ id: String?) throws -> Bool {
        guard let ghostexColours, ghostexColours.installed() else { return false }
        let saved = try stored()
        if id != nil, saved.pilotOnly != true, saved.ghostexInterfaceOff != true { return true }
        return try !(ledger().1.ghostexSettings ?? []).isEmpty
    }

    /// The pack and a shipped pack's fetched pictures loaded off the main thread (theme-switch, Sven on combined-14: a pick
    /// waited 130 ms on a pack's first load there, decoding every picture whole), and the plan plans from this load: each
    /// load reads and hashes every picture, which held the main thread 28 ms a press for two 3.4 MB ones (theme-switch-lag,
    /// 2026-11-27); Apply's freshness check reads the revision again. Nil for one that does not load. `pictured`: a shipped
    /// pack with its copy's pictures when it has them, read here too (speed spec T5: the plan read the copy again on main).
    private func loadedOffMain(_ id: String?, pictured: Bool) async -> ThemePackStore.Loaded? {
        guard let id else { return nil }
        let store = store, wallpapers = pictured ? shipped?.wallpapers : nil
        return await Task.detached(priority: .userInitiated) {
            guard let loaded = try? store.load(id) else { return nil }
            return wallpapers?.picturing(loaded) ?? loaded
        }.value
    }

    /// `id`'s pictures as `loadedOffMain` will have them, from its manifest and their headers alone, none decoded.
    private func listedOffMain(_ id: String) async -> ThemePackStore.Browsed? {
        let store = store, wallpapers = shipped?.wallpapers
        return await Task.detached(priority: .userInitiated) {
            let shape: (URL) -> WallpaperCycle.Shape? = WallpaperSwitch.shapes.shape
            guard let listed = try? store.browse(id, shape: shape) else { return nil }
            return wallpapers?.browsing(listed, shape: shape) ?? listed
        }.value
    }

    /// A shipped pack's pictures fetched from the catalogue before its plan reads them, and the pack with the copy's pictures,
    /// read off the main thread; why there are none to use, else nil.
    private func fetchShipped(_ loaded: ThemePackStore.Loaded) async -> (note: String?, pack: ThemePackStore.Loaded) {
        guard let shipped, ShippedWallpapers.wants(loaded) else { return (nil, loaded) }
        let wallpapers = shipped.wallpapers, id = loaded.pack.id
        // A copy fetched before is used offline; none leaves the wallpaper as it is.
        func pictured(_ why: String?) async -> (note: String?, pack: ThemePackStore.Loaded) {
            let pack = await Task.detached { wallpapers.picturing(loaded) }.value
            return (pack.images.isEmpty ? why : nil, pack)
        }
        do {
            guard let theme = try await shipped.index().theme(id) else { return await pictured("\(loaded.pack.title)'s wallpapers are not in Pilot's catalogue yet.") }
            // The plan's picks first, the rest landing behind; once they are in, the collection lists them (speed spec T34).
            // A copy there already needs no pick: it has its pictures, and the rest land behind them.
            let copy = URL(filePath: wallpapers.root, directoryHint: .isDirectory).appending(path: id, directoryHint: .isDirectory)
            let first = loaded.images.isEmpty ? Self.firstPictures(theme, on: try? wallpaper?.read(), in: copy) : []
            let began = ContinuousClock.now
            func ms() -> Int { Int(((ContinuousClock.now - began).inSeconds * 1000).rounded()) }
            if let behind = try await Task.detached(operation: { try await wallpapers.fetch(theme, for: loaded, first: first) }).value {
                looklog.notice("theme: \(id, privacy: .public)'s first pictures in \(ms()) ms, the rest behind")
                Task {
                    do { try await behind.value; looklog.notice("theme: \(id, privacy: .public)'s wallpapers all in after \(ms()) ms") }
                    catch { looklog.notice("theme: \(id, privacy: .public)'s other wallpapers not all fetched: \(ExtensionCatalogue.Problem.reason(error), privacy: .public)") }
                    healLogged()
                }
            }
            return await pictured(nil)
        } catch {
            log.notice("theme: \(id, privacy: .public)'s wallpapers not fetched: \(ExtensionCatalogue.Problem.reason(error), privacy: .public)")
            return await pictured("\(loaded.pack.title)'s wallpapers could not be downloaded. \(ExtensionCatalogue.Problem.reason(error))")
        }
    }
    /// `pack`: `id` as loadedOffMain read it, a shipped pack's pictures included, nil to load it here. `folder`: the
    /// person's wallpaper folders and their pictures, which this plan sets in place of the pack's. The collection becomes the
    /// folders themselves, so what is added to one later cycles too; the pictures pick each screen's image.
    private func plan(_ id: String?, _ pack: ThemePackStore.Loaded?, ghostex ghostexState: [String: String]?, shippedNote: String? = nil,
                      folder: (paths: [String], images: [String], portraits: Set<String>)? = nil, desktop: ThemeWallpaperState? = nil) throws -> ThemePlan {
        guard try state("pending").bytes == nil else { throw ThemeFailure("Pilot is still putting back an earlier theme change. Try again in a moment.") }
        let (recordFile, kept) = try ledger()
        let loaded = try id.map { id in
            if let folder { return try (pack ?? store.load(id)).picturing(folder.images, portraits: folder.portraits) }
            if let pack { return pack }
            let plain = try store.load(id)
            return shipped?.wallpapers.picturing(plain) ?? plain
        }
        // Pilot only (Look's "Themes recolour other apps" off): the pack reaches no other app, so it plans as Restore does
        // for every one of them and only Pilot's own look, the Mac's parts and the wallpaper take it.
        let (local, notes, left, ghosttyHere) = try effective(for: loaded?.pack), others = local.pilotOnly == true ? nil : loaded
        let gone = goneRoots(try stored(), claims: kept.claims)
        var record = kept
        record.claims.removeAll { gone.contains($0.root) }
        let heldClaims = record.claims.filter { $0.bindingID == nil && left.contains($0.root) }
        record.claims.removeAll { heldClaims.contains($0) }
        if let pack = loaded?.pack {
            guard Set(pack.adapters.keys).isSubset(of: ["ghostty", "zed", "obsidian"]),
                  pack.adapters.values.allSatisfy({ $0 == .object([:]) }) else { throw ThemeFailure("unsupported adapter data; palette-only Ghostty/Zed/Obsidian mappings") }
            if !pack.compatible(with: style()) { throw ThemeFailure("incompatible style") }
            if detect == nil, others != nil, pack.adapters["zed"] != nil, local.zed == nil, !local.zedOptOut { throw ThemeFailure("Zed not selected/bound; select an explicit configuration root or explicitly opt out; installation unknown") }
        }
        if detect == nil, others?.pack.adapters["obsidian"] != nil, (local.obsidian ?? []).isEmpty, local.obsidianOptOut != true {
            throw ThemeFailure("Obsidian not selected/bound; choose explicit vault and config folder or opt out; installation unknown")
        }
        // Ghostty counts as a detected app: not installed, or with no config folder and nothing owned, it is skipped silently.
        // Its switch off releases what Pilot wrote there, as every app's does.
        let ghosttyOwned = record.claims.contains { $0.root == binding.root }
        let ghosttyFollows = others?.pack.adapters["ghostty"] != nil && local.ghosttyOff != true && !left.contains(binding.root)
        let ghostty = ghosttyOwned || ghosttyFollows && ghosttyHere && (detect == nil || Self.folder(binding.root))
        var targets = try ghostty ? [binding.generated, binding.config].map { try destination(binding.root, $0) } : []
        if let zed = local.zed, others?.pack.adapters["zed"] != nil && !local.zedOptOut || record.claims.contains(where: { $0.root == zed.root }) {
            guard zed.config == "settings.json", zed.generated == "themes/pilot-theme.json" else { throw ThemeFailure("unsupported Zed destination binding") }
            targets += try [zed.generated, zed.config].map { try observe(zed.root, $0) }
        }
        for vault in local.obsidian ?? [] where others?.pack.adapters["obsidian"] != nil || record.claims.contains(where: { $0.root == vault.root }) {
            targets += try [vault.generated, vault.config].map { try observe(vault.root, $0) }
        }
        if let oldGhostex = local.ghostex { targets += try [oldGhostex.generated, oldGhostex.config].map { try ThemeFiles.read(root: oldGhostex.root, path: $0) } }
        let appsOff = local.appsOff ?? []
        for app in local.apps ?? [] where others != nil && !appsOff.contains(app.kind) || record.claims.contains(where: { $0.root == app.root }) {
            targets += try app.paths.map { try observe(app.root, $0) }
        }
        let custom = (local.custom ?? []).filter { item in
            others?.pack.customMappings?.contains(where: { $0.id == item.id }) == true || record.claims.contains(where: { $0.bindingID == item.id })
        }
        for item in custom {
            targets.append(try ThemeFiles.read(root: item.root, path: item.path))
        }
        targets = targets.reduce(into: []) { result, target in
            if !result.contains(where: { $0.root == target.root && $0.path == target.path }) { result.append(target) }
        }
        let legacy = try protectedLegacy(ghostty: ghostty, files: !targets.isEmpty)
        try checkDestinations(targets, legacy: legacy)
        // A theme applies to every file it owns (Sven, 2026-11-17): Pilot's part is taken as the file holds it now, even one
        // that moved, whose link points elsewhere, or that was changed outside Pilot, and written like any other. A part
        // changed outside Pilot is copied to the backups folder first, so nothing the person wrote is lost.
        var takenFiles: [ThemeClaim] = [], backups: [ThemeClaim] = []
        record.claims = try record.claims.map { claim in
            guard let current = targets.first(where: { $0.root == claim.root && $0.path == claim.path }) else { throw ThemeFailure(changedSince(claim)) }
            let now = try ThemeRegions.owned(claim.selector, in: current.bytes)
            let moved = !anchored(claim.anchor, current) || current.resolved != claim.resolved
            let changed = !ThemeRegions.sameMeaning(claim.selector, now, claim.last)
            let taken = claim.reading(now, at: moved ? current : nil)
            if moved || changed { takenFiles.append(taken) }
            if changed, now != nil { backups.append(taken) }
            return taken
        }
        var changes: [ThemeMutation] = []
        var warnings = (ghostty ? ["Ghostty: other config files or launch flags can still change its colours", "Ghostty: your fonts and Pilot's older settings stay"] : []) + notes
            + gone.sorted().map { "\($0) no longer exists, so Pilot leaves it out and writes nothing" }
            + targets.filter(\.linkedOut).map { "\($0.root)/\($0.path) is a link. Pilot writes its part in the real file, \($0.resolved), and the link stays" }
            + targets.filter { $0.anchor == ThemeFiles.folderMissing }.map { "Apply creates \(URL(fileURLWithPath: $0.resolved).deletingLastPathComponent().path). Restore removes it if it is still empty" }
            + Set(backups.map { AppConfigs.tilde($0.resolved, home: NSHomeDirectory()) }).sorted().map { "\($0) changed outside Pilot since the theme. Pilot writes it anyway, but first saves a copy of its part in \(AppConfigs.tilde(backupRoot, home: NSHomeDirectory()))" }
        if ghostty, ghosttyFollows, let pack = others?.pack {
            changes += try GhosttyThemeAdapter.prepare(pack.adapter("ghostty"), binding: binding, snapshots: Array(targets.prefix(2)), claims: record.claims.filter { $0.root == binding.root })
        }
        if let oldGhostex = local.ghostex { warnings.append("Ghostex terminal colours no longer follow themes, so Pilot removes its earlier change from \(oldGhostex.root)") }
        if let pack = others?.pack, pack.adapters["zed"] != nil, !local.zedOptOut, let zed = local.zed {
            let asset = targets.first { $0.root == zed.root && $0.path == zed.generated }!
            let settings = targets.first { $0.root == zed.root && $0.path == zed.config }!
            let (selectors, notices) = try ZedThemeAdapter.selectors(pack, settings: settings.bytes, absentFollows: detect != nil)
            warnings += notices
            guard asset.bytes == nil || record.claims.contains(where: { same($0, asset, .file) }) else { throw ThemeFailure("unclaimed generated Zed theme collision") }
            let generated = try ZedThemeAdapter.asset(pack), value = try ThemeDigest.encoded(ZedThemeAdapter.name(pack))
            changes.append(ThemeMutation(target: asset, selector: .file, before: asset.bytes, after: generated, replacement: generated))
            for selector in selectors {
                changes.append(ThemeMutation(target: settings, selector: selector, before: try ThemeRegions.owned(selector, in: settings.bytes), after: value,
                                             replacement: try ThemeRegions.replacing(selector, in: settings.bytes, with: value)))
            }
        } else if detect == nil || local.zedOptOut { warnings.append(local.zedOptOut ? "Zed skipped: you turned it off" : "Zed skipped: not found, or this theme has no Zed colours") }
        if let pack = others?.pack, pack.adapters["obsidian"] != nil {
            if detect == nil || !(local.obsidian ?? []).isEmpty { warnings += ObsidianThemeAdapter.warnings }
            let generated = try ObsidianThemeAdapter.asset(pack), value = try ThemeDigest.encoded(ObsidianThemeAdapter.element)  // One snippet for every vault.
            // Opting out of all vaults drops every bound one, so a vault bound after it is one the person chose: it follows.
            for vault in local.obsidian ?? [] where detect == nil || !(local.obsidianOff ?? []).contains(vault.root) {
                let asset = targets.first { $0.root == vault.root && $0.path == vault.generated }!
                let settings = targets.first { $0.root == vault.root && $0.path == vault.config }!
                let document = try ThemeJSONC(settings.bytes ?? Data("{}".utf8))
                let previous = record.claims.first { $0.root == vault.root && $0.path == vault.config }
                let selector: ThemeSelector
                if let previous { selector = previous.selector }
                else {
                    let container = try document.owned(ObsidianThemeAdapter.membershipPath)
                    selector = .jsonMembership(path: ObsidianThemeAdapter.membershipPath, element: ObsidianThemeAdapter.element, removeEmptyContainer: container == nil)
                }
                try ObsidianThemeAdapter.validateExisting(asset.bytes)
                changes += [ThemeMutation(target: asset, selector: .file, before: asset.bytes, after: generated, replacement: generated),
                            ThemeMutation(target: settings, selector: selector, before: try ThemeRegions.owned(selector, in: settings.bytes), after: value,
                                          replacement: try ThemeRegions.replacing(selector, in: settings.bytes, with: value))]
            }
            if (local.obsidian ?? []).isEmpty, detect == nil || local.obsidianOptOut == true { warnings.append("Obsidian skipped: you turned it off") }
        } else if detect == nil { warnings.append("Obsidian skipped: this theme has no Obsidian colours") }
        var reloads: [ThemeReloadIntent] = []
        for mapping in others?.pack.customMappings ?? [] {
            guard let item = local.custom?.first(where: { $0.id == mapping.id }),
                  let target = targets.first(where: { $0.root == item.root && $0.path == item.path }) else { throw ThemeFailure("missing local custom binding: \(mapping.id)") }
            let previous = record.claims.first { $0.bindingID == item.id && $0.root == item.root && $0.path == item.path }
            if let previous, !customSelector(previous.selector, matches: mapping) { throw ThemeFailure("Restore before changing custom ownership selector") }
            changes.append(try mapping.prepare(palette: others!.pack.palette, target: target, previous: previous))
            warnings.append("Custom app \(mapping.id): changes \(item.root)/\(item.path)")
            if let command = item.reload {
                let relative = String(command.executable.dropFirst(item.app.count + 1))
                let program = try ThemeFiles.read(root: item.app, path: relative)
                guard program.bytes != nil, program.resolved == command.executable else { throw ThemeFailure("missing/aliased local reload executable") }
                reloads.append(.init(binding: item, executable: program, app: try ThemeFiles.read(root: item.app, path: "Contents/Info.plist")))
            } else { warnings.append("\(mapping.id): reload the app yourself to see it") }
        }
        if let pack = others?.pack {
            for app in local.apps ?? [] where !appsOff.contains(app.kind) {
                let prepared = try ThemeApps.prepare(pack, app: app, snapshots: targets.filter { $0.root == app.root }, claims: record.claims.filter { $0.root == app.root })
                changes += prepared.changes; warnings += prepared.notes
            }
        }
        // Retire selectors no longer supplied (including dark->light) before composing the resource's single write.
        let releases = try record.claims.filter { claim in !changes.contains(where: { same(claim, $0.target, $0.selector) }) }.map { claim in
            try restoration(claim, targets.first { $0.root == claim.root && $0.path == claim.path }!)
        }
        changes = releases + changes
        try validateOverlaps(changes.map { ($0.target.root, $0.target.path, $0.selector) })
        changes = try changes.map { change in
            let group = changes.filter { resource($0.target) == resource(change.target) }
            return ThemeMutation(target: change.target, selector: change.selector, before: change.before, after: change.after,
                                 replacement: try composedResource(group, claims: record.claims), release: change.release, bindingID: change.bindingID)
        }
        // Assets precede selectors on Apply (even a retired dark selector); Restore does the reverse.
        changes = changes.enumerated().sorted { lhs, rhs in
            func priority(_ change: ThemeMutation) -> Int {
                if case .file = change.selector { return change.release == true ? 2 : 0 }; return 1
            }
            let a = priority(lhs.element), b = priority(rhs.element)
            return a == b ? lhs.offset < rhs.offset : a < b
        }.map(\.element)
        let wallpaperState = try desktop ?? wallpaper?.read()
        try wallpaperState?.validate()
        guard wallpaperState?.preferences["cycling"] != .bool(true) else { throw ThemeFailure("wallpaper cycle in progress; plan again") }
        var rekeyedWallpapers: [ThemeWallpaperClaim]?
        if let state = wallpaperState, let claims = record.wallpapers {
            let moved = Self.rekeyed(claims, on: state.displays)
            if moved != claims { record.wallpapers = moved; rekeyedWallpapers = moved }
        }
        let components = try following()
        let nativePlan = try appearancePlan(loaded?.pack, old: appearanceOwnership(record, current: native?.read()), following: components)
        let onDisk = loaded.map { $0.picturing(Self.onDisk($0.images), portraits: $0.portraits) }  // One list for every decision below.
        let unpictured = folder == nil && (onDisk.map { ShippedWallpapers.wants($0) && $0.images.isEmpty } ?? false)
        let (wallpapers, keptWallpapers, heldWallpapers) = try wallpaperPlan(components.wallpapers ? onDisk : nil, record: record, state: wallpaperState, keep: unpictured,
                                                                             collection: folder?.paths)
        if loaded != nil, cursorIsSystem(), components.cursor != false, nativePlan.1?.cursor != true {
            warnings.append(Self.cursorSkipped)
        }
        if loaded != nil, components.mode != false, nativePlan.1?.before.auto == true { warnings.append(Self.modeSkipped) }
        if let change = nativePlan.1, change.cursor == true, change.before.cursor != change.after.cursor {
            warnings.append("Cursor colours: \(change.before.cursor ?? "unknown") → \(change.after.cursor ?? "unknown"). Restore puts your previous choice back")
        }
        let ghostexPlan = try ghostexPlan(others?.pack, record: record, off: local.ghostexInterfaceOff == true, state: ghostexState, warnings: &warnings)
        if loaded?.images.isEmpty == false, wallpaper == nil { warnings.append("Wallpaper skipped: Pilot can't set it here") }
        if let loaded, unpictured, components.wallpapers {
            warnings.append("Your wallpaper stays and the colours change. \(shippedNote ?? "\(loaded.pack.title)'s wallpapers are not downloaded.")")
        }
        if loaded != nil, others == nil { warnings.append(Self.pilotOnly) }
        let appObservations = try custom.map { try ThemeFiles.read(root: $0.app, path: "Contents/Info.plist") }
        let plan = ThemePlan(id: UUID().uuidString, packID: id, revision: loaded?.revision, binding: binding, style: style(),
                             ledger: recordFile, protectedLegacy: legacy, zed: local.zed, zedOptOut: local.zedOptOut, observations: targets + appObservations + [try state("bindings"), try state("components")],
                             obsidian: local.obsidian ?? [], obsidianOptOut: local.obsidianOptOut ?? false, mutations: changes, selection: loaded?.pack, warnings: warnings, wallpaperState: wallpaperState, wallpapers: wallpapers, wallpaperImages: folder?.images.count, keptWallpapers: keptWallpapers, heldWallpapers: heldWallpapers, takenFiles: takenFiles, backups: backups, rekeyedWallpapers: rekeyedWallpapers, keptLook: nativePlan.2, reloads: reloads, ghostexState: ghostexPlan.state, ghostex: ghostexPlan.changes, ghostexClaims: ghostexPlan.claims, heldClaims: heldClaims, apps: local.apps ?? [], packStamps: loaded?.stamps ?? [:])
        if plans.count >= 32 { plans.removeAll() }
        plans[plan.id] = (plan, try context(), nativePlan.0, nativePlan.1)
        return plan
    }

    /// `justPlanned`: press() made the plan a moment before, so Ghostex is not asked again. The review panel's plan is from
    /// its Preview, and is checked against Ghostex as the CLI's is.
    private func fresh(_ plan: ThemePlan, contextRevision: String, appearance: ThemeAppearanceMutation?, justPlanned: Bool = false, clock: ThemeSwitchClock? = nil) async throws {
        // The one wait, first: every other check below then runs in the same main-actor turn as the commit after it.
        if !justPlanned, try plan.ghostexState != nil || ghostexMatters(plan.packID) {
            guard try await ghostexColours?.read() == plan.ghostexState else { throw ThemeFailure("Ghostex's colours changed since the preview. Preview the theme again") }
        }
        if let appearance { guard try native?.read() == appearance.before else { throw ThemeFailure("stale native appearance/personal override") } }
        clock?.mark("native read", .step)
        let local = try effective(for: plan.selection).local
        clock?.mark("apps detected", .step)
        guard plan.obsidian == (local.obsidian ?? []), plan.obsidianOptOut == (local.obsidianOptOut ?? false), plan.binding == binding, plan.zed == local.zed, plan.zedOptOut == local.zedOptOut, plan.apps == (local.apps ?? []), plan.style == style(), try context() == contextRevision,
              try state("pending").bytes == nil, try ledger().0 == plan.ledger else { throw ThemeFailure("stale plan context/ledger") }
        clock?.mark("context read", .step)
        guard try wallpaper?.read() == plan.wallpaperState else { throw ThemeFailure("stale wallpaper state/bindings/overrides") }
        clock?.mark("wallpapers read", .step)
        // A press's pack was loaded a moment before, off the main thread: its files are checked unchanged by their identity,
        // never read and hashed again on the main thread (speed spec T5: 44 of the check's 55 ms). Any other Apply, its plan
        // older and its Allow asked, loads the pack again.
        if let id = plan.packID {
            let same = justPlanned ? ThemeFileStamp.unchanged(plan.packStamps) : try store.load(id).revision == plan.revision
            guard same else { throw ThemeFailure("stale pack/assets") }
        }
        clock?.mark("pack checked", .step)
        guard try protectedLegacy(ghostty: plan.observations.contains { $0.root == binding.root }, files: !plan.mutations.isEmpty) == plan.protectedLegacy else { throw ThemeFailure("stale protected legacy resource") }
        clock?.mark("legacy read", .step)
        for target in plan.observations + plan.reloads.map(\.executable) {
            guard try observe(target.root, target.path) == target else { throw ThemeFailure("stale target plan") }
        }
    }

    /// One press in Pilot's own window (Sven, after testing 2180): plan and apply at once, with no Allow, since Sven is the
    /// one pressing; the result names what changed, and Restore undoes it. The pilot CLI, a link and an agent go through
    /// plan, then apply, which always asks.
    func press(_ id: String?) async throws(ControlError) -> JSONValue { try await press { id } }
    /// The theme in use pressed again, for a setting it reads; nothing while none is applied.
    func pressApplied() async throws(ControlError) -> JSONValue {
        if PilotFolder.readOnly { return try await pressInMainApp(nil, as: "applied") }
        return try await press {
            guard let id = try appliedTheme().id else { throw ControlError(.badValue, "no theme is applied") }
            return id
        }
    }
    /// `pick` answers once the switch before this one has ended, so what it reads (the theme in use, the one before) is that
    /// switch's outcome.
    func press(_ pick: () throws -> String?) async throws(ControlError) -> JSONValue {
        func picked() throws(ControlError) -> String? {
            do { return try pick() } catch { throw error as? ControlError ?? ControlError(.badValue, String(describing: error)) }
        }
        // Apply and Restore change other apps' files and Pilot's ledger: the settings process's press is the main app's.
        if PilotFolder.readOnly { return try await pressInMainApp(picked()) }
        try await takeTurn()
        defer { endTurn() }
        let id = try picked()
        MemoryLog.used(.themeSwitch)
        // The press's own time before its clock starts (speed spec T1): the applied theme's read below.
        let entered = ContinuousClock.now, counts = SpeedCounts.now()
        // What the menu's Undo theme puts back (ThemeMenu): the theme on now, nil for the default look.
        let before = (try? appliedTheme()).flatMap { $0.any ? $0.id : nil }
        let clock = ThemeSwitchClock()
        clock.entered = entered
        clock.counts = counts
        // The pictures painted at the pick (speed spec T6) go with a press that ends any way but applied; the commit
        // releases them.
        let cover = Cover()
        defer { uncover(cover, applied: false) }
        // Pilot's own window first, from the pack's manifest alone, before the plan reads anything.
        let shown = id.flatMap { try? store.pack($0) }
        // Its frame comes while the pack loads off the main thread, the plan's first wait (speed spec T5: a fixed 17 ms
        // sleep here held every press).
        if let shown {
            showPressed(shown)
            clock.mark("Pilot tried on", .step)
        }
        let planned: ThemePlan
        // The catalogue is read for a shipped pack after the switch, never before it (theme-switch: GitHub's index every
        // ten minutes held a pick); a newer copy of its pictures is there for the next pick.
        // A newer copy renames the pictures the switch just listed: the collection lists the copy's (wallpaper-paths).
        defer { if let due = shippedDue { shippedDue = nil; Task { _ = await fetchShipped(due); healLogged() } } }
        do { planned = try await plan(id, catalogue: false, clock: clock, cover: cover) } catch {
            if shown != nil { showPressed(nil) }
            looklog.notice("\(clock.line(shown?.title ?? id ?? "Restore", status: "not planned: \(error)"), privacy: .public)")
            throw ControlError(.badValue, String(describing: error))
        }
        clock.mark("planned", .step)
        // A fixture's hold between plan and commit, where a proof edits what the plan read (speed spec T5).
        do { try fault("planned") } catch {
            if shown != nil { showPressed(nil) }
            throw ControlError(.badValue, String(describing: error))
        }
        let result = try await apply(planned.id, peer: nil, pressed: true, shown: shown != nil, justPlanned: true, clock: clock, cover: cover)
        if ["applied", "restored"].contains(result.fields["status"]?.string), before != id { ThemeMenu.remember(previous: before) }
        return result
    }
    /// The sandbox's stand-in for Look's button: the same press, only on a fixture host.
    func fixturePress(_ id: String?) async throws(ControlError) -> JSONValue {
        guard fixtureRoot != nil else { throw ControlError(.badValue, "fixture host required") }
        return try await press(id)
    }

    /// The settings process's press: `theme press` in the main app, which plans and applies there. Its own window shows
    /// the pack at once, as the main app's does.
    /// `word`: what the main app works the theme out from itself, so it is not shown here first.
    private func pressInMainApp(_ id: String?, as word: String? = nil) async throws(ControlError) -> JSONValue {
        let shown = id.flatMap { try? store.pack($0) }
        if let shown { showPressed(shown) }
        defer { if shown != nil { showPressed(nil) } }
        let result: JSONValue
        do { result = try await MainApp.press("theme", ["press", word ?? id ?? "restore"]) } catch { throw ControlError(.badValue, error.localizedDescription) }
        // What Pilot applied is this window's look too, before the try-on ends (its `look` event says the same later).
        if word == nil, ["applied", "restored"].contains(result.fields["status"]?.string) { Look.shared.packChanged(shown) }
        return result
    }

    /// `shown`: a press already shows the pack in Pilot's own window. `justPlanned` and `clock`: press() planned it a
    /// moment before, and timed it from the pick.
    func apply(_ planID: String, peer: ControlPeer?, pressed: Bool = false, shown: Bool = false, justPlanned: Bool = false,
               clock: ThemeSwitchClock = ThemeSwitchClock(), cover: Cover? = nil) async throws(ControlError) -> JSONValue {
        // The review panel's Apply in the settings process: its plan is this process's, so the main app plans the same
        // pack afresh and applies it, as one press.
        if PilotFolder.readOnly {
            guard let (plan, _, _, _) = plans.removeValue(forKey: planID) else { throw ControlError(.badValue, "This preview is no longer valid. Preview the theme again") }
            return try await pressInMainApp(plan.packID)
        }
        // The theme a press shows in Pilot's own window comes off as the apply ends, however it ends: an applied pack
        // looks the same, a refused or failed one goes.
        var tried = shown
        defer { if tried { showPressed(nil) } }
        guard !busy else { throw ControlError(.badValue, "theme mutation already waiting/running") }
        guard let (plan, revision, ownership, appearance) = plans.removeValue(forKey: planID) else {
            // The agent passed a pack's id here more than once (skills-test): say which id this takes.
            if (try? store.load(planID)) != nil {
                throw ControlError(.badValue, "\(planID) is a theme, not a plan: run pilot theme plan apply \(planID) --summary, then the apply command it answers")
            }
            throw ControlError(.badValue, "unknown or spent plan (a plan applies once): plan again with pilot theme plan apply <theme> --summary, or plan restore --summary")
        }
        var own = false
        defer { if own { endTurn() } }  // Once `busy` is off, so the press that waited goes in.
        busy = true; defer { busy = false; removeMadeFolders(); listWholeCopies(plan); settleLater() }  // Also after a throw: an empty folder from a failed Apply goes.
        var outcome = "not applied"
        defer {
            looklog.notice("\(clock.line(plan.selection?.title ?? "Restore", status: outcome), privacy: .public)")
            looklog.notice("\(clock.parts(), privacy: .public)")
        }
        // Pilot's own window takes the theme at the press, before any check or write: one frame for it to draw, then the
        // rest follows.
        if pressed, !tried, let pack = plan.selection {
            showPressed(pack)
            tried = true
            try? await Task.sleep(for: Self.pressedFrame)
        }
        // A stale plan is refused before its Allow is asked; a press asks none, so its one check is the one below.
        if !pressed {
            do { try await fresh(plan, contextRevision: revision, appearance: appearance) }
            catch { throw ControlError(.badValue, String(describing: error)) }
        }
        // The plan's identity is the spent key above, not anything shown here. A press asks nothing, so its words are not
        // built (speed spec T5).
        let ask: ControlGate.Ask? = pressed ? nil : {
            let words = review(plan, appearance: appearance)
            return ControlGate.Ask(plan.packID == nil ? "Restore default appearance" : "Apply theme",
                                   ThemeAllowText.fit(lead: plan.selection?.title ?? "Your previous look", entries: words.entries, skipped: words.skipped.filter { $0 != Self.cursorSkipped && $0 != Self.modeSkipped } + words.kept, limit: ControlGate.Ask.longest - 150, home: NSHomeDirectory()))
        }()
        let committed = try await gate.allow(ask, peer: peer) { () throws(ControlError) in
            do {
                try await fresh(plan, contextRevision: revision, appearance: appearance, justPlanned: justPlanned, clock: clock)
                clock.mark("checked", .step)
                let ready = try self.makingFolders(plan)
                try self.adoptDetected(ready)
                clock.mark("adopted", .step)
                // A press made from here on waits for a planned Apply too; one made at its Allow is refused.
                if self.turn == nil { self.turn = Turn(); own = true }
                return try await self.commit(ready, ownership: ownership, appearance: appearance, clock: clock, cover: cover)
            } catch { throw ControlError(.badValue, String(describing: error)) }
        }
        guard case .object(var result) = committed else { return committed }
        outcome = result["status"]?.string ?? outcome
        // The line says why: build 3282's said only "failed" (Sven's Gruvbox, 2026-11-29).
        if outcome == "failed", let recovery = result["recovery"] { outcome += " (\(result["error"]?.string ?? "unknown"); \(Self.recoveryWords(recovery)))" }
        guard ["applied", "restored"].contains(outcome) else { return committed }
        // Turning the theme on or off is a settings change an open Vesktop never reads; a new colour in its theme file it
        // takes live. Said in the result, first, because Sven missed it in Preview (test-5, build 2454).
        if let app = plan.apps.first(where: { $0.kind == .vesktop }),
           plan.mutations.contains(where: { $0.target.root == app.root && $0.target.path == app.config && $0.before != $0.after }) {
            if await effects.vesktopOpen() {
                result["vesktop"] = .string("open; it switches the theme on or off only when it starts")
                let line = "Vesktop is open, so you don't see the theme in it yet. Quit it (Cmd+Q) and open it again."
                result["next"] = .array([.string(line)] + (result["next"].flatMap { if case .array(let rows) = $0 { rows } else { nil } } ?? []))
            } else { result["vesktop"] = .string("not running; it reads the theme when it starts") }
        }
        guard result["status"] == .string("applied") else { return .object(result) }
        var outcomes: [JSONValue] = []
        for intent in plan.reloads {
            guard let command = intent.binding.reload else { continue }
            let detail = "\(intent.binding.app) runs \(String(decoding: (try? ThemeDigest.encoded(command)) ?? Data(), as: UTF8.self)). The theme's files have already changed"
            do {
                let committedLedger = try ledger().0, committedBindings = try state("bindings")
                let committedFiles = try uniqueResources(plan.mutations).map { change in
                    let current = try self.destination(change.target.root, change.target.path)
                    guard current.bytes == change.replacement, current.anchor == change.target.anchor, current.resolved == change.target.resolved else { throw ThemeFailure("files changed after commit; reload not run") }
                    return current
                }
                let outcome = try await gate.allow(.init("Reload custom theme app", detail), peer: peer) { () async throws(ControlError) -> String in
                    do {
                        guard try self.state("bindings") == committedBindings,
                              try self.context() == revision,
                              try self.ledger().0 == committedLedger,
                              try ThemeFiles.read(root: intent.executable.root, path: intent.executable.path) == intent.executable,
                              try self.state("pending").bytes == nil else { throw ThemeFailure("stale reload authority after Allow") }
                        for target in committedFiles + plan.observations.filter({ $0.root == intent.binding.app }) {
                            guard try self.destination(target.root, target.path) == target else { throw ThemeFailure("files/app identity changed before reload; command not run") }
                        }
                        if let id = plan.packID { guard try self.store.load(id).revision == plan.revision else { throw ThemeFailure("stale pack before reload") } }
                        try self.fault("reload")
                        return try await self.reload(intent)
                    } catch { throw ControlError(.badValue, String(describing: error)) }
                }
                outcomes.append(.object(["binding": .string(intent.binding.id), "outcome": .string(outcome)]))
                clock.mark(intent.binding.id + " reload", .reload)
            } catch {
                outcomes.append(.object(["binding": .string(intent.binding.id), "outcome": .string((error as? ControlError)?.code == .denied ? "declined, so it did not run. Reload the app yourself to see it" : "failed: \(error). The theme is in place; reload the app yourself")]))
            }
        }
        result["reloads"] = .array(outcomes)
        return .object(result)
    }

    /// A commit's file write off the main thread, which runs the key tap (perf-round, Sven on combined-5: applying a theme
    /// stalled): staged, synced and renamed there, its target checked again just before the rename as it always has. The
    /// journal and the ledger go one at a time; the apps' files together. `busy` keeps every other mutation out meanwhile.
    private nonisolated static func offMain<T: Sendable>(_ write: @Sendable @escaping () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try write() }.value
    }

    /// Starts what `start` adds, then awaits every one, even after one fails or `start` throws, and throws the first
    /// failure: nothing a commit started is still running when recovery reads what it touched.
    private static func together(_ start: (inout [Task<Void, Error>]) async throws -> Void) async throws {
        var started: [Task<Void, Error>] = [], first: Error?
        do { try await start(&started) } catch { first = error }
        for task in started { do { try await task.value } catch { first = first ?? error } }
        if let first { throw first }
    }

    /// Ghostty's and btop's reloads, sent as soon as their files are written (theme-switch, Sven on combined-14: the apps
    /// changed at different moments); the result reads how each went. Ghostty's menu item, never its key (ADR 0001); colours
    /// reload in open windows (Ghostty's config docs).
    private struct Nudges {
        var ghostty: Task<Bool?, Never>?
        var btop: Task<Int, Never>?
    }
    private func nudge(_ plan: ThemePlan, clock: ThemeSwitchClock) -> Nudges {
        var nudges = Nudges()
        if plan.mutations.contains(where: { $0.target.root == binding.root }) {
            nudges.ghostty = Task { let reloaded = await effects.ghostty(); if reloaded != nil { clock.mark("Ghostty reload", .reload) }; return reloaded }
        }
        if plan.apps.contains(where: { app in app.kind == .btop && plan.mutations.contains { $0.target.root == app.root } }) {
            nudges.btop = Task { let count = await effects.btop(); if count > 0 { clock.mark("btop reload", .reload) }; return count }
        }
        return nudges
    }

    /// A switch Ghostex did not take whole: why, and what its settings were left as.
    private struct GhostexKept {
        enum Left { case whole, mixed, changed }
        let why: String, left: Left
        /// What the ledger holds instead of the switch's own: the earlier claims, and what Ghostex may hold or still save.
        let claims: [ThemeSettingClaim]
        /// The one plain line a person reads; `retry` is what sets it.
        func line(_ retry: String) -> String {
            switch left {
            case .whole: "Ghostex kept its old colours: it did not save the new ones. \(retry) again to retry."
            case .mixed: "Ghostex may show part of each theme: it did not save all the new colours. \(retry) again to finish."
            case .changed: "Ghostex's colours changed while the theme went in, so Pilot left them. \(retry) again to set them."
            }
        }
    }

    /// Ghostex's settings, one at a time (GhostexInterface.ordered), each confirmed by Ghostex against its saved settings.
    /// nil once every one is set and read back; else why not, with every one changed put back and the rest of the theme
    /// applied.
    private func writeGhostex(_ plan: ThemePlan, over old: [ThemeSettingClaim], clock: ThemeSwitchClock) async -> GhostexKept? {
        guard let ghostexColours else { return .init(why: "Ghostex is not bound", left: .whole, claims: old) }
        var writes = GhostexWrites(ghostex: ghostexColours, claims: old, turn: turn)
        do {
            for written in try await writes.run(GhostexInterface.ordered(plan.ghostex), fault: faultOffMain) {
                clock.mark("Ghostex", at: written)
            }
            return nil
        } catch {
            // Each one that took the theme goes back as recovery puts it back, the last first; one changed since, or that will
            // not go back, stays as it is and is named.
            writes.wayBack()
            let rows = await rollbackGhostex(plan.ghostex, &writes), done = rows.compactMap { $0.fields["rollback"]?.string }
            let left = Self.named(.object(["rows": .array(rows)]), "left")
            let whole = done.count == rows.count && done.allSatisfy { ["not needed", Self.putBack].contains($0) }
            return .init(why: String(describing: error) + (left.map { "; not put back: " + $0 } ?? ""),
                         left: whole ? .whole : left == nil && done.contains(Self.laterEditKept) ? .changed : .mixed,
                         claims: Self.claims(after: plan, over: old, rows: rows, unconfirmed: writes.unconfirmed))
        }
    }

    /// Whose each setting is after a switch Ghostex did not take whole. One put back, with nothing on its way, keeps the
    /// claim it had. Else its original is what the switch would have kept, with every value Pilot sent that may be there or
    /// still come.
    private static func claims(after plan: ThemePlan, over old: [ThemeSettingClaim], rows: [JSONValue], unconfirmed: [String: Set<String>]) -> [ThemeSettingClaim] {
        let settled = Set(rows.filter { $0.fields["left"] == nil && $0.fields["rollback"] != nil }.compactMap { $0.fields["ghostex"]?.string })
        return GhostexInterface.keys.compactMap { key in
            let prior = old.first { $0.key == key }
            guard let change = plan.ghostex.first(where: { $0.key == key }) else { return prior }
            let sent = (unconfirmed[key] ?? []).union(settled.contains(key) ? [] : [change.after])
            guard !sent.isEmpty else { return prior }
            return .init(key: key, original: (plan.ghostexClaims.first { $0.key == key } ?? prior)?.original ?? change.before, last: change.before, sent: sent.union(prior?.sent ?? []).sorted())
        }
    }

    /// One switch's writes to Ghostex, or their way back, all off the main thread (speed spec T7): its child processes and
    /// the steps between them never wait for the main thread, which the wallpapers hold. The switch is not over meanwhile, so
    /// no newer one is ever overwritten.
    private struct GhostexWrites {
        let ghostex: GhostexEffects
        /// The earlier claims: a value one of them sent and never saw saved is Pilot's own wherever it turns up.
        var claims: [ThemeSettingClaim] = []
        var turn: Turn?
        /// Each value sent and not seen saved after Ghostex's own wait, which may still land.
        private(set) var unconfirmed: [String: Set<String>] = [:]
        /// The one resend these writes share.
        private var resent = false
        /// The settings as last read after a slow write; nil while every write was confirmed.
        private var seen: [String: String]?

        init(ghostex: GhostexEffects, claims: [ThemeSettingClaim] = [], turn: Turn? = nil) { self.ghostex = ghostex; self.claims = claims; self.turn = turn }

        /// Whether this is an older switch's value, saved late.
        func late(_ key: String, _ value: String?) -> Bool { claims.contains { $0.key == key && $0.sentHolds(value) } }
        /// The way back has a resend of its own.
        mutating func wayBack() { resent = false; seen = nil }

        /// Sets them all and reads them back; answers when each was written. One an older switch's late save replaced
        /// meanwhile is set again, once.
        @concurrent mutating func run(_ changes: [(offset: Int, element: ThemeSettingMutation)], fault: @Sendable (String) throws -> Void) async throws -> [ContinuousClock.Instant] {
            var written: [ContinuousClock.Instant] = []
            for (index, change) in changes {
                try fault("ghostex:\(index)")
                try await set(change)
                written.append(.now)
            }
            let changes = changes.map(\.element), reset = changes.contains { GhostexInterface.resets($0.key, $0.after) }
            while let state = try await ghostex.read() {
                // A colour Ghostex resets, one Restore gives back, reads as Ghostex's default, and colourfulness with it.
                let wrong = changes.filter { state[$0.key] != $0.after && !(reset && (GhostexInterface.resets($0.key, $0.after) || GhostexInterface.numbers.contains($0.key))) }
                if wrong.isEmpty { return written }
                guard !resent, turn?.superseded != true, wrong.allSatisfy({ late($0.key, state[$0.key]) }) else { break }
                resent = true
                for change in wrong { try await set(change) }
            }
            throw ThemeFailure("Ghostex colours not verified")
        }

        /// One setting written. One Ghostex did not confirm in its 3 s is read again: saved by now counts, and one still as it
        /// was, or holding an older switch's, is sent once more unless a newer pick waits. Anything else there is the person's,
        /// and so is a later setting that read shows changed.
        mutating func set(_ change: ThemeSettingMutation) async throws {
            let (key, after) = (change.key, change.after)
            func ours(_ value: String?) -> Bool { value == change.before || late(key, value) }
            if let seen, seen[key] != after, !ours(seen[key]) { throw ThemeFailure("\(GhostexInterface.names[key] ?? key) changed meanwhile") }
            while true {
                do { return try await ghostex.write(key, after) } catch {
                    seen = try? await ghostex.read()
                    let saved = seen?[key]
                    if saved == after || (GhostexInterface.resets(key, after) && saved != nil && saved != change.before) { return }
                    unconfirmed[key, default: []].insert(after)
                    guard !resent, turn?.superseded != true, ours(saved) else { throw error }
                    resent = true
                }
            }
        }
    }

    /// The effects that wait on another app (macOS's mode, Ghostex) and the file writes are awaited off the main thread;
    /// every check, the wallpaper and Pilot's own look run on it.
    private func commit(_ plan: ThemePlan, ownership: ThemeAppearanceOwnership?, appearance: ThemeAppearanceMutation?, clock: ThemeSwitchClock,
                        cover pressed: Cover? = nil) async throws -> JSONValue {
        var (oldFile, old) = try ledger()
        if plan.mutations.isEmpty && plan.wallpapers.isEmpty && plan.keptWallpapers.isEmpty && plan.heldWallpapers.isEmpty && appearance == nil && old.claims.isEmpty && plan.ghostex.isEmpty && plan.ghostexClaims == (old.ghostexSettings ?? []) { return .object(["status": .string("unchanged"), "files": .string("unchanged"), "refresh": .string("not needed"), "warning": .string(plan.warnings.joined(separator: "; "))]) }
        // Files that moved or were changed outside Pilot, and wallpaper claims on a screen with a new UUID: their claims as the
        // plan read them are recorded first, and each part changed outside Pilot is copied, so the journal's before-ledger
        // says what the files and screens hold and nothing of theirs is lost.
        var saved: [String] = []
        if !plan.takenFiles.isEmpty || plan.rekeyedWallpapers != nil {
            old.claims = old.claims.map { claim in plan.takenFiles.first { $0.identity == claim.identity } ?? claim }
            if let moved = plan.rekeyedWallpapers { old.wallpapers = moved }
            try validate(old)
            saved = try backUp(plan.backups)
            try fault("taken")
            oldFile = try ThemeFiles.write(ThemeDigest.encoded(old), over: oldFile)
        }
        try validateComposition(plan.mutations, claims: old.claims)
        var next = old; next.epoch += 1; next.selected = plan.selection; next.appearance = ownership
        next.claims = plan.packID == nil ? [] : plan.mutations.filter { $0.release != true }.map { change in
            let prior = old.claims.first { same($0, change.target, change.selector) }
            var claim = ThemeClaim(root: change.target.root, path: change.target.path, resolved: change.target.resolved,
                              anchor: change.target.anchor, selector: change.selector,
                              original: prior == nil ? change.before : prior!.original, last: change.after, codec: 1,
                              originalFileAbsent: prior?.originalFileAbsent ?? (change.target.bytes == nil))
            claim.bindingID = change.bindingID
            return claim
        }
        next.claims += plan.heldClaims
        let wallpaperClaims = plan.wallpapers.filter { !$0.release }.map { change in
            ThemeWallpaperClaim(target: change.target, original: plan.keptWallpapers.contains(change.target) ? change.before : old.wallpapers?.first { $0.target == change.target }?.original ?? change.before, last: change.after,
                                identity: plan.wallpaperState?.displays.first { .display($0.id) == change.target }?.identity)
        }
        let claimed = wallpaperClaims + plan.heldWallpapers
        next.wallpapers = claimed.isEmpty ? nil : claimed
        next.ghostexSettings = plan.ghostexClaims.isEmpty ? nil : plan.ghostexClaims
        if next.claims.isEmpty && next.wallpapers == nil && next.appearance == nil { next.selected = nil }  // Everything it owned has gone.
        var nextBytes = try ThemeDigest.encoded(next)
        let before = oldFile.bytes
        func journal(_ after: Data, ghostex: [ThemeSettingMutation]) throws -> Data {
            try ThemeDigest.encoded(ThemeJournal(schema: 1, beforeLedger: before, afterLedger: after, mutations: plan.mutations, wallpapers: plan.wallpapers.isEmpty ? nil : plan.wallpapers, appearance: appearance, ghostexSettings: ghostex.isEmpty ? nil : ghostex, keptWallpapers: plan.keptWallpapers.isEmpty ? nil : plan.keptWallpapers,
                                                 keptLook: plan.keptLook.isEmpty ? nil : plan.keptLook))
        }
        let pending = try state("pending"), journalBytes = try journal(nextBytes, ghostex: plan.ghostex)
        try fault("journal")
        _ = try await Self.offMain { try ThemeFiles.write(journalBytes, over: pending) }
        clock.mark("journal", .step)
        // The new pictures painted now, with the apps, as macOS takes 0.9 to 3.3 s to show its own (WallpaperCover); a press
        // painted its pack's at the pick and keeps that cover while it is up and the plan sets the same.
        let covered = plan.wallpapers.compactMap { change -> (display: String, path: String)? in
            guard case .display(let id) = change.target, case .image(let path?) = change.after, change.before != change.after else { return nil }
            return (id, path)
        }
        let cover = pressed ?? Cover()
        let same = cover.pictures.elementsEqual(covered, by: { $0.display == $1.display && $0.path == $1.path })
        if !same || cover.generation != paintedLast {
            if !same, cover.generation != nil {
                SpeedCounts.add("cover repaints")
                looklog.error("theme switch: the pictures painted at the pick are not the plan's; painted again")
            }
            uncover(cover, applied: false)  // A newer pick's cover took its place, or it shows other pictures.
            paint(covered, as: cover)
            if cover.generation != nil { clock.mark("cover asked", .step) }
        }
        defer { uncover(cover, applied: false) }
        var recovered: JSONValue?
        var warning: String?
        var nudges = Nudges()
        // Ghostex's settings go out now, off the main thread, while the rest of the switch runs (speed spec T7); a failure
        // below waits for them before recovery reads what they touched.
        let earlier = old.ghostexSettings ?? []
        let ghostexWrite = plan.ghostex.isEmpty ? nil : Task { await self.writeGhostex(plan, over: earlier, clock: clock) }
        var ghostexKept: GhostexKept?
        do {
            // Pilot's own parts first (its window took the colours at the pick), with nothing awaited since this read; macOS's
            // mode later. A stop between leaves the theme's parts with the old mode, the one in-between state recovery accepts
            // (review 3, blocker 1).
            if let appearance {
                try fault("native")
                guard try native?.read() == appearance.before else { throw ThemeFailure("later personal appearance edit") }
                try native!.write(appearance.after)
                clock.mark("Pilot look")
                var parts = appearance.after; parts.dark = appearance.before.dark
                guard try native?.read() == parts else { throw ThemeFailure("native appearance not verified") }
                try fault("after-native")
            }
            // Every app's files in one batch off the main thread, each checked again just before its rename; then Ghostty and
            // btop are nudged, while macOS's mode and Ghostex still change, so every app changes together.
            let files = uniqueResources(plan.mutations)
            try await Self.together { started in
                for (i, change) in files.enumerated() {
                    try fault("write:\(i)")
                    let (bytes, target, leaf, name) = (change.replacement, change.target, linked(change.target.root, change.target.path), app(change.target.root, in: plan).name)
                    started.append(Task {
                        _ = try await Self.offMain { try ThemeFiles.write(bytes, over: target, linkedLeaf: leaf) }
                        clock.mark(name)
                    })
                }
            }
            clock.mark("files", .step)
            for i in files.indices { try fault("after-write:\(i)") }
            if !files.isEmpty { nudges = nudge(plan, clock: clock) }
            // macOS's mode waits on another app: it goes out off the main thread and is awaited after the wallpapers, with
            // Ghostex's settings, which go one at a time (writeGhostex); one Ghostex does not confirm keeps Ghostex as it was
            // while the rest of the theme applies.
            let dark = appearance.flatMap { change in change.mode == true && change.before.dark != change.after.dark && native!.mode != nil ? change.after.dark : nil }
            try await Self.together { started in
                if let dark { started.append(Task { try await self.switchMode(dark); clock.mark("macOS mode") }) }
                for (index, change) in plan.wallpapers.enumerated() {
                    await Task.yield()  // What waits for the main thread goes before each screen holds it.
                    try fault("wallpaper:\(index)")
                    try writeWallpaper(change)
                    clock.mark("wallpaper")
                    try fault("after-wallpaper:\(index)")
                }
                clock.mark("wallpapers", .step)
            }
            if let appearance {
                if dark != nil { try fault("after-mode") }
                // After the mode wait only the owned parts count: an edit to a part the theme leaves alone is the person's.
                guard try appearance.matches(native!.read(), appearance.after) else { throw ThemeFailure("native appearance not verified") }
            }
            ghostexKept = await ghostexWrite?.value
            for index in plan.ghostex.indices { try fault("after-ghostex:\(index)") }
            if let ghostexKept {
                // The theme does not claim Ghostex: the ledger keeps its earlier Ghostex claims and what may be left there,
                // and the journal says so before the ledger is written, so a stop between recovers to this.
                next.ghostexSettings = ghostexKept.claims.isEmpty ? nil : ghostexKept.claims
                nextBytes = try ThemeDigest.encoded(next)
                let keptBytes = try journal(nextBytes, ghostex: []), written = try state("pending")
                _ = try await Self.offMain { try ThemeFiles.write(keptBytes, over: written) }
            }
            try fault("ledger")
            let (ledgerFile, ledgerBytes) = (oldFile, nextBytes)
            _ = try await Self.offMain { try ThemeFiles.write(ledgerBytes, over: ledgerFile) }
            clock.mark("ledger", .step)
            try fault("after-ledger")
            try fault("cleanup")
            let written = try state("pending")
            _ = try await Self.offMain { try ThemeFiles.write(nil, over: written) }
            try fault("after-cleanup")
        } catch {
            let reason = String(describing: error)
            // Ghostex's writes finish before recovery reads what they touched.
            _ = await ghostexWrite?.value
            var recovery = try recover()
            if let rest = await finishDue() { recovery = rest }
            Self.logRecovery("after a failed change", recovery)
            var verified = false, failure = reason
            if try ledger().0.bytes == nextBytes {
                do {
                    let targets = try uniqueResources(plan.mutations).map { try destination($0.target.root, $0.target.path) }
                    try checkDestinations(targets, legacy: protectedLegacy(ghostty: plan.observations.contains { $0.root == binding.root }, files: !plan.mutations.isEmpty))
                    verified = try plan.mutations.allSatisfy { change in
                        let current = targets.first { $0.root == change.target.root && $0.path == change.target.path }!
                        let owned = try ThemeRegions.owned(change.selector, in: current.bytes)
                        return current.anchor == change.target.anchor && current.resolved == change.target.resolved && owned == change.after && preservesExistence(current.bytes, of: change.replacement) && ThemeRegions.preservesContainer(change.selector, in: current.bytes, of: change.replacement)
                    }
                    if verified { verified = try plan.wallpapers.allSatisfy { try wallpaper?.value($0.target) == $0.after } }
                    if verified, let appearance { verified = try native?.read() == appearance.after }
                } catch { failure += "; commit verification: \(error)" }
            }
            guard verified else {
                // Nudged before the failure put the files back: nudged again, so they show what the files hold.
                if let ghostty = nudges.ghostty { _ = await ghostty.value; _ = await effects.ghostty() }
                if let btop = nudges.btop { _ = await btop.value; _ = await effects.btop() }
                return .object(["status": .string("failed"), "files": .string("see recovery"), "error": .string(failure), "recovery": recovery, "refresh": .string("not attempted"), "wallpaper": .string("see recovery")])
            }
            recovered = recovery; warning = reason
        }
        uncover(cover, applied: true)  // The new pictures are what the screens hold: the cover goes once macOS shows them.
        if native == nil { effects.appearance(plan.selection) }
        var result: [String: JSONValue] = ["status": .string(plan.packID == nil ? "restored" : "applied"), "files": .string("verified"), "epoch": .number(Double(next.epoch))]
        let words = review(plan, appearance: appearance)
        // A Ghostex kept as it was is not among the apps changed, and says so first (Sven's coordinator, 2026-12-01).
        result["changed"] = .array(words.short.filter { ghostexKept == nil || $0 != "Ghostex" }.map(JSONValue.string))
        var steps = words.next
        if let ghostexKept {
            // A newer pick waiting sets Ghostex next: nothing for the person to do.
            if turn?.superseded != true {
                let line = ghostexKept.line(plan.packID == nil ? "Restore the default" : "Apply the theme")
                steps.insert(line, at: 0)
                result["ghostexLine"] = .string(line)
            }
            let said = "\(ghostexKept.left == .whole ? "kept as it was" : "left part way"): \(ghostexKept.why)"
            result["ghostex"] = .string(said); clock.note("Ghostex \(said)")
        }
        result["next"] = .array(steps.map(JSONValue.string))
        result["changes"] = .array(words.entries.map { .string($0.name) })  // Shown after a press: what changed, row by row.
        result["kept"] = .array(keptWords(plan, done: true, appearance: appearance).map(JSONValue.string))
        if !saved.isEmpty { result["backups"] = .array(saved.map(JSONValue.string)) }
        result["wallpaper"] = .string(plan.wallpapers.isEmpty ? "unchanged" : "assignments verified; " + effects.kind)
        result["warning"] = .string(plan.warnings.joined(separator: "; "))
        if let recovered { result["recovery"] = recovered }
        if let warning { result["warning"] = .string(warning + "; " + plan.warnings.joined(separator: "; ")) }
        do { try fault("effect"); result["refresh"] = .string(try effects.refresh()) }
        catch { result["refresh"] = .string("failed: \(error); reload needed"); result["rollback"] = .string("not attempted; files committed") }
        if let ghostty = nudges.ghostty {
            switch await ghostty.value {
            case true?: result["ghostty"] = .string("reloaded")
            case nil: result["ghostty"] = .string("not running; it reads the theme when it opens")
            case false?:
                result["ghostty"] = .string("no Reload Configuration menu item")
                result["next"] = .array([.string("Press Cmd+Shift+, in Ghostty to see the theme. Pilot couldn't find the menu item that does it.")] + (result["next"].flatMap { if case .array(let rows) = $0 { rows } else { nil } } ?? []))
            }
        }
        if let btop = nudges.btop {
            let count = await btop.value
            result["btop"] = .string(count > 0 ? "reloaded \(count) running" : "not running; it reads the theme when it starts")
        }
        return .object(result)
    }

    /// Where a part changed outside Pilot is copied before Pilot writes over it: beside the ledger's folder, one folder per
    /// Apply or Restore, each file under its own path. Only Pilot's part is copied, never the rest of the file.
    var backupRoot: String { URL(fileURLWithPath: stateRoot).deletingLastPathComponent().appending(path: "backups").path }
    private func backUp(_ claims: [ThemeClaim]) throws -> [String] {
        guard !claims.isEmpty else { return [] }
        let stamp = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: true).timeSeparator(.omitted))
        let folder = URL(fileURLWithPath: backupRoot).appending(path: stamp), files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return try claims.map { claim in
            let url = folder.appending(path: String(claim.resolved.drop { $0 == "/" }))
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard files.createFile(atPath: url.path, contents: claim.last, attributes: [.posixPermissions: 0o600]) else { throw ThemeFailure("cannot save a copy of \(claim.resolved) before writing it") }
            return url.path
        }
    }

    private func uniqueResources(_ mutations: [ThemeMutation]) -> [ThemeMutation] {
        var seen = Set<String>()
        return mutations.filter { seen.insert(resource($0.target)).inserted }
    }

    /// Both Apply and recovery derive the whole resource from the saved bytes and owned selectors.
    /// A journal's replacement never grants authority over unrelated snapshot bytes.
    private func composedResource(_ changes: [ThemeMutation], claims: [ThemeClaim]) throws -> Data? {
        guard let first = changes.first else { throw ThemeFailure("empty resource composition") }
        var bytes = first.target.bytes
        for change in changes {
            guard change.target == first.target,
                  try ThemeRegions.owned(change.selector, in: first.target.bytes) == change.before else {
                throw ThemeFailure("inconsistent resource snapshot/owned before state")
            }
            bytes = try ThemeRegions.replacing(change.selector, in: bytes, with: change.after)
            if change.release == true, let prior = claims.first(where: { same($0, change.target, change.selector) }), prior.originalFileAbsent {
                if case .block = change.selector, bytes?.isEmpty == true { bytes = nil }
                if case .jsonMembership = change.selector, bytes == Data("{}".utf8) { bytes = nil }
                if case .jsonValue = change.selector, ThemeRegions.emptyObject(bytes) { bytes = nil }
            }
        }
        return bytes
    }

    private func validateComposition(_ mutations: [ThemeMutation], claims: [ThemeClaim]) throws {
        for first in uniqueResources(mutations) {
            let group = mutations.filter { resource($0.target) == resource(first.target) }
            let expected = try composedResource(group, claims: claims)
            guard group.allSatisfy({ $0.replacement == expected }) else {
                throw ThemeFailure("inconsistent resource before/after composition")
            }
        }
    }

    /// Later nonempty unrelated bytes may keep a resource alive, but empty never substitutes for absent.
    private func preservesExistence(_ bytes: Data?, of expected: Data?) -> Bool {
        expected == nil ? bytes?.isEmpty != true : bytes != nil
    }

    /// Reconcile a durable pending journal. Rollback only regions still matching this operation, never unrelated bytes.
    /// What recovery owes and never waits for itself: macOS's mode and Ghostex's colours, each a child process awaited
    /// off the main thread here, Ghostex first, the mode before the rest; then recovery runs again to finish. Launch starts
    /// it without waiting; a failed Apply or Restore waits for it.
    @discardableResult func finishDue() async -> JSONValue? {
        guard modeDue != nil || ghostexDue != nil else { return nil }
        let dark = modeDue, ghostex = ghostexDue
        modeDue = nil; ghostexDue = nil
        var settled: [JSONValue]?
        if let ghostex, let ghostexColours {
            var writes = GhostexWrites(ghostex: ghostexColours)
            settled = await rollbackGhostex(ghostex, &writes)
        }
        // A mode that did not switch back is the person's too: the pass below keeps Pilot's look as it is.
        var modeFailure: Error?
        if let dark { do { try await switchMode(dark) } catch { modeFailure = error } }
        do { return try recover(ghostex: settled, modeFailure: modeFailure) }
        catch { return .object(["status": .string("recovery retained"), "journal": .string("retained: unreadable: \(error)")]) }
    }
    func recoverAtLaunch() throws -> JSONValue {
        let result = try recoverLogged("at launch")
        if modeDue != nil || ghostexDue != nil {
            recovering = Task { let rest = await finishDue() ?? result; Self.logRecovery("at launch", rest); recovering = nil; return rest }
        }
        settleLater()
        return result
    }

    /// A row recovery leaves as it found it: set since the change, so the person's, and it never holds the journal.
    static let laterEditKept = "not attempted; changed since, so it stays yours"
    /// A Ghostex setting recovery put back.
    static let putBack = "attempted; verified"
    /// Launch's recovery while it waits on Ghostex or macOS's mode; a plan waits for it rather than recovering twice.
    private var recovering: Task<JSONValue, Never>?

    /// recover(), logged as `theme recovery <when>: …` unless it waits on Ghostex or macOS's mode (finishDue logs that).
    private func recoverLogged(_ when: String) throws -> JSONValue {
        do {
            let result = try recover()
            if modeDue == nil && ghostexDue == nil { Self.logRecovery(when, result) }
            return result
        } catch {
            looklog.notice("theme recovery \(when, privacy: .public): refused: \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    /// A journal a failed or interrupted change left is recovered again before a plan, so it never blocks every later Apply
    /// until a restart (Sven, build 3362: "theme still reverts"); one that still cannot finish refuses with what holds it.
    private func settlePending() async throws {
        // The settings process never recovers (production()); its press is the main app's, which does.
        guard !PilotFolder.readOnly else { return }
        if let recovering { _ = await recovering.value }
        guard try state("pending").bytes != nil else { return }
        guard !busy else { throw ThemeFailure("theme mutation already waiting/running") }
        busy = true; defer { busy = false }
        func refused(_ why: String) -> ThemeFailure {
            ThemeFailure("An earlier theme change could not be put back (\(why)). Pilot changes nothing until that works. It tries again the next time you press Apply.")
        }
        var result: JSONValue
        do { result = try recoverLogged("before a plan") } catch { throw refused(String(describing: error)) }
        if let rest = await finishDue() { result = rest; Self.logRecovery("before a plan", rest) }
        guard result.fields["journal"]?.string == "cleared" else { throw refused(Self.held(result)) }
    }

    /// What still holds a journal: the rows waiting on Ghostex or macOS's mode, else why its removal failed.
    static func held(_ result: JSONValue) -> String {
        named(result, "holds") ?? result.fields["journal"]?.string ?? "unknown"
    }
    /// The rows marked `flag` (`holds`, `left`), as Details reads them; nil when none is.
    static func named(_ result: JSONValue, _ flag: String) -> String? {
        let rows = (result.fields["rows"] ?? .null).items.filter { $0.fields[flag] == .bool(true) }
        return rows.isEmpty ? nil : rows.map(recoveryRow).joined(separator: "; ")
    }
    /// One recovery row as a person reads it: what it is, then what recovery did.
    static func recoveryRow(_ row: JSONValue) -> String {
        let fields = row.fields
        guard let rollback = fields["rollback"]?.string else {
            return "\(fields["native"] != nil ? "Pilot's look" : "Ghostex"): \((fields["native"] ?? fields["ghostex"])?.string ?? "no answer")"
        }
        return "\((fields["path"] ?? fields["wallpaper"] ?? fields["ghostex"] ?? fields["journal"] ?? fields["native"])?.string ?? "Pilot"): \(rollback)"
    }
    /// A recovery's status and the journal's end, with what holds it or what was left as the person's: the `theme switch:`
    /// and `theme recovery` lines ("kept as yours; journal cleared; left …", Sven, W112 Q444).
    static func recoveryWords(_ result: JSONValue) -> String {
        let status = result.fields["status"]?.string ?? "unknown"
        var words = "\(status); journal \(result.fields["journal"]?.string ?? "retained")"
        if status == "recovery retained" { words += "; held by \(held(result))" }
        if let left = named(result, "left") { words += "; left \(left)" }
        return words
    }

    private static func logRecovery(_ when: String, _ result: JSONValue) {
        guard result.fields["status"]?.string != "clean" else { return }
        looklog.notice("theme recovery \(when, privacy: .public): \(recoveryWords(result), privacy: .public)")
    }
    /// macOS's mode, awaited off the main thread. A switch that throws yet lands late counts: the mode is read once more.
    private func switchMode(_ dark: Bool) async throws {
        do { try await native!.mode!(dark) }
        catch { guard try native!.read().dark == dark else { throw error } }
    }

    /// Throws only when the ledger or the journal file cannot be read at all. Anything recovery cannot finish is the person's
    /// (Sven, W112 Q444): left exactly as it is, nothing more written for it, and the journal cleared; a journal it cannot
    /// read or trust (corrupt, a display or target gone, a ledger that matches neither side) is left whole, nothing written.
    /// Only Ghostex or macOS's mode still owed keeps it, until finishDue runs this again.
    @discardableResult func recover(ghostex settled: [JSONValue]? = nil, modeFailure: Error? = nil) throws -> JSONValue {
        modeDue = nil; ghostexDue = nil
        let (currentLedger, record) = try ledger()
        let pending = try state("pending")
        guard let bytes = pending.bytes else {
            if native == nil { effects.appearance(record.selected) }
            return .object(["status": .string("clean")])
        }
        do { return try reconcile(bytes, pending: pending, ledger: currentLedger, record: record, settled: settled, modeFailure: modeFailure) }
        catch {
            if native == nil { effects.appearance(record.selected) }
            return endJournal(pending, rows: [Self.left("journal", "pending.json", error)], committed: false)
        }
    }

    /// A part recovery could not finish, kept as the person's: what it is, and why.
    static func left(_ key: String, _ name: String, _ why: Error) -> JSONValue {
        .object([key: .string(name), "rollback": .string("kept as yours, as it is: \(why)"), "left": .bool(true)])
    }

    /// The journal's end: kept while a row still waits on Ghostex or macOS's mode, else cleared.
    private func endJournal(_ pending: ThemeSnapshot, rows: [JSONValue], committed: Bool) -> JSONValue {
        let waits = rows.contains { $0.fields["holds"] == .bool(true) }, left = rows.contains { $0.fields["left"] == .bool(true) }
        var cleanup = "retained"
        if !waits {
            do { try fault("recovery-cleanup"); _ = try ThemeFiles.write(nil, over: pending); cleanup = "cleared" }
            catch { cleanup = "retained: \(error)" }
        }
        let status = waits ? "recovery retained" : left ? "kept as yours" : committed ? "committed verified" : "rollback verified"
        return .object(["status": .string(status), "rows": .array(rows), "journal": .string(cleanup), "refresh": .string("unverified; reload needed; recovery executes no refresh")])
    }

    private func reconcile(_ bytes: Data, pending: ThemeSnapshot, ledger currentLedger: ThemeSnapshot, record: ThemeLedger, settled: [JSONValue]?,
                           modeFailure: Error?) throws -> JSONValue {
        let journal = try JSONDecoder().decode(ThemeJournal.self, from: bytes)
        guard journal.schema == 1, (!journal.mutations.isEmpty || !(journal.wallpapers ?? []).isEmpty || journal.appearance != nil || !(journal.ghostexSettings ?? []).isEmpty
                                    || !(journal.keptWallpapers ?? []).isEmpty || !(journal.keptFiles ?? []).isEmpty || !(journal.keptLook ?? []).isEmpty),
              (journal.ghostexSettings ?? []).allSatisfy({ GhostexInterface.valid(key: $0.key, values: [$0.before, $0.after]) }),
              journal.mutations.allSatisfy({ validSelector($0.selector, root: $0.target.root, path: $0.target.path) }),
              Set(journal.mutations.map { resource($0.target) + ":" + ((try? ThemeDigest.encoded($0.selector)).map(ThemeDigest.of) ?? "invalid") }).count == journal.mutations.count else { throw ThemeFailure("corrupt recovery journal") }
        try validateOverlaps(journal.mutations.map { ($0.target.root, $0.target.path, $0.selector) })
        for bytes in [journal.beforeLedger, journal.afterLedger].compactMap({ $0 }) { try validate(ThemeLedger.decode(bytes)) }
        let beforeClaims = try journal.beforeLedger.map(ThemeLedger.decode)?.claims ?? []
        let afterClaims = try journal.afterLedger.map(ThemeLedger.decode)?.claims ?? []
        let custom = try selection().custom ?? []
        for change in journal.mutations where custom.contains(where: { $0.root == change.target.root && $0.path == change.target.path }) {
            guard let id = change.bindingID, custom.contains(where: { $0.id == id && $0.root == change.target.root && $0.path == change.target.path }) else { throw ThemeFailure("unbound custom recovery identity") }
            let before = beforeClaims.first { same($0, change.target, change.selector) && $0.bindingID == id }
            let after = afterClaims.first { same($0, change.target, change.selector) && $0.bindingID == id }
            if change.release == true {
                guard let before, after == nil, ThemeRegions.sameMeaning(change.selector, change.before, before.last), change.after == before.original else { throw ThemeFailure("inconsistent custom release journal") }
            } else {
                guard let after, after.last == change.after, after.original == (before == nil ? change.before : before!.original),
                      before == nil || ThemeRegions.sameMeaning(change.selector, change.before, before!.last) else { throw ThemeFailure("inconsistent custom original/last journal") }
            }
        }
        try validateWallpaperJournal(journal)
        try validateAppearanceJournal(journal)
        try ThemeLedger.validateNativeFields(bytes, appearance: journal.appearance.map { try ThemeDigest.encoded($0) })
        let resources = uniqueResources(journal.mutations)
        try validateComposition(journal.mutations, claims: beforeClaims)
        let committed = currentLedger.bytes == journal.afterLedger
        guard committed || currentLedger.bytes == journal.beforeLedger else { throw ThemeFailure("recovery ledger conflict: the ledger matches neither side of the change") }
        // No appearance effect precedes validation of every embedded authority record.
        if native == nil { effects.appearance(record.selected) }
        let ghostty = (beforeClaims + afterClaims).contains { $0.root == binding.root } || resources.contains { $0.target.root == binding.root }
        let legacy = try protectedLegacy(ghostty: ghostty, files: !resources.isEmpty)
        // Targets that alias each other or a protected file refuse the whole journal; one moved or gone is its own row's.
        try checkDestinations(resources.compactMap { try? destination($0.target.root, $0.target.path) }, legacy: legacy)
        var rows: [JSONValue] = []
        for (i, change) in journal.mutations.enumerated().reversed() {
            do {
                // A journal cannot add destination authority, even if damaged or edited.
                guard validSelector(change.selector, root: change.target.root, path: change.target.path) else { throw ThemeFailure("unsafe journal destination") }
                let current = try destination(change.target.root, change.target.path)
                try checkDestinations([current], legacy: legacy)
                guard anchored(change.target.anchor, current), current.resolved == change.target.resolved else { throw ThemeFailure("target identity conflict") }
                let owned = try ThemeRegions.owned(change.selector, in: current.bytes)
                // Pilot's part edited since, to neither the before nor the after: the person's, kept as it is; the ledger the
                // journal settles on reads it as changed outside Pilot at the next plan, as any edit after an Apply.
                if owned != change.after && (committed || owned != change.before) {
                    rows.append(.object(["path": .string(current.root + "/" + current.path), "rollback": .string(Self.laterEditKept)]))
                } else if committed {
                    guard preservesExistence(current.bytes, of: change.replacement) && ThemeRegions.preservesContainer(change.selector, in: current.bytes, of: change.replacement) else { throw ThemeFailure("committed target changed") }
                    rows.append(.object(["path": .string(current.root + "/" + current.path), "rollback": .string("not attempted; committed state verified")]))
                } else if owned == change.before {
                    guard preservesExistence(current.bytes, of: change.target.bytes) && ThemeRegions.preservesContainer(change.selector, in: current.bytes, of: change.target.bytes) else { throw ThemeFailure("pre-state resource existence changed") }
                    rows.append(.object(["path": .string(current.root + "/" + current.path), "rollback": .string("not needed; pre-state verified")]))
                } else {
                    if case .block = change.selector, owned == nil, change.before != nil, current.bytes != change.replacement {
                        throw ThemeFailure("absent block placement changed")
                    }
                    try fault("rollback:\(i)")
                    var restore = try ThemeRegions.replacing(change.selector, in: current.bytes, with: change.before)
                    let singleSelector = journal.mutations.filter { resource($0.target) == resource(change.target) }.count == 1
                    if current.bytes == change.replacement, singleSelector { restore = change.target.bytes }
                    let restored = try replace(restore, over: current)
                    guard try ThemeRegions.owned(change.selector, in: restored.bytes) == change.before,
                          preservesExistence(restored.bytes, of: change.target.bytes) && ThemeRegions.preservesContainer(change.selector, in: restored.bytes, of: change.target.bytes) else { throw ThemeFailure("rollback owned region/resource existence not verified") }
                    rows.append(.object(["path": .string(current.root + "/" + current.path), "rollback": .string("attempted; verified")]))
                }
            } catch { rows.append(Self.left("path", change.target.root + "/" + change.target.path, error)) }
        }
        rows += recoverWallpapers(journal.wallpapers ?? [], committed: committed)
        rows += recoverGhostex(journal.ghostexSettings ?? [], committed: committed, settled: settled)
        if let change = journal.appearance {
            do {
                let current = try native!.read()
                // macOS's mode goes back first, on its own, awaited off the main thread (finishDue); this pass then puts back the rest.
                var reached = change.after
                if !committed, current.dark == change.before.dark { reached.dark = current.dark }
                // A look picked since is the person's, kept as the files' are.
                let verified: JSONValue = .object(["native": .string("verified; personal items and fonts untouched")])
                if !change.matches(current, reached) && (committed || !change.matches(current, change.before)) {
                    rows.append(.object(["native": .string(Self.laterEditKept)]))
                } else if !committed && !change.matches(current, change.before) {
                    try fault("native-rollback")
                    if change.mode == true, let dark = change.before.dark, current.dark != dark, native!.mode != nil {
                        if let modeFailure { throw ThemeFailure("macOS did not switch back to \(dark ? "Dark" : "Light") mode: \(modeFailure)") }
                        modeDue = dark
                        rows.append(.object(["native": .string("macOS switching back to \(dark ? "Dark" : "Light") mode; the rest follows"), "holds": .bool(true)]))
                    } else {
                        try native!.write(change.merging(change.before, into: current))
                        guard try change.matches(native!.read(), change.before) else { throw ThemeFailure("native rollback not verified") }
                        rows.append(verified)
                    }
                } else { rows.append(verified) }
            } catch { rows.append(Self.left("native", "Pilot's look", error)) }
        }
        return endJournal(pending, rows: rows, committed: committed)
    }
}

/// Separate composition, called before Engine, live settings, Keychain or production registration.
struct ThemeFixture: Decodable {
    let root, packs, writablePacks, state, socket, effects, control: String
    let binding: ThemeBinding
    let zed: ThemeBinding?
    let zedOptOut: Bool?
    let obsidian: [ThemeBinding]?
    let obsidianOptOut: Bool?
    let detectHome: String?
    let cursorIsMacOS: Bool?
    let ghostexSettings: String?
    let factoryPacks, wallpaperState, cursorRoot, nativeState: String?
    let wallpaperBindings: [String]?
    let nativeBaseline: ThemeNativeAppearance?
    let custom: [ThemeMappingBinding]?
    /// A catalogue/ folder inside the root a shipped pack's pictures are fetched from (ShippedWallpapers), into
    /// <root>/wallpapers; nil fetches none.
    let catalogue: String?

    @MainActor static func serve(_ manifest: String) async throws {
        let env = ProcessInfo.processInfo.environment
        guard !env.keys.contains(where: { $0.hasPrefix("PILOT_SANDBOX") }), env["CFFIXED_USER_HOME"] == nil,
              env["PILOT_LIVE"] == nil, env["PILOT_FOCUS"] == nil else { throw ThemeFailure("incompatible fixture environment") }
        let manifestBytes = try Data(contentsOf: URL(fileURLWithPath: manifest))
        let config = try JSONDecoder().decode(Self.self, from: manifestBytes)
        try ThemeLedger.validateFields(manifestBytes, field: "custom", encoded: config.custom.map { try ThemeDigest.encoded($0) })
        guard config.root.hasPrefix("/"), URL(fileURLWithPath: config.root).resolvingSymlinksInPath().path == config.root,
              config.effects == "recording", config.socket.utf8.count < 100,
              URL(fileURLWithPath: config.socket).resolvingSymlinksInPath().path == config.socket,
              ![config.packs, config.writablePacks, config.state, config.binding.root].contains(where: { config.socket.hasPrefix($0 + "/") }),
              config.socket != config.control, config.socket != manifest,
              [config.packs, config.writablePacks, config.state, config.socket, config.control, config.binding.root].allSatisfy({ $0.hasPrefix(config.root + "/") }),
              config.packs != config.state, config.binding.root != config.state,
              ThemeFiles.relative(config.binding.config), ThemeFiles.relative(config.binding.generated) else { throw ThemeFailure("fixture requires explicit isolated roots/binding/private socket/recording effects") }
        if let zed = config.zed {
            guard zed.root.hasPrefix(config.root + "/"), !config.socket.hasPrefix(zed.root + "/"), zed.config == "settings.json", zed.generated == "themes/pilot-theme.json" else { throw ThemeFailure("unsafe fixture Zed binding") }
        }
        for vault in config.obsidian ?? [] {
            let configDir = String(vault.config.dropLast("/appearance.json".count))
            guard try ObsidianThemeAdapter.binding(root: vault.root, configDir: configDir) == vault,
                  vault.root.hasPrefix(config.root + "/"), !config.socket.hasPrefix(vault.root + "/") else { throw ThemeFailure("unsafe fixture Obsidian binding") }
        }
        if let home = config.detectHome { guard home.hasPrefix(config.root + "/") else { throw ThemeFailure("unsafe fixture detection home") } }
        for directory in [config.packs, config.writablePacks, config.state, config.binding.root] + [config.zed?.root, config.detectHome].compactMap({ $0 }) + (config.obsidian ?? []).map(\.root) {
            guard URL(fileURLWithPath: directory).resolvingSymlinksInPath().path == directory else { throw ThemeFailure("fixture root symlink") }
        }
        for path in [config.factoryPacks, config.wallpaperState, config.cursorRoot, config.nativeState, config.catalogue].compactMap({ $0 }) {
            guard path.hasPrefix(config.root + "/"), URL(fileURLWithPath: path).resolvingSymlinksInPath().path == path,
                  !config.socket.hasPrefix(path + "/"), path != config.socket else { throw ThemeFailure("unsafe fixture wallpaper/factory/cursor path") }
        }
        guard (config.wallpaperState == nil) == (config.wallpaperBindings == nil),
              Set(config.wallpaperBindings ?? []).count == (config.wallpaperBindings ?? []).count else { throw ThemeFailure("explicit fixture display bindings required") }
        // This optional transport proof composition never changes production registration/gates.
        let agentSkills: [AISkill]?
        if let path = env["PILOT_THEME_AGENT_SKILLS"] {
            guard path.hasPrefix(config.root + "/"), URL(fileURLWithPath: path).resolvingSymlinksInPath().path == path,
                  config.nativeState != nil, config.wallpaperState != nil else { throw ThemeFailure("explicit isolated agent skills/native/wallpaper stores required") }
            let loaded = AISkills.load { name in
                guard let read = try? ThemeFiles.read(root: path, path: name + "/SKILL.md"),
                      read.resolved == path + "/" + name + "/SKILL.md", let bytes = read.bytes else { return nil }
                return String(data: bytes, encoding: .utf8)
            }
            guard loaded.map(\.name) == AISkills.names else { throw ThemeFailure("missing/incompatible fixture skill resources") }
            agentSkills = AISkills.guides(loaded)
        } else { agentSkills = nil }
        @Sendable func controls() throws -> [String: String] {
            let relative = String(config.control.dropFirst(config.root.count + 1))
            guard let data = try ThemeFiles.read(root: config.root, path: relative).bytes else { throw ThemeFailure("missing fixture control") }
            return try JSONDecoder().decode([String: String].self, from: data)
        }
        let gate = ControlGate { ask, peer in
            do {
                let values = try controls()
                if agentSkills != nil {
                    // The model can request an operation, but only the separate proof host
                    // writes this response inside the protected state root. Match a fresh
                    // question and the socket's actual peer; caller-supplied yes is inert.
                    guard let peer, peer.pid > 0, peer.uid == getuid() else { return false }
                    let question = UUID().uuidString
                    let request: JSONValue = .object(["id": .string(question), "title": .string(ask.title),
                        "detail": .string(ask.detail), "pid": .number(Double(peer.pid)), "uid": .number(Double(peer.uid))])
                    let response = try ThemeFiles.read(root: config.state, path: "agent-response.json")
                    _ = try ThemeFiles.write(ThemeDigest.encoded(request), over: ThemeFiles.read(root: config.state, path: "agent-request.json"))
                    var allowed = false
                    for _ in 0..<(values["agentWait"] == "yes" ? 100 : 1) {
                        let current = try ThemeFiles.read(root: config.state, path: "agent-response.json")
                        if current != response, let bytes = current.bytes,
                           case .object(let answer) = try JSONDecoder().decode(JSONValue.self, from: bytes),
                           answer["id"] == .string(question), answer["pid"] == .number(Double(peer.pid)),
                           answer["title"] == .string(ask.title) {
                            allowed = answer["allow"] == .bool(true); break
                        }
                        if values["agentWait"] != "yes" { break }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    let event = try ThemeFiles.read(root: config.state, path: "agent-gates.jsonl")
                    let record: JSONValue = .object(["request": request, "allowed": .bool(allowed), "authority": .string("separate fixture host response only")])
                    _ = try ThemeFiles.write((event.bytes ?? Data()) + ThemeDigest.encoded(record) + Data([10]), over: event)
                    return allowed
                }
                print("THEME Allow asked: \(ask.text)"); fflush(stdout)
                let isReload = ask.title == "Reload custom theme app"
                if values[isReload ? "reloadHold" : "hold"] == "yes" {
                    let asked = config.root + (isReload ? "/reload-asked" : "/asked"), go = config.root + (isReload ? "/reload-go" : "/go")
                    try Data(ask.text.utf8).write(to: URL(fileURLWithPath: asked))
                    for _ in 0..<250 {
                        if FileManager.default.fileExists(atPath: go) { break }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    guard FileManager.default.fileExists(atPath: go) else { return false }
                }
                if ask.title == "Reload custom theme app" { return values["reloadAllow"] == "yes" }
                return values["allow"] == "yes"
            } catch { return false }
        }
        // Pilot's own prompt answers from this gate too: `theme get`'s install asked it, and a fixture run put a real Allow
        // panel on the Mac's screen for its 60 s (skills-test, 2026-11-15).
        AllowPrompt.gate.decider = gate.decider
        let fixtureCatalogue: CursorCatalogue?
        if let root = config.cursorRoot {
            guard let bytes = try ThemeFiles.read(root: root, path: "cursors.json").bytes else { throw ThemeFailure("missing fixture cursor catalogue") }
            fixtureCatalogue = try JSONDecoder().decode(CursorCatalogue.self, from: bytes)
        } else { fixtureCatalogue = nil }
        let samples = fixtureCatalogue.map { CursorSamples(folder: nil, catalogue: $0) }
        func recordAppearance(_ pack: ThemePack?, stock: String? = nil) {
            let appearance = pack?.appearance(keeping: .standard) ?? stock.flatMap(PilotTheme.named) ?? .standard
            print("THEME appearance: \(pack?.id ?? "baseline") ground=\(appearance.ground)"); fflush(stdout)
            if let catalogue = fixtureCatalogue {
                do {
                    let palettes = catalogue.sets.mapValues { $0.palette(.theme, theme: appearance.id, resolved: appearance) }
                    let cached = catalogue.sets.keys.reduce(into: [String: JSONValue]()) { result, id in
                        guard let set = CursorSetID(rawValue: id), let samples else { return }
                        result[id] = .object(samples.palette(set, .theme, theme: appearance.id, custom: .init(set: set), resolved: appearance).mapValues(JSONValue.string))
                    }
                    let effects = CursorEffectColours.of(appearance.id, resolved: appearance)
                    let roles = ["ground": appearance.ground, "sidebar": appearance.sidebar, "surface": appearance.surface, "raised": appearance.raised,
                        "line": appearance.line, "line2": appearance.line2, "text": appearance.text, "text2": appearance.text2, "text3": appearance.text3,
                        "accent": appearance.accent, "second": appearance.second, "third": appearance.third, "good": appearance.good, "amber": appearance.amber, "problem": appearance.problem]
                    let record: JSONValue = .object(["id": .string(appearance.id), "roles": .object(roles.mapValues { .string(ColourAnswer.hex($0)) }),
                        "graphs": .array(appearance.graphs.map { .string(ColourAnswer.hex($0)) }), "selection": .number(appearance.selection.alpha),
                        "cursor": .object(palettes.mapValues { .object($0.mapValues(JSONValue.string)) }), "cachedCursor": .object(cached), "effect": .string(ColourAnswer.hex(effects.effectRGB)),
                        "radius": .number(appearance.radius), "face": .string(appearance.face.family), "focus": .string(appearance.focus.rawValue)])
                    _ = try ThemeFiles.write(ThemeDigest.encoded(record), over: ThemeFiles.read(root: config.state, path: "appearance.json"))
                } catch { print("THEME appearance recording failed: \(error)"); fflush(stdout) }
            }
        }
        let wallpaper: ThemeCoordinator.WallpaperEffects?
        if let path = config.wallpaperState {
            let relative = String(path.dropFirst(config.root.count + 1))
            func readWallpaper() throws -> ThemeWallpaperState {
                guard let bytes = try ThemeFiles.read(root: config.root, path: relative).bytes else { throw ThemeFailure("missing fixture wallpaper state") }
                let state = try JSONDecoder().decode(ThemeWallpaperState.self, from: bytes)
                try state.validate()
                guard Set(state.displays.map(\.id)) == Set(config.wallpaperBindings!),
                      (state.sources + state.displays.compactMap(\.image)).allSatisfy({ $0.hasPrefix(config.root + "/") }) else { throw ThemeFailure("fixture wallpaper outside explicit root/display bindings") }
                return state
            }
            _ = try readWallpaper() // Prove fake bindings/state before constructing any host or running Apply.
            wallpaper = .init(read: readWallpaper, write: { change in
                guard try controls()["wallpaperFail"] != "before" else { throw ThemeFailure("recording effect refused before assignment") }
                let file = try ThemeFiles.read(root: config.root, path: relative), before = try readWallpaper()
                var sources = before.sources, displays = before.displays
                switch (change.target, change.after) {
                case (.sources, .sources(let paths)): sources = paths
                case (.display(let id), .image(let image)):
                    displays = displays.map { $0.id == id ? .init(id: $0.id, workspace: $0.workspace, portrait: $0.portrait, image: image, pinned: $0.pinned, identity: $0.identity) : $0 }
                default: throw ThemeFailure("invalid recording wallpaper effect")
                }
                let next = ThemeWallpaperState(sources: sources, displays: displays, preferences: before.preferences)
                guard (next.sources + next.displays.compactMap(\.image)).allSatisfy({ $0.hasPrefix(config.root + "/") }) else { throw ThemeFailure("recording effect escapes fixture") }
                _ = try ThemeFiles.write(ThemeDigest.encoded(next), over: file)
                let log = try ThemeFiles.read(root: config.state, path: "wallpaper-effects.jsonl")
                _ = try ThemeFiles.write((log.bytes ?? Data()) + ThemeDigest.encoded(change) + Data([10]), over: log)
                // As WallpaperSwitch's own set does: the watch feed and the bars hear it (Verbs+Watch rechecks none for it).
                NotificationCenter.default.post(name: WallpaperSwitch.changed, object: nil)
                guard try controls()["wallpaperFail"] != "after" else { throw ThemeFailure("recording effect failed after assignment") }
            })
        } else { wallpaper = nil }
        // Records calls in the fixture's file. No process runs, so a proof can never reach the real Ghostex.
        var ghostexColours: ThemeCoordinator.GhostexEffects? = nil
        if let path = config.ghostexSettings {
            guard path.hasPrefix(config.root + "/") else { throw ThemeFailure("unsafe fixture Ghostex state") }
            let relative = String(path.dropFirst(config.root.count + 1))
            @Sendable func fake() throws -> [String: JSONValue] {
                guard let bytes = try ThemeFiles.read(root: config.root, path: relative).bytes,
                      case .object(let fields) = try JSONDecoder().decode(JSONValue.self, from: bytes) else { throw ThemeFailure("missing fixture Ghostex state") }
                return fields
            }
            @Sendable func values() throws -> [String: String]? {
                let fields = try fake()
                guard fields["running"] == .bool(true), case .object(var found)? = fields["values"] else { return nil }
                // Each read puts a Custom look on a removed preset's colour back to the default, as Ghostex 14.0.0's does.
                for (preset, tint, plain) in [("darkThemePreset", "customSidebarTitlebarBackgroundTintColor", "#404e78"), ("lightThemePreset", "customSidebarTitlebarLightBackgroundTintColor", "#fcf3da")]
                where found[preset] == .string("custom") && GhostexInterface.resets(tint, found[tint]?.string ?? "") {
                    found[tint] = .string(plain)
                    for key in GhostexInterface.numbers { found[key] = .number(0) }
                }
                // Colourfulness is a number, as the real CLI lists it.
                return found.compactMapValues { switch $0 { case .string(let text): text; case .number(let value): GhostexInterface.text(value); default: nil } }
            }
            ghostexColours = .init(installed: { (try? fake())?["installed"] == .bool(true) }, read: {
                try await ThemeCoordinator.fixtureWait(controls()["ghostexWait"]); return try values()
            }, write: { key, value in
                try await ThemeCoordinator.fixtureWait(controls()["ghostexWait"])
                guard try controls()["ghostexFail"] != key, var found = try values() else { throw ThemeFailure("recording Ghostex set refused: \(key)") }
                found[key] = value
                var fields = try fake()
                fields["values"] = .object(Dictionary(uniqueKeysWithValues: found.map { key, text in
                    (key, GhostexInterface.numbers.contains(key) ? Double(text).map(JSONValue.number) ?? .string(text) : .string(text))
                }))
                _ = try ThemeFiles.write(ThemeDigest.encoded(fields), over: ThemeFiles.read(root: config.root, path: relative))
                let log = try ThemeFiles.read(root: config.state, path: "ghostex-effects.jsonl")
                _ = try ThemeFiles.write((log.bytes ?? Data()) + ThemeDigest.encoded(["set", key, value]) + Data([10]), over: log)
                guard try values()?[key] == value else { throw ThemeFailure("recording Ghostex set not confirmed: \(key)") }
            })
        }
        let native: ThemeCoordinator.NativeEffects?
        if let path = config.nativeState {
            let relative = String(path.dropFirst(config.root.count + 1))
            func readNative() throws -> ThemeNativeAppearance {
                guard let bytes = try ThemeFiles.read(root: config.root, path: relative).bytes else { throw ThemeFailure("missing native fixture state") }
                let value = try JSONDecoder().decode(ThemeNativeAppearance.self, from: bytes)
                try value.validate()
                guard try JSONDecoder().decode(JSONValue.self, from: bytes) == (try JSONDecoder().decode(JSONValue.self, from: ThemeDigest.encoded(value))) else { throw ThemeFailure("unknown native fixture fields") }
                return value
            }
            _ = try readNative()
            try config.nativeBaseline?.validate()
            func writeNative(_ value: ThemeNativeAppearance) throws {
                try value.validate()
                _ = try ThemeFiles.write(ThemeDigest.encoded(value), over: ThemeFiles.read(root: config.root, path: relative))
                let file = try ThemeFiles.read(root: config.state, path: "native-effects.jsonl")
                _ = try ThemeFiles.write((file.bytes ?? Data()) + ThemeDigest.encoded(value) + Data([10]), over: file)
            }
            native = .init(read: readNative, write: { value in
                ThemeCoordinator.fixtureBlock(try controls()["modeWait"])
                let state = try readNative(); var value = value; value.dark = state.dark; value.auto = state.auto  // As in production, write never sets macOS's mode.
                try writeNative(value)
                switch value.palette { case .pack(let pack): recordAppearance(pack); case .stock(let id): recordAppearance(nil, stock: id) }
            }, baseline: config.nativeBaseline.map { value in { value } }, mode: { dark in
                try await ThemeCoordinator.fixtureWait(controls()["modeWait"])
                var value = try readNative(); value.dark = dark; try writeNative(value)
                // "late": the switch lands but reports failure, as a slow System Events can after osascript gives up.
                if try controls()["modeWait"] == "late" { throw ThemeFailure("recording mode switch reported failure") }
            })
        } else { native = nil }
        // The proofs' faults and barriers, on the main thread and off it (the Ghostex chain, speed spec T7).
        let fixtureFault: @Sendable (String) throws -> Void = { stage in
            let values = try controls()
            if values["editorHold"] == stage {
                try Data(stage.utf8).write(to: URL(fileURLWithPath: config.root + "/editor-asked"))
                for _ in 0..<1000 {
                    if FileManager.default.fileExists(atPath: config.root + "/editor-go") { break }
                    usleep(10_000)
                }
                guard FileManager.default.fileExists(atPath: config.root + "/editor-go") else { throw ThemeFailure("fixture writer barrier timed out") }
            }
            if values["crash"] == stage { fflush(stdout); _exit(86) }
            if values["fail"]?.split(separator: "+").contains(Substring(stage)) == true { throw ThemeFailure("injected \(stage)") }
        }
        let coordinator = ThemeCoordinator(store: ThemePackStore(root: config.packs, writableRoot: config.writablePacks, factoryRoot: config.factoryPacks), binding: config.binding,
            stateRoot: config.state, effects: .init(kind: "recording only", refresh: {
                let file = try ThemeFiles.read(root: config.state, path: "effects.json")
                let record = (file.bytes ?? Data()) + Data("recorded Ghostty/Zed/Obsidian refresh; reload needed\n".utf8)
                _ = try ThemeFiles.write(record, over: file)
                return "recorded; reload needed (no live refresh)"
            }, appearance: { recordAppearance($0) }, ghostty: {
                // Recorded only: a fixture never presses a real menu. The control file plays a closed or menu-less Ghostty.
                let state = (try? controls())?["ghostty"]
                if state == "closed" { return nil }
                if state == "missing" { return false }
                if let file = try? ThemeFiles.read(root: config.state, path: "ghostty-reloads.log") {
                    _ = try? ThemeFiles.write((file.bytes ?? Data()) + Data("Ghostty › Reload Configuration\n".utf8), over: file)
                }
                return true
            }, btop: {
                // Recorded only: a fixture never signals a real process. The control file says how many are running.
                let running = (try? controls())?["btop"].flatMap { Int($0) } ?? 1
                if running > 0, let file = try? ThemeFiles.read(root: config.state, path: "btop-reloads.log") {
                    _ = try? ThemeFiles.write((file.bytes ?? Data()) + Data("btop SIGUSR2 ×\(running)\n".utf8), over: file)
                }
                return running
            }, vesktopOpen: {
                // Recorded only: the control file plays an open Vesktop.
                (try? controls())?["vesktop"] == "open"
            }), reload: { intent in
                // Pause after the asynchronous handoff, before the same final validation as production.
                try await Task.detached {
                    let values = try controls()
                    if values["launchHold"] == "yes" {
                        try Data("detached launch handoff".utf8).write(to: URL(fileURLWithPath: config.root + "/launch-asked"))
                        for _ in 0..<1000 {
                            if FileManager.default.fileExists(atPath: config.root + "/launch-go") { break }
                            try await Task.sleep(for: .milliseconds(10))
                        }
                        guard FileManager.default.fileExists(atPath: config.root + "/launch-go") else { throw ThemeFailure("fixture launch barrier timed out") }
                    }
                    return try intent.launch { command in
                        let file = try ThemeFiles.read(root: config.state, path: "reload-effects.jsonl")
                        let ownership = try ThemeFiles.read(root: config.state, path: "ownership.json")
                        guard ownership.bytes != nil, try ThemeFiles.read(root: config.state, path: "pending.json").bytes == nil else { throw ThemeFailure("reload recorder requires committed files/ledger") }
                        let record: JSONValue = .object(["command": try JSONDecoder().decode(JSONValue.self, from: ThemeDigest.encoded(command)), "ledgerDigest": .string(ThemeDigest.of(ownership.bytes!)), "pendingAbsent": .bool(true)])
                        _ = try ThemeFiles.write((file.bytes ?? Data()) + ThemeDigest.encoded(record) + Data([10]), over: file)
                        guard try controls()["reloadFail"] != "yes" else { throw ThemeFailure("recording reload failed; app refresh unverified") }
                        return "recorded only; no process executed; app refresh unverified"
                    }
                }.value
            }, native: native, gate: gate, style: { (try? controls()["style"]) ?? "invalid" }, context: {
                ThemeDigest.of(try Data(contentsOf: URL(fileURLWithPath: manifest)))
            }, fault: fixtureFault, faultOffMain: fixtureFault, zed: config.zed, zedOptOut: config.zedOptOut ?? false, fixtureRoot: config.root, obsidian: config.obsidian ?? [], obsidianOptOut: config.obsidianOptOut ?? false, custom: config.custom ?? [], wallpaper: wallpaper,
            detect: config.detectHome.map { home in { ThemeCoordinator.detectApps(home: home, within: config.root) } },
            cursorIsSystem: { config.cursorIsMacOS == true }, ghostexColours: ghostexColours, appsHome: config.detectHome)
        _ = try coordinator.zedSelection // Validate every explicit fixture binding before exposing a socket.
        // A switch's cover recorded where a proof asks (`coverLog`, speed spec T6): each ask with its pictures, and its
        // release or end, by generation (the line's number).
        @MainActor func recordCover(_ row: [String: JSONValue]) -> Int {
            guard (try? controls())?["coverLog"] == "yes", let log = try? ThemeFiles.read(root: config.root, path: "cover.jsonl") else { return 0 }
            let line = (log.bytes ?? Data()).split(separator: 10).count + 1
            guard let record = try? ThemeDigest.encoded(JSONValue.object(row.merging(["line": .number(Double(line))]) { kept, _ in kept })) else { return 0 }
            _ = try? ThemeFiles.write((log.bytes ?? Data()) + record + Data([10]), over: log)
            return line
        }
        coordinator.coverWallpapers = { pictures in
            recordCover(["ask": .array(pictures.map { .object(["display": .string($0.display), "path": .string($0.path)]) })])
        }
        coordinator.uncoverWallpapers = { generation, applied in _ = recordCover(["end": .number(Double(generation)), "applied": .bool(applied)]) }
        if let catalogue = config.catalogue.map({ URL(filePath: $0, directoryHint: .isDirectory) }) {
            let source = ExtensionCatalogue.Source.folder(catalogue)
            coordinator.shipped = ThemeCoordinator.Shipped(wallpapers: ShippedWallpapers(root: config.root + "/wallpapers", source: source),
                                          index: { try ExtensionCatalogue.index(await source.fetch(ExtensionCatalogue.indexPath, ExtensionCatalogue.indexLimit)) })
        }
        // Themes › Catalogue's model reads production(): in the fixture that is this coordinator, so theme catalogue and get
        // stand and install in the fixture's packs, never the test process's own library (skills-test, 2026-11-16).
        ThemeCoordinator.live = coordinator
        let verbs = ControlVerbs(); verbs.registerCore(); verbs.registerThemes { coordinator }
        if env["PILOT_THEME_CAROUSEL"] == "1" {  // T8's proof only.
            let carousel = WallpaperCarousel.Source.fixture(coordinator, root: config.root)
            coordinator.forgetFavourite = { carousel.settings.forgetThemeFavourite($0) }
            verbs.registerCarousel(carousel)
        }
        if let agentSkills { verbs.registerGuides(skills: { agentSkills }) }
        let socket = ControlSocket(path: URL(fileURLWithPath: config.socket), verbs: verbs)
        guard socket.start() else { throw ThemeFailure("fixture socket refused") }
        defer { socket.stop() }
        print("THEME FIXTURE ONLY: Engine=absent settings=absent Keychain=absent production-registry=absent effects=recording fallback=none")
        print("THEME roots: \(config.root); socket: \(config.socket); verbs: \(verbs.sorted.map(\.name).joined(separator: ","))")
        print("THEME recovery: \(try coordinator.recoverAtLaunch())"); fflush(stdout)
        // The main thread's checks, as the app runs them: the speed bench reads its busy time and hangs (speed spec T1).
        Diagnostics.shared.start()
        let hold = URL(fileURLWithPath: config.socket + ".hold")
        try Data("\(getpid())".utf8).write(to: hold)   // the pid, for the speed bench
        defer { try? FileManager.default.removeItem(at: hold) }
        let start = Date()
        while FileManager.default.fileExists(atPath: hold.path), Date().timeIntervalSince(start) < 600 {
            SpeedCounts.answer(socket: config.socket)
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}

/// One theme switch timed from the pick (Sven on combined-14, build 3188: a switch wasn't instant and the apps changed at
/// different moments), for the one `theme switch:` line each logs: every target written and every reload sent.
@MainActor final class ThemeSwitchClock {
    enum Kind { case step, write, reload }
    private let start = ContinuousClock.now
    private var marks: [(name: String, at: Duration, kind: Kind)] = []
    /// When the press began, before the clock (its applied-theme read), and the counts then: the parts line's (speed spec T1).
    var entered: ContinuousClock.Instant?
    var counts: [String: Int]?
    /// The marks Pilot names itself; any other is an app's file, counted, never named, in the parts line.
    private static let named: Set<String> = ["Pilot look", "wallpaper", "Ghostex", "macOS mode", "Ghostty reload", "btop reload"]
    /// Past this the line names each part's time from the pick.
    static let slow = Duration.milliseconds(250)

    func mark(_ name: String, _ kind: Kind = .write, at time: ContinuousClock.Instant = .now) { marks.append((name, time - start, kind)) }
    /// What the line says besides the times: a part kept as it was.
    private var notes: [String] = []
    func note(_ text: String) { notes.append(text) }

    /// The speed bench's line, whatever the time (speed spec T1): every step from the pick in order, Pilot's own parts by
    /// name, an app's files and reloads only counted, what the press counted, and its time before the clock. No names.
    func parts() -> String {
        let before = entered.map { String(format: "before the clock %.1f; ", (start - $0).inSeconds * 1000) } ?? ""
        let named = grouped(decimals: 1) { $0.kind == .step || Self.named.contains($0.name) ? $0.name : ($0.kind == .reload ? "app reloads" : "app files") }
        return "theme switch parts: \(before)\(named); counted \(counts.map(SpeedCounts.since) ?? "none")"
    }

    /// The marks grouped by `key`, each group once at its last mark with how many it covers, in time order: "name ms (n), …".
    private func grouped(decimals: Int, by key: ((name: String, at: Duration, kind: Kind)) -> String) -> String {
        Dictionary(grouping: marks, by: key).map { (name: $0.key, at: $0.value.last!.at, count: $0.value.count) }.sorted { $0.at < $1.at }
            .map { "\($0.name) \(String(format: "%.\(decimals)f", $0.at.inSeconds * 1000))" + ($0.count > 1 ? " (\($0.count))" : "") }
            .joined(separator: ", ")
    }

    /// "theme switch: <name>, written N targets in X ms, reloads sent in Y ms", and each part's time when it was slow.
    func line(_ name: String, status: String) -> String {
        func ms(_ time: Duration) -> Int { Int((time.inSeconds * 1000).rounded()) }
        let writes = marks.filter { $0.kind == .write }, reloads = marks.filter { $0.kind == .reload }
        let line = "theme switch: \(name), " + (["applied", "restored"].contains(status) ? "" : status + ", ")
            + "written \(writes.count) targets in \(ms(writes.map(\.at).max() ?? .zero)) ms, "
            + (reloads.isEmpty ? "no reloads to send" : "reloads sent in \(ms(reloads.map(\.at).max()!)) ms")
            + notes.map { "; " + $0 }.joined()
        guard (marks.map(\.at).max() ?? .zero) > Self.slow else { return line }
        // Each part once, at its last mark, with how many it covers (Ghostex's settings, an app's files).
        return line + "; " + grouped(decimals: 0, by: \.name)
    }
}
