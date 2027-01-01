import AppKit
import CoreText
import Foundation
import Observation
import PilotCore
import Testing
@testable import Pilot

/// Design round 4's foundation on the app side (card agent-bo-95422890): the Look settings are stored, saved at once and
/// observed; the material carries over as Glass; a pick restyles Ghostty; the display faces load from the bundle's Fonts;
/// the window takes its material. Throwaway defaults only: nothing of Sven's is read or written, no window is shown.
@MainActor
@Suite("Look themes")
struct LookThemeTests {
    @MainActor
    struct Bench {
        let look: Look
        let ghostty = LookTests.FakeGhostty()
        let defaults: UserDefaults

        init(defaults: UserDefaults? = nil) {
            self.defaults = defaults ?? LookTests.defaults()
            look = Look(themes: LookTests.themes, ghostty: ghostty, defaults: self.defaults)
        }

        func again() -> Look { Look(themes: LookTests.themes, ghostty: LookTests.FakeGhostty(), defaults: defaults) }
    }

    @Test("A fresh install is Instrument, Tokyo Night, Glass off with Transparency at 33 %, the window and panels solid")
    func defaults() {
        let look = Bench().look
        #expect(look.style == .instrument && look.themeID == "tokyo-night" && look.theme.id == "tokyo-night")
        #expect(!look.glass && look.transparency == 33)
        let l = look.layers
        #expect([l.ground, l.sidebar, l.card, l.well, l.raised, l.keyFree] == Array(repeating: 1, count: 6))
        #expect(look.effectiveMaterial == .solid)
    }

    @Test("Every setting is saved as it changes and read back by the next start")
    func persisted() {
        let bench = Bench()
        let look = bench.look
        look.themeID = "dracula"
        look.glass = true
        look.transparency = 55
        let next = bench.again()
        #expect(next.themeID == "dracula" && next.theme.id == "dracula")
        #expect(next.glass && next.transparency == 55 && next.effectiveMaterial == .glass)
        // Transparency stays between 0 and 100.
        look.transparency = -12
        #expect(look.transparency == 0 && bench.again().transparency == 0)
        look.transparency = 140
        #expect(look.transparency == 100)
    }

    @Test("A saved Strength carries over as the Transparency whose ground draws what it drew, saved under its own key")
    func strengthCarriesOver() {
        let defaults = LookTests.defaults()
        defaults.set(80, forKey: "look.strength")
        defaults.set("glass", forKey: "look.material")
        let bench = Bench(defaults: defaults)
        // Glass at Strength 80 drew its ground at 44 %; Transparency 97 draws it at 43.7 %.
        #expect(bench.look.transparency == 97 && defaults.integer(forKey: "look.transparency") == 97)
        #expect(Layers.strength(transparency: bench.look.transparency) == 80)
        // Once carried over, the old key is never read again.
        defaults.set(40, forKey: "look.strength")
        #expect(bench.again().transparency == 97)
    }

    @Test("The saved material carries over once as Glass: Tinted and Glass on, Solid and Transparency 0 % off; the user's Glass at 100 % stays")
    func materialCarriesOver() {
        for (material, transparency, glass, slider) in [("tinted", 40, true, 40), ("glass", 100, true, 100), ("solid", 60, false, 60),
                                                        ("glass", 0, false, 33)] {
            let defaults = LookTests.defaults()
            defaults.set(material, forKey: "look.material")
            defaults.set(transparency, forKey: "look.transparency")
            defaults.set(false, forKey: "look.panelsGlass")
            let look = Bench(defaults: defaults).look
            #expect(look.glass == glass && look.transparency == slider, "\(material) \(transparency)")
            #expect(defaults.object(forKey: "look.glass") as? Bool == glass && defaults.integer(forKey: "look.transparency") == slider)
            // The old keys stay, for an older Pilot; the new one wins from now on.
            #expect(defaults.string(forKey: "look.material") == material)
            look.glass.toggle()
            #expect(Bench(defaults: defaults).look.glass == !glass)
        }
        // Nothing saved: off, and nothing written until it changes.
        let fresh = Bench()
        #expect(!fresh.look.glass && fresh.defaults.object(forKey: "look.glass") == nil)
    }

    @Test("Views reading the theme and the material redraw when one changes, without a relaunch")
    func observed() {
        let bench = Bench()
        let look = bench.look
        final class Flag: @unchecked Sendable { var raised = false }
        let theme = Flag(), material = Flag()
        withObservationTracking { _ = look.theme } onChange: { theme.raised = true }
        withObservationTracking { _ = look.layers } onChange: { material.raised = true }
        look.themeID = "folio"
        look.transparency = 60
        #expect(theme.raised && material.raised)
        #expect(look.colors.ground == ThemeColors(PilotTheme.named("folio")!).ground && !look.theme.dark)
    }

    @Test("Picking a theme writes Ghostty once from its Omarchy palette, and nothing else")
    func pickRestylesGhostty() throws {
        let bench = Bench()
        bench.look.pick("void")
        #expect(bench.ghostty.written == [GhosttyLook(theme: LookTests.themes.named("vantablack"))])
    }

    @Test("A retired theme starts as the kept theme closest to it, saved, and Ghostty follows through the pick's path; an unknown id is the default")
    func retired() async throws {
        // The whole map is PilotThemeTests.migration's; here the app's start with a retired id and an unknown one.
        for (old, new) in [("paper", "folio"), ("nope", "tokyo-night")] {
            let defaults = LookTests.defaults()
            defaults.set(old, forKey: "look.theme")
            let bench = Bench(defaults: defaults)
            #expect(bench.look.themeID == new && bench.look.theme.id == new, "\(old)")
            #expect(defaults.string(forKey: "look.theme") == new && bench.again().themeID == new, "\(old) saved")
            try await SetupSoundTests.until { !bench.ghostty.written.isEmpty }
            #expect(bench.ghostty.written.map { $0.theme?.id } == [PilotTheme.named(new)?.source], "\(old): Ghostty takes \(new)'s palette once")
        }
        // A designed id, or none saved, writes nothing.
        let defaults = LookTests.defaults()
        defaults.set("void", forKey: "look.theme")
        let bench = Bench(defaults: defaults), fresh = Bench()
        try await Task.sleep(for: .milliseconds(50))
        #expect(bench.look.themeID == "void" && bench.ghostty.written.isEmpty && fresh.ghostty.written.isEmpty)
        #expect(fresh.look.themeID == "tokyo-night" && fresh.defaults.string(forKey: "look.theme") == nil)
        // Pilot's look taken out of Ghostty stays out: the id moves on, Ghostty is left alone.
        let out = LookTests.defaults()
        out.set("hearth", forKey: "look.theme")
        let ghostty = LookTests.FakeGhostty()
        ghostty.isApplied = false
        #expect(Look(themes: LookTests.themes, ghostty: ghostty, defaults: out).themeID == "void")
        try await Task.sleep(for: .milliseconds(50))
        #expect(ghostty.written.isEmpty && out.string(forKey: "look.theme") == "void")
    }

    @Test("The wallpaper's brightness is read only from a file that is there: a renamed one leaves the theme's own spot")
    func currentWallpaper() throws {
        let look = Bench().look
        let dir = FileManager.default.temporaryDirectory.appending(path: "pilot-look-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let gone = dir.appending(path: "Wallpapers/anime-nun-with-the-lantern - 3440x1440.png")
        look.desktopPicture = { gone }
        #expect(look.currentWallpaper == nil)
        let there = dir.appending(path: "wall.png")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data([0]).write(to: there)
        look.desktopPicture = { there }
        #expect(look.currentWallpaper == there)
    }

    @Test("Reduce transparency makes the window and panels solid; Increase contrast makes every surface solid")
    func accessibility() {
        let bench = Bench()
        let look = bench.look
        look.glass = true
        #expect(look.effectiveMaterial == .glass && look.layers.card < 1)
        look.setAccessibility(reduceTransparency: true, increaseContrast: false)
        #expect(look.effectiveMaterial == .solid && look.layers.ground == 1)
        look.setAccessibility(reduceTransparency: false, increaseContrast: true)
        #expect(look.effectiveMaterial == .glass && look.layers.card == 1 && look.layers.raised == 1 && look.layers.ground < 1)
        // Glass stays on, so turning the setting off brings it back.
        #expect(look.glass)
    }

    static let fonts = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Packaging/Fonts").standardizedFileURL

    @Test("Every theme's display face loads from the bundled fonts at its weight and axes, its OFL licence beside it")
    func faces() throws {
        DisplayFaces.directory = Self.fonts
        #expect(DisplayFaces.register() == PilotTheme.designed.count)
        for theme in PilotTheme.designed {
            let face = theme.face
            let font = DisplayFaces.font(face, size: 24)
            #expect(font.familyName == face.family, "\(theme.id): \(font.familyName ?? "none")")
            let axes = (CTFontCopyVariation(font as CTFont) as? [NSNumber: NSNumber]) ?? [:]
            if !axes.isEmpty, let wght = axes[NSNumber(value: DisplayFaces.tag("wght"))] {
                #expect(abs(wght.doubleValue - Double(face.weight)) < 1, "\(theme.id) weight \(wght)")
            }
            for (tag, value) in face.axes {
                #expect(axes[NSNumber(value: DisplayFaces.tag(tag))]?.doubleValue == value, "\(theme.id) \(tag)")
            }
            let licence = try String(contentsOf: Self.fonts.appending(path: "\(face.file)/OFL.txt"), encoding: .utf8)
            #expect(licence.contains("SIL OPEN FONT LICENSE"), "\(theme.id) licence")
        }
        // The system face is the system's.
        #expect(DisplayFaces.font(.system, size: 20).familyName == NSFont.systemFont(ofSize: 20).familyName)
    }

    @Test("Packaging/Fonts holds only faces a theme or style draws, so a retired theme's face leaves the bundle (story 142)")
    func onlyUsedFaces() throws {
        let folders = try FileManager.default.contentsOfDirectory(at: Self.fonts, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .map(\.lastPathComponent)
        let used = (PilotTheme.designed.map(\.face) + StyleTokens.faces).filter { !$0.isSystem }.map(\.file)
        #expect(Set(folders) == Set(used))
    }

    @Test("The window takes its material: none behind Solid, Liquid Glass behind Glass")
    func windowMaterial() throws {
        let bench = Bench()
        let look = bench.look
        let window = AppWindowController.makeWindow(content: NSView())
        defer { window.close() }
        let host = try #require(window.contentView as? MaterialBackdrop)
        AppWindowController.applyLook(look, to: window)
        #expect(window.isOpaque && host.effect == nil && window.backgroundColor == NSColor(look.colors.ground))
        look.glass = true
        AppWindowController.applyLook(look, to: window)
        let glass = try #require(host.effect as? NSGlassEffectView)
        #expect(glass.tintColor?.alphaComponent ?? 0 > 0.3)
        // Instrument takes the material and Transparency too (round 15).
        look.transparency = 100
        look.style = .instrument
        AppWindowController.applyLook(look, to: window)
        #expect(!window.isOpaque && host.effect is NSGlassEffectView && look.layers.card < 1)
        #expect(abs(((host.effect as? NSGlassEffectView)?.tintColor?.alphaComponent ?? 0) - look.layers.ground) < 0.01)
        // Transparency 0 % is solid.
        look.transparency = 0
        AppWindowController.applyLook(look, to: window)
        #expect(window.isOpaque && host.effect == nil)
        look.transparency = 33
        look.setAccessibility(reduceTransparency: true, increaseContrast: false)
        AppWindowController.applyLook(look, to: window)
        #expect(window.isOpaque && host.effect == nil)
        // A light theme gives the window light controls.
        look.themeID = "porcelain"
        AppWindowController.applyLook(look, to: window)
        #expect(window.appearance?.name == .aqua)
    }

    @Test("The window's glass stays live when the window is not key (Sven, 2026-10-17: it went solid)")
    func glassWhenNotKey() throws {
        let bench = Bench()
        let look = bench.look
        look.glass = true
        look.transparency = 100
        let window = AppWindowController.makeWindow(content: NSView())
        defer { window.close() }
        let host = try #require(window.contentView as? MaterialBackdrop)
        AppWindowController.applyLook(look, to: window)
        for note in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.post(name: note, object: window)
            #expect(!window.isKeyWindow && !window.isOpaque)
            #expect(host.effect is NSGlassEffectView && host.effect?.isHidden == false, "\(note.rawValue): glass shown")
            #expect(host.layer?.backgroundColor == nil, "\(note.rawValue): no still colour over the desktop")
        }
    }

    /// Themes on a fresh install (Sven, 2026-12-06, macOS 27 VM): the settings process makes no folder, so its
    /// pack list and state reads found no ThemeSystem folder, threw, and left Apply theme grey. The main app's launch makes them.
    @Test("A fresh install's Pilot folder lists Pilot's themes and reads the theme state once the main app has launched")
    func freshInstallThemeFolders() throws {
        let (made, system, store) = try Self.themeSystem("fresh")
        defer { try? FileManager.default.removeItem(at: made) }
        #expect(try store.list().contains { $0.id == PilotTheme.defaultID })
        #expect(try ThemeFiles.read(root: system.appending(path: "state").path, path: "ownership.json").bytes == nil)
    }

    /// A throwaway ThemeSystem folder as the main app's launch makes it, link-free (the pack store refuses /var, a link to
    /// /private/var), and a store over it with Pilot's own packs; the caller removes `made`.
    static func themeSystem(_ label: String) throws -> (made: URL, system: URL, store: ThemePackStore) {
        let made = FileManager.default.temporaryDirectory.appending(path: "pilot-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        let system = made.resolvingSymlinksInPath().appending(path: "ThemeSystem")
        try ThemeCoordinator.makeFolders(in: system)
        let factory = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Packaging/ThemePacks").standardizedFileURL.path
        return (made, system, ThemePackStore(root: system.appending(path: "packs").path, writableRoot: system.appending(path: "packs").path, factoryRoot: factory))
    }
    /// A theme coordinator over `themeSystem`'s folder: recording nothing, asking no one, Allow always refused.
    /// `home`: a made-up home whose installed apps follow too.
    static func coordinator(_ system: URL, _ store: ThemePackStore, wallpaper: ThemeCoordinator.WallpaperEffects? = nil,
                            ghostex: ThemeCoordinator.GhostexEffects? = nil, home: String? = nil) -> ThemeCoordinator {
        ThemeCoordinator(store: store, binding: ThemeBinding(root: system.deletingLastPathComponent().path, config: "config", generated: "pilot-theme.conf"),
                         stateRoot: system.appending(path: "state").path, effects: .init(kind: "test", refresh: { "" }, appearance: { _ in }),
                         gate: ControlGate { _, _ in false }, style: { "instrument" }, zedOptOut: true, obsidianOptOut: true, wallpaper: wallpaper,
                         detect: home.map { home in { ThemeCoordinator.detectApps(home: home, within: home) } }, ghostexColours: ghostex, appsHome: home)
    }

    /// A theme applied to VS Code in a made-up home, then VS Code removed: its settings file, and the coordinator.
    private static func themedThenGone(_ label: String) async throws -> (made: URL, settings: URL, owner: ThemeCoordinator) {
        let (made, system, store) = try themeSystem(label)
        let home = made.resolvingSymlinksInPath().appending(path: "home"), app = home.appending(path: "Applications/Visual Studio Code.app")
        let settings = home.appending(path: "Library/Application Support/Code/User/settings.json")
        for folder in [app, settings.deletingLastPathComponent()] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data("{\n  \"editor.fontSize\": 14\n}\n".utf8).write(to: settings)
        let owner = coordinator(system, store, home: home.path)
        _ = try await owner.press("nord")
        try #require(String(contentsOf: settings, encoding: .utf8).contains(ThemeApps.colourKey))
        try FileManager.default.removeItem(at: app)
        return (made, settings, owner)
    }

    @Test("An app that is gone: a theme leaves its settings as they are; Restore takes out Pilot's colours alone, and a later edit stays")
    func goneAppRestores() async throws {
        let (made, settings, owner) = try await Self.themedThenGone("gone-app")
        defer { try? FileManager.default.removeItem(at: made) }
        let edited = try String(contentsOf: settings, encoding: .utf8).replacingOccurrences(of: "14", with: "15, \"files.autoSave\": \"off\"")
        try edited.write(to: settings, atomically: true, encoding: .utf8)
        _ = try await owner.press("gruvbox")
        #expect(try String(contentsOf: settings, encoding: .utf8) == edited)
        _ = try await owner.press(nil)
        let left = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any])
        #expect(left.keys.sorted() == ["editor.fontSize", "files.autoSave"] && left["editor.fontSize"] as? Int == 15)
    }

    @Test("An app that is gone with its settings folder: neither a theme nor Restore makes the folder again")
    func goneFolderStaysGone() async throws {
        let (made, settings, owner) = try await Self.themedThenGone("gone-folder")
        defer { try? FileManager.default.removeItem(at: made) }
        let folder = settings.deletingLastPathComponent().deletingLastPathComponent()
        try FileManager.default.removeItem(at: folder)
        _ = try await owner.press("gruvbox")
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        _ = try await owner.press(nil)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("Pilot's own terminal without the Ghostty app: a theme colours it through Ghostty's settings, and its switch is listed")
    func ownTerminalFollows() async throws {
        let (made, system, store) = try Self.themeSystem("own-terminal")
        defer { try? FileManager.default.removeItem(at: made) }
        let home = made.resolvingSymlinksInPath().appending(path: "home")
        for folder in [".config/ghostty", "Library/Application Support/Pilot/Terminal/made-up-pack"] {
            try FileManager.default.createDirectory(at: home.appending(path: folder), withIntermediateDirectories: true)
        }
        let owner = Self.coordinator(system, store, home: home.path)
        #expect(try owner.appFollowing().ghosttyFound)
        _ = try await owner.press("nord")
        #expect(FileManager.default.fileExists(atPath: made.appending(path: "pilot-theme.conf").path))
    }

    /// Speed spec T2: every read of the ownership ledger read every screen once a wallpaper claim (32 desktop reads a
    /// press). Reading it now reads none, and a claim's malformed path or a duplicate claim still refuses.
    @Test("The applied theme reads no screen; a relative wallpaper path or a duplicate claim still refuses")
    func ledgerReadsNoScreen() throws {
        let (made, system, store) = try Self.themeSystem("ledger")
        defer { try? FileManager.default.removeItem(at: made) }
        let screen = ThemeWallpaperState(sources: ["/a.png"], displays: [.init(id: "wide", workspace: nil, portrait: false, image: "/a.png", pinned: false)], preferences: [:])
        var reads = 0
        let owner = Self.coordinator(system, store, wallpaper: .init(read: { reads += 1; return screen }, write: { _ in }))
        var ledger = ThemeLedger()
        ledger.selected = try store.pack(PilotTheme.defaultID)
        let sources = ThemeWallpaperClaim(target: .sources, original: .sources(["/a.png"]), last: .sources(["/b.png"]))
        func claims(_ wallpapers: [ThemeWallpaperClaim]) throws {
            ledger.wallpapers = wallpapers
            try ThemeDigest.encoded(ledger).write(to: system.appending(path: "state/ownership.json"))
        }
        try claims([sources, .init(target: .display("wide"), original: .image("/a.png"), last: .image("/b.png"))])
        #expect(try owner.appliedTheme().id == PilotTheme.defaultID)
        try claims([sources, .init(target: .display("wide"), original: .image("/a.png"), last: .image("b.png"))])
        #expect(throws: ThemeFailure.self) { try owner.appliedTheme() }
        try claims([sources, sources])
        #expect(throws: ThemeFailure.self) { try owner.appliedTheme() }
        #expect(reads == 0)
    }

    @Test("My folder at launch leaves a list no theme owns as the person left it; only their pick replaces it")
    func launchKeepsList() throws {
        let (made, system, store) = try Self.themeSystem("launch-list")
        defer { try? FileManager.default.removeItem(at: made) }
        let owner = Self.coordinator(system, store)
        var set: [[String]] = []
        owner.wallpaperFolders = { ["/Pictures/Mine"] }
        owner.cycleFolders = { set.append($0) }
        #expect(try !owner.adoptWallpaperFolders(atLaunch: true) && set.isEmpty)
        #expect(try !owner.adoptWallpaperFolders() && set == [["/Pictures/Mine"]])
    }

    /// Three reviews each found another way to lose the list, so this walks every pair of ways to change it on one store.
    @Test("No way to change wallpapers or themes loses a folder a person added: it is in the list or in a kept copy")
    func noFolderIsLost() async throws {
        let (made, system, store) = try Self.themeSystem("walk")
        defer { try? FileManager.default.removeItem(at: made) }
        let base = made.resolvingSymlinksInPath()
        func folder(_ name: String) throws -> String {
            let url = base.appending(path: name)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Data([1]).write(to: url.appending(path: "one.png"))
            return url.path
        }
        let mine = try folder("Mine"), other = try folder("Other"), start = try folder("Start")
        let defaults = UserDefaults(suiteName: testSuite())!
        var settings = WallpaperSettings(defaults: defaults), image: String? = start + "/one.png", breaks = false
        settings.add([URL(filePath: start)]); settings.themeFolders = [mine]
        let owner = Self.coordinator(system, store, wallpaper: .init(read: {
            settings.themeState(displays: [.init(id: "wide", workspace: nil, portrait: false, image: image, pinned: false)])
        }, write: {
            if case .sources(let paths) = $0.after {
                settings.themeSources(paths)
                // Broken off once the list is written, so what is tested is putting it back.
                if breaks { breaks = false; throw ThemeFailure("broken off") }
            } else if case .image(let path) = $0.after { image = path }
        }))
        owner.wallpaperFolders = { settings.themeOverride }
        owner.cycleFolders = { settings.themeSources($0) }
        let packs = ["nord", "void"]
        let ways: [(String, () async throws -> Void)] = [
            ("launch", { settings = WallpaperSettings(defaults: defaults); try owner.adoptWallpaperFolders(atLaunch: true) }),
            ("My folder on", { settings.themeFolderOn = true; try owner.adoptWallpaperFolders() }),
            ("The theme's", { settings.themeFolderOn = false; try owner.adoptWallpaperFolders() }),
            ("another My folder", { settings.themeFolders = [other]; settings.themeFolderOn = true; try owner.adoptWallpaperFolders() }),
            ("a My folder that is gone", { settings.themeFolders = ["/Volumes/Gone"]; settings.themeFolderOn = true; try owner.adoptWallpaperFolders() }),
            ("a theme", { _ = try await owner.press(packs[0]) }), ("another theme", { _ = try await owner.press(packs[1]) }),
            ("a theme broken off", { breaks = true; defer { breaks = false }; _ = try await owner.press(packs[0]) }),
            ("the theme again", { _ = try await owner.pressApplied() }), ("Restore", { _ = try await owner.press(nil) }),
            ("renamed pictures", { try owner.healStalePictures() }), ("reset", { settings.reset() }), ("shuffle", { settings.shuffleAgain() }),
        ]
        var added: [String] = [start], ran = Set<String>(), step = 0
        for first in ways {
            for second in ways {
                for way in [first, second] {
                    // A new folder before each, so a copy kept earlier can't stand in for this one.
                    step += 1; added.append("/Pictures/\(step)"); settings.add([URL(filePath: added.last!)])
                    let gone = "/Volumes/Gone", applied = try owner.appliedTheme().id != nil
                    do { try await way.1(); ran.insert(way.0) } catch {
                        // Only these may refuse; any other refusal would leave the rest of the walk checking nothing.
                        let may = way.0 == "a theme broken off" || settings.themeOverride == [gone] || way.0 == "the theme again" && !applied
                        #expect(may, "\(way.0) after \(first.0) refused: \(error)")
                    }
                    let safe = Set(settings.sources + settings.keptSources.flatMap(\.self)), lost = added.filter { !safe.contains($0) }
                    #expect(lost.isEmpty, "\(way.0) after \(first.0) lost \(lost)")
                    if !lost.isEmpty { return }
                }
            }
        }
        #expect(ran.isSuperset(of: ways.map(\.0).filter { $0 != "a theme broken off" }), "each way ran: \(ran.sorted())")
    }

    /// Sven, 2027-01-01: "when switching from own folder and im on wallpaper 40/45 for example then i switch to theme and back i
    /// get put on wallpaper 1/45".
    @Test("The theme's and back to My folder puts each screen on the picture it had, after a theme change and a restart too")
    func keepsEachScreensPicture() async throws {
        // In Pilot's own theme folder, as a theme's pictures are told by it.
        let made = PilotFolder.support.appending(path: "ThemeSystem/\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: made) }
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        let base = made.resolvingSymlinksInPath(), packs = base.appending(path: "ThemeSystem/packs"), mine = base.appending(path: "Mine")
        try ThemeCoordinator.makeFolders(in: packs.deletingLastPathComponent())
        let store = ThemePackStore(root: packs.path, writableRoot: packs.path)
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try #require(rep.representation(using: .png, properties: [:]))
        func pictures(in folder: URL) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for n in 1...5 { try png.write(to: folder.appending(path: "\(n).png")) }
        }
        try pictures(in: mine)
        let nord = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Packaging/ThemePacks/nord/manifest.json")
        for id in ["one", "two"] {
            var fields = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: nord)) as? [String: Any])
            (fields["id"], fields["title"], fields["wallpapers"]) = (id, id, (1...5).map { "pictures/\($0).png" })
            try pictures(in: packs.appending(path: "\(id)/pictures"))
            try JSONSerialization.data(withJSONObject: fields).write(to: packs.appending(path: "\(id)/manifest.json"))
        }
        let defaults = UserDefaults(suiteName: testSuite())!
        var settings = WallpaperSettings(defaults: defaults), shown = ["left": "/start.png", "right": "/start.png"]
        func show(_ path: String, on screen: String) {
            settings.shown(URL(filePath: path).standardizedFileURL.path, replacing: shown[screen].map { URL(filePath: $0).standardizedFileURL.path }, on: screen)
            shown[screen] = path
        }
        let owner = Self.coordinator(packs.deletingLastPathComponent(), store, wallpaper: .init(read: {
            settings.themeState(displays: ["left", "right"].map { .init(id: $0, workspace: nil, portrait: false, image: shown[$0], pinned: false) })
        }, write: { change in
            if case .sources(let paths) = change.after { settings.themeSources(paths) }
            if case .display(let id) = change.target, case .image(let path?) = change.after { show(path, on: id) }
        }))
        owner.wallpaperFolders = { settings.themeOverride }
        owner.lastPictures = { settings.lastPictures($0) }
        var now: [String: String] { shown.mapValues { URL(filePath: $0).standardizedFileURL.path } }  // One spelling of the temp folder.
        let own = ["left": mine.path + "/4.png", "right": mine.path + "/2.png"]
        let themes = ["left": packs.path + "/one/pictures/3.png", "right": packs.path + "/one/pictures/5.png"]
        settings.themeFolders = [mine.path]
        _ = try await owner.press("one")
        for (screen, path) in themes { show(path, on: screen) }
        settings.themeFolderOn = true; _ = try await owner.pressApplied()
        for (screen, path) in own { show(path, on: screen) }

        settings.themeFolderOn = false; _ = try await owner.pressApplied()
        #expect(now == themes, "The theme's again")
        settings = WallpaperSettings(defaults: defaults)
        settings.themeFolderOn = true; _ = try await owner.pressApplied()
        #expect(now == own, "My folder again, after a restart")
        _ = try await owner.press("two")
        #expect(now == own, "another theme, on My folder")
        settings.themeFolderOn = false; _ = try await owner.pressApplied()
        #expect(now == ["left", "right"].reduce(into: [:]) { $0[$1] = packs.path + "/two/pictures/1.png" }, "a theme not seen before starts at its first")
        settings.themeFolderOn = true; _ = try await owner.pressApplied()
        #expect(now == own)
    }

    @Test("Restore puts a person's own list back and leaves it, with My folder on; a theme in use keeps a pick from replacing it")
    func restoreKeepsList() async throws {
        let (made, system, store) = try Self.themeSystem("restore-list")
        defer { try? FileManager.default.removeItem(at: made) }
        let settings = WallpaperSettings(defaults: UserDefaults(suiteName: testSuite())!)
        let folder = made.resolvingSymlinksInPath().appending(path: "Mine")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: folder.appending(path: "one.png"))
        settings.themeSources(["/Pictures/A", "/Pictures/B"])
        let owner = Self.coordinator(system, store, wallpaper: .init(read: { settings.themeState(displays: []) }, write: {
            if case .sources(let paths) = $0.after { settings.themeSources(paths) }
        }))
        owner.wallpaperFolders = { settings.themeOverride }
        owner.cycleFolders = { settings.themeSources($0) }
        settings.themeFolders = [folder.path]; settings.themeFolderOn = true
        _ = try await owner.press("nord")
        #expect(settings.sources == [folder.path])
        _ = try await owner.press(nil)
        #expect(settings.sources == ["/Pictures/A", "/Pictures/B"])
        var ledger = ThemeLedger()
        ledger.selected = try store.pack(PilotTheme.defaultID)
        ledger.wallpapers = [.init(target: .display("wide"), original: .image("/a.png"), last: .image("/b.png"))]
        try ThemeDigest.encoded(ledger).write(to: system.appending(path: "state/ownership.json"))
        #expect(try !owner.adoptWallpaperFolders() && settings.sources == ["/Pictures/A", "/Pictures/B"])
    }

    /// The colours go to `PILOT_THEME_DRAWN` when that names a file, for `Scripts/theme-proof/matrix.py`.
    @Test("Quiet, good and problem words read at 4.5:1 on every ground Pilot writes them on, in every theme, in their own hue")
    func wordsRead() throws {
        var drawn: [String: [String: String]] = [:]
        for theme in PilotTheme.designed {
            let colors = ThemeColors(theme), desk = DeskKit(theme), style = StyleTokens.of(.instrument, theme: theme).colors
            for (role, own, shown) in [("text3", theme.text3, [colors.quietWords.rgb, style.text3.rgb, desk.text3.rgb]),
                                       ("good", theme.good, [colors.goodWords.rgb, desk.good.rgb]),
                                       ("problem", theme.problem, [colors.problemWords.rgb, desk.problem.rgb])] {
                let words = shown[0], turned = abs(Contrast.hsl(words).h - Contrast.hsl(own).h)
                #expect(Set(shown).count == 1 && min(turned, 360 - turned) < 2, "\(theme.id) \(role)")
                for ground in [theme.ground, theme.sidebar, theme.surface, theme.raised] {
                    #expect(Contrast.ratio(words, ground) >= 4.5, "\(theme.id) \(role) on #\(String(ground, radix: 16)): \(Contrast.ratio(words, ground))")
                }
                drawn[theme.id, default: [:]][role] = String(format: "%06X", words)
            }
        }
        if let path = ProcessInfo.processInfo.environment["PILOT_THEME_DRAWN"] { try JSONEncoder().encode(drawn).write(to: URL(fileURLWithPath: path)) }
    }
}
