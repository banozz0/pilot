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
