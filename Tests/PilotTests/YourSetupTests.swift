import Foundation
@testable import Pilot
import Testing

@Suite @MainActor struct YourSetupTests {
    /// One that hangs is ended and Pilot goes on: the timer that ends it runs off the main thread, as the start waits on it.
    @Test func aHelperThatHangsIsEnded() {
        let shell = URL(filePath: "/bin/sh"), began = ContinuousClock.now
        #expect(YourSetup.answer(of: shell, to: Data("echo fine".utf8), within: 20) == Data("fine\n".utf8))
        #expect(YourSetup.answer(of: shell, to: Data("exec sleep 30".utf8), within: 0.3).isEmpty)
        #expect(ContinuousClock.now - began < .seconds(15))
    }
}
