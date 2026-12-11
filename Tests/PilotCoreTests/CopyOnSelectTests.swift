import CoreGraphics
import Testing
@testable import PilotCore

/// Copy on select's rules (spec copy-on-select): a drag or a double or triple click, and only new text is written.
@Suite("Copy on select rules")
struct CopyOnSelectTests {
    @Test("A drag, a double click or a triple click may select; a plain click does not")
    func selects() {
        let down = CGPoint(x: 10, y: 10)
        #expect(CopyOnSelect.selects(from: down, to: CGPoint(x: 40, y: 10), clicks: 1))
        #expect(CopyOnSelect.selects(from: down, to: down, clicks: 2) && CopyOnSelect.selects(from: down, to: down, clicks: 3))
        #expect(!CopyOnSelect.selects(from: down, to: CGPoint(x: 12, y: 11), clicks: 1))
        #expect(!CopyOnSelect.selects(from: nil, to: down, clicks: 1))
    }

    @Test("Only a selection the gesture changed, and not already the clipboard, is written")
    func writes() {
        #expect(CopyOnSelect.writes("fox", clipboard: "dog", before: nil))
        #expect(CopyOnSelect.writes("fox", clipboard: "dog", before: "fo".hashValue))
        #expect(!CopyOnSelect.writes("", clipboard: nil, before: nil))
        #expect(!CopyOnSelect.writes("fox", clipboard: "fox", before: nil))
        #expect(!CopyOnSelect.writes("fox", clipboard: "a later Cmd+C", before: "fox".hashValue), "a window dragged, the old selection unchanged")
    }

    @Test("A gesture that starts in Pilot's own window (its Notes panel over Ghostex, or Pilot in front) reads Pilot; others the app")
    func reader() {
        let terminals = SelectionPill.standardSkip, never = ["com.bitwarden.desktop"]
        func read(secure: Bool = false, overPilot: Bool = false, frontIsPilot: Bool = false, _ front: String?) -> CopyOnSelect.Reader {
            CopyOnSelect.reader(secureInput: secure, overPilot: overPilot, frontIsPilot: frontIsPilot, front: front, skip: terminals, ignored: never)
        }
        #expect(read(overPilot: true, "com.madda.ghostex.host") == .pilot, "Pilot's Notes panel keeps Ghostex in front")
        #expect(read(overPilot: true, frontIsPilot: true, "dev.banozz.pilot") == .pilot)
        #expect(read(frontIsPilot: true, "dev.banozz.pilot") == .skip("Pilot is in front"))
        #expect(read(secure: true, overPilot: true, "com.madda.ghostex.host") == .skip("secure input is on"))
        #expect(read("com.google.Chrome") == .app)
        #expect(read("com.mitchellh.ghostty") == .skip("on the selection pill's skip list"))
        #expect(read("com.bitwarden.desktop") == .skip("on Never record from"))
    }
}
