import Foundation
import Testing
@testable import PilotCore

/// Every test run's Trash is a throwaway folder (FileOps), a run that moves the home with CFFIXED_USER_HOME (the renders,
/// a scratch home) too: macOS's Trash is the account's own ~/.Trash whatever HOME or CFFIXED_USER_HOME say.
@Suite("FileOps Trash in a test run")
struct FileOpsTrashTests {
    /// The account's own ~/.Trash, as getpwuid has it.
    static let accountTrash = URL(filePath: String(cString: getpwuid(getuid())!.pointee.pw_dir), directoryHint: .isDirectory)
        .appending(path: ".Trash").resolvingSymlinksInPath().path(percentEncoded: false)

    @Test("systemTrash and trashNow keep off ~/.Trash in any test run")
    func neverAccountTrash() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "fileops-trash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "pilot-fileops-probe-\(UUID().uuidString.prefix(8)).txt")
        try Data("x".utf8).write(to: file)
        let went = try await FileOps.systemTrash(file)
        defer { try? FileManager.default.removeItem(at: went) }
        #expect(!went.resolvingSymlinksInPath().path(percentEncoded: false).hasPrefix(Self.accountTrash), "\(went.path)")

        let other = folder.appending(path: "pilot-fileops-probe-\(UUID().uuidString.prefix(8)).txt")
        try Data("x".utf8).write(to: other)
        try FileOps.trashNow(other)
        let inAccountTrash = Self.accountTrash + "/" + other.lastPathComponent
        defer { try? FileManager.default.removeItem(atPath: inAccountTrash) }
        #expect(!FileManager.default.fileExists(atPath: inAccountTrash), "trashNow reached ~/.Trash")
    }
}
