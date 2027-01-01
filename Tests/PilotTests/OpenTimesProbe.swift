// First-open probe (2026-12-29, Sven: "launcher 1st open is a bit slow and topbar and dock i think aswell"): how long the
// launcher, each bar popover, Other apps, the workspace overview, the bars and the docks take from the call to their first
// commit, the first time and the next ones, in a hidden test process. Env-gated and alone: PILOT_OPENTIMES=<part>,
// PILOT_STORE=<folder> (its defaults.plist holds the look, bar and dock to draw). One part a process, or its first open is
// not a first one: launcher, parts, theme, popover:<name>, overview, bars, docks, hover. The bars and docks are up before
// every other part, as they are in Pilot before anybody presses a key. PILOT_OPENTIMES_AHEAD=1 reads the app list off the
// main thread first, as PilotApp does. Its windows are off every screen, clear and never key: what the window server and the
// key press add is not in it. Lines: `[open] <what>|<ms of each open>|<ms of each on the main thread>|<MB added>`, and
// `[speed]`, the same sum before and after, since a busy Mac holds the whole process back.
#if DEBUG
import AppKit
@testable import PilotCore
import SwiftUI
import Testing
@testable import Pilot

extension SharedLook {
@MainActor
@Suite("Open times", .serialized)
struct OpenTimesProbe {
    nonisolated static let env = ProcessInfo.processInfo.environment
    nonisolated static let part = env["PILOT_OPENTIMES"]
    nonisolated static let far = CGPoint(x: -20_000, y: -20_000)

    static func ms(_ from: ContinuousClock.Instant) -> Double { (ContinuousClock.now - from) / .milliseconds(1) }

    /// The Mac's speed for this process now: one sum, always the same.
    static func speed(_ when: String) {
        drawingQoS()
        let start = ContinuousClock.now
        var x: UInt64 = 1
        for i in 0..<3_000_000 as Range<UInt64> { x = x &* 6_364_136_223_846_793_005 &+ i }
        print("[speed] \(when)|\(String(format: "%.1f", ms(start)))|\(x & 1)")
    }

    /// From before `work` to the commit after it, and how much of that `work` itself held the main thread.
    static func open(_ work: () -> Void) -> (drawn: Double, held: Double) {
        drawingQoS()
        let start = ContinuousClock.now
        var drawn: Double?
        work()
        let held = ms(start)
        _ = AfterCommit.observe(repeats: false) { drawn = ms(start) }
        let until = Date().addingTimeInterval(5)
        while drawn == nil, Date() < until { RunLoop.current.run(mode: .default, before: Date() + 0.002) }
        return (drawn ?? 5_000, held)
    }

    /// `work` `times` times, `after` between; a line with every time and what the lot added.
    static func say(_ name: String, times: Int = 4, after: () -> Void = {}, _ work: () -> Void) {
        let foot = Diagnostics.footprintMB() ?? 0
        var opens: [(drawn: Double, held: Double)] = []
        for _ in 0..<times {
            autoreleasepool {
                opens.append(open(work))
                CPUProbe.pump(0.2)
                after()
            }
            CPUProbe.pump(0.2)
        }
        func list(_ values: [Double]) -> String { values.map { String(format: "%.0f", $0) }.joined(separator: " ") }
        print("[open] \(name)|\(list(opens.map(\.drawn)))|\(list(opens.map(\.held)))|\(String(format: "%+.1f", (Diagnostics.footprintMB() ?? 0) - foot))")
        fflush(stdout)
    }

    static func popover(_ name: String, _ content: @escaping () -> AnyView) {
        var panel: KeyPanel?
        say("popover \(name)", after: { panel?.contentView = nil; panel?.orderOut(nil); panel = nil }) {
            panel = BarPanelWindow.keyPanel(content().extensionGlass().environment(\.barPopoverRoom, 900), surface: .barPopovers, level: .popUpMenu, takesKey: false) {
                CGRect(origin: far, size: $0)
            }
            panel?.alphaValue = 0
        }
    }

    @Test("What each first and later open takes", .enabled(if: part != nil))
    func opens() async throws {
        testApp()
        DisplayFaces.directory = LookThemeTests.fonts
        let part = try #require(Self.part), store = try #require(Self.env["PILOT_STORE"])
        Self.speed("before")
        let engine = Engine()
        DockFixture.install(nil, on: engine.dock)
        let rig = try CPUProbe.Rig(file: URL(filePath: store).appending(path: "defaults.plist").path(percentEncoded: false))
        await rig.menus.refresh().value
        CPUProbe.pump(0.5)
        let islands = { rig.show(TopBarSide.allCases, screens: [3440, 1920]) }
        if part.hasPrefix("mem:") { return memory(String(part.dropFirst("mem:".count)), engine, rig) }
        if part == "bars" { Self.say("bars, three islands on two screens", times: 3, after: { rig.close() }, islands) }
        islands()
        CPUProbe.pump(0.5)
        // Their own icons and names: the app list is read by nothing before the part itself.
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.prefix(14).enumerated().map { i, app in
            DockRunning(bundleID: app.bundleIdentifier, url: app.bundleURL, name: app.localizedName ?? "?", pid: Int32(90_000 + i))
        }
        engine.dock.readRunning = { running }
        engine.dock.refreshRunning()
        if part == "docks" {
            var shown: [NSWindow] = []
            Self.say("two docks", times: 3, after: { shown.forEach { $0.close() }; shown = [] }) { shown = dockHosts(engine, rig) }
        }
        let docks = dockHosts(engine, rig)
        CPUProbe.pump(1)
        if Self.env["PILOT_OPENTIMES_AHEAD"] == "1" { await Task.detached(priority: .utility) { AppsModule.readFoldersAhead() }.value }
        CPUProbe.pump(1)
        let cold = Diagnostics.footprintMB() ?? 0
        let menu = PilotMenu()
        if let mode = Self.env["PILOT_OPENTIMES_WARM"], !mode.isEmpty {
            for step in mode.split(separator: "+") { warm(String(step), engine, menu) }
            CPUProbe.pump(3)
            print("[warm] \(mode)|\(String(format: "%+.1f", (Diagnostics.footprintMB() ?? 0) - cold))")
        }
        if let hold = Self.env["PILOT_OPENTIMES_HOLD"].flatMap(Double.init) { print("[hold] \(getpid())"); fflush(stdout); CPUProbe.pump(hold) }
        print("[rest] before|\(String(format: "%.1f", Diagnostics.footprintMB() ?? 0))")
        switch part {
        case "launcher": launcher(engine, menu)
        case "parts": parts(engine)
        case "theme": theme(engine)
        case "overview": overview(engine)
        case "hover": hover(docks[0], running: Array(running))
        case let name where name.hasPrefix("popover:"): popovers(engine, rig, only: String(name.dropFirst("popover:".count)))
        default: break
        }
        CPUProbe.pump(2)
        print("[rest] after|\(String(format: "%.1f", Diagnostics.footprintMB() ?? 0))")
        Self.speed("after")
        docks.forEach { $0.close() }
        rig.close()
    }

    private static func rows(_ engine: Engine) -> [MenuEntry] { PilotMenu.entries(engine, scripts: ScriptCommand.find(), extensions: Extension.find().extensions) }

    /// The launcher opened and closed in `menu`: rows, model, panel, window, first commit, each step's ms under `named`.
    private func opening(_ engine: Engine, _ menu: PilotMenu, _ named: String, times: Int) {
        var panel: NSPanel?, steps: [String] = []
        let look = Look.shared.launcherLook
        Self.say("\(named) (\(look))", times: times, after: { panel?.orderOut(nil); menu.putAway(look) }) {
            let start = ContinuousClock.now
            let rows = Self.rows(engine), read = Self.ms(start)
            let nav = MenuNavigator(entries: rows, branch: nil, frecency: Frecency(), favourites: FavouriteBook.shared.favourites, aliases: AliasBook.shared.aliases,
                                    root: MenuRootSettings.shared.offered, hub: look == .hub)
            let model = MenuModel(nav: nav)
            model.look = look
            let modelled = Self.ms(start)
            let made = PanelTestSupport.hide(menu.keptPanel(model)), built = Self.ms(start)
            made.setFrameOrigin(Self.far)
            made.orderFront(nil)
            panel = made
            steps.append(String(format: "rows %.0f, model %.0f, panel %.0f, shown %.0f", read, modelled - read, built - modelled, Self.ms(start) - built))
        }
        print("[steps] \(named)|\(steps.joined(separator: " / "))")
    }

    /// A way to have the first open's work done before it, each timed; what it leaves in memory is `[warm]`.
    private func warm(_ how: String, _ engine: Engine, _ menu: PilotMenu) {
        let start = ContinuousClock.now
        let other = PilotMenu()
        /// A list of `rows` in a panel off every screen, to its first commit, then gone.
        func shown(_ rows: [MenuEntry]) {
            let model = rows.isEmpty ? KeptMenu.blank() : MenuModel(nav: MenuNavigator(entries: rows, branch: nil, frecency: Frecency(), hub: Look.shared.launcherLook == .hub))
            model.look = Look.shared.launcherLook
            let panel = PanelTestSupport.hide(other.keptPanel(model))
            _ = Self.open { panel.setFrameOrigin(Self.far); panel.orderFront(nil) }
            panel.orderOut(nil)
            panel.contentView = nil
        }
        autoreleasepool {
            switch how {
            case "rows": _ = Self.rows(engine)
            case "keep": _ = menu.keptPanel(KeptMenu.blank())
            case "drop": other.keptPanel(KeptMenu.blank()).contentView = nil
            case "shown": shown([])
            case "listed": shown(Array(Self.rows(engine).prefix(12)))
            case "whole": shown(Self.rows(engine))
            default: break
            }
        }
        print("[warm] \(how) held the main thread|\(String(format: "%.0f", Self.ms(start)))")
        CPUProbe.pump(0.3)
    }

    private func launcher(_ engine: Engine, _ menu: PilotMenu) {
        opening(engine, menu, "launcher", times: 4)
        if Self.env["PILOT_OPENTIMES_WARM"] != nil { return }
        // Half a minute untouched: as long as a run can wait. What hours do (memory squeezed, a download) it cannot say.
        CPUProbe.pump(30)
        opening(engine, menu, "launcher after 30 s", times: 2)
    }

    private func parts(_ engine: Engine) {
        func part(_ name: String, _ work: () -> Void) {
            let start = ContinuousClock.now
            work()
            print("[part] \(name)|\(String(format: "%.1f", Self.ms(start)))")
        }
        for round in ["first", "again"] {
            part("\(round), scripts and extensions found") { _ = (ScriptCommand.find(), Extension.find()) }
            part("\(round), apps scanned") { _ = AppsModule.installedApps() }
            part("\(round), sound outputs") { _ = SystemModule.outputRows(hiding: .shared) }
            part("\(round), role apps") { _ = AppsModule.roleApps() }
            part("\(round), switches read") { _ = SystemModule.switchStates() }
            part("\(round), rows") { _ = Self.rows(engine) }
        }
        // What a download costs the next open: the folders scanned again, whatever is kept.
        part("the scan alone") { _ = AppsModule.installedAppFiles() }
    }

    private func theme(_ engine: Engine) {
        let menu = PilotMenu(), before = Look.shared.themeID
        opening(engine, menu, "launcher", times: 2)
        var ids = PilotTheme.designed.map(\.id).filter { $0 != before }.prefix(4).map { $0 }
        Self.say("a theme change, bars and docks up", times: 1) { Look.shared.preview(ids.removeFirst()); CPUProbe.pump(0.001) }
        opening(engine, menu, "launcher after a theme", times: 2)
        Self.say("a later theme change, bars and docks up", times: 3) { Look.shared.preview(ids.removeFirst()); CPUProbe.pump(0.001) }
        Look.shared.preview(before)
    }

    private func overview(_ engine: Engine) {
        let overview = OverviewController(tiler: engine.observers.tiler, names: { _ in nil }, layout: { _ in .unset })
        overview.pictures.seed(OverviewRenders.stills())
        overview.seed(OverviewRenders.desks, focused: "2", size: OverviewRenders.size)
        var window: NSWindow?
        Self.say("workspace overview", after: { window?.close(); window = nil }) {
            window = MemOwnersProbe.window(NSHostingView(rootView: OverviewView(model: overview).styled(.overlay).pilotTheme()),
                                           CGRect(origin: Self.far, size: OverviewRenders.size))
        }
    }

    private func dockHosts(_ engine: Engine, _ rig: CPUProbe.Rig) -> [NSWindow] {
        [BarWallpapers.main, "probe"].enumerated().map { i, screen in
            let place = engine.dock.place(screen), drag = DockDrag()
            drag.dock = place
            let host = NSHostingView(rootView: DockView(place: place, screen: screen, tiler: engine.observers.tiler, observers: engine.observers,
                                                        sources: rig.sources, store: rig.store, drag: drag))
            host.sizingOptions = []
            return MemOwnersProbe.window(host, CGRect(x: -20_000, y: -20_000 + CGFloat(i) * 200, width: 1400, height: 100))
        }
    }

    /// The pointer onto the dock's icons, then along them, through the view's own tracking areas as AppKit tells of it; and
    /// the right-click menu's rows (the menu itself is macOS's). `[hover]` says whether the dock drew any other for it.
    private func hover(_ dock: NSWindow, running: [DockRunning]) {
        guard let host = dock.contentView else { return }
        func picture() -> Data? { snapshot(host)?.tiffRepresentation }
        func areas(_ view: NSView) -> [NSTrackingArea] { view.trackingAreas + view.subviews.flatMap(areas) }
        let rest = picture()
        var x: CGFloat = 640
        func event(_ type: NSEvent.EventType, _ number: Int) -> NSEvent? {
            let at = NSPoint(x: x, y: 45), now = ProcessInfo.processInfo.systemUptime
            return type == .mouseMoved
                ? NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: now, windowNumber: dock.windowNumber, context: nil, eventNumber: number, clickCount: 0, pressure: 0)
                : NSEvent.enterExitEvent(with: type, location: at, modifierFlags: [], timestamp: now, windowNumber: dock.windowNumber, context: nil, eventNumber: number, trackingNumber: 0, userData: nil)
        }
        var entered = false
        Self.say("the pointer over the dock's icons", times: 8) {
            x += 12
            for area in areas(host) {
                guard let owner = area.owner as? NSResponder else { continue }
                if !entered, let on = event(.mouseEntered, 1) { owner.mouseEntered(with: on) }
                if let move = event(.mouseMoved, 2) { owner.mouseMoved(with: move) }
            }
            entered = true
        }
        print("[hover] \(areas(host).count) tracking areas, the dock drew \(picture() == rest ? "the same: no hover reached it" : "its icons grown")")
        guard let first = running.first else { return }
        let app = DockApp(bundleID: first.bundleID, url: first.url, name: first.name, pinned: true, pid: first.pid, windows: 0, front: false)
        Self.say("dock menu's rows") {
            _ = DockMenuItem.menu(app, windows: [], workspaces: ["1", "2", "3"], docks: [], shown: DockSet.all, widget: nil)
        }
    }

    /// What each surface holds drawn as it is, and as a bare AppKit stand-in with the same icons and words (no hover, no
    /// animation, no VoiceOver, so the least a rewrite could hold), over a process that has SwiftUI up already:
    /// mem:bars, mem:docks, mem:launcher, each with ` plain`.
    private func memory(_ what: String, _ engine: Engine, _ rig: CPUProbe.Rig) {
        var kept: [AnyObject] = [MemOwnersProbe.window(NSHostingView(rootView: Text("Up").styled(.overlay).pilotTheme()), CGRect(origin: Self.far, size: CGSize(width: 200, height: 40)))]
        let icons = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.prefix(14).compactMap { app in app.bundleURL.map { NSWorkspace.shared.icon(forFile: $0.path) } }
        func plain(_ size: CGSize, items: Int, icon side: CGFloat, words: Bool) -> NSWindow {
            let view = NSView(frame: CGRect(origin: .zero, size: size))
            for i in 0..<items {
                let picture = NSImageView(frame: CGRect(x: CGFloat(i) * (words ? side + 60 : side + 6), y: 4, width: side, height: side))
                picture.image = icons.isEmpty ? nil : icons[i % icons.count]
                view.addSubview(picture)
                guard words else { continue }
                let label = NSTextField(labelWithString: "Item \(i)")
                label.frame = CGRect(x: picture.frame.maxX + 4, y: 4, width: 54, height: 18)
                view.addSubview(label)
            }
            return MemOwnersProbe.window(view, CGRect(origin: Self.far, size: size))
        }
        CPUProbe.pump(2)
        let foot = Diagnostics.footprintMB() ?? 0, live = MemPagesProbe.malloc()
        switch what {
        case "bars": rig.show(TopBarSide.allCases, screens: [3440, 1920])
        case "bars plain": for _ in 0..<6 { kept.append(plain(CGSize(width: 1100, height: 40), items: 6, icon: 18, words: true)) }
        case "docks": kept += dockHosts(engine, rig)
        case "docks plain": for _ in 0..<2 { kept.append(plain(CGSize(width: 1400, height: 100), items: 24, icon: 48, words: false)) }
        case "launcher":
            let menu = PilotMenu()
            kept.append(menu)
            opening(engine, menu, "launcher", times: 2)
        case "launcher plain":
            let rows = Self.rows(engine)
            kept.append(rows as NSArray)
            for _ in 0..<1 { kept.append(plain(CGSize(width: 1200, height: 60), items: 14, icon: 24, words: true)) }
        default: break
        }
        CPUProbe.pump(4)
        let after = MemPagesProbe.malloc()
        print(String(format: "[mem] %@|footprint %+.1f|live %+.1f|blocks %+d", what, (Diagnostics.footprintMB() ?? 0) - foot, after.mb - live.mb, after.blocks - live.blocks))
        withExtendedLifetime(kept) {}
        rig.close()
    }

    /// One popover by name, or "all" in turn, where only the first is a session's first popover.
    private func popovers(_ engine: Engine, _ rig: CPUProbe.Rig, only: String) {
        let displays = SetupDisplays(system: SetupDisplaysTests.FakeDisplays(), after: SetupKeepAwakeTests.FakeTime().after)
        var sources = rig.sources
        sources.displays = { displays }
        sources.brightness = { nil }
        let from = sources
        func show(_ name: String, _ content: @escaping () -> AnyView) { if only == "all" || only == name { Self.popover(name, content) } }
        show("Pilot menu") { engine.dropdown }
        for kind: BarKind in [.workspaces, .focusedApp, .volume, .keyboardLayout, .displays, .power, .clock, .timer, .keepAwake, .extensions, .modes, .cpu, .memory, .network] {
            show(kind.rawValue) { AnyView(BarPopover(kinds: [kind], sources: from, store: rig.store)) }
        }
        let fake = MenuAppsTests.FakeExtras(), apps = MenuApps(reader: fake, ownPid: 13)
        show("other apps") { AnyView(OtherAppsPanelContent(model: OtherAppsPanelModel(apps: apps, store: rig.store, chevron: nil))) }
        let windows = (0..<4).map { AeroWindow(id: $0, appName: "TextEdit", bundleId: "com.apple.TextEdit", pid: 1, workspace: "\($0 + 1)", monitorId: 1, layout: "h_tiles", title: "Note \($0)") }
        show("dock window list") { AnyView(DockWindowList(app: "TextEdit", windows: windows) { _ in }) }
    }
}
}
#endif
