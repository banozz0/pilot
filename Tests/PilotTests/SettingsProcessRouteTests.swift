import Foundation
import PilotCore
import Testing
@testable import Pilot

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

        // Look › Wallpaper's folders, the child's started as the rig's are: an image outside ~/Pictures, asking nothing.
        let wallpaper = WallpaperSettings(defaults: try Self.defaults())
        wallpaper.reset()
        wallpaper.add([rig.pictures])
        wallpaper.remove(WallpaperCycle.standardFolder.path)
        let sentWallpaper = Sent()
        wallpaper.mainApp = { sentWallpaper.requests.append(ControlRequest(verb: $0, args: $1)) }
        let image = rig.pictures.appending(path: "a.jpg").resolvingSymlinksInPath()
        wallpaper.add([image])
        wallpaper.remove(rig.pictures.standardizedFileURL.path)
        await Self.replay(sentWallpaper, on: rig.verbs, "wallpaper-sources")
        #expect(rig.wallpaper.sources == wallpaper.sources && rig.asked.isEmpty, "\(rig.wallpaper.sources) \(wallpaper.sources)")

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
}
