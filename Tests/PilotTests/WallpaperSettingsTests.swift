import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// A drag as a SwiftUI onDrag makes it: a file promise that also carries the file's address.
private final class PromisedFile: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
    var file = URL(filePath: "/")
    override func writableTypes(for board: NSPasteboard) -> [NSPasteboard.PasteboardType] { super.writableTypes(for: board) + [.fileURL] }
    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == .fileURL ? (file as NSURL).pasteboardPropertyList(forType: type) : super.pasteboardPropertyList(forType: type)
    }
    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String { "a.png" }
    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping ((any Error)?) -> Void) { completionHandler(nil) }
}

@MainActor
private final class MadeUpDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard, draggingDestinationWindow: NSWindow?
    init(_ board: NSPasteboard, over window: NSWindow) { draggingPasteboard = board; draggingDestinationWindow = window }
    let draggingSourceOperationMask = NSDragOperation.copy, draggingLocation = NSPoint(x: 20, y: 20), draggedImageLocation = NSPoint.zero
    let draggedImage: NSImage? = nil, draggingSource: Any? = nil, draggingSequenceNumber = 1, springLoadingHighlight = NSSpringLoadingHighlight.none
    var draggingFormation = NSDraggingFormation.default, animatesToDestination = false, numberOfValidItemsForDrop = 1
    func slideDraggedImage(to point: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

/// Story 160: Desktop › Wallpapers keeps the folders and images that cycle, the order, the screens and the interval; the timer
/// runs only while an interval is set and the screen is seen. The block drawn offscreen in each style and read back;
/// PILOT_RENDER_DIR keeps the PNGs.
@MainActor
@Suite("Wallpaper settings")
struct WallpaperSettingsTests {
    @Test("A screen's card takes a picture dragged from Browse all, and one from Finder")
    func cardTakesDrop() async throws {
        let file = URL(filePath: "/made-up/a.png"), promise = PromisedFile()
        (promise.fileType, promise.delegate, promise.file) = ("public.png", promise, file)
        for (from, item) in [("Browse all", promise as any NSPasteboardWriting), ("Finder", file as NSURL)] {
            var took: [URL] = []
            let card = NSHostingView(rootView: Color.clear.frame(width: 40, height: 40).takesPicture(radius: 4) { took.append($0) })
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [], backing: .buffered, defer: true)
            window.contentView = card
            card.layoutSubtreeIfNeeded()
            func takers(_ view: NSView) -> [NSView] { (view.registeredDraggedTypes.isEmpty ? [] : [view]) + view.subviews.flatMap(takers) }
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.writeObjects([item])
            let drag = MadeUpDrag(board, over: window), taker = try #require(takers(card).first)
            #expect(taker.draggingEntered(drag) == .copy, "\(from)")
            #expect(taker.performDragOperation(drag), "\(from)")
            for _ in 0..<50 where took.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
            #expect(took == [file], "\(from)")
        }
    }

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
          arguments: ["theme", "mine", "idle"])
    func renders(_ state: String) throws {
        let mine = state != "theme"
        let settings = WallpaperSettings(defaults: Self.defaults())
        settings.themeFolders = [NSHomeDirectory() + "/Pictures/Favourite wallpapers"]; settings.themeFolderOn = mine
        if state == "mine" { settings.themeSources(settings.themeFolders) }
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
                try rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: dir).appending(path: "wallpapers-\(state).png"))
            }
            text = try pageText(in: rep)
        }
        for line in ["LG HDR WQHD", "3 of 12", "mountain.jpg", "The theme's", "My folder", "Favourite wallpapers", "45 images", "Shuffle", "Change every", "Hour", "Next wallpaper"] {
            #expect(ocrReads(text, line), "\(line) missing, read: \(text)")
        }
        // My folder is lit and Next steps through something else: the page says so.
        #expect(ocrReads(text, "using My folder yet") == (state == "idle"), "read: \(text)")
    }

    @Test("Words read from a picture: one letter misread in a long line passes; a short word, a digit, a missing or cut line does not")
    func readsWords() {
        #expect(ocrReads("GIFs\ndance tloor", "dance floor") && ocrReads("~/Pictures/Eveiy theme", "~/Pictures/Every theme"))
        #expect(!ocrReads("dance tlour", "dance floor") && !ocrReads("dance flo", "dance floor") && !ocrReads("Powered by", "dance floor"))
        #expect(!ocrReads("412 images read, 8 waiting", "412 images read, 3 waiting") && !ocrReads("Notis", "Notes"))
        #expect(ocrReads("show more", "Show more") && !ocrReads("show more", "Show more", ignoringCase: false)
                && !ocrReads("install Mole", "Install Mole", ignoringCase: false))
    }

    @Test("A replaced list keeps the person's folders, never a theme's own pictures, and each list once")
    func keepsReplaced() {
        let settings = WallpaperSettings(defaults: Self.defaults())
        let packs = PilotFolder.support.appending(path: "ThemeSystem/packs/nord").path
        settings.themeSources([packs + "/one.png", "/Pictures/C", "/Pictures/single.jpg"])
        let before = settings.keptSources
        for _ in 0..<2 { settings.themeSources([packs + "/two.png"]); settings.themeSources(["/Pictures/C", "/Pictures/single.jpg"]) }
        settings.themeSources(["/Pictures/C", "/Pictures/single.jpg", "/Pictures/D"])
        #expect(settings.keptSources == before + [["/Pictures/C", "/Pictures/single.jpg"]])
    }

    @Test("A store from before My folder opens as it was: no list is merged, moved or removed")
    func keepsOldLists() {
        let store = Self.defaults()
        let old: [String: Any] = ["wallpaper.sources": ["/Pictures/Shared", "/Pictures/Two"], "wallpaper.screenSources": ["LG": ["/Pictures/Tall"]],
                                  "wallpaper.workspaceSources": ["2": ["/Pictures/Work"]], "wallpaper.themeFolder": "/Pictures/Mine", "wallpaper.themeFolderOn": true]
        for (key, value) in old { store.set(value, forKey: key) }
        WallpaperSettings(defaults: store).ownFolders = .eachScreen
        let before = store.dictionaryRepresentation().filter { $0.key.hasPrefix("wallpaper.") } as NSDictionary
        let settings = WallpaperSettings(defaults: store)
        #expect(settings.urls(for: "LG").map(\.path) == ["/Pictures/Tall"] && settings.urls(for: "Studio").map(\.path) == ["/Pictures/Shared", "/Pictures/Two"])
        #expect(settings.themeOverride == ["/Pictures/Mine"])
        #expect(before.isEqual(to: store.dictionaryRepresentation().filter { $0.key.hasPrefix("wallpaper.") }))
    }

    static func picture(_ colour: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 160, height: 90), flipped: false) { rect in
            colour.setFill()
            rect.fill()
            return true
        }
    }
}
