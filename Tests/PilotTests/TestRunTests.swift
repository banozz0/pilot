import Foundation
import Testing

/// Stops the main run loop as AppKit does: without Tests/Fixtures/TestRunLoop the run ends here, with exit 0 and no summary,
/// which Scripts/tests-for-changes fails.
@MainActor
@Suite("Test run")
struct TestRunTests {
    @Test("A stopped main run loop goes on: the run reaches its summary")
    func stopped() async throws {
        CFRunLoopStop(CFRunLoopGetMain())
        try await Task.sleep(for: .milliseconds(20))
    }
}
