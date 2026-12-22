import AppKit
import PilotCore
import Testing
@testable import Pilot

/// The theme switch's wallpaper cover (WallpaperCover): the window it builds and how it leaves. No window is shown.
@MainActor
@Suite("Wallpaper cover")
struct WallpaperCoverTests {
    @Test("The cover leaves every screen in one step, with no fade")
    func leavesAtOnce() throws {
        let covers = [try Self.cover(CGSize(width: 344, height: 144)), try Self.cover(CGSize(width: 192, height: 108))]
        let mine = WallpaperCover.show([])
        WallpaperCover.windows = covers
        WallpaperCover.end(mine)
        // Freed as the call returns: a fade frees them only once it ends.
        #expect(covers.allSatisfy { $0.contentView == nil && $0.alphaValue == 1 && $0.animationBehavior == .none })
        #expect(WallpaperCover.windows.isEmpty)
    }

    @Test("macOS's wallpaper stays visible to macOS under the cover, whose picture leaves no gap")
    func hidesNothingFromMacOS() throws {
        let size = CGSize(width: 344, height: 144), cover = try Self.cover(size)
        #expect(!cover.isOpaque && cover.backgroundColor == .clear)
        let ground = try #require(cover.contentView?.layer)
        #expect(ground.frame == CGRect(origin: .zero, size: size) && ground.backgroundColor?.alpha == 1 && ground.opacity == 1)
    }

    /// A cover off every screen, Fit to Screen: its picture leaves bars at the sides for the fill colour.
    static func cover(_ size: CGSize) throws -> NSWindow {
        let context = try #require(CGContext(data: nil, width: 16, height: 9, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        return WallpaperCover.window(CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size), scale: 1,
                                     image: try #require(context.makeImage()), placement: .init(scaling: 3, clips: false))
    }
}
