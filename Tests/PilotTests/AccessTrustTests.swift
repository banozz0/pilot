import ApplicationServices
import PilotCore
import Testing
@testable import Pilot

@Suite("Whether Pilot may see keys everywhere")
struct AccessTrustTests {
    @Test("Where macOS has no all-apps question the plain answer stands; where it has one, some apps alone is not enough")
    func answers() {
        #expect(AccessTrust.of(plain: true, allApps: nil) == .yes && AccessTrust.of(plain: false, allApps: nil) == .no)
        #expect(AccessTrust.of(plain: true, allApps: true) == .yes && AccessTrust.of(plain: true, allApps: false) == .someApps)
        #expect(AccessTrust.of(plain: false, allApps: true) == .no)
    }

    @Test("A constant is found by name as Pilot runs, one this macOS lacks is nil, and before 27.3 Pilot's answer is macOS's plain one")
    func lookup() {
        #expect(AccessTrust.constant("kAXTrustedCheckOptionPrompt") as String? == "AXTrustedCheckOptionPrompt")
        #expect(AccessTrust.constant("kAXMadeUpConstant") == nil)
        if AccessPage.system != .protectionOverride { #expect(AccessTrust.isGiven == AXIsProcessTrusted()) }
    }
}
