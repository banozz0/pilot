import Foundation
import PilotCore
import Testing
@testable import PilotSetup

/// What arrived off stays off however it is asked for.
struct ArrivedOffTests {
    @Test func wordsTypedForAnActionDoNotTurnItOn() {
        let link = UUID(uuidString: "0B0E8C5A-7C1D-4C6B-9E0F-1A2B3C4D5E6F")!.uuidString
        let off: Set<String> = [Quicklink.prefix + link, "scripts.run:tidy.sh", "ext.todo.add", "drive.shell:echo hi"]
        for id in off { #expect(ArrivedOff.holds(id, in: off)) }
        #expect(ArrivedOff.holds(Quicklink.prefix + link.lowercased() + ":some words", in: off))
        #expect(ArrivedOff.holds("scripts.run:tidy.sh/[\"a\"]", in: off))
        #expect(ArrivedOff.holds("ext.todo.add/\"milk\"", in: off))
        #expect(!ArrivedOff.holds("scripts.run:other.sh", in: off) && !ArrivedOff.holds("ext.todo.list", in: off) && !ArrivedOff.holds("system.menu", in: off))
    }

    /// This Mac had the script already; only the one with words came in.
    @Test func whatThisMacHadStaysOn() {
        let off: Set<String> = ["scripts.run:tidy.sh/[\"all\"]"]
        #expect(ArrivedOff.holds("scripts.run:tidy.sh/[\"all\"]", in: off))
        #expect(!ArrivedOff.holds("scripts.run:tidy.sh", in: off) && !ArrivedOff.holds("scripts.run:tidy.sh/[\"one\"]", in: off))
    }
}
