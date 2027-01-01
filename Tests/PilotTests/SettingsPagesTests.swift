#if DEBUG
import AppKit
import CoreAudio
import PilotCore
import SwiftUI
import Synchronization
import Testing
@testable import Pilot

/// Setup, Clipboard and Pilot on the kit (card agent-bo-95422898, design round 4 section 7): what the Menu bar page
/// picks, and every old Pilot part landing on General. The pages themselves are drawn in the gated renders.
@MainActor
@Suite("Settings pages")
struct SettingsPagesTests {
    static func setupDevices() -> SetupDevices {
        SetupDevices(audio: SetupSoundTests.FakeAudio(), bluetooth: SetupBluetoothTests.FakeBluetooth(), wifi: SetupWiFiTests.FakeWiFi(),
                     displays: SetupDisplays(system: SetupDisplaysTests.FakeDisplays()), look: Look(inputSources: SetupKeepAwakeTests.FakeSources()))
    }

    static func setup(open: SetupSection = .sound, onScreen: Bool = false) -> SetupPage {
        SetupPage(onScreen: onScreen, open: open, devices: setupDevices())
    }

    /// The fake sound, counting the Mac's listeners its watches would add and remove.
    final class CountingAudio: AudioSystem {
        let fake = SetupSoundTests.FakeAudio()
        var adds = 0, removes = 0
        func devices(_ direction: AudioDirection) -> [AudioDevice] { fake.devices(direction) }
        func defaultDevice(_ direction: AudioDirection) -> AudioDeviceID? { fake.defaultDevice(direction) }
        func setDefault(_ id: AudioDeviceID, _ direction: AudioDirection) -> Bool { fake.setDefault(id, direction) }
        func volume(_ id: AudioDeviceID, _ direction: AudioDirection) -> AudioLevel? { fake.volume(id, direction) }
        func setVolume(_ value: Float, _ id: AudioDeviceID, _ direction: AudioDirection) -> Bool { fake.setVolume(value, id, direction) }
        func muted(_ id: AudioDeviceID, _ direction: AudioDirection) -> Bool? { fake.muted(id, direction) }
        func setMuted(_ muted: Bool, _ id: AudioDeviceID, _ direction: AudioDirection) -> Bool { fake.setMuted(muted, id, direction) }
        func watch(_ devices: [AudioDeviceID], changed: @escaping @MainActor (Bool) -> Void) -> Watch {
            adds += 1
            let inner = fake.watch(devices, changed: changed)
            return Watch { [weak self] in self?.removes += 1; inner.cancel() }
        }
    }

    @Test("System follows the sound only while it shows, its reads after the frame: 20 shows and hides, some quicker than the reads, add as many listeners as they remove (T17)")
    func soundListenersBalance() async throws {
        testApp()
        let audio = CountingAudio()
        var devices = Self.setupDevices()
        devices.audio = audio
        devices.warm = {}
        func page(_ onScreen: Bool) -> SetupPage { SetupPage(onScreen: onScreen, devices: devices) }
        let (window, view) = ExtensionDetailViewTests.host(page(false), CGSize(width: 800, height: 600))
        defer { window.close() }
        let host = try #require(view as? NSHostingView<SetupPage>)
        // The reads run in a main-actor Task: the test waits off the main actor for them, or not, to hide the page first.
        func show(_ onScreen: Bool, wait: Bool = true) async throws {
            host.rootView = page(onScreen)
            host.layoutSubtreeIfNeeded()
            PanelTestSupport.pump()
            if wait { try await Task.sleep(for: .milliseconds(50)) }
        }
        try await show(false)
        #expect(audio.adds == 0, "built hidden: read once, not followed")
        for cycle in 0..<20 {
            try await show(true, wait: cycle.isMultiple(of: 2))
            try await show(false)
            #expect(audio.adds == audio.removes, "hide \(cycle): \(audio.adds) added, \(audio.removes) removed")
        }
        #expect(audio.adds == 10, "each show the reads waited for follows the sound once")
    }

    /// Whether `met` comes true: at once when it does, and not given up early, as a full run keeps the main thread for seconds.
    private static func comes(_ met: () -> Bool) async throws -> Bool {
        let limit = Date.now + 30
        while !met(), Date.now < limit { try await Task.sleep(for: .milliseconds(20)) }
        return met()
    }

    /// The rows' height with the switch alone, as macOS says on. Never measured on the rows a test watches: an answer that comes
    /// fast enough is in them as they are first laid out, and their line would count as the start.
    private static func switchAlone() throws -> CGFloat {
        let item = LoginItem(service: .init(status: { .enabled }, register: {}, unregister: {}))
        let settings = PilotSettings(defaults: try #require(UserDefaults(suiteName: testSuite())), loginItem: item)
        let (window, view) = ExtensionDetailViewTests.host(VStack { LaunchAtLoginRows(settings: settings, item: item) }, CGSize(width: 800, height: 300))
        defer { window.close() }
        return view.fittingSize.height
    }

    @Test("Launch at login's rows never ask macOS for the login item while they draw: asked off the main thread, its answer comes under the switch")
    func loginItemReadOffMain() async throws {
        testApp()
        let asked = Mutex((main: 0, off: 0))
        let item = LoginItem(service: .init(status: { @Sendable in
            let main = Thread.isMainThread
            asked.withLock { if main { $0.main += 1 } else { $0.off += 1 } }
            return .requiresApproval
        }, register: {}, unregister: {}))
        let settings = PilotSettings(defaults: try #require(UserDefaults(suiteName: testSuite())), loginItem: item)
        let (window, view) = ExtensionDetailViewTests.host(VStack { LaunchAtLoginRows(settings: settings, item: item) }, CGSize(width: 800, height: 300))
        defer { window.close() }
        let switchAlone = try Self.switchAlone()
        #expect(try await Self.comes { view.fittingSize.height > switchAlone }, "the line that waits for an approval came")
        // How often is not counted: another test's "Pilot is in front" reaches these rows too, and they ask again.
        let (main, off) = asked.withLock { $0 }
        #expect(main == 0 && off > 0, "asked \(main) times on the main thread, \(off) off it")
    }

    @Test("An approval given in System Settings shows under Launch at login as Pilot comes back to the front, and a press of the switch asks again")
    func loginItemReadAgain() async throws {
        testApp()
        let said = Mutex(LaunchAtLogin.Status.requiresApproval)
        let item = LoginItem(service: .init(status: { said.withLock { $0 } }, register: {}, unregister: {}))
        let settings = PilotSettings(defaults: try #require(UserDefaults(suiteName: testSuite())), loginItem: item)
        let (window, view) = ExtensionDetailViewTests.host(VStack { LaunchAtLoginRows(settings: settings, item: item) }, CGSize(width: 800, height: 300))
        defer { window.close() }
        let switchAlone = try Self.switchAlone()
        func waits(_ line: Bool) async throws -> Bool { try await Self.comes { (view.fittingSize.height > switchAlone) == line } }
        #expect(try await waits(true))
        said.withLock { $0 = .enabled }
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        #expect(try await waits(false), "approved, and Pilot in front again")
        said.withLock { $0 = .requiresApproval }
        settings.launchAtLogin = true
        #expect(try await waits(true), "a press asks again")
    }

    @Test("In the settings window a press of Launch at login shows no refusal: the login item is the main app's, and what it says stands")
    func loginItemIsMainApps() async throws {
        var said: [String: JSONValue] = ["status": .string("requiresApproval"), "problem": .null]
        let refused = { throw LoginItem.LoginItemRefused() }
        let item = LoginItem(service: .init(status: { .notRegistered }, register: refused, unregister: refused), main: { said })
        let settings = PilotSettings(defaults: try #require(UserDefaults(suiteName: testSuite())), loginItem: item)
        settings.launchAtLogin = true
        #expect(item.problem == nil)
        #expect(await item.read() == .requiresApproval && item.mainStatus == .requiresApproval)
        said = ["status": .string("notRegistered"), "problem": .string("Operation not permitted")]
        #expect(await item.read() == .notRegistered && item.problem == "Operation not permitted", "the main app's own failure shows")
    }

    @Test("A failed Launch at login press keeps its red line until macOS says what the press asked for, or the switch goes back")
    func loginItemProblemEnds() async {
        nonisolated(unsafe) var status = LaunchAtLogin.Status.notRegistered
        let refused = { throw LoginItem.LoginItemRefused() }
        let item = LoginItem(service: .init(status: { status }, register: refused, unregister: refused))
        item.apply(true)
        _ = await item.read()
        #expect(item.problem != nil, "still not registered")
        status = .enabled
        _ = await item.read()
        #expect(item.problem == nil, "approved in System Settings")
        item.apply(false)
        _ = await item.read()
        #expect(item.problem != nil, "off was refused, and it is still on")
        item.apply(true)
        #expect(item.problem == nil, "the switch went back")
    }

    static func clipboard() -> ClipboardSettingsView {
        ClipboardSettingsView(history: ClipboardHistory(defaults: UserDefaults(suiteName: testSuite())!))
    }

    @Test("Pilot's parts are places on its front, its More gone (pages round 4): every old Pilot part and link lands on the page, a place with its block asked for")
    func pilotParts() {
        #expect(AppPage.general.tabs.isEmpty)
        for name in ["pilot", "general", "permissions", "otherApps", "about", "pilotMore"] {
            let model = AppWindowModel(defaults: UserDefaults(suiteName: testSuite())!)
            let place = AppPlace.linked(URL(string: "pilot://open?page=\(name)")!)
            #expect(place?.page == .general, "\(name)")
            guard let place else { continue }
            model.go(place)
            #expect(model.page == .general && model.section(of: .general) == nil
                    && model.blockFocus == (place.section?.onFront == true ? place.section : nil), "\(name)")
        }
    }

    @Test("General's old Data and Helpers parts land on their new tabs: Binds' Export and import, Pilot's Command-line tools")
    func movedParts() {
        for (link, section) in [("page=exportImport", AppSection.exportImport), ("page=general&tab=exportImport", .exportImport),
                                ("page=helpers", .helpers), ("page=general&tab=helpers", .helpers)] {
            let place = AppPlace.linked(URL(string: "pilot://open?\(link)")!)
            #expect(place?.section == section && place?.page == section.page, "\(link)")
        }
        #expect(AppSection.exportImport.page == .binds && AppSection.helpers.page == .general)
    }
}

extension SharedLook {
/// Offscreen renders of the three pages for Moody beside the approved artifact 5sh21HWjCjsWYAwWKTibcE: in
/// Tokyo Night and Folio, folded and with More open; Setup with Sound and Wi-Fi open; Pilot with the permission granted
/// and missing. Opt-in like the other renders, in a moved home (an Engine is built):
/// `CFFIXED_USER_HOME=/tmp/pilot-render-home PILOT_RENDER_DIR=/tmp/pilot-renders swift test --filter SettingsPagesRenders`
@MainActor
@Suite("Settings pages renders")
struct SettingsPagesRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment

    @Test("Setup, Clipboard and Pilot render in two themes", .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil))
    func render() async throws {
        let home = try #require(Self.env["CFFIXED_USER_HOME"])
        try #require(NSHomeDirectory() == home, "the home directory did not move; refusing to start an engine on Sven's data")
        let dir = URL(fileURLWithPath: try #require(Self.env["PILOT_RENDER_DIR"])).appendingPathComponent("settings")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        testApp()
        DisplayFaces.directory = LookThemeTests.fonts
        DisplayFaces.register()
        let engine = Engine()
        engine.observers.tiler.seed(focused: "1", occupied: [OccupiedWorkspace(name: "1", apps: ["Ghostty"])])
        let look = Look.shared

        // The main actor is let go before each picture, longer for Setup, so its own reads (Wi-Fi, Bluetooth) finish.
        func shot(_ name: String, _ page: some View, height: CGFloat, settle: Duration = .milliseconds(150)) async throws {
            let host = NSHostingView(rootView: page.environment(engine).frame(width: 1000, height: height).pilotTheme().background(Theme.background))
            host.frame.size = host.fittingSize
            let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = host
            defer { w.close() }
            try await Task.sleep(for: settle)
            host.layoutSubtreeIfNeeded()
            try #require(snapshot(host, scale: 2)?.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name).png"))
        }
        for theme in ["tokyo-night", "folio"] {
            look.themeID = theme
            look.preview(spot: nil)
            let tall: CGFloat = 1000
            try await shot("setup-\(theme)", SettingsPagesTests.setup(onScreen: true), height: tall, settle: .milliseconds(700))
            try await shot("setup-wifi-\(theme)", SettingsPagesTests.setup(open: .wifi, onScreen: true), height: tall, settle: .milliseconds(700))
            try await shot("clipboard-\(theme)", SettingsPagesTests.clipboard(), height: tall)
            engine.gate.seed(trusted: true)
            try await shot("general-\(theme)", GeneralPage(), height: tall)
            try await shot("general-acknowledgements-open-\(theme)", GeneralPage(acknowledgementsOpen: true), height: tall)
            engine.gate.seed(trusted: false)
            try await shot("general-permission-missing-\(theme)", GeneralPage(), height: tall)
            // The page map's two new tabs (2026-10-17).
            try await shot("helpers-\(theme)", HelpersBlock(installed: ["homebrew", "mas"]), height: 600)
            try await shot("binds-export-import-\(theme)", KitPage { ExportImportRows() }, height: 600)
        }
        look.themeID = PilotTheme.defaultID
        look.preview(spot: nil)
    }
}
}
#endif
