import AppKit
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// macOS's own Quit & Reopen (System Settings' sheet after Screen Recording is turned on) quits the settings process, waits
/// for it to end, then opens Pilot. A settings process that ended before the main app had the open handed to the main app,
/// still quitting, and no Pilot came back (Sven's 1.4.6 VM check 5, 2026-12-07; a probe app laid out the same way).
@Suite("Settings process ending")
struct SettingsRoleEndingTests {
    @Test("A quit or relaunch the main app took ends the settings process with the main app; a close, or a quit not taken, at once")
    func endsAfterMainApp() {
        #expect(SettingsRole.ending(asked: ["quit"], answered: true) == .withMainApp)
        #expect(SettingsRole.ending(asked: ["relaunch", "Screen Recording"], answered: true) == .withMainApp)
        #expect(SettingsRole.ending(asked: nil, answered: false) == .now)
        #expect(SettingsRole.ending(asked: ["quit"], answered: false) == .now)
    }
}

/// A change made just before the window closed was lost (2027-01-01): a page saves its resting draft as it goes, the
/// block's edit waits for the tiler, and the process ended on what had been queued by then.
@MainActor @Suite("Settings process: the last change before a close", .serialized)
struct SettingsLastChangeTests {
    /// The app window on `page`, never shown; its close ends in `sendLast`, then `ended`, as the settings process's does.
    private func window(_ page: some View, _ block: PilotBlockStore, ended: @escaping @MainActor () -> Void) throws -> AppWindowController {
        let c = AppWindowController()
        c.autosaveName = nil
        c.applyDockIcon = { _ in }
        c.countsWindow = { [weak c] in $0 === c?.window }
        c.quit = {}
        c.prepare()
        try #require(c.window).contentView = NSHostingView(rootView: page)
        SettingsRole.watchClose(c) {
            RunLoop.main.perform(inModes: [.common]) {
                Task { @MainActor in
                    await SettingsRole.sendLast(block)
                    ended()
                }
            }
        }
        return c
    }

    private func block() throws -> (PilotBlockStore, UserDefaults) {
        let defaults = try #require(UserDefaults(suiteName: testSuite()))
        defaults.set(try JSONEncoder().encode(PilotBlock(gaps: .init(inner: 24, outer: 24))), forKey: "pilotBlock")
        return (PilotBlockStore(tiler: TilerService(engine: WorkspaceListTests.FakeTiler(), tip: { _ in }), defaults: defaults) { _ in [:] }, defaults)
    }

    private func savedGap(_ defaults: UserDefaults) -> Int? {
        defaults.data(forKey: "pilotBlock").flatMap { try? JSONDecoder().decode(PilotBlock.self, from: $0) }?.gaps.inner
    }

    private func until(_ done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(done(), "the close never ended")
    }

    @Test("A gap moved and the window closed before the slider rests is in the store when the process ends")
    func gapMovedAtTheClose() async throws {
        testApp()
        let engine = Engine(), (block, defaults) = try block()
        var ended = false, atEnd: Int?
        let c = try window(TilingBody(block: block, settings: engine.settings, apps: []).environment(engine).pilotTheme(), block) {
            (ended, atEnd) = (true, savedGap(defaults))
        }
        let assistive = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        NSApp.accessibilitySetValue(true, forAttribute: assistive)
        defer { NSApp.accessibilitySetValue(false, forAttribute: assistive) }
        let content = try #require(c.window?.contentView)
        content.layoutSubtreeIfNeeded()
        PanelTestSupport.pump()
        let slider = try #require(DisplayNicknameUITests.element("Gap between windows", in: content))
        #expect(slider.accessibilityPerformIncrement?() == true)
        PanelTestSupport.pump(0.1)
        #expect(savedGap(defaults) == 24, "the slider rested before the close")

        c.window?.close()
        try await until { ended }
        #expect(atEnd.map { $0 > 24 } == true, "the store held \(atEnd ?? -1) as the process ended")
    }

    @Test("A change already on its way to the main app is answered before the process ends")
    func sendUnderwayAtTheClose() async throws {
        let engine = Engine()
        var answered = false
        SettingsForwarder.begin { try? await Task.sleep(for: .milliseconds(50)); answered = true }
        await SettingsForwarder.drain()
        #expect(answered)
        withExtendedLifetime(engine) {}
    }

    @Test("An app's rule added and the window closed at once has reached the main app when the process ends")
    func ruleAddedAtTheClose() async throws {
        testApp()
        let engine = Engine(), (block, _) = try block()
        block.mainApp = MainApp.forward
        var ended = false, sent: [String] = [], atEnd: [String] = []
        let real = StoreSync.sender
        defer { StoreSync.sender = real }
        StoreSync.sender = { request in
            try? await Task.sleep(for: .milliseconds(20))
            sent.append(([request.verb] + request.args).joined(separator: " "))
            return .failure(request.id, ControlError(.notReady, "a test"))
        }
        let c = try window(EmptyView(), block) { (ended, atEnd) = (true, sent) }
        block.edit { $0.rules.append(.init(appId: "com.apple.Safari", workspace: "4")) }
        c.window?.close()
        try await until { ended }
        #expect(atEnd == ["add app-rules --app com.apple.Safari --workspace 4"])
        withExtendedLifetime(engine) {}
    }

    /// The window sends a new size as `set` and the dock whole beside it. The size arrives first, so Pilot tells the window the
    /// dock from before (2027-01-02). In this suite because its closes empty the same queue.
    @Test("The dock from before an edit does not come back in the settings window while the edit is on its way", .enabled(if: UserDefaults.runStore != nil))
    func anOlderDockStaysOut() async throws {
        let name = "defaults:\(DockController.settingsKey)", engine = Engine(), window = engine.dock, apps = [DockAppWidgetTests.calendarPin]
        let real = DockController(defaults: try #require(UserDefaults(suiteName: testSuite())), readPins: { [] }, writeRoom: { _ in }, panels: DockNoWindow())
        let (seeded, started) = (SettingsSeed.seeded, window.stored)
        window.told = { _, _ in }
        window.settings.kept = []
        real.take(window.stored)
        let size: DockSize = window.settings.size == .large ? .small : .large
        var toldTheOld = false
        real.told = { data, itsOwn in
            guard !itsOwn else { return }
            toldTheOld = true
            Engine.shared = engine
            StoreSync.adopt(name, data)
        }
        let verbs = ControlVerbs()
        verbs.register(ControlVerb("store-write", help: "The dock, the size before it.") { call in
            real.settings.size = size
            if let data = Data(base64Encoded: call.words[1]), let sent = try? JSONDecoder().decode(DockSettings.self, from: data) { real.take(sent) }
            return .bool(true)
        })
        let socket = ControlSocket(path: ControlSocketTests.tempPath(), verbs: verbs)
        #expect(socket.start())
        setenv("PILOT_SOCKET", socket.path.path(percentEncoded: false), 1)
        SettingsSeed.seeded = true
        defer {
            unsetenv("PILOT_SOCKET")
            socket.stop()
            window.adopt(started)
            SettingsSeed.seeded = seeded
        }

        window.settings.size = size
        window.settings.kept = apps
        StoreSync.send(name, try JSONEncoder().encode(window.stored))
        await StoreSync.drain()
        #expect(toldTheOld && real.stored.kept == apps && real.stored.size == size)
        #expect(window.stored.kept == apps, "the window shows the dock from before the edit")
    }

    @Test("Two stars put on right after each other in the settings window both arrive")
    func quickStarsBothArrive() async throws {
        let main = FolderStars(defaults: try SettingsProcessRouteTests.defaults()), real = StoreSync.writer
        let window = FolderStars(defaults: try SettingsProcessRouteTests.defaults())
        defer { StoreSync.writer = real }
        StoreSync.writer = { request in
            if request.args[0] == "value:\(FolderStars.key)", let data = Data(base64Encoded: request.args[1]) { try? main.adopt(data) }
            return nil
        }
        main.mainValue = nil
        window.mainValue = MainApp.change
        window.toggle("lagoon")
        window.toggle("mint")
        await StoreSync.drain()
        #expect(main.ids == ["lagoon", "mint"])
    }

    @Test("A list from before an edit does not undo it in the settings window, and the newest one shows once the edit is answered")
    func listWaitsForTheEdit() async throws {
        let window = FolderStars.shared, was = window.ids, real = StoreSync.writer, name = "value:\(FolderStars.key)"
        defer { (StoreSync.writer, window.mainValue) = (real, nil); for id in window.ids where !was.contains(id) { window.toggle(id) } }
        let before = try JSONEncoder().encode([was + ["lagoon"]]), after = try JSONEncoder().encode([was + ["lagoon", "mint"]])
        var kept = false
        StoreSync.writer = { request in
            guard request.args[0] == name else { return nil }
            StoreSync.adopt(name, before)
            kept = window.contains("mint")
            StoreSync.adopt(name, after)
            return nil
        }
        window.mainValue = MainApp.change
        window.toggle("mint")
        await StoreSync.drain()
        #expect(kept && window.ids == was + ["lagoon", "mint"], "\(window.ids)")
    }

    @Test("A held arrow on Your menu keeps every step, though Pilot's list from before them comes in between (review, 2027-01-02)")
    func heldArrowKeepsItsSteps() async throws {
        let menu = MenuRootSettings.shared, kept = menu.root, real = StoreSync.writer, name = "value:\(MenuRootSettings.placesKey)"
        defer { (StoreSync.writer, menu.mainApp) = (real, nil); menu.root = kept }
        menu.mainApp = nil
        menu.root = MenuRoot()
        StoreSync.writer = { _ in nil }
        let row = MenuRoot.Row.branch(MenuBranch.top[0]), older = try #require(StoreSync.listsNow()[name]?.string.flatMap { Data(base64Encoded: $0) })
        menu.mainApp = MainApp.change
        for _ in 1...3 {
            menu.move(row, to: try #require(menu.root.rows().firstIndex(of: row)) + 1)
            StoreSync.adopt(name, older)
        }
        #expect(menu.root.rows().firstIndex(of: row) == 3)
        await StoreSync.drain()
    }
}
