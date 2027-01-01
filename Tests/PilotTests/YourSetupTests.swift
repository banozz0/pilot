import Clipboard
import Foundation
@testable import Pilot
import PilotCore
import Testing

@Suite @MainActor struct YourSetupTests {
    /// One that hangs is ended and Pilot goes on: the timer that ends it runs off the main thread, as the start waits on it.
    @Test func aHelperThatHangsIsEnded() {
        let shell = URL(filePath: "/bin/sh"), began = ContinuousClock.now
        #expect(YourSetup.answer(of: shell, to: Data("echo fine".utf8), within: 20) == Data("fine\n".utf8))
        #expect(YourSetup.answer(of: shell, to: Data("exec sleep 30".utf8), within: 0.3).isEmpty)
        #expect(ContinuousClock.now - began < .seconds(15))
    }

    /// Cancel while this Mac's setup is being kept: Pilot stays open, so nothing changes.
    @Test func cancelWhileTheCopyIsKeptClosesNothing() async throws {
        for cancels in [true, false] {
            var closed = 0, pressed: [String] = [], said: [String] = [], keep: CheckedContinuation<Void, Never>?
            let task = Task {
                try await SetupChange.use(["open", "a.pilotsetup"], press: { words in
                    pressed.append(words[0])
                    if words == ["busy"] { return pressed.count == 1 ? .object(["busy": .string("the recording")]) : .object([:]) }
                    await withCheckedContinuation { keep = $0 }
                    return .null
                }, pause: .milliseconds(1), say: { said.append($0) }, close: { closed += 1 })
            }
            while keep == nil { await Task.yield() }
            #expect(pressed == ["busy", "busy", "open"] && said[1] == "Waiting for the recording to end…" && closed == 0)
            if cancels { task.cancel() }
            keep?.resume()
            let end = await task.result
            if case .failure = end { #expect(cancels && closed == 0) } else { #expect(!cancels && closed == 1) }
        }
    }

    /// What is used is what was shown: no box moves after the press, and the button waits for the look at these very boxes.
    @Test func thePressUsesWhatWasShown() {
        let shown: Set = ["keys", "notes"]
        #expect(SetupPhase.ready(shown).goes(with: shown) && !SetupPhase.ready(shown).goes(with: ["keys"]) && !SetupPhase.ready([]).goes(with: []))
        for phase in [SetupPhase.looking, .keeping("Keeping"), .closing] { #expect(!phase.goes(with: shown)) }
        #expect(SetupPhase.looking.picks && !SetupPhase.keeping("Keeping").picks && !SetupPhase.closing.picks)
        #expect(SetupPhase.keeping("Keeping").stops && !SetupPhase.closing.stops)
    }

    /// A count from a file anybody may have written is never one Pilot cannot hold.
    @Test func aCountIsNeverTooLarge() {
        for (number, count) in [(1e300, 1_000_000_000), (-1e300, 0), (.nan, 0), (.infinity, 1_000_000_000), (3, 3)] as [(Double, Int)] { #expect(SetupWords.count(.number(number)) == count) }
        #expect(SetupWords.count(nil) == 0 && SetupWords.count(.string("7")) == 0)
    }

    /// The settings window asked Pilot to close for a setup and it cannot: it says so at once, so the window does not wait for
    /// a quit, and its process is no asker of one.
    @Test func aCloseThatIsRefusedIsSaid() async {
        let verbs = ControlVerbs(), child = ControlPeer(pid: 4242, uid: getuid(), trusted: true)
        PagePress.registerVerb(verbs)
        defer { SettingsProcess.shared.quitAsker = nil }
        // Nothing waits here, so there is nothing to close for.
        #expect(await !verbs.answer(ControlRequest(verb: "page-press", args: ["close-for-setup"]), peer: child).ok)
        #expect(SettingsProcess.shared.quitAsker == nil)
        // In Pilot's own window the popup keeps its copy of the file, so the next press has one.
        var isGone = false
        #expect(throws: ControlError.self) { try SetupChange.close { isGone = true } }
        #expect(!isGone)
    }

    /// The popup shows an error by its description: Pilot's own reason, not macOS's words for an error it does not know.
    @Test func aRefusalSaysWhyInThePopup() async {
        let why = "Closing Pilot would end the recording. Nothing was changed."
        do {
            try await SetupChange.use(["open", "a.pilotsetup"], press: { _ in .object([:]) }, say: { _ in }, close: { throw ControlError(.taken, why) })
            Issue.record("it did not refuse")
        } catch { #expect(error.localizedDescription == why) }
    }

    /// Try again is about what is missing: the Dock and the top bar stay as they were chosen since.
    @Test func tryAgainSwitchesNothing() {
        let after: [String: JSONValue] = ["switches": .object(["dock.switch": .bool(true), "topBar.switch": .bool(false)]), "extensions": .array([.object(["id": .string("not-here-at-all")])])]
        #expect(SetupChange.orders(after, again: false) == [["set", "dock.on", "on"], ["set", "topBar.on", "off"], ["ext", "get", "not-here-at-all"]])
        #expect(SetupChange.orders(after, again: true) == [["ext", "get", "not-here-at-all"]])
    }

    /// What is named in one line stays a few lines long, its end included: that is where the reason is.
    @Test func aFewNamesStayShort() {
        let long = String(repeating: "n", count: 400) + ": why"
        #expect(SetupWords.few([long, long, long, long]).count < 260 && SetupWords.few([long]).hasSuffix(": why"))
        #expect(SetupWords.stays(["/a/One.md"], 2) == "One.md; 2 more are no longer where they came in" && SetupWords.stays([], 1) == "1 is no longer where it came in")
        #expect(SetupWords.stayed(1, 2) == "1 note, canvas or picture stays" && SetupWords.stayed(0, 2) == "2 notes, canvases and pictures came in")
    }

    /// What a setup from another Mac may hold is what Settings lets a person pick (Packaging/setup-items.json, `ranges`).
    @Test func theRangesAreTheSettingsOwn() throws {
        let list = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Packaging/setup-items.json").standardizedFileURL
        let held = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: list)).fields["ranges"]?.fields.mapValues { $0.items.compactMap(\.number) } ?? [:]
        func whole(_ range: ClosedRange<Int>) -> [Double] { [Double(range.lowerBound), Double(range.upperBound)] }
        func part(_ range: ClosedRange<Double>) -> [Double] { [range.lowerBound, range.upperBound] }
        func picks(_ values: [Int]) -> [Double] { whole(values.min()!...values.max()!) }
        let wanted = [
            "workspaces.count": whole(1...Workspaces.all.count), "capture.historyCap": picks(CaptureHistory.caps), "clipboard.keepCount": [1, 1_000_000], "clipboard.keepDays": [0, 365],
            "clipboard.secretMinutes": whole(ClipboardSettings.secretMinuteRange), "passwords.length": whole(PasswordSettings.lengths), "passwords.clearAfter": picks(PasswordSettings.clearChoices),
            "notifications.popupSeconds": whole(NotificationSettings.popupRange), "notes.reopenMinutes": whole(NotesReopen.range), "notes.frameMargins": [0, 1_000], "look.transparency": [0, 100],
            "look.windowBorderWidth": whole(WindowBorder.widths), "look.defocusStrength": whole(Defocus.strengths), "look.defocusDim": whole(Defocus.dims),
            "look.defocusShakeSwings": whole(ShakeDetector.swingsRange), "look.defocusShakeWithin": part(ShakeDetector.withinRange), "speech.rate": part(ReadAloudSettings.rates), "overlay.delay": part(HoldOverlay.delayRange),
        ]
        #expect(held == wanted)
    }
}
