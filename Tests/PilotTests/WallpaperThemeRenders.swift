#if DEBUG
import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// Theme from wallpaper (spec launcher-best T15): each picture beside the theme read from it, as Pilot's kit and a
/// terminal's sixteen colours wear it. The pictures are the run's own (`PILOT_WALLPAPER_IMAGES`, paths split by `:`);
/// nothing is saved or applied. Opt-in, in a moved home:
/// `CFFIXED_USER_HOME=<tmp> PILOT_RENDER_DIR=<tmp> PILOT_WALLPAPER_IMAGES=<a.jpg>:<b.jpg> swift test --filter WallpaperThemeRenders`
extension SharedLook {
@MainActor
@Suite("Wallpaper theme renders")
struct WallpaperThemeRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment

    @Test("Each picture and the theme read from it render", .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil
                                                                    && env["PILOT_WALLPAPER_IMAGES"] != nil))
    func render() throws {
        let home = try #require(Self.env["CFFIXED_USER_HOME"])
        try #require(NSHomeDirectory() == home, "the home directory did not move; refusing to start an engine on Sven's data")
        let dir = URL(fileURLWithPath: try #require(Self.env["PILOT_RENDER_DIR"])).appendingPathComponent("wallpaper-themes")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        testApp()
        DisplayFaces.directory = LookThemeTests.fonts
        DisplayFaces.register()
        defer { Look.shared.endTrial() }
        for path in try #require(Self.env["PILOT_WALLPAPER_IMAGES"]).split(separator: ":").map(String.init) {
            let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            let pack = try WallpaperPalette.pack(path, id: "wallpaper-render", title: "From wallpaper \(name)")
            Look.shared.tryOn(id: pack.id, pack: pack)
            let picture = try #require(NSImage(contentsOfFile: path))
            let view = HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    Image(nsImage: picture).resizable().aspectRatio(contentMode: .fit).frame(width: 520).clipShape(.rect(cornerRadius: 12))
                    Terminal(pack: pack).frame(width: 520)
                }
                KitGallery().frame(width: 1000)
            }
            .padding(18).pilotTheme().background(Theme.background)
            try writeRender(view, to: dir.appendingPathComponent("\(name).png"))
        }
    }

    /// Themes › More › From wallpaper…'s sheet with the first picture's colours and the rest added, in Tokyo Night and
    /// Porcelain, in a titled window as a sheet shows, so its Cancel and Create draw.
    @Test("The From wallpaper sheet renders, dark and light", .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil
                                                                     && env["PILOT_WALLPAPER_IMAGES"] != nil))
    func renderSheet() throws {
        let home = try #require(Self.env["CFFIXED_USER_HOME"])
        try #require(NSHomeDirectory() == home, "the home directory did not move; refusing to start an engine on Sven's data")
        let dir = URL(fileURLWithPath: try #require(Self.env["PILOT_RENDER_DIR"])).appendingPathComponent("wallpaper-themes")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        testApp()
        DisplayFaces.directory = LookThemeTests.fonts
        DisplayFaces.register()
        let look = Look.shared, saved = (look.themeID, look.style)
        defer { (look.themeID, look.style) = saved }
        look.style = .instrument
        let pictures = try #require(Self.env["PILOT_WALLPAPER_IMAGES"]).split(separator: ":").map(String.init)
        let name = URL(fileURLWithPath: pictures[0]).deletingPathExtension().lastPathComponent
        let colours = try WallpaperPalette.pack(pictures[0], id: WallpaperPalette.id(for: name), title: name)
        for (theme, dark) in [("tokyo-night", true), ("porcelain", false)] {
            look.themeID = theme
            let host = NSHostingView(rootView: WallpaperThemeSheet(colours: colours, pictures: pictures, name: name) { _, _ in }.floating())
            host.frame.size = host.fittingSize
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            let frame = try #require(window.contentView?.superview)
            frame.layoutSubtreeIfNeeded()
            try #require(snapshot(frame, scale: 2)?.representation(using: .png, properties: [:]))
                .write(to: dir.appendingPathComponent("sheet-\(theme).png"))
        }
    }

    /// A terminal's grounds, texts and sixteen colours, as Ghostty would show the pack.
    private struct Terminal: View {
        let pack: ThemePack
        private func colour(_ role: String) -> Color { Color(hex: Contrast.hex(pack.palette[role] ?? "#000000")) }

        var body: some View {
            let hues = ["red", "yellow", "green", "cyan", "blue", "magenta"]
            VStack(alignment: .leading, spacing: 6) {
                Text("\(pack.title) · \(pack.dark ? "dark" : "light")").foregroundStyle(colour("foreground"))
                Text("~/code/pilot on main · secondary").foregroundStyle(colour("light_foreground"))
                Text("tertiary and muted text").foregroundStyle(colour("native_text3"))
                HStack(spacing: 10) { Text("accent").foregroundStyle(colour("accent")); ForEach(hues, id: \.self) { Text($0).foregroundStyle(colour($0)) } }
                HStack(spacing: 10) { ForEach(hues, id: \.self) { Text($0).foregroundStyle(colour("bright_" + $0)) } }
                HStack(spacing: 0) {
                    ForEach(["dark_background", "background", "darker_background", "lighter_background", "selection", "muted", "accent"] + hues, id: \.self) {
                        colour($0).frame(maxWidth: .infinity).frame(height: 22)
                    }
                }
            }
            .font(.system(size: 13, design: .monospaced))
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(colour("background"), in: .rect(cornerRadius: 12))
        }
    }
}
}
#endif
