#if DEBUG
import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// Pilot's folder designs (P54) as Pilot loads them, through `FolderDesigns.art` into NSImage: each at 16, 32, 128 and
/// 512 px on Finder's light and dark grounds, sheets of all of them (the twelve, plain and the kinds' 54, T61) twelve to a
/// sheet per ground, two folders in the moved home dressed and their icons read back as Finder reads them, plain with a
/// picture in its front, and Extras › Folder designs' Design list, Lagoon starred, in Tokyo Night (dark) and Porcelain (light) with the moved home's
/// Downloads ticked, so its kind's designs come first. On the way it checks the picker lists a Downloads folder's designs
/// first and that pictures waiting in To add join Your designs once. Opt-in like the other renders:
/// `CFFIXED_USER_HOME=<fresh dir> PILOT_RENDER_DIR=<fresh dir> PILOT_RESOURCES=Packaging swift test --filter FolderDesignsRenders`
/// With `PILOT_RENDER_PHOTO=<a photo of a pet or person>` it also lifts the subject (folder-ideas T3), saves it on the
/// photo, the brand colour and Lagoon as Your designs, dresses a folder in each and reads it back at the four sizes, and
/// draws the page with From a photo open.
extension SharedLook {
@MainActor
@Suite("Folder designs renders")
struct FolderDesignsRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment

    static let sizes = [16, 32, 128, 512]
    static let grounds: [(String, NSColor)] = [("light", NSColor(white: 1, alpha: 1)), ("dark", NSColor(white: 0.118, alpha: 1))]

    /// `images` side by side on `ground`, each at its size in pixels, bottoms aligned, 1x.
    static func strip(_ images: [(NSImage, Int)], ground: NSColor, gap: Int = 24) throws -> NSBitmapImageRep {
        let width = images.reduce(gap) { $0 + $1.1 + gap }, height = (images.map(\.1).max() ?? 0) + gap * 2
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        context.imageInterpolation = .high
        NSGraphicsContext.current = context
        ground.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        var x = gap
        for (image, side) in images {
            image.draw(in: NSRect(x: x, y: gap, width: side, height: side), from: .zero, operation: .sourceOver, fraction: 1)
            x += side + gap
        }
        return rep
    }

    @Test("Each folder design at 16, 32, 128 and 512 px on light and dark, and the Design grid",
          .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil && env["PILOT_RESOURCES"] != nil))
    func render() async throws {
        let home = try #require(Self.env["CFFIXED_USER_HOME"])
        try #require(URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath() == URL(fileURLWithPath: home).resolvingSymlinksInPath(), "the home directory did not move; refusing to touch Sven's files")
        let dir = URL(fileURLWithPath: try #require(Self.env["PILOT_RENDER_DIR"])).appendingPathComponent("folder-designs")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ids = FolderDesign.all.map(\.id) + [FolderDesign.plain]
        let art = try ids.map { id in (id, try #require(FolderDesigns.art(id), "\(id) did not load")) }

        for (ground, colour) in Self.grounds {
            for (id, image) in art {
                let rep = try Self.strip(Self.sizes.map { (image, $0) }, ground: colour)
                try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(id)-\(ground).png"))
            }
            // Twelve at a time at 128 over their 16 and 32: the set as a whole, and how it reads small.
            for (n, start) in stride(from: 0, to: art.count, by: 12).enumerated() {
                let some = art[start..<min(start + 12, art.count)]
                let big = try Self.strip(some.map { ($0.1, 128) }, ground: colour)
                let small = try Self.strip(some.flatMap { [($0.1, 16), ($0.1, 32)] }, ground: colour, gap: 20)
                for (name, rep) in [("sheet-\(ground)-128-\(n + 1)", big), ("sheet-\(ground)-small-\(n + 1)", small)] {
                    try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name).png"))
                }
            }
        }

        // Through Finder's path: a folder in the moved home dressed as Pilot dresses one, its icon read back as Finder
        // reads it, so the 32 px small drawing is shown surviving NSWorkspace.setIcon (or not).
        let dressed = URL(fileURLWithPath: home).appending(path: "Dressed", directoryHint: .isDirectory)
        for id in ["terminal", "paper"] {
            let folder = dressed.appending(path: id, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FolderDesigns.looks.apply(try #require(FolderDesigns.art(id)), design: id, to: folder)
            defer { _ = try? FolderDesigns.looks.reset(folder) }
            let icon = NSWorkspace.shared.icon(forFile: folder.path)
            for (ground, colour) in Self.grounds {
                let rep = try Self.strip(Self.sizes.map { (icon, $0) }, ground: colour)
                try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("dressed-\(id)-\(ground).png"))
            }
        }

        // Plain with a picture of your own (any picture that is not cut out) fitted into its front, as `icon` fits it.
        let photo = try #require(FolderDesigns.picture(dir.appendingPathComponent("sheet-light-128-1.png")))
        for (ground, colour) in Self.grounds {
            let rep = try Self.strip([(photo, 128), (photo, 512)], ground: colour)
            try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("plain-picture-\(ground).png"))
        }

        // A known folder offers its kind's designs first (T61): the moved home's Downloads in the picker and on the page.
        let downloads = URL(fileURLWithPath: home).appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let none = YourFolderDesigns(folder: URL(fileURLWithPath: home).appending(path: "No designs", directoryHint: .isDirectory))
        let picker = FolderDesignSource([downloads], inGit: [], yours: none)
        let first = picker.rows().prefix(3).map(\.section)
        #expect(picker.suggested.map(\.id) == ["downloads"] && first == ["For Downloads", "For Downloads", "For Downloads"],
                "Downloads suggests \(picker.suggested.map(\.id)); the picker's first sections \(first)")
        #expect(FolderDesigns.kind(of: URL(filePath: "/Applications")) == nil, "/Applications is never suggested a design")

        // A starred design lists first, under Starred, and only there (folder-ideas T2); the grid below shows it starred.
        FolderStars.shared.toggle("lagoon")
        defer { FolderStars.shared.forget("lagoon") }
        let starred = FolderDesignSource([downloads], inGit: [], yours: none).rows()
        #expect(starred.first?.title == "Lagoon" && starred.first?.section == "Starred" && starred.count { $0.title == "Lagoon" } == 1
                    && starred.first?.ownActions?[1] == "Unstar", "first row \(String(describing: starred.first?.title)) in \(String(describing: starred.first?.section))")

        // Pictures waiting in To add join Your designs once, the folder emptied; a second pass adds nothing.
        let store = YourFolderDesigns(folder: URL(fileURLWithPath: home).appending(path: "Your folder designs", directoryHint: .isDirectory))
        let waiting = store.folder.appending(path: YourFolderDesigns.waiting, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: waiting, withIntermediateDirectories: true)
        for id in ["lagoon", "downloads-pour"] {
            try FileManager.default.copyItem(at: try #require(BundledJSON.url(id, "heic", in: "folder-designs")), to: waiting.appending(path: "\(id) text-free.heic"))
        }
        let added = store.addWaiting().map(\.design.title)
        #expect(added == ["downloads-pour text-free", "lagoon text-free"] && store.list().count == 2 && !FileManager.default.fileExists(atPath: waiting.path),
                "added \(added), listed \(store.list().count)")
        #expect(store.addWaiting().isEmpty)

        // From a photo (folder-ideas T3): the subject lifted, saved as Your designs, a folder dressed in each, read back as
        // Finder reads it; at 16 and 32 px the small drawing shows, not the photo.
        var photoModel: FolderPhotoModel?
        if let photo = Self.env["PILOT_RENDER_PHOTO"] {
            let lifted = try #require(await FolderPhoto.lift(URL(fileURLWithPath: photo)), "no subject lifted from \(photo)")
            let mine = YourFolderDesigns(folder: URL(fileURLWithPath: home).appending(path: "Photo designs", directoryHint: .isDirectory))
            for behind in [FolderPhoto.Behind.photo, .brand, .design("lagoon")] {
                let file = try await FolderPhoto.save(lifted, on: behind)
                let added = try #require(mine.add([file]).first, "\(behind.id) was not added")
                #expect(added.design.title == FolderPhoto.name(lifted, behind))
                let folder = dressed.appending(path: "photo-\(behind.id)", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try FolderDesigns.looks.apply(try #require(FolderDesigns.icon(.yours(added.design, added.file))), design: added.design.id, to: folder)
                defer { _ = try? FolderDesigns.looks.reset(folder) }
                let icon = NSWorkspace.shared.icon(forFile: folder.path)
                for (ground, colour) in Self.grounds {
                    let rep = try Self.strip(Self.sizes.map { (icon, $0) }, ground: colour)
                    try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("photo-\(behind.id)-\(ground).png"))
                }
            }
            let model = FolderPhotoModel()
            await model.load(URL(fileURLWithPath: photo))
            #expect(model.tiles.count == FolderPhoto.backgrounds.count, "\(model.tiles.count) tiles")
            photoModel = model
        }

        // Extras › Folder designs with Downloads ticked: the Design list by kind as the page shows it.
        testApp()
        DisplayFaces.directory = LookThemeTests.fonts
        DisplayFaces.register()
        let look = Look.shared
        let saved = (look.themeID, look.style)
        defer { (look.themeID, look.style) = saved }
        look.style = .instrument
        for theme in ["tokyo-night", "porcelain"] where PilotTheme.named(theme) != nil {
            look.themeID = theme
            let model = FolderDesignsModel(yours: none)
            await model.add([downloads])
            let view = FolderDesignsView(model: model).frame(width: 900, height: 2060).background(Theme.background).styled(.page(.files)).pilotTheme(look: look)
            try writeRender(view, to: dir.appendingPathComponent("grid-\(theme).png"))
            // The Theme tab (folder-ideas T6) with Tokyo Night's pack on, then Sakura's: one design per kind in its colours.
            for pack in ["tokyo-night", "sakura"] {
                let manifest = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                    .appending(path: "catalogue/themes/\(pack)/manifest.json")
                look.packChanged(try ThemePack.decode(Data(contentsOf: manifest)))
                defer { look.packChanged(nil) }
                await model.loadTheme(look.packPalette)
                #expect(model.themeTiles.count == FolderDesign.themed.count, "\(model.themeTiles.count) theme tiles")
                let tab = FolderDesignsView(model: model, tab: .theme).frame(width: 900, height: 900).background(Theme.background).styled(.page(.files)).pilotTheme(look: look)
                try writeRender(tab, to: dir.appendingPathComponent("theme-\(pack)-in-\(theme).png"))
            }
            if let photoModel {
                let open = FolderDesignsView(model: model, photo: photoModel).frame(width: 900, height: 900).background(Theme.background).styled(.page(.files)).pilotTheme(look: look)
                try writeRender(open, to: dir.appendingPathComponent("photo-page-\(theme).png"))
            }
        }
    }
}

}
#endif
