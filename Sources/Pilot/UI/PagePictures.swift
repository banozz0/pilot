import AppKit
import ImageScale
import OSLog
import PilotCore
import SwiftUI

/// Pictures of whole pages as they last showed, so a first visit shows the whole page at once while its live part is
/// built under it (speed spec T33). A picture is kept under its page key and a key that names everything it shows: the
/// window's size and scale, the look, the part's frame, the page's own values (`stamp`) and the build, digested, so a
/// picture whose key no longer matches is never shown and goes. Only the pages in `pages` keep one: pages that show their
/// settings alone, each proved by the speed probe's first-visit rows; never Clipboard, Snippets, Notes, AI, Captures or
/// Files, nor a page with readings or rows read after it shows (General's grants, the menu bar's strip).
///
/// A part of a page that fills after it shows (a read from disk) is marked `pictureEdge()`: while one is in the window,
/// its page takes no picture, so at that window size (the key's) none shows.
///
/// Every window is a process of its own (ADR 0019), so a picture lives on disk, in `folder`: one PNG a page, mode 0600,
/// written off the main thread and read at the pick. None is held in memory but the one a first visit shows.
@MainActor
final class PagePictures {
    static let shared = PagePictures(folder: defaultFolder)
    static let log = Logger(subsystem: "dev.banozz.pilot", category: "window")

    /// The pages that keep a picture.
    static let pages: Set<AppPage> = [.tiling]

    /// The page part `key` is when it keeps a picture.
    static func keeps(_ key: String) -> AppPage? { AppPage(rawValue: key).flatMap { pages.contains($0) ? $0 : nil } }

    /// Where the pictures are kept: Pilot's caches' `pages` folder; in a test run or under PILOT_STORE only the folder
    /// `PILOT_PICTURES_FOLDER` names (a test run or a dev build only), and none without it (a throwaway run's caches sit
    /// in Pilot's folder, which the settings process writes nothing in).
    nonisolated static let defaultFolder: URL? = {
        if isTestRun || PilotStore.isDevBuild, let named = ProcessInfo.processInfo.environment["PILOT_PICTURES_FOLDER"] {
            return URL(filePath: named, directoryHint: .isDirectory)
        }
        guard !isTestRun, PilotStore.folder == nil else { return nil }
        return PilotFolder.caches.appending(path: "pages", directoryHint: .isDirectory)
    }()

    /// This store's folder; nil keeps no pictures.
    let folder: URL?
    init(folder: URL?) { self.folder = folder }

    private let writes = DispatchQueue(label: "dev.banozz.pilot.page-pictures", qos: .utility)

    /// The picture of part `page` under `key`, nil when there is none; one kept under another key goes.
    func image(_ page: String, key: String) -> CGImage? {
        guard let folder else { return nil }
        guard let source = CGImageSourceCreateWithURL(Self.file(page, key, in: folder) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else {
            writes.async { Self.clear(page, keeping: nil, in: folder) }
            return nil
        }
        return image
    }

    /// Whether part `page` has a picture under `key` already.
    func has(_ page: String, key: String) -> Bool {
        folder.map { FileManager.default.fileExists(atPath: Self.file(page, key, in: $0).path) } == true
    }

    /// `image` kept for part `page` under `key`, in place of any before it: written off the main thread, the one before
    /// removed once it is.
    func keep(_ image: CGImage, page: String, key: String) {
        guard let folder else { return }
        writes.async {
            if Self.write(image, to: Self.file(page, key, in: folder)) { Self.clear(page, keeping: key, in: folder) }
        }
    }

    /// Part `page`'s picture file under `key`: its name carries a share of the key, so one under another key is not it.
    nonisolated static func file(_ page: String, _ key: String, in folder: URL) -> URL {
        folder.appending(path: "\(page).\(key.prefix(32)).png", directoryHint: .notDirectory)
    }

    /// Writes `image` as a PNG at `url`, mode 0600 from its first byte, whole or not at all: a file of this write's own
    /// beside it (two window processes may write at once), then moved over.
    nonisolated private static func write(_ image: CGImage, to url: URL) -> Bool {
        let files = FileManager.default
        let folder = url.deletingLastPathComponent()
        guard (try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil,
              let data = ImageFormat.png.encode(image) else { return false }
        let part = folder.appending(path: ".\(url.lastPathComponent).\(UUID().uuidString.prefix(8))", directoryHint: .notDirectory)
        guard files.createFile(atPath: part.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return false }
        guard rename(part.path, url.path) == 0 else {
            try? files.removeItem(at: part)
            return false
        }
        return true
    }

    /// Removes part `page`'s pictures but the one under `keeping`.
    nonisolated private static func clear(_ page: String, keeping key: String?, in folder: URL) {
        let keep = key.map { file(page, $0, in: folder).lastPathComponent }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix("\(page).") && name != keep {
            try? FileManager.default.removeItem(at: folder.appending(path: name, directoryHint: .notDirectory))
        }
    }

    /// The key a picture of part `page` is kept under now: nil for a part that keeps none. A digest of words that read the
    /// same in every process of this build.
    static func key(_ page: String, size: NSSize, scale: CGFloat, look: PageDeck.LookKey, appearance: NSAppearance.Name,
                    chrome: String, tiler: PilotBlock? = nil) -> String? {
        guard let shown = keeps(page) else { return nil }
        let words = [page, "\(Int(size.width))x\(Int(size.height))@\(scale)", stable(look), appearance.rawValue, chrome,
                     stamp(shown, tiler: tiler), GeneralPage.version].joined(separator: "\n")
        return ThemeDigest.of(Data(words.utf8))
    }

    /// `value` in words that read the same in every process: a dictionary's or a set's entries sorted, as their order is
    /// seeded per process.
    static func stable(_ value: Any) -> String {
        let mirror = Mirror(reflecting: value)
        let children = mirror.children.map { child in (child.label.map { "\($0):" } ?? "") + stable(child.value) }
        switch mirror.displayStyle {
        case .dictionary?, .set?: return "[\(children.sorted().joined(separator: ","))]"
        case _ where children.isEmpty: return "\(value)"
        default: return "\(mirror.subjectType)(\(children.joined(separator: ",")))"
        }
    }

    /// What page `page` shows that a picture of it would show again: its settings' values (no secret's), and Tiling's
    /// float rules (the window titles and the apps, from the tiler's block `tiler`, which its page draws) and the zoom
    /// box's key (Captures' setting, which Tiling's drag key row names).
    static func stamp(_ page: AppPage, tiler: PilotBlock? = nil) -> String {
        let schema = SettingsSchema.live
        var lines = schema.sorted.filter { $0.page == page.rawValue }.map { setting in
            if case .secret = setting.kind { return setting.key }
            return "\(setting.key)=\((try? schema.get(setting.key)).map { "\($0)" } ?? "-")"
        }
        if page == .tiling {
            lines.append("\(ZoomBoxKey.modifierKey)=\((try? schema.get(ZoomBoxKey.modifierKey)).map { "\($0)" } ?? "-")")
            lines.append("floats=\(tiler.map { "\($0.floatTitles)|\($0.floatAppIds)|\($0.floatApps)" } ?? "-")")
        }
        return lines.joined(separator: "\n")
    }

    /// Whether a part marked `pictureEdge()` shows in `host` now: its frame within the host's (`visibleRect` does not
    /// clip inside SwiftUI's scroll views: it read 1122 × 717 for a 1030 × 300 mark below the window).
    static func edgeShows(in host: NSView) -> Bool {
        func shows(_ view: NSView) -> Bool {
            view.subviews.contains { view in
                if view is PictureEdge.Mark { return !view.isHiddenOrHasHiddenAncestor && host.convert(view.bounds, from: view).intersects(host.bounds) }
                return shows(view)
            }
        }
        return shows(host)
    }

    /// A duration in the window log's words.
    static func ms(_ duration: Duration) -> String { String(format: "%.1f", duration / .milliseconds(1)) }
}

/// The mark under a part that fills after its page shows (PagePictures): it takes no click and draws nothing.
struct PictureEdge: NSViewRepresentable {
    final class Mark: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Mark { Mark() }
    func updateNSView(_ view: Mark, context: Context) {}
}

extension View {
    /// This part fills after its page shows: no picture of the page covers it (PagePictures).
    func pictureEdge() -> some View { background(PictureEdge()) }
}
