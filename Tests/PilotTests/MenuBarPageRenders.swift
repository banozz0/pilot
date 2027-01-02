#if DEBUG
import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

extension SharedLook {
/// The Menu bar page on a made-up bar, in a dark and a light theme: each bar, the picked items' cards, and the window narrow,
/// as it opens and across a wide screen. Opt-in, in a moved home:
/// `CFFIXED_USER_HOME=<tmp> PILOT_RENDER_DIR=<tmp> swift test --filter MenuBarPageRenders`
@MainActor
@Suite("Menu bar page renders")
struct MenuBarPageRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment

    @Test("The Menu bar page", .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil))
    func page() async throws {
        let dir = try ClockRenders.dir("menu-bar-page")
        testApp()
        DisplayFaces.directory = LookThemeTests.fonts
        DisplayFaces.register()
        let home = try #require(Self.env["CFFIXED_USER_HOME"]), toml = (home as NSString).appendingPathComponent(".aerospace.toml")
        if !FileManager.default.fileExists(atPath: toml) { FileManager.default.createFile(atPath: toml, contents: Data()) }
        // The top bar on as in his drawing, in this run's own store; `off` has it off.
        let own = try #require(UserDefaults.runStore)
        own.set(try JSONEncoder().encode(TopBarSwitch(isOn: true, savedAutohide: nil)), forKey: "topBar.switch")
        let engine = Engine()
        own.removeObject(forKey: "topBar.switch")
        let off = Engine(), store = BarItemsStore.shared, kept = store.settings, look = Look.shared, bell = NotificationSettings.shared
        let was = (look.style, look.themeID, look.glass, store.background), rang = (bell.enabled, bell.showIn, bell.dockOn, store.isTopBarOn)
        defer { (look.style, look.themeID, look.glass, store.background) = was; store.settings = kept; (bell.enabled, bell.showIn, bell.dockOn, store.isTopBarOn) = rang }
        StatsRenders.seed(SystemSampler.shared)
        let windows = try AeroWindow.parse(InstrumentTopBarRenders.windows)
        for engine in [engine, off] {
            engine.gate.seed(trusted: true)
            engine.observers.tiler.seed(focused: "2", occupied: OccupiedWorkspace.list(windows), windows: windows, perMonitor: try AeroMonitorWorkspace.parse(InstrumentTopBarRenders.monitors))
        }
        let (folder, exts, storage) = try SurfacesV2Tests.fixtureFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let faces = ["ghostex": ("Ghostex", "👻 5"), "todo": ("To-do", "☑️ 3"), "weather": ("Weather", "🌤 18°"), "stocks": ("Stocks", "▲ 1.2%"), "git": ("Git", "")]
        for (id, face) in faces { try ExtensionSurfaceTests.write(id, title: face.0, in: exts) }
        let bar = ExtensionBar(folder: exts, storage: storage, run: { surface, _ in .bar(Extension.BarAnswer(text: faces[surface.command.id.extension]?.1 ?? "")) })
        await bar.round()
        for id in ["ghostex", "todo", "weather"] { store.settings.toggle(extension: id, in: .topBar) }
        for kind in [BarKind.cpu, .memory, .volume, .displays, .power] { _ = store.settings.drop(.kind(kind), on: .top(.right, index: .max), placement: .topBar) }
        for kind in [BarKind.cpu, .memory, .heat] { store.settings.group(kind) }
        store.background = .solid
        let still = Self.env["PILOT_DOCK_WALL"].flatMap(NSImage.init(contentsOfFile:)) ?? DockRenders.dusk()
        let group = try #require((store.settings.preview(.topBar).top?.values.joined()).flatMap { $0.first(where: \.isGroup)?.item })
        let picture = folder.appendingPathComponent("still.png")
        try NSBitmapImageRep(data: try #require(still.tiffRepresentation))?.representation(using: .png, properties: [:])?.write(to: picture)
        let ground = WallpaperStrip.grid(picture, screen: CGSize(width: 1600, height: 1000), strip: 30)
        let placed = store.settings
        for theme in ["dracula", "porcelain"] {
            (look.style, look.themeID, look.glass) = (.instrument, theme, false)
            for (name, placement, picked, width) in [("clock", .topBar, .kind(.clock), 1650), ("group", .topBar, group, 1650), ("apps", .topBar, .kind(.otherApps), 1650), ("both", .both, nil, 1650),
                                                     ("menu", .menuBar, nil, 1650), ("off", .menuBar, nil, 1650), ("docked", .topBar, .kind(.clock), 1650), ("wide", .topBar, .kind(.cpu), 3348), ("narrow", .topBar, .kind(.clock), 1000)] as [(String, BarPlacement, BarTrayItem?, CGFloat)] {
                let engine = name == "off" ? off : engine, on = engine.topBar.isOn
                store.isTopBarOn = { on }
                (bell.showIn, bell.dockOn) = (name == "docked" ? .dock : .floating, { name == "docked" })
                bell.enabled = name == "docked"
                let page = MenuBarPage(model: AppWindowModel(), placement: placement, extensionBar: bar)
                    .environment(engine).environment(\.pageShown, true).environment(\.lookPreviewStill, still)
                let window = hosted(page.background(Theme.background).styled(.window, look: look).pilotTheme(look: look).frame(width: width - 232, height: name == "narrow" ? 2300 : 1290))
                defer { window.close() }
                await DockRenders.settled(window, 1)
                let view = try #require(DockRenders.find(MenuBarPageView.self, in: window.contentView))
                view.state.ground = ground
                if let picked { view.state.picked = try #require(view.state.pick(picked), "\(picked) is on no bar") }
                await DockRenders.settled(window, 1.5)
                for panel in DockRenders.all(DrawnPanel.self, in: window.contentView!) { for spot in panel.sheet.spots { #expect(spot.rect.width > 4 && spot.rect.height > 4, "\(spot.label) has no place to press") } }
                try #require(drawn(window, scale: 2)?.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(theme)-\(name).png"))
            }
            let had = NotificationSettings.shared.enabled
            NotificationSettings.shared.enabled = true
            defer { NotificationSettings.shared.enabled = had }
            try store.choosePreset(BarPreset.pills.name)
            defer { store.settings = placed }
            let popups: [(String, AnyView)] = [("notifications", AnyView(MenuBarNotifications(done: {}))), ("sizes", AnyView(MenuBarSizes(store: store)))]
            for (name, popup) in popups {
                let window = hosted(popup.environment(engine).fixedSize().background(Theme.background).styled(.window, look: look).pilotTheme(look: look))
                defer { window.close() }
                await DockRenders.settled(window, 0.5)
                try #require(drawn(window, scale: 2)?.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(theme)-popup-\(name).png"))
            }
        }
    }
}
}
#endif
