import Foundation
import os
import PilotCore
import SwiftUI
import Testing
@testable import Pilot
@testable import PilotTiler

/// The settings process's defaults are a throwaway suite (ADR 0019), so a page's edit to a store it holds only a copy of
/// reaches the main app only as that store's own verbs (MainApp.route). Each row edits a child store as its page does,
/// replays what it sent on a main-app rig as the trusted child, and the main app's store must end where the child's did
/// (live bug, Sven 2026-12-08: a Monitor pick stayed in the settings process; the same held for these).
@MainActor @Suite("Settings process routes", .serialized)
struct SettingsProcessRouteTests {
    final class Sent { var requests: [ControlRequest] = [] }
    static let child = ControlPeer(pid: 1, uid: getuid(), trusted: true)

    /// Replays what the child sent since `from` on `verbs`, each answered ok.
    static func replay(_ sent: Sent, on verbs: ControlVerbs, from: Int = 0, _ store: String) async {
        #expect(sent.requests.count > from, "\(store): the settings process sent nothing")
        for request in sent.requests.dropFirst(from) {
            let answer = await verbs.answer(request, peer: child)
            #expect(answer.ok, "\(store): \(request.verb) \(request.args.joined(separator: " ")): \(answer.error?.message ?? "")")
        }
    }

    static func defaults() throws -> UserDefaults { try #require(UserDefaults(suiteName: testSuite())) }

    /// Waits for every edit queued on `block` so far.
    static func settled(_ block: PilotBlockStore) async {
        await withCheckedContinuation { done in block.edit({ _ in }) { _ in done.resume() } }
    }

    @Test("Workspaces › Delete on a workspace before the last deletes that one in the main app, the ones after moving down")
    func deleteAWorkspaceBeforeTheLast() async throws {
        let rig = try CollectionsDesktopTests.Rig()
        _ = await rig.ok("add", "monitor-pins", "--workspace", "4", "--monitor", "main")
        _ = await rig.ok("add", "app-rules", "--app", "com.apple.Safari", "--workspace", "4")

        // The settings process's copies, as the seed left them: the same pin, rule and nine workspaces.
        let defaults = try Self.defaults()
        var seeded = PilotBlock()
        seeded.rules = [.init(appId: "com.apple.Safari", workspace: "4")]
        defaults.set(try JSONEncoder().encode(seeded), forKey: "pilotBlock")
        WorkspaceMonitors.save(["4": .main], in: defaults)
        Workspaces.save(kept: Workspaces.all, in: defaults)
        let tiler = TilerService(engine: WorkspaceListTests.FakeTiler(), tip: { _ in })
        let block = PilotBlockStore(tiler: tiler, defaults: defaults) { _ in [:] }
        let monitors = WorkspaceMonitorStore(tiler: tiler, block: block, defaults: defaults)
        let list = WorkspaceList(tiler: tiler, block: block, monitors: monitors, defaults: defaults)
        let sent = Sent()
        let record: MainApp.Send = { sent.requests.append(ControlRequest(verb: $0, args: $1)) }
        (list.mainApp, block.mainApp, monitors.mainApp) = (record, record, record)

        list.remove("3")
        await Self.settled(block)
        #expect(list.names == Array(Workspaces.all.dropLast()) && monitors.pins == ["3": .main])
        await Self.replay(sent, on: rig.verbs, "workspaces")
        await Self.settled(rig.block)
        #expect(rig.list.names == list.names, "\(rig.list.names)")
        #expect(rig.monitors.pins == monitors.pins && rig.block.block.rules == block.block.rules, "\(rig.monitors.pins) \(rig.block.block.rules)")
    }

    /// What the child sent by StoreSync's `value:` route, each change, which the main app makes to its own list.
    final class Values { var sent: [(key: String, data: Data)] = [] }

    @Test("A preset's layout row, a float by name, Your menu, overlay picks under every bind, a display's name and theme favourites reach the main app")
    func theRestReachTheMainApp() async throws {
        let rig = try CollectionsDesktopTests.Rig()

        // A preset's save: its file goes by store-write (the main app reloads it), its layout row by `add layouts`.
        let childFile = FileManager.default.temporaryDirectory.appending(path: "pilot-route-\(UUID().uuidString)/workspace-presets.json")
        defer { try? FileManager.default.removeItem(at: childFile.deletingLastPathComponent()) }
        let defaults = try Self.defaults()
        let observers = EngineObservers(tiler: rig.tiler)
        let presets = WorkspacePresets(observers: observers, store: WorkspacePresetStore(url: childFile), defaults: defaults)
        let layouts = WorkspaceLayouts(observers: observers, defaults: defaults)
        presets.onSave = { workspace, preset, auto in layouts.set(workspace, layouts.layout(workspace).saving(preset, auto: auto)) }
        let sentLayouts = Sent()
        layouts.mainApp = { sentLayouts.requests.append(ControlRequest(verb: $0, args: $1)) }
        presets.save(WorkspacePreset(name: "Write", apps: [.init(bundleId: "com.apple.TextEdit", name: "TextEdit", percent: 100)], layout: .rows),
                     to: "3", keepLayout: false)
        #expect(presets.lastError == nil, "\(String(describing: presets.lastError))")
        try FileManager.default.createDirectory(at: rig.presetsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: rig.presetsFile)
        try FileManager.default.copyItem(at: childFile, to: rig.presetsFile)
        rig.presets.reload()
        await Self.replay(sentLayouts, on: rig.verbs, "a preset's layout row")
        #expect(rig.layouts.layout("3") == layouts.layout("3") && layouts.layout("3") == WorkspaceLayout(preset: .rows, auto: false))

        // Tiling › Floating apps: a name from before bundle ids, switched back on.
        let blockDefaults = try Self.defaults()
        blockDefaults.set(try JSONEncoder().encode(PilotBlock()), forKey: "pilotBlock")
        let block = PilotBlockStore(tiler: TilerService(engine: WorkspaceListTests.FakeTiler(), tip: { _ in }), defaults: blockDefaults) { _ in [:] }
        let sentBlock = Sent()
        block.mainApp = { sentBlock.requests.append(ControlRequest(verb: $0, args: $1)) }
        let row = FloatApps.Row(name: "Old App", bundle: nil, floats: false)
        block.edit { FloatApps.set(row, on: true, in: &$0) }
        await Self.settled(block)
        await Self.replay(sentBlock, on: rig.verbs, "float-apps by name")
        #expect(rig.block.block.floatApps == ["Old App"] && block.block.floatApps == ["Old App"])

        // Look's right-click Favourite on a theme.
        let wallpaper = WallpaperSettings(defaults: try Self.defaults())
        let values = Values()
        let record: MainApp.SendValue = { values.sent.append(($0, $1)) }
        wallpaper.mainValue = record
        wallpaper.toggleThemeFavourite("tokyo-night")
        for value in values.sent where value.key == WallpaperSettings.themeFavouritesRoute { try rig.wallpaper.adoptThemeFavourites(value.data) }
        #expect(!values.sent.isEmpty && rig.wallpaper.themeFavourites == ["tokyo-night"])

        // Launcher › Your menu: a branch hidden and one moved first.
        let menu = try CollectionsMenuTests()
        let root = MenuRootSettings(defaults: try Self.defaults())
        root.mainApp = record
        var edited = root.root
        edited.show(MenuBranch.top[1], false)
        edited.move(.branch(MenuBranch.top[2]), before: .branch(MenuBranch.top[0]))
        root.root = edited
        for value in values.sent where value.key == MenuRootSettings.placesKey { try menu.stores.menuRoot.adopt(value.data) }
        #expect(menu.stores.menuRoot.root.order == root.root.order && menu.stores.menuRoot.root.hidden == root.root.hidden)
        #expect(menu.stores.menuRoot.root.hidden == [MenuBranch.top[1].rawValue])

        // The Binds editor's In the overlay while the overlay shows every bind: the picks change, the mode stays.
        let binds = ControlBindsTests.Rig()
        let main = binds.engine.settings
        let (mode, picks) = (main.overlayMode, main.overlayPicks)
        defer { (main.overlayPicks, main.overlayMode) = (picks, mode) }
        main.overlayMode = .every
        let overlay = PilotSettings(defaults: try Self.defaults())
        overlay.overlayMode = .every
        overlay.mainValue = record
        overlay.editPicks(["apps.clipboard"])
        for value in values.sent where value.key == PilotSettings.picksKey { try main.adoptPicks(value.data) }
        #expect(main.overlayPicks == ["apps.clipboard"] && main.overlayMode == .every)

        // Setup › Displays: a display's own name.
        let displays = DisplayNicknameTests.Rig(defaults: try Self.defaults())
        let nicknames = DisplayNicknames(defaults: try Self.defaults())
        let sentName = Sent()
        nicknames.mainApp = { sentName.requests.append(ControlRequest(verb: $0, args: $1)) }
        try nicknames.set("Desk", for: DisplayNicknameTests.wideUUID)
        await Self.replay(sentName, on: displays.verbs, "a display's name")
        #expect(displays.displays.nicknames.nickname(for: DisplayNicknameTests.wideUUID) == "Desk")
    }

    @Test("Every store a settings-process page edits reaches the main app's")
    func everyPageEditReachesTheMainApp() async throws {
        let rig = try CollectionsDesktopTests.Rig()

        // Workspaces › Layout, for a workspace with no apps.
        let layouts = WorkspaceLayouts(observers: EngineObservers(tiler: rig.tiler), defaults: try Self.defaults())
        let sentLayouts = Sent()
        layouts.mainApp = { sentLayouts.requests.append(ControlRequest(verb: $0, args: $1)) }
        layouts.set("5", WorkspaceLayout(preset: .scrolling, auto: false))
        layouts.set("6", WorkspaceLayout(preset: .grid, auto: true))
        await Self.replay(sentLayouts, on: rig.verbs, "layouts")
        #expect(rig.layouts.layout("5") == layouts.layout("5") && rig.layouts.layout("6") == layouts.layout("6"))
        let sent = sentLayouts.requests.count
        layouts.set("6", .unset)
        await Self.replay(sentLayouts, on: rig.verbs, from: sent, "layouts")
        #expect(rig.layouts.layout("6") == layouts.layout("6"))

        // Workspaces › App rules, Tiling › Floating apps and titles, Tiling › Column rules.
        let blockDefaults = try Self.defaults()
        blockDefaults.set(try JSONEncoder().encode(PilotBlock()), forKey: "pilotBlock")
        let block = PilotBlockStore(tiler: TilerService(engine: WorkspaceListTests.FakeTiler(), tip: { _ in }), defaults: blockDefaults) { _ in [:] }
        let sentBlock = Sent()
        block.mainApp = { sentBlock.requests.append(ControlRequest(verb: $0, args: $1)) }
        func edit(_ change: @escaping @MainActor (inout PilotBlock) -> Void) async {
            await withCheckedContinuation { done in block.edit(change) { _ in done.resume() } }
        }
        await edit { block in
            block.rules = [.init(appId: "com.apple.Safari", workspace: "2"), .init(appId: "com.apple.Notes", workspace: "3")]
            block.floatAppIds = ["com.apple.calculator"]
            block.floatTitles = ["Picture in Picture"]
            var rule = PilotBlock.ColumnRule(appId: "com.apple.Terminal")
            rule.width = .half
            block.scrolling.apps = [rule]
        }
        await Self.replay(sentBlock, on: rig.verbs, "the block's lists")
        let firstBlock = sentBlock.requests.count
        await edit { block in
            block.rules = [.init(appId: "com.apple.Safari", workspace: "4")]
            block.floatAppIds = []
            block.floatTitles = ["Picture in Picture", "Copy"]
            block.scrolling.apps[0].focus = false
        }
        await Self.replay(sentBlock, on: rig.verbs, from: firstBlock, "the block's lists")
        #expect(rig.block.block.rules == block.block.rules && rig.block.block.floatAppIds == block.block.floatAppIds)
        #expect(rig.block.block.floatTitles == block.block.floatTitles && rig.block.block.scrolling.apps == block.block.scrolling.apps)

        // Menu bar › Screens.
        let bar = ControlBarTests.Rig()
        let topBar = TopBarController(defaults: try Self.defaults(), autohide: TopBarControllerTests.FakeAutohide(), writeBars: { _ in },
                                      screens: { TopBarControllerTests.screens }, panels: TopBarControllerTests.FakePanels())
        let sentBar = Sent()
        topBar.mainApp = { sentBar.requests.append(ControlRequest(verb: $0, args: $1)) }
        let screen = try #require(TopBarControllerTests.screens.last).name
        topBar.leftOut.insert(screen)
        await Self.replay(sentBar, on: bar.verbs, "top-bar-screens")
        #expect(bar.topBar.leftOut == topBar.leftOut)
        let barSent = sentBar.requests.count
        topBar.leftOut.remove(screen)
        await Self.replay(sentBar, on: bar.verbs, from: barSent, "top-bar-screens")
        #expect(bar.topBar.leftOut == topBar.leftOut)

        // Launcher › Abilities and Files › Never index.
        let menu = try CollectionsMenuTests()
        let id = "apps.bitwardenLock"
        menu.installed.checks = [try #require(Abilities.optional[id])]
        let abilities = AbilitySettings(defaults: try Self.defaults())
        let files = FileSearchSettings(defaults: try Self.defaults(), home: menu.home.path(percentEncoded: false))
        files.onExcludedChange = {}
        let sentMenu = Sent()
        abilities.mainApp = { sentMenu.requests.append(ControlRequest(verb: $0, args: $1)) }
        files.mainApp = { sentMenu.requests.append(ControlRequest(verb: $0, args: $1)) }
        abilities.add(id)
        #expect(files.add("pilot-route-test") == nil)
        files.remove(try #require(files.excluded.first))
        await Self.replay(sentMenu, on: menu.verbs, "abilities and excluded-folders")
        #expect(menu.stores.abilities.added == abilities.added && menu.stores.files.excluded == files.excluded)
        let menuSent = sentMenu.requests.count
        abilities.remove(id)
        await Self.replay(sentMenu, on: menu.verbs, from: menuSent, "abilities")
        #expect(menu.stores.abilities.added == abilities.added)

        // Tools › Extras: a switch off, then on.
        let tools = SmallToolSettings(defaults: try Self.defaults())
        tools.mainApp = { sentMenu.requests.append(ControlRequest(verb: $0, args: $1)) }
        for on in [false, true] {
            let before = sentMenu.requests.count
            tools.set(.canvas, on: on)
            await Self.replay(sentMenu, on: menu.verbs, from: before, "extras")
            #expect(menu.stores.tools.hidden == tools.hidden && tools.isOn(.canvas) == on)
        }

        // Binds › Overlay: a switch, then Show none.
        let binds = ControlBindsTests.Rig()
        let main = binds.engine.settings
        let (mode, picks) = (main.overlayMode, main.overlayPicks)
        defer { (main.overlayPicks, main.overlayMode) = (picks, mode) }
        main.overlayMode = .every
        let overlay = PilotSettings(defaults: try Self.defaults())
        let sentOverlay = Sent()
        overlay.mainApp = { sentOverlay.requests.append(ControlRequest(verb: $0, args: $1)) }
        let shown = binds.engine.overlayShown()
        let action = try #require(shown.sorted().first)
        overlay.showInOverlay(action, false, shown: shown)
        await Self.replay(sentOverlay, on: binds.verbs, "overlay-picks")
        #expect(main.overlayPicks == overlay.overlayPicks && main.overlayMode == .pick)
        let overlaySent = sentOverlay.requests.count
        overlay.pickOverlay([])
        await Self.replay(sentOverlay, on: binds.verbs, from: overlaySent, "overlay-picks")
        #expect(main.overlayPicks.isEmpty)
    }

    /// Dictation is left out: SettingsSchema.live keeps the first engine of a test run, whose dictation key is not this one's.
    @Test("An extra's switch, pressed off, on, off and on in the settings process, shows there what it did in the main app",
          arguments: SmallTool.allCases.filter { $0 != .dictation })
    func extrasSwitchShowsWhatItDid(_ tool: SmallTool) async throws {
        let engine = Engine(), schema = SettingsSchema.live, menu = try CollectionsMenuTests()
        defer { withExtendedLifetime(engine) {} }
        let tools = SmallToolSettings.shared
        menu.stores.tools = tools
        (CursorEffects.shared.trail, CursorEffects.shared.spotlight) = (.comet, true)
        if !tools.isOn(tool) { tools.set(tool, on: true) }
        defer { for other in SmallTool.allCases where other.kind == .setting { tools.set(other, on: false) } }
        let keys = SmallTool.allCases.filter { $0.kind == .setting }.flatMap(\.settings)
        func held() throws -> [String: JSONValue] { try Dictionary(uniqueKeysWithValues: keys.map { ($0, try schema.get($0)) }) }

        for on in [false, true, false, true] {
            // Another suite's engine takes Engine.shared, which the feeds and Zoom box read, and may be gone by now.
            Engine.shared = engine
            let before = try held(), hidden = tools.hidden
            // Watched for the press alone: here one store stands for both processes, and the feed would send the put-back too.
            let sent = OSAllocatedUnfairLock(initialState: [JSONValue]())
            let watcher = ControlWatch.shared.add([.setting, .status]) { event in sent.withLock { $0.append(event) } }
            let press = ControlRequest(verb: on ? "add" : "remove", args: on ? ["extras", "--id", tool.id] : ["extras", tool.id])
            let answer = await menu.verbs.answer(press, peer: Self.child)
            Engine.shared = engine
            ControlWatch.shared.answered(press, answer)
            ControlWatch.shared.remove(watcher)
            let after = try held()
            #expect(tools.isOn(tool) == on, "\(tool.name) \(on ? "on" : "off") did nothing in the main app")

            // The settings process: its stores, and what it last sent, as they were before the press, then the press's events.
            for (key, value) in before {
                if value != after[key] { _ = try await schema.setting(key).apply(value) }
                await SettingsForwarder.adopt(key, value)
            }
            tools.adopt(hidden: hidden.map(\.id))
            for event in sent.withLock({ $0 }) { SettingsMirror.shared.apply(event) }
            for _ in 0..<100 where try held() != after { try await Task.sleep(for: .milliseconds(5)) }
            #expect(tools.isOn(tool) == on, "\(tool.name) shows \(on ? "off" : "on") in the settings window after it went \(on ? "on" : "off")")
            #expect(try held() == after, "\(tool.name)'s page shows other settings than the main app holds")
        }
    }

    @Test("A tool switched while no window is open (a tip's Turn on) lets the waiting settings process go, so the next open shows it")
    func hiddenToolLetsTheSpareGo() {
        let engine = Engine(), tools = SmallToolSettings.shared, was = tools.isOn(.readAloud)
        defer { withExtendedLifetime(engine) { tools.set(.readAloud, on: was) } }
        let before = SettingsProcess.shown()
        tools.set(.readAloud, on: !was)
        #expect(SettingsProcess.shown() != before)
    }

    @Test("The settings window's close hands the front back through Pilot, whose tiler keeps Show desktop's windows away (review, 2026-12-31)")
    func handBackReachesTheTiler() async {
        let verbs = ControlVerbs()
        PagePress.registerVerb(verbs)
        defer { appFront = AppFront() }
        #expect(await verbs.answer(ControlRequest(verb: "page-press", args: ["hand-back", "4242"]), peer: Self.child).ok)
        appFront.activated(4242)
        #expect(appFront.cameForward?.picked == false, "the app handed the front counts as picked")
        appFront.activated(7)
        appFront.activated(4242)
        #expect(appFront.cameForward?.picked == true)
    }

    @Test("AI › Setup's calendar switch shows Pilot's remembered Allow, its Off forgets it and its On remembers it in Pilot, On the spawned child's alone")
    func calendarSwitchIsPilots() async throws {
        let verbs = ControlVerbs()
        verbs.registerCalendar()
        PagePress.registerVerb(verbs)
        let main = CalendarAllow.shared
        main.remembered = true
        defer { main.remembered = false }
        // The spawned child, as the link sends it: `calendar` is no page verb, so it answers it as any caller's.
        let child = CalendarAllow(defaults: try Self.defaults()) { verb, args in
            let answer = await verbs.answer(ControlRequest(verb: verb, args: args), peer: Self.child)
            guard answer.ok else { throw MainApp.Failure(message: answer.error?.message ?? "") }
            return answer.result ?? .null
        }

        await child.read()
        #expect(child.remembered, "the switch shows the settings process's own copy, not Pilot's")
        await child.switched(false)
        #expect(!main.remembered, "Off changed only the settings process's copy: Pilot's Allow is still remembered")
        #expect(!child.remembered)
        await child.switched(true)
        #expect(main.remembered && child.remembered, "On in the settings window changed nothing in Pilot")

        main.remembered = false
        let stranger = await verbs.answer(ControlRequest(verb: "page-press", args: ["calendar-remember"]), peer: ControlPeer(pid: 1, uid: getuid()))
        #expect(!stranger.ok && !main.remembered, "another caller turned the remembered Allow on")
    }

    /// One side's Look, bar and Material on throwaway stores, the schema keys the forwarder reads over them.
    static func materialSide() -> (look: Look, bar: BarItemsStore, material: LookMaterialStores, schema: SettingsSchema) {
        let look = Look(themes: LookTests.themes, ghostty: LookTests.FakeGhostty(), defaults: LookTests.defaults())
        let bar = BarItemsStore(defaults: LookTests.defaults(), statsPrefs: { [:] }, extensionOrder: { [] })
        let material = LookMaterialStores(look: look, bar: bar, dock: nil)
        let schema = SettingsSchema()
        schema.registerLook(look); schema.registerBarAppearance(bar); schema.registerMaterial(material)
        return (look, bar, material, schema)
    }

    @Test("A part of Look's Material changed on its page reaches the main app, which the Material's own Custom reading never stops (live bug, Sven 2026-12-11: the top bar's Background on Glass, Clear picked, snapped back to Glass)")
    func materialPartReachesTheMainApp() async throws {
        let changes: [(String, @MainActor (Look, BarItemsStore) -> Void, @MainActor (Look, BarItemsStore) -> Bool)] = [
            ("bar Clear", { _, bar in bar.background = .clear }, { _, bar in bar.background == .clear }),
            ("bar Solid", { _, bar in bar.background = .solid }, { _, bar in bar.background == .solid }),
            ("Look's Glass off", { look, _ in look.glass = false }, { look, _ in !look.glass }),
        ]
        for (name, change, done) in changes {
            let child = Self.materialSide(), main = Self.materialSide()
            try child.material.pick(.glass); try main.material.pick(.glass)
            let before = SettingsForwarder.read(child.schema)
            change(child.look, child.bar)
            for (key, value) in SettingsForwarder.moved(SettingsForwarder.read(child.schema), since: before) {
                let setting = try main.schema.setting(key), word = try #require(ControlPlan.word(value))
                do throws(ControlError) { _ = try await setting.apply(try setting.value(word)) } catch {
                    Issue.record("\(name): the main app refused set \(key) \(value): \(error.message); the child puts its page back")
                }
            }
            #expect(done(main.look, main.bar), "\(name) did not reach the main app")
            #expect(main.material.material == .custom && child.material.material == .custom, "\(name): Material reads \(main.material.material)")
        }
    }

    @Test("A microphone hidden on System › Sound is hidden in the main app, whose own hides since the window opened stay")
    func hiddenRows() async throws {
        let main = HiddenRows.shared, verbs = ControlVerbs(), sent = Sent()
        PagePress.registerVerb(verbs)
        let page = HiddenRows(defaults: try Self.defaults())
        page.mainApp = { sent.requests.append(ControlRequest(verb: $0, args: $1)) }
        main.set(["route-bar-mic"], hidden: true, in: .soundInput)
        page.set(["route-page-mic"], hidden: true, in: .soundInput)
        await Self.replay(sent, on: verbs, "a hidden microphone")
        #expect(main.isHidden(["route-page-mic"], in: .soundInput) && main.isHidden(["route-bar-mic"], in: .soundInput))
        page.set(["route-page-mic"], hidden: false, in: .soundInput)
        await Self.replay(sent, on: verbs, from: 1, "a microphone shown again")
        #expect(!main.isHidden(["route-page-mic"], in: .soundInput))
    }

    @Test("What the bar keeps in its own data is not also sent as settings, which reached Pilot's old bar first (review of the lost edits, 2027-01-02)")
    func barKeysGoWithTheBar() throws {
        let child = Self.materialSide(), before = SettingsForwarder.read(child.schema)
        child.schema.registerStatsBar(child.bar)
        child.bar.background = .clear
        child.bar.settings.clock = try #require(TopBarClockFormat.presets.map(\.format).first { $0 != child.bar.settings.clock })
        child.bar.settings.set(.clock, style: try #require(BarKind.clock.styles.first { $0 != child.bar.settings.entry(.clock).style }))
        child.bar.settings.clockZone = "Asia/Tokyo"
        child.bar.settings.clockEvents.toggle()
        child.bar.settings.combineProcesses.toggle()
        child.bar.settings.setReadingsLook(try #require(BarSettings.ReadingsLook.allCases.first { $0 != child.bar.settings.readingsLook }))
        let now = SettingsForwarder.read(child.schema)
        #expect(SettingsForwarder.moved(now, since: before, seeded: true).map(\.key) == ["bar.background"])
        // A window that could not start from Pilot's own bar sends no bar, so there they still go.
        #expect(SettingsForwarder.moved(now, since: before, seeded: false).count == 7)
    }

    @Test("A theme favourite from the settings window keeps what the carousel changed while it was open")
    func themeFavouritesKeepTheCarousels() throws {
        let main = WallpaperSettings(defaults: try Self.defaults())
        main.toggleThemeFavourite("nord")
        main.toggleThemeFavourite("gruvbox")
        // The window's copy as it opened; then one more in the carousel, and a theme deleted.
        let window = WallpaperSettings(defaults: try Self.defaults())
        for id in main.themeFavourites { window.toggleThemeFavourite(id) }
        window.mainValue = { _, data in try? main.adoptThemeFavourites(data) }
        main.toggleThemeFavourite("everforest")
        main.forgetThemeFavourite("gruvbox")
        window.toggleThemeFavourite("tokyo-night")
        #expect(main.themeFavourites == ["nord", "everforest", "tokyo-night"])
        window.toggleThemeFavourite("nord")
        #expect(main.themeFavourites == ["everforest", "tokyo-night"])
    }

    @Test("An edit on Your menu keeps the rows the pilot command moved and hid while the settings window was open")
    func yourMenuKeepsTheCommands() throws {
        let main = MenuRootSettings(defaults: try Self.defaults()), window = MenuRootSettings(defaults: try Self.defaults())
        window.mainApp = { _, data in try? main.adopt(data) }
        main.root.show(.learn, false)
        main.root.move(.clean, to: 0)
        window.root.move(.system, to: 1)
        window.root.show(.about, false)
        #expect(main.root.shown() == [.clean, .apps, .system, .trigger, .install, .remove, .update, .extensions], "\(main.root.shown())")
        // A row just switched on is moved before its switch has arrived: it stands there once it has.
        let qr = try #require(MenuRoot.extraRows.first { $0.id == "qr" })
        window.root.show(extra: "qr", true)
        window.root.move(.extra(qr), to: 0)
        window.root.move(.about, to: 0)
        main.root.show(extra: "qr", true)
        #expect(main.root.shownRows().first == .extra(qr), "\(main.root.shownRows().map(\.id))")
        window.reset()
        #expect(main.root.isDefault() && main.root.extras == ["qr"])
    }

    @Test("One step up or down on Your menu moves the row picked, and Pilot's last row stays, though its list changed since the window opened (review, 2027-01-02)")
    func oneStepMovesTheRowPicked() throws {
        func pair() throws -> (main: MenuRootSettings, window: MenuRootSettings) {
            let main = MenuRootSettings(defaults: try Self.defaults()), window = MenuRootSettings(defaults: try Self.defaults())
            window.mainApp = { _, data in try? main.adopt(data) }
            return (main, window)
        }
        let top = MenuBranch.top, rest = Array(top.dropFirst(3))
        let up = try pair(), down = try pair(), last = try pair()
        for main in [up.main, down.main] { main.root.move(top[2], to: top.count) }
        up.window.move(.branch(top[2]), to: 1)
        #expect(up.main.root.arranged() == [top[0], top[2], top[1]] + rest, "\(up.main.root.arranged())")
        down.window.move(.branch(top[1]), to: 2)
        #expect(down.main.root.arranged() == [top[0]] + rest + [top[2], top[1]], "\(down.main.root.arranged())")
        for branch in top.dropFirst() { last.main.root.show(branch, false) }
        last.window.root.show(top[0], false)
        #expect(last.main.root.shown() == [top[0]])
    }

    @Test("A row moved on Your menu stands after the row it shows after there, not after a hidden one that stands elsewhere by now (review, 2027-01-02)")
    func movesPastAHiddenRow() throws {
        let main = MenuRootSettings(defaults: try Self.defaults()), window = MenuRootSettings(defaults: try Self.defaults()), top = MenuBranch.top
        for root in [main, window] { root.root.show(top[1], false) }
        main.root.move(top[1], to: top.count)
        window.mainApp = { _, data in try? main.adopt(data) }
        window.move(.branch(top[3]), to: 2)
        #expect(main.root.shown() == window.root.shown(), "\(main.root.shown())")
        // Where both have the hidden row in one place, it keeps it.
        let (same, other) = (MenuRootSettings(defaults: try Self.defaults()), MenuRootSettings(defaults: try Self.defaults()))
        for root in [same, other] { root.root.show(top[1], false) }
        other.mainApp = { _, data in try? same.adopt(data) }
        other.move(.branch(top[3]), to: 2)
        #expect(same.root.arranged() == other.root.arranged(), "\(same.root.arranged())")
    }

    @Test("A right-click menu's Star and Favourite do what they said as the menu opened, though the list changed meanwhile (review, 2027-01-02)")
    func menuDoesWhatItSaid() throws {
        let stars = FolderStars(defaults: try Self.defaults()), wallpapers = WallpaperSettings(defaults: try Self.defaults())
        (stars.mainValue, wallpapers.mainValue) = (nil, nil)
        for on in [true, false] {
            // Made outside while the menu was open.
            stars.toggle("lagoon")
            wallpapers.toggleThemeFavourite("nord")
            stars.set("lagoon", on)
            wallpapers.setThemeFavourite("nord", on)
            #expect(stars.contains("lagoon") == on && wallpapers.themeFavourites.contains("nord") == on)
        }
    }

    @Test("⌘S on a folder design in the launcher does what its row says, though the star changed since the row was made (review, 2027-01-02)")
    func starKeyDoesWhatItsRowSays() throws {
        let stars = FolderStars.shared, was = stars.contains("lagoon")
        defer { stars.set("lagoon", was) }
        let picker = FolderDesignSource([URL(filePath: "/tmp/Designs", directoryHint: .isDirectory)], inGit: [], suggested: [])
        for on in [true, false] {
            stars.set("lagoon", !on)
            let row = try #require(picker.rows().first { $0.target == .action("folders.design:lagoon") })
            #expect(row.ownActions?[1] == (on ? "Star" : "Unstar"))
            stars.set("lagoon", on)
            guard case .keep(_, _, let run) = picker.pick(row, action: 1) else { Issue.record("⌘S closes the picker"); continue }
            _ = run()
            #expect(stars.contains("lagoon") == on)
        }
    }

    @Test("Saving a bind leaves its overlay pick as it is now unless the checkbox was changed (review, 2027-01-02)")
    func bindSaveKeepsAnOutsidePick() {
        func saved(_ now: Set<String>, _ edited: String?, _ target: String, listed: Bool, opened: Bool) -> Set<String> {
            BindEditor.picks(now, edited: edited, freed: true, target: target, listed: listed, opened: opened)
        }
        #expect(saved(["a"], "a", "a", listed: false, opened: false) == ["a"])
        #expect(saved([], "a", "a", listed: true, opened: true) == [])
        #expect(saved(["a"], "a", "a", listed: false, opened: true) == [])
        #expect(saved([], "a", "a", listed: true, opened: false) == ["a"])
        #expect(saved(["a"], "a", "b", listed: true, opened: true) == ["b"])
        #expect(saved([], nil, "b", listed: true, opened: false) == ["b"])
    }

    @Test("In the overlay in the Binds editor keeps the picks the pilot command changed while the settings window was open")
    func overlayPicksKeepTheCommands() throws {
        let main = PilotSettings(defaults: try Self.defaults()), window = PilotSettings(defaults: try Self.defaults())
        main.overlayPicks = ["apps.clipboard", "ai.chat"]
        window.overlayPicks = main.overlayPicks
        window.mainValue = { _, data in try? main.adoptPicks(data) }
        main.overlayPicks = ["apps.clipboard", "dictation.toggle"]
        window.editPicks(window.overlayPicks.union(["engine.reload"]))
        #expect(main.overlayPicks == ["apps.clipboard", "dictation.toggle", "engine.reload"])
        window.editPicks(window.overlayPicks.subtracting(["apps.clipboard"]))
        #expect(main.overlayPicks == ["dictation.toggle", "engine.reload"])
    }

    @Test("A list changed outside the settings window shows there, and the window kept ready goes, so the next open shows it too")
    func outsideListChangesShow() async throws {
        let engine = Engine(), stars = FolderStars.shared, wallpapers = WallpaperSettings.shared, menu = MenuRootSettings.shared
        defer { withExtendedLifetime(engine) {} }
        let sent = OSAllocatedUnfairLock(initialState: [JSONValue]())
        Engine.shared = engine
        let watcher = ControlWatch.shared.add([.store]) { event in sent.withLock { $0.append(event) } }
        defer { ControlWatch.shared.remove(watcher) }
        // Each list, and a change that undoes itself when made again.
        let lists: [(name: String, held: () -> [String], flip: () -> Void)] = [
            (FolderStars.key, { stars.ids }, { stars.toggle("outside") }),
            (WallpaperSettings.themeFavouritesRoute, { wallpapers.themeFavourites }, { wallpapers.toggleThemeFavourite("outside") }),
            (MenuRootSettings.placesKey, { menu.root.hidden.sorted() }, { menu.root.show(.learn, !menu.root.isShown(.learn)) }),
            (PilotSettings.picksKey, { engine.settings.overlayPicks.sorted() }, { engine.settings.overlayPicks.formSymmetricDifference(["outside"]) }),
        ]
        for list in lists {
            let name = "value:\(list.name)"
            Engine.shared = engine
            let shown = SettingsProcess.shown()
            sent.withLock { $0 = [] }
            list.flip()
            let now = list.held()
            #expect(SettingsProcess.shown() != shown, "the window kept ready stays with the old \(list.name)")
            func event() -> JSONValue? { sent.withLock { $0.last { $0.fields["name"]?.string == name } } }
            for _ in 0..<200 where event() == nil { try await Task.sleep(for: .milliseconds(5)) }
            let told = event()
            // One store stands for both processes here: back as the window still has it, then the event.
            list.flip()
            if let told { SettingsMirror.shared.apply(told) }
            #expect(list.held() == now, "\(list.name) shows as it was before the change")
            if list.held() == now { list.flip() }
        }
    }

    @Test("An extension's setting saved in the settings process reaches the main app's preferences.json (live bug, Sven 2026-12-13: AI usage's Providers shown never saved, so Grok stayed off the bar)")
    func anExtensionsSettingReachesTheMainApp() async throws {
        let verbs = ControlVerbs()
        StoreSync.registerVerb(verbs)
        let id = "route-test-\(UUID().uuidString.prefix(8).lowercased())"
        let file = ExtensionStorage.preferences(id)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let bytes = Data(#"{"barProviders":"all"}"#.utf8)
        let answer = await verbs.answer(ControlRequest(verb: "store-write", args: ["ExtensionData/\(id)/preferences.json", bytes.base64EncodedString()]),
                                        peer: Self.child)
        #expect(answer.ok, "\(answer.error?.message ?? "")")
        #expect((try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: JSONValue].self, from: $0) } == ["barProviders": .string("all")])
        for name in ["ExtensionData/../binds.json/preferences.json", "ExtensionData/\(id)/data/x.json", "ExtensionData/Bad_ID/preferences.json"] {
            let refused = await verbs.answer(ControlRequest(verb: "store-write", args: [name, bytes.base64EncodedString()]), peer: Self.child)
            #expect(!refused.ok, "\(name) is not an extension's settings")
        }
        let notJSON = await verbs.answer(ControlRequest(verb: "store-write", args: ["ExtensionData/\(id)/preferences.json", Data("[1".utf8).base64EncodedString()]),
                                         peer: Self.child)
        #expect(!notJSON.ok, "bytes that are no settings object never replace the file")
    }
}

extension SharedLook {
/// The bar both processes edit, in the suites that change it one at a time.
@MainActor @Suite("The bar in the settings window")
struct BarInTheWindowTests {
    /// A change in the bar reads every setting, and one of these tests may be the run's first to: the live list has General
    /// and part 2's only once an engine was up. An engine takes `shared` as it starts: another test's goes back.
    init() {
        let was = Engine.shared
        withExtendedLifetime(Engine()) { _ = SettingsSchema.live }
        Engine.shared = was
    }

    @Test("The settings list asked for before the engine is up has General's and the bar's keys once it is (the bar's suites, 2027-01-02)")
    func settingsAskedEarlyAreNotKept() throws {
        let (was, made) = (Engine.shared, SettingsSchema.made)
        defer { (Engine.shared, SettingsSchema.made) = (was, made) }
        (Engine.shared, SettingsSchema.made) = (nil, nil)
        #expect(throws: ControlError.self) { try SettingsSchema.live.setting("zoom.modifier") }
        try withExtendedLifetime(Engine()) {
            for key in ["zoom.modifier", "bar.clockZone"] { _ = try SettingsSchema.live.setting(key) }
            #expect(SettingsSchema.live === SettingsSchema.live)
        }
    }

    @Test("An edit on the Menu bar page keeps what changed in the bar outside the settings window while it was open (review of the Menu bar page, 2027-01-02)")
    func aBarChangeOutsideTheWindowStays() async throws {
        let main = BarItemsStore.shared, verbs = ControlVerbs(), kept = main.settings, name = "defaults:\(BarItemsStore.key)"
        defer { main.settings = kept }
        StoreSync.registerVerb(verbs)
        let sent = OSAllocatedUnfairLock(initialState: [Data]())
        let watcher = ControlWatch.shared.add([.store]) { event in
            guard event.fields["name"]?.string == name, let data = event.fields["data"]?.string.flatMap({ Data(base64Encoded: $0) }) else { return }
            sent.withLock { $0.append(data) }
        }
        defer { ControlWatch.shared.remove(watcher) }
        // The window's copy as it opened, then a change in the real bar, then an edit on the page, which saves the copy whole.
        let page = BarItemsStore(defaults: try SettingsProcessRouteTests.defaults()) { [:] }
        page.settings = main.settings
        page.takeLate = { page.adopt($0)?() }
        let (outside, inside) = (!main.settings.entry(.memory).on, !main.settings.entry(.cpu).on)
        main.settings.set(.memory, on: outside)
        // It comes during a drag on the page that is then given up.
        page.hold()
        if let data = sent.withLock({ $0.last }) { page.adopt(try JSONDecoder().decode(BarSettings.self, from: data))?() }
        page.release(restore: true)
        page.settings.set(.cpu, on: inside)
        // The page's store tells too in this one process, so only what comes after its send counts as sent back.
        let window = page.settings, told = sent.withLock { $0.count }
        let answer = await verbs.answer(ControlRequest(verb: "store-write", args: [name, try JSONEncoder().encode(window).base64EncodedString()]), peer: SettingsProcessRouteTests.child)
        #expect(answer.ok, "\(answer.error?.message ?? "")")
        #expect(main.settings.entry(.cpu).on == inside, "the page's own edit arrived")
        #expect(main.settings.entry(.memory).on == outside, "the change made outside the window was put back")
        #expect(!sent.withLock { $0 }.dropFirst(told).contains { (try? JSONDecoder().decode(BarSettings.self, from: $0)) == window }, "what the window sent is not sent back to it")
    }

    @Test("A change in the bar that came during a drag is handed on as Pilot's, not kept as the window's own")
    func lateChangeIsPilots() throws {
        let page = BarItemsStore(defaults: try SettingsProcessRouteTests.defaults()) { [:] }, before = page.settings
        var (handed, outside) = ([BarSettings](), before)
        outside.set(.memory, on: !before.entry(.memory).on)
        page.takeLate = { handed.append($0) }
        page.hold()
        #expect(page.adopt(outside) == nil)
        page.release()
        #expect(handed == [outside] && page.settings == before)
    }

    @Test("What a command changed in the bar during a spacer's drag stays, whether the drag changed the width or not (review of the lost edits, 2027-01-02)", arguments: [true, false], [true, false])
    func commandDuringADragStays(_ stretched: Bool, _ switched: Bool) async throws {
        let page = BarItemsStore.shared, kept = page.settings, take = page.takeLate, zone = "bar.clockZone"
        let old = try SettingsSchema.live.get(zone)
        page.takeLate = { page.adopt($0)?() }
        // `pilot set bar.clockZone`, and with `switched` an item too: Pilot tells the bar, then the setting.
        var outside = kept
        outside.clockZone = "Asia/Tokyo"
        if switched { outside.set(.memory, on: !kept.entry(.memory).on) }
        page.hold()
        #expect(page.adopt(outside) == nil)
        await SettingsForwarder.adopt(zone, .string("Asia/Tokyo"))
        #expect(page.settings.clockZone == "Asia/Tokyo", "the setting told on its own is left out")
        if stretched {
            page.settings.setSpacer(width: 77)
            outside.setSpacer(width: 77)
        }
        page.release()
        #expect(page.settings == outside)
        let saved = page.defaults.data(forKey: BarItemsStore.key).flatMap { try? JSONDecoder().decode(BarSettings.self, from: $0) }
        #expect(saved == outside, "what the bar shows is not saved")
        await SettingsForwarder.adopt(zone, old)
        page.takeLate = take
        page.settings = kept
    }

    @Test("A spacer's width slider that goes during its drag, with its page, lets the bar go (review, 2027-01-02)")
    func sliderGoneLetsGo() async throws {
        testApp()
        let page = BarItemsStore(defaults: try SettingsProcessRouteTests.defaults()) { [:] }
        let host = NSHostingView(rootView: AnyView(SpacerSlider(store: page)))
        // Never shown: a window for the slider to appear in.
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 40), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        page.hold()
        page.settings.setSpacer(width: 77)
        func saved() -> BarSettings? { page.defaults.data(forKey: BarItemsStore.key).flatMap { try? JSONDecoder().decode(BarSettings.self, from: $0) } }
        #expect(saved() != page.settings, "a drag saves nothing yet")
        host.rootView = AnyView(EmptyView())
        host.layoutSubtreeIfNeeded()
        for _ in 0..<50 where saved() != page.settings { try await Task.sleep(for: .milliseconds(20)) }
        #expect(saved() == page.settings, "the bar stays held, so no later edit is saved")
    }
}
}
