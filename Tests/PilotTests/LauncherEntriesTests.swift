import AppKit
import PilotCore
import Testing
@testable import Pilot

/// Speed T26: the launcher's entries are built again only when what they are built from changed (LauncherInputs); which
/// apps run, the switches and the call to join are read at every open. Reads this Mac's apps, running apps and switches
/// as an open does, writes nothing.
@MainActor
@Suite("Launcher entries", .serialized)
struct LauncherEntriesTests {
    static func built(_ work: () -> Void) -> Int {
        let before = SpeedCounts.now()["launcher entries built"] ?? 0
        work()
        return (SpeedCounts.now()["launcher entries built"] ?? 0) - before
    }

    static let script = ScriptCommand(file: "zz-launcher-test.sh", header: "#!/bin/bash\n# @pilot.title Launcher cache test\n# @pilot.mode silent\n")

    @Test("An open with nothing changed builds no entries; a changed script builds them again")
    func keptUntilAnInputChanges() {
        let engine = Engine()
        PilotMenu.forgetEntries()
        var first: [MenuEntry] = [], again: [MenuEntry] = []
        #expect(Self.built { first = PilotMenu.entries(engine, scripts: [], extensions: []) } == 1)
        #expect(Self.built { again = PilotMenu.entries(engine, scripts: [], extensions: []) } == 0)
        #expect(first == again && first.count > 100)
        var scripted: [MenuEntry] = []
        #expect(Self.built { scripted = PilotMenu.entries(engine, scripts: [Self.script], extensions: []) } == 1)
        #expect(scripted.contains { $0.title == "Launcher cache test" } && !again.contains { $0.title == "Launcher cache test" })
    }

    /// The entries as they were built before the cache, every input read at the call: the kept ones with what changes by
    /// the minute set are the same rows.
    @Test("Kept entries with the running apps and switches set are the rows a full build makes")
    func keptEqualsBuilt() {
        let engine = Engine()
        PilotMenu.forgetEntries()
        _ = PilotMenu.entries(engine, scripts: [Self.script], extensions: [])
        let kept = PilotMenu.entries(engine, scripts: [Self.script], extensions: [])
        let scripts = [Self.script], apps = AppsModule.installedApps(), installed = Extension.menu([], catalogue: ExtensionCatalogueMenu.actionID)
        let built = MenuEntries.build(apps: apps, actions: Extension.actions(ScriptCommand.actions(engine.bindActions, with: scripts), with: []),
                                      store: engine.binds.store, roleApps: AppsModule.roleApps(), menu: AppsModule.menuID, openID: AppsModule.openID(bundle:),
                                      running: Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)),
                                      extras: [MenuLayout.system("Sound"): SystemModule.outputRows(hiding: .shared)].merging(installed.extras) { mine, _ in mine },
                                      branches: installed.branches, switches: SystemModule.switchStates(), fills: ScriptCommand.fills(scripts))
        let links = QuicklinkBook.shared.links
        let rows = MenuEntries.commands(built, catalogue: DriveModule.catalogue, installed: Set(apps.map(\.bundle))) + MenuEntries.quicklinks(links)
        let full = rows + MenuFallbacks.templates(MenuRootSettings.shared.fallbacks ?? [], links: links, among: rows) + PilotMenu.joinRow(DockCalendar.shared.calls)
        #expect(kept == full)
    }

    /// Sven, 2026-12-24: a 574 ms open on a busy Mac. Asked at every open, the sound outputs alone took up to 180 ms.
    @Test("A second open asks macOS neither for the sound outputs nor for the running apps, and a change asks again")
    func macOSAskedOnce() {
        let engine = Engine()
        _ = PilotMenu.entries(engine, scripts: [], extensions: [])
        let before = SpeedCounts.now()
        _ = PilotMenu.entries(engine, scripts: [], extensions: [])
        let after = SpeedCounts.now()
        for name in ["running apps read", "sound outputs read"] {
            let once: Int = before[name] ?? 0, now: Int = after[name] ?? 0
            #expect(once > 0, "\(name)")
            #expect(now == once, "\(name)")
        }
        var reads = 0, changed: (@MainActor () -> Void)?
        let answer = KeptAnswer(read: { reads += 1; return reads }, follow: { changed = $0; return NSObject() })
        #expect(answer.now() == 1 && answer.now() == 1)
        changed?()
        #expect(answer.now() == 2 && answer.now() == 2)
        let unfollowed = KeptAnswer(read: { reads += 1; return reads }, follow: { _ in nil })
        #expect(unfollowed.now() == 3 && unfollowed.now() == 4)
    }

    /// What macOS's Wi-Fi service said while its connection was down is never heard: the switch stood wrong until the next change.
    @Test("A broken connection to macOS's Wi-Fi service has the next ask read again, a lost one every ask")
    func wifiConnectionBroken() async {
        final class Held { var answer: KeptAnswer<Int>?, watch: WiFiPowerWatch?, reads = 0 }
        let held = Held()
        held.answer = KeptAnswer(read: { held.reads += 1; return held.reads }, follow: {
            held.watch = WiFiPowerWatch($0, lost: { held.answer?.lose() }, start: { _ in true })
            return held.watch
        })
        func told() async { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }
        #expect(held.answer?.now() == 1 && held.answer?.now() == 1)
        held.watch?.clientConnectionInterrupted()
        await told()
        #expect(held.answer?.now() == 2 && held.answer?.now() == 2)
        held.watch?.clientConnectionInvalidated()
        await told()
        #expect(held.answer?.now() == 3 && held.answer?.now() == 4)
        held.answer = nil
    }

    @Test("Escape from a menu opened straight into Emoji finds the root's rows, set while the branch changes")
    func rowsOnTheWayOut() {
        let entries = PilotMenu.entries(Engine(), scripts: [], extensions: [])
        let model = MenuModel(nav: MenuNavigator(entries: [], branch: .emoji))
        model.onBranch = { [weak model] _ in
            guard let model else { return }
            model.nav = MenuNavigator(entries: entries).standing(as: model.nav, leaving: .emoji)
        }
        _ = model.nav.handle(.escape)
        #expect(model.nav.branch == MenuBranch.emoji.parent && model.nav.selected?.target == .branch(.emoji))
        model.onBranch = nil
        _ = model.nav.handle(.escape)
        model.nav.query = "Finder"
        #expect(model.nav.rows.contains { $0.target == .app("com.apple.finder") })
    }

    @Test("What changes by the minute is set on kept rows: an app's running, a switch's state; other rows keep theirs")
    func liveRows() {
        let rows = [MenuEntry(title: "Zed", target: .app("dev.zed.Zed")), MenuEntry(title: "Mail", target: .app("com.apple.mail"), running: true),
                    MenuEntry(title: "Wi-Fi", target: .action("system.wifi")), MenuEntry(title: "Own", target: .action("ext.own"), isOn: true)]
        let live = PilotMenu.live(rows, running: ["dev.zed.Zed"], switches: ["system.wifi": false])
        #expect(live.map(\.running) == [true, false, false, false])
        #expect(live.map(\.isOn) == [nil, nil, false, true])
    }

    /// LauncherInputs.same compares an action by each of its fields: one added to BindsPage.ActionInfo must be compared
    /// there too, or a change to it alone would keep the old rows.
    @Test("LauncherInputs compares every field BindsPage.ActionInfo has")
    func everyActionField() {
        let info = BindsPage.ActionInfo(id: "a", label: "A", module: "m", icon: nil, keywords: "k")
        #expect(Mirror(reflecting: info).children.map(\.label) == ["id", "label", "module", "icon", "keywords"])
    }
}
