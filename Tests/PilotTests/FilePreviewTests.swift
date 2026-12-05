import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// The Files view's preview pane (spec file-search-v2 T2): what it reads of a file, and the pane drawn beside the list.
@Suite("File preview")
struct FilePreviewTests {
    static func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "pilot-preview-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appending(path: "Shots"), withIntermediateDirectories: true)
        return dir
    }

    @Test("A text file shows its first lines, tabs as spaces; an unknown extension is read to see")
    func text() throws {
        let dir = try Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let notes = dir.appending(path: "notes.md")
        try (["# Plan", "\tship it"] + (1...30).map { "line \($0)" }).joined(separator: "\n").write(to: notes, atomically: true, encoding: .utf8)
        let preview = try #require(FilePreview.read(notes.path))
        guard case .lines(let lines) = preview.look else { Issue.record("not lines: \(preview.look)"); return }
        #expect(lines.count == FilePreview.lineLimit)
        #expect(lines[0] == "# Plan" && lines[1] == "    ship it")
        #expect(preview.facts.map(\.label) == ["Kind", "Size", "Edited"])
        let rust = dir.appending(path: "main.rs")
        try "fn main() {}".write(to: rust, atomically: true, encoding: .utf8)
        #expect(FilePreview.read(rust.path)?.look == .lines(["fn main() {}"]))
    }

    @Test("A folder counts its visible items; binary shows its icon; a gone file shows nothing")
    func folderBinaryGone() throws {
        let dir = try Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data([1, 0, 2, 0]).write(to: dir.appending(path: "blob.bin"))
        try Data().write(to: dir.appending(path: ".hidden"))
        let folder = try #require(FilePreview.read(dir.path))
        #expect(folder.look == .folder(2), "Shots and blob.bin, not the dot file")
        #expect(!folder.facts.map(\.label).contains("Size"), "a folder has no size line")
        #expect(FilePreview.read(dir.appending(path: "blob.bin").path)?.look == .icon)
        #expect(FilePreview.read(dir.appending(path: "gone.txt").path) == nil)
    }

    @Test("An image is a picture with its pixel size")
    @MainActor func image() throws {
        let dir = try Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let shot = dir.appending(path: "shot.png")
        try SharedLook.FileThumbnailRenders.png(shot, width: 64, height: 32)
        let preview = try #require(FilePreview.read(shot.path))
        #expect(preview.look == .picture)
        #expect(preview.facts.contains(.init(label: "Dimensions", value: "64 × 32")))
    }

    @Test("A gallery card: images, Markdown, folders and the rest; a Markdown card's title and first lines; the filter")
    func galleryCards() {
        func item(_ name: String, folder: Bool = false) -> FolderItem {
            FolderItem(url: URL(filePath: "/g/\(name)"), name: name, isFolder: folder, size: nil, modified: nil, kind: "", type: nil)
        }
        let items = [item("Dunes.HEIC"), item("plan.md"), item("Shots", folder: true), item("a.zip"), item("b.webp")]
        #expect(items.map(Gallery.kind) == [.image, .markdown, .folder, .other, .image])
        #expect(Gallery.filter(items, " dun ").map(\.name) == ["Dunes.HEIC"])
        #expect(Gallery.filter(items, "").count == 5)
        let card = Gallery.markdownCard("---\ntitle: x\n---\n\n# **Launch** plan\n\n- Ship `Pilot`\n1. Typo search\n> quoted\n---\n```\n", name: "plan")
        #expect(card == Gallery.MarkdownCard(title: "Launch plan", lines: ["Ship Pilot", "Typo search", "quoted"]))
        #expect(Gallery.markdownCard("just text", name: "notes").title == "notes", "no heading: the file name")
        #expect(Gallery.pixels(120) == 320 && Gallery.pixels(200) == 480 && Gallery.pixels(512) == 800)
        // The wallpaper folders: an image picked on its own brings its folder, each once.
        let folders = WallpaperSettings.containingFolders([URL(filePath: "/w/a"), URL(filePath: "/w/a/x.png"), URL(filePath: "/w/b/y.jpg"), URL(filePath: "/w/b")])
        #expect(folders.map(\.path) == ["/w/a", "/w/b"])
    }

    @Test("Edited reads today, yesterday or the date")
    func edited() {
        let now = Date(timeIntervalSince1970: 1_792_000_000)
        #expect(FilePreview.edited(now.addingTimeInterval(-60), now: now).hasPrefix("today "))
        #expect(FilePreview.edited(now.addingTimeInterval(-86_400), now: now).hasPrefix("yesterday "))
        #expect(!FilePreview.edited(now.addingTimeInterval(-10 * 86_400), now: now).contains("day"))
    }
}
