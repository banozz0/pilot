#if DEBUG
import AppKit
import Foundation
import Testing
import ImageScale
import PilotCore
@testable import Pilot

/// Cursor sets (P84), proved without touching the system cursor: nothing here registers, removes or applies a cursor.
/// The probe only looks the private calls up (`PILOT_CURSOR_PROBE=1 swift test --filter CursorRenders`); `packaging` is
/// the sets' folder other suites read.
@MainActor
@Suite("Cursor renders")
struct CursorRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment
    nonisolated static let packaging = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Packaging/Cursors")

    @Test("Every private cursor call resolves", .enabled(if: env["PILOT_CURSOR_PROBE"] != nil))
    func probe() {
        let found = CursorCalls.probe()
        for (name, ok) in found { print("cursor probe on \(CursorBackup.osBuild): \(name) \(ok ? "found" : "MISSING")") }
        #expect(found.count == 7 && found.allSatisfy(\.found), "\(found.filter { !$0.found }.map(\.name))")
        #expect(CursorCalls.loaded != nil)
    }
}
#endif
