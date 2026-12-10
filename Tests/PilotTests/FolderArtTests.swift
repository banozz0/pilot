import Foundation
import Testing
@testable import Pilot

/// A folder design's downloaded art (FolderArt) is used only when it is exactly the file its pin names: the repo's own
/// art passes, a copy one byte off or cut short is refused, and so is a kept copy changed on disk.
@Suite("Folder art pins")
struct FolderArtTests {
    static let packaging = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Packaging/folder-designs")

    @Test("The pin accepts the design's own art and refuses any other bytes")
    func pin() throws {
        let pin = try #require(FolderArt.pins["lagoon"])
        let art = try Data(contentsOf: Self.packaging.appending(path: "lagoon.heic"))
        #expect(FolderArt.matches(art, pin))
        var flipped = art
        flipped[flipped.count / 2] ^= 1
        #expect(!FolderArt.matches(flipped, pin))
        #expect(!FolderArt.matches(art.dropLast(), pin))

        let folder = FileManager.default.temporaryDirectory.appending(path: "folder-art-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try art.write(to: folder.appending(path: "lagoon.heic"))
        #expect(FolderArt.cached("lagoon", in: folder) == art)
        try flipped.write(to: folder.appending(path: "lagoon.heic"))
        #expect(FolderArt.cached("lagoon", in: folder) == nil)
    }
}
