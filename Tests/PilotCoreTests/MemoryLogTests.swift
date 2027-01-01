import Foundation
@testable import PilotCore
import Testing

/// What a release's memory log may do on a Mac: nothing with no file there, and never past its size with one.
@Suite struct MemoryLogTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "memory-log-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var file: URL { folder.appending(path: "memory-log.txt") }

    @Test("No file: no log is kept and none is made, also once the file is taken away")
    func noFile() throws {
        #expect(MemoryLog.kept(at: file, always: false) == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.path))

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: file)
        let log = try #require(MemoryLog.kept(at: file, always: false))
        log.append("one\n")
        #expect(try String(contentsOf: file, encoding: .utf8) == "one\n")
        try FileManager.default.removeItem(at: file)
        log.append("two\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test("Full, it drops its oldest lines and keeps whole ones")
    func full() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = MemoryLog(file: file, makes: true, most: 1000)
        for n in 0..<500 {
            log.append("line \(n)\n")
            #expect(try Data(contentsOf: file).count <= 1000)
        }
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lines.count > 40)
        #expect(lines == (500 - lines.count..<500).map { "line \($0)" })
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["memory-log.txt"])
    }
}
