import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// Story 160: Desktop › Wallpapers keeps the folders and images that cycle, the order, the screens and the interval; the timer
/// runs only while an interval is set and the screen is seen. The block drawn offscreen in each style and read back;
/// PILOT_RENDER_DIR keeps the PNGs.
@MainActor
@Suite("Wallpaper settings")
struct WallpaperSettingsTests {
    static func defaults() -> UserDefaults { UserDefaults(suiteName: testSuite())! }

    @Test("Starts on ~/Pictures/Wallpapers by name on the screen in front, never on its own; every change is kept")
    func kept() {
        let store = Self.defaults()
        let settings = WallpaperSettings(defaults: store)
        #expect(settings.sources == [WallpaperCycle.standardFolder.path] && settings.isStandard)
        #expect(settings.order == .name && settings.scope == .focusedScreen && settings.interval == 0 && !settings.isScheduled)
        settings.add([URL(filePath: "/Volumes/Art/walls"), URL(filePath: "/Users/ada/Desktop/one.jpg"), URL(filePath: "/Volumes/Art/walls/")])
        settings.remove(WallpaperCycle.standardFolder.path)
        settings.order = .shuffle
        settings.scope = .everyScreen
        let seed = settings.seed
        settings.shuffleAgain()
        #expect(settings.seed != seed)
        let again = WallpaperSettings(defaults: store)
        #expect(again.sources == ["/Volumes/Art/walls", "/Users/ada/Desktop/one.jpg"])
        #expect(again.order == .shuffle && again.scope == .everyScreen && again.seed == settings.seed)
        again.remove("/Volumes/Art/walls")
        again.remove("/Users/ada/Desktop/one.jpg")
        #expect(again.urls == [WallpaperCycle.standardFolder], "none left falls back to ~/Pictures/Wallpapers")
        again.reset()
        #expect(again.isStandard)
    }

    @Test("Settings saved before folders per screen read back unchanged: shared folders, every screen on them")
    func migrates() {
        let store = Self.defaults()
        // The five keys as a build before 2026-10-17 left them, and nothing else.
        store.set(["/Users/ada/Pictures/Wallpapers/1440p-ultrawide"], forKey: "wallpaper.sources")
        store.set("shuffle", forKey: "wallpaper.order")
        store.set("12345", forKey: "wallpaper.seed")
        store.set("everyScreen", forKey: "wallpaper.scope")
        store.set(30, forKey: "wallpaper.interval")
        let settings = WallpaperSettings(defaults: store)
        #expect(settings.sources == ["/Users/ada/Pictures/Wallpapers/1440p-ultrawide"] && settings.order == .shuffle && settings.seed == 12345)
        #expect(settings.scope == .everyScreen && settings.interval == 30)
        #expect(settings.folders == .shared && settings.screenSources.isEmpty)
        #expect(settings.urls(for: "37D8832A-2D66-02CA-B9F7-8F30A301B230") == settings.urls && settings.urls(for: nil) == settings.urls)
    }

    @Test("Each screen its own: a screen's folders are kept by its display UUID, one without takes the shared ones, shared mode ignores them")
    func perScreen() {
        let store = Self.defaults()
        let settings = WallpaperSettings(defaults: store)
        let main = "37D8832A-2D66-02CA-B9F7-8F30A301B230", second = "9A1B6E0C-4F55-4C2B-8D11-5E6F7A8B9C0D"
        settings.add([URL(filePath: "/Volumes/Art/ultrawide")])
        settings.add([URL(filePath: "/Volumes/Art/portrait"), URL(filePath: "/Volumes/Art/portrait/")], display: second)
        #expect(settings.ownSources(second) == ["/Volumes/Art/portrait"] && settings.ownSources(main).isEmpty)
        #expect(settings.sources == [WallpaperCycle.standardFolder.path, "/Volumes/Art/ultrawide"], "a screen's add leaves the shared ones")
        #expect(settings.urls(for: second) == settings.urls, "shared mode cycles the shared folders on every screen")
        settings.folders = .perScreen
        #expect(settings.urls(for: second) == [URL(filePath: "/Volumes/Art/portrait")] && settings.urls(for: main) == settings.urls)
        let again = WallpaperSettings(defaults: store)
        #expect(again.folders == .perScreen && again.ownSources(second) == ["/Volumes/Art/portrait"])
        again.remove("/Volumes/Art/portrait", display: second)
        #expect(again.screenSources.isEmpty && again.urls(for: second) == again.urls, "none left takes the shared ones")
        again.add([URL(filePath: "/Volumes/Art/one.jpg")], display: main)
        again.reset(display: main)
        #expect(again.ownSources(main).isEmpty && again.sources == [WallpaperCycle.standardFolder.path, "/Volumes/Art/ultrawide"])
        #expect(WallpaperSettings.imageLists([[], [], again.urls], order: .name, seed: 1).count == 2, "a list two screens share is listed once")
    }

    @Test("An interval starts the timer, Never stops it; a locked screen pauses it and an unlock starts it again; a stray value reads Never")
    func timer() {
        let store = Self.defaults()
        let settings = WallpaperSettings(defaults: store)
        settings.interval = 15
        #expect(settings.isScheduled)
        settings.pause()
        #expect(!settings.isScheduled)
        settings.resume()
        #expect(settings.isScheduled)
        #expect(WallpaperSettings(defaults: store).interval == 15)
        settings.interval = 0
        #expect(!settings.isScheduled)
        store.set(7, forKey: "wallpaper.interval")
        #expect(WallpaperSettings(defaults: store).interval == 0)
    }

    /// `PILOT_RENDER_DIR=<dir>` keeps the pictures.
    @Test("The page shows each screen's wallpaper and its place, The theme's or My folder with its image count, Shuffle, Change every and the key",
          arguments: [false, true])
    func renders(_ mine: Bool) throws {
        let settings = WallpaperSettings(defaults: Self.defaults())
        settings.themeFolders = [NSHomeDirectory() + "/Pictures/Favourite wallpapers"]; settings.themeFolderOn = mine
        settings.interval = 60
        defer { settings.interval = 0 }
        let screens = [WallpaperScreen(id: 1, name: "LG HDR WQHD", portrait: false, detail: "kanagawa.png · 3 of 12", thumb: Self.picture(.systemTeal), displayUUID: "LG"),
                       WallpaperScreen(id: 2, name: "DELL U2723QE", portrait: true, detail: "mountain.jpg · not in the cycle", thumb: Self.picture(.systemOrange), displayUUID: "DELL")]
        let look = try LookPageTests().look().0
        let view = WallpapersPage(settings: settings, look: look, screens: screens, picks: .init(theme: Self.picture(.systemPurple), mine: Self.picture(.systemGreen), count: 45))
            .frame(width: 1000, height: 660).styled(.page(.wallpapers), look: look).background(Theme.background).pilotTheme(look: look)
        var text = ""
        try LookPageTests().hosted(view, height: 660) { host in
            let rep = try #require(snapshot(host, scale: 2))
            if let dir = ProcessInfo.processInfo.environment["PILOT_RENDER_DIR"] {
                try rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: dir).appending(path: "wallpapers-\(mine ? "mine" : "theme").png"))
            }
            text = try pageText(in: rep)
        }
        for line in ["LG HDR WQHD", "3 of 12", "mountain.jpg", "The theme's", "My folder", "Favourite wallpapers", "45 images", "Shuffle", "Change every", "Hour", "Next wallpaper"] {
            #expect(ocrReads(text, line), "\(line) missing, read: \(text)")
        }
    }

    @Test("Own folders are joined into My folder once: what the shared list and each screen had is kept, then shown")
    func joinsOwnFolders() {
        let settings = WallpaperSettings(defaults: Self.defaults())
        settings.add([URL(filePath: "/Pictures/Shared")])
        settings.add([URL(filePath: "/Pictures/Tall")], display: "LG")
        settings.add([URL(filePath: "/Pictures/Work")], workspace: "2")
        settings.ownFolders = .eachScreen
        settings.joinFolders(shared: settings.sources)
        // The workspace's was not on, so it stays where it was kept.
        #expect(settings.themeOverride == [WallpaperCycle.standardFolder.path, "/Pictures/Shared", "/Pictures/Tall"] && settings.ownFolders == .nothing)
        settings.themeFolders = ["/Pictures/Later"]; settings.ownFolders = .eachScreen
        settings.joinFolders(shared: settings.sources)
        #expect(settings.themeFolders == ["/Pictures/Later"] && settings.ownFolders == .eachScreen, "a second start changes nothing")
        // A My folder picked before keeps its place, though it was off.
        let themed = WallpaperSettings(defaults: Self.defaults())
        themed.themeFolders = ["/Pictures/Mine"]
        themed.add([URL(filePath: "/Pictures/Tall")], display: "LG"); themed.ownFolders = .eachScreen
        themed.joinFolders(shared: [])
        #expect(themed.themeOverride == ["/Pictures/Mine", "/Pictures/Tall"])
    }

    @Test("The standard folder stays in the cycle when one screen or workspace had its own; alone it is no pick")
    func joinKeepsStandardFolder() {
        for own in [WallpaperCycle.OwnFolders.eachScreen, .eachWorkspace] {
            let settings = WallpaperSettings(defaults: Self.defaults())
            settings.add([URL(filePath: "/Pictures/Tall")], display: own == .eachScreen ? "LG" : nil, workspace: own == .eachWorkspace ? "2" : nil)
            settings.ownFolders = own
            settings.joinFolders(shared: settings.sources)
            #expect(settings.themeOverride == [WallpaperCycle.standardFolder.path, "/Pictures/Tall"], "\(own)")
        }
        let untouched = WallpaperSettings(defaults: Self.defaults())
        untouched.ownFolders = .eachScreen
        untouched.joinFolders(shared: untouched.sources)
        #expect(untouched.themeOverride == nil && untouched.ownFolders == .eachScreen)
    }

    static func picture(_ colour: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 160, height: 90), flipped: false) { rect in
            colour.setFill()
            rect.fill()
            return true
        }
    }
}
