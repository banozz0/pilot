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
    static func coordinator(_ system: URL, _ store: ThemePackStore, wallpaper: ThemeCoordinator.WallpaperEffects? = nil,
                            ghostex: ThemeCoordinator.GhostexEffects? = nil) -> ThemeCoordinator {
        ThemeCoordinator(store: store, binding: ThemeBinding(root: system.deletingLastPathComponent().path, config: "config", generated: "pilot-theme.conf"),
                         stateRoot: system.appending(path: "state").path, effects: .init(kind: "test", refresh: { "" }, appearance: { _ in }),
                         gate: ControlGate { _, _ in false }, style: { "instrument" }, zedOptOut: true, obsidianOptOut: true, wallpaper: wallpaper, ghostexColours: ghostex)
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

    /// Simpler Settings' join at the first launch, over a theme's collection: a folder added behind its pictures was taken
    /// for the theme's, and a changed collection never became My folder.
    @Test("At launch a folder added behind a theme's pictures becomes My folder, and Next's list is the folders; an untouched one stays the theme's")
    func joinOverTheme() throws {
        /// The settings after launch, with what the collection holds and what Restore would put back.
        func launch(_ live: [String], own: [String] = [], open: Bool = false, breaks: Bool = false, again: Bool = false) throws -> (settings: WallpaperSettings, restore: ThemeWallpaperValue?, failed: Bool) {
            let (made, system, store) = try Self.themeSystem("join")
            defer { try? FileManager.default.removeItem(at: made) }
            let settings = WallpaperSettings(defaults: UserDefaults(suiteName: testSuite())!)
            settings.themeSources(live)
            if !own.isEmpty { settings.add(own.map { URL(filePath: $0) }, display: "tall"); settings.ownFolders = .eachScreen }
            var breaking = breaks
            let owner = Self.coordinator(system, store, wallpaper: .init(read: {
                ThemeWallpaperState(sources: settings.sources, displays: [.init(id: "wide", workspace: nil, portrait: false, image: "/pack/1.png", pinned: false)], preferences: [:])
            }, write: {
                if case .sources(let paths) = $0.after { settings.themeSources(paths) }
                if breaking { breaking = false; throw ThemeFailure("broken off") }
            }))
            owner.wallpaperFolders = { settings.themeOverride }
            var ledger = ThemeLedger()
            ledger.selected = try store.pack(PilotTheme.defaultID)
            ledger.wallpapers = [.init(target: .sources, original: .sources(["/before"]), last: .sources(["/pack/1.png", "/pack/2.png"]))]
            try ThemeDigest.encoded(ledger).write(to: system.appending(path: "state/ownership.json"))
            let pending = system.appending(path: "state/pending.json")
            if open { try Data("{}".utf8).write(to: pending) }
            var failed = false
            do { try owner.adoptMyFolders(settings, atLaunch: true) } catch { failed = true }
            if again {
                if open { try FileManager.default.removeItem(at: pending) }
                try owner.adoptMyFolders(settings, atLaunch: true)
            }
            return (settings, try owner.wallpaperClaims().first?.original, failed)
        }
        let pack = ["/pack/1.png", "/pack/2.png"]
        let added = try launch(pack + ["/Pictures/Mine"])
        #expect(added.settings.themeOverride == ["/Pictures/Mine"] && added.settings.sources == ["/Pictures/Mine"])
        #expect(added.restore == .sources(pack + ["/Pictures/Mine"]), "Restore puts the person's list back")
        let both = try launch(pack + ["/Pictures/Mine"], own: ["/Pictures/Tall"])
        #expect(both.settings.themeOverride == ["/Pictures/Mine", "/Pictures/Tall"] && both.settings.sources == ["/Pictures/Mine", "/Pictures/Tall"])
        let theirs = try launch(pack)
        #expect(theirs.settings.themeOverride == nil && theirs.settings.sources == pack && theirs.restore == .sources(["/before"]))
        // A theme change still open at that launch: the join is saved, and the collection follows at the next one.
        let waited = try launch(pack + ["/Pictures/Mine"], open: true)
        #expect(waited.failed && waited.settings.joinOwed && waited.settings.themeOverride == ["/Pictures/Mine"] && waited.settings.sources == pack + ["/Pictures/Mine"])
        let later = try launch(pack + ["/Pictures/Mine"], open: true, again: true)
        #expect(!later.settings.joinOwed && later.settings.sources == ["/Pictures/Mine"])
        // Broken off halfway: the person's list is back, and the next launch finishes.
        let broken = try launch(pack + ["/Pictures/Mine"], breaks: true)
        #expect(broken.failed && broken.settings.joinOwed && broken.settings.sources == pack + ["/Pictures/Mine"])
        let mended = try launch(pack + ["/Pictures/Mine"], breaks: true, again: true)
        #expect(!mended.settings.joinOwed && mended.settings.sources == ["/Pictures/Mine"])
    }
}
