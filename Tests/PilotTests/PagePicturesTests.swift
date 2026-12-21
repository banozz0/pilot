import AppKit
import Foundation
import PilotCore
import Testing
@testable import Pilot

/// A first visit's picture (speed spec T33): its key names everything the picture shows, so a stale one is never shown,
/// and it lives on disk, mode 0600, one a page.
@MainActor
@Suite("Page pictures")
struct PagePicturesTests {
    private static func key(_ page: AppPage = .tiling, size: NSSize = NSSize(width: 1296, height: 838), scale: CGFloat = 2,
                            appearance: NSAppearance.Name = .darkAqua, chrome: String = "tabs", tiler: PilotBlock? = nil) -> String? {
        PagePictures.key(page.rawValue, size: size, scale: scale, look: PageDeck.LookKey(.shared), appearance: appearance, chrome: chrome,
                         tiler: tiler)
    }

    @Test("Pages whose content moves on its own, or is read after they show, keep no picture")
    func neverPictured() {
        for page in [AppPage.clipboard, .snippets, .notes, .ai, .captures, .files, .home, .general, .menuBar] {
            #expect(Self.key(page) == nil, "\(page)")
        }
        #expect(Self.key(.tiling) != nil)
    }

    @Test("The key moves with the window's size and scale, the appearance and the part's frame")
    func keyMoves() throws {
        let base = try #require(Self.key())
        #expect(Self.key() == base)
        #expect(Self.key(size: NSSize(width: 1400, height: 900)) != base)
        #expect(Self.key(scale: 1) != base)
        #expect(Self.key(appearance: .aqua) != base)
        #expect(Self.key(chrome: "tabs and another") != base)
    }

    @Test("Tiling's key moves with the tiler's float rules")
    func floatsMove() throws {
        let base = try #require(Self.key(tiler: PilotBlock()))
        #expect(Self.key(tiler: PilotBlock()) == base)
        #expect(Self.key(tiler: PilotBlock(floatTitles: ["Google Accounts"])) != base)
        #expect(Self.key(tiler: PilotBlock(floatAppIds: ["com.apple.Notes"])) != base)
        #expect(Self.key(tiler: PilotBlock(floatApps: ["Notes"])) != base)
    }

    @Test("A part that fills late counts only while its mark is inside the part")
    func edge() {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let page = NSView(frame: host.bounds)
        let mark = PictureEdge.Mark(frame: NSRect(x: 10, y: 10, width: 20, height: 20))
        host.addSubview(page)
        page.addSubview(mark)
        #expect(PagePictures.edgeShows(in: host))
        mark.frame.origin.y = 150
        #expect(!PagePictures.edgeShows(in: host))
        mark.frame.origin.y = 90
        #expect(PagePictures.edgeShows(in: host))
        mark.isHidden = true
        #expect(!PagePictures.edgeShows(in: host))
    }

    @Test("A picture is written once, 0600, read by another store, and goes once its key is stale")
    func onDisk() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "page-pictures-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let image = try #require(context.makeImage())
        PagePictures(folder: folder).keep(image, page: "general", key: "one")
        let file = PagePictures.file("general", "one", in: folder)
        #expect(await Self.until { FileManager.default.fileExists(atPath: file.path) })
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let other = PagePictures(folder: folder)
        #expect(other.image("general", key: "one")?.width == 8)
        #expect(other.image("general", key: "two") == nil)
        #expect(await Self.until { !FileManager.default.fileExists(atPath: file.path) })
    }

    private static func until(_ check: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if check() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return check()
    }
}
