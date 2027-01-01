#if DEBUG
import Foundation
@testable import Pilot
import Testing

/// What Set up saves of its two marks, which a later look still settles: a code, and the lines saved before it.
@MainActor
@Suite("Set up's saved marks")
struct SetupLedgerTests {
    @Test("A mark saved as either line or as its code is kept by Run setup again, and saved as the code",
          arguments: [("nothing heard for 30 minutes; Pilot looks again when this list shows, or install it from General › Helpers", "still on this Mac; the Terminal window says why"),
                      ("no news for 30 minutes. Pilot looks again when you open this list, or you can install it from Pilot › Helpers", "still on this Mac. The Terminal window says why"),
                      ("quiet", "still")])
    func marksAreKept(quiet: String, still: String) throws {
        let suite = "pilot-setup-ledger-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved = #"["mas",{"state":{"failed":{"_0":"\#(quiet)"}},"before":"kept"},"mole",{"state":{"undoFailed":{"_0":"\#(still)"}}},"npm",{"state":{"failed":{"_0":"stopped with exit 1"}}}]"#
        defaults.set(Data(saved.utf8), forKey: OnboardingSetup.ledgerKey)
        let mac = RecordingMac(defaults: defaults)
        mac.installed = [.mole]

        let setup = OnboardingSetup(system: mac, defaults: defaults)
        setup.again()

        #expect(setup.ledger == [.mas: .init(state: .failed(OnboardingSetup.quietReason), before: "kept"), .mole: .init(state: .undoFailed(OnboardingSetup.stillReason))])
        let after = String(decoding: try #require(defaults.data(forKey: OnboardingSetup.ledgerKey)), as: UTF8.self)
        #expect(after.contains(#"{"_0":"quiet"}"#) && after.contains(#"{"_0":"still"}"#) && !after.contains("minutes"), "\(after)")
    }
}
#endif
