import Foundation
import PilotCore
import Testing
@testable import Pilot

extension SharedLook {
/// Look › Theme's try-on in the main app, as the settings process asks for it (`theme try`, `theme end-try`).
@MainActor
@Suite("Theme try")
struct ThemeTryTests {
    /// Speed spec T3: the settings process's tries wait in its queue, which sends them one at a time, newest only; an
    /// Apply or a Restore (MainApp.press) overtakes them, and a window's close ends the trial here. Each try and end is
    /// stamped when it was made: one made before the trial ended here never lands after it.
    @Test("50 rapid tries show the last; a try queued before an Apply, a close or a leave never lands after it")
    func lateTryNeverLands() async throws {
        let (made, system, store) = try LookThemeTests.themeSystem("try")
        defer { try? FileManager.default.removeItem(at: made) }
        let owner = LookThemeTests.coordinator(system, store), verbs = ControlVerbs()
        verbs.registerThemes { owner }
        let look = Look.shared
        defer { look.endTrial() }
        func ask(_ args: String...) async -> ControlAnswer { await verbs.answer(ControlRequest(verb: "theme", args: args), peer: nil) }
        func now() -> String { String(DispatchTime.now().uptimeNanoseconds) }
        let ids = try store.list().map(\.id)
        for i in 0..<50 { #expect(await ask("try", ids[i % ids.count], now()).ok) }
        #expect(look.trialID == ids[49 % ids.count])
        // An Apply in the main app (its press tries the pack on, then ends the trial) overtakes a try still queued.
        let queued = now()
        look.tryOn(id: ids[1], pack: nil); look.endTrial()
        #expect(await ask("try", ids[2], queued).result?.fields["stale"] == .bool(true) && look.trialID == nil)
        // A window's close ends the trial here; a try made before it lands late.
        #expect(await ask("try", ids[3], now()).ok && look.trialID == ids[3])
        let beforeClose = now()
        look.endTrial()
        #expect(await ask("try", ids[4], beforeClose).ok && look.trialID == nil)
        // A leave (the settings process's end-try) ends it as made; a try made after it lands.
        #expect(await ask("try", ids[5], now()).ok && look.trialID == ids[5])
        #expect(await ask("end-try", now()).ok && look.trialID == nil)
        #expect(await ask("try", ids[6], now()).ok && look.trialID == ids[6])
        // An unstamped try (the CLI's, an agent's) always lands.
        #expect(await ask("try", ids[7]).ok && look.trialID == ids[7])
    }
}
}
