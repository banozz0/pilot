import AppKit
import PilotCore
import Synchronization
import Testing
@testable import Pilot

/// A text field in a made-up app, which Accessibility reads and writes. `takesWrites` false: it says yes and changes nothing.
final class FakeField: TakeField, @unchecked Sendable {
    var value: String, caret: NSRange, isFocused = true, takesWrites = true
    init(_ value: String = "") { self.value = value; caret = NSRange(location: value.utf16.count, length: 0) }

    var text: String? { value }
    var selection: NSRange? { caret }
    var selected: String? { (value as NSString).substring(with: caret) }
    func select(_ range: NSRange) -> Bool {
        guard NSMaxRange(range) <= value.utf16.count else { return false }
        caret = range
        return true
    }
    func write(_ text: String) -> Bool { if takesWrites { put(text) }; return true }

    func put(_ text: String) {
        value = (value as NSString).replacingCharacters(in: caret, with: text)
        caret = NSRange(location: caret.location + text.utf16.count, length: 0)
    }
    func delete() {
        if caret.length == 0 {
            guard caret.location > 0 else { return }
            caret = (value as NSString).rangeOfComposedCharacterSequence(at: caret.location - 1)
        }
        put("")
    }
}

/// The app in front as the last take sees it: its field, whether it shares its text, and what his hands did.
@MainActor
final class FakeApp {
    let field: FakeField
    var shares = true, title = "Notes", touches: HyperTap.Touches? = .init()
    /// Ghostex or a terminal; nil when that is what shares no text.
    var takesKeys: Bool?
    /// What happens while Pilot saves the clipboard, before its keys go out.
    var meanwhile: () -> Void = {}
    var copied: [String] = [], deletes = 0
    let notes = NotificationCenter()
    private let front: () -> pid_t, secure: () -> Bool
    private(set) lazy var world: DictationLastTake.World = {
        var world = DictationLastTake.World()
        world.front = { self.front() }
        world.secure = { self.secure() }
        world.touches = { self.touches }
        world.window = { TakeWindow(element: AXUIElementCreateApplication(1), title: self.title) }
        world.field = { self.shares ? self.field : nil }
        world.takesKeys = { self.takesKeys ?? !self.shares }
        world.type = { text, erasing, still in
            self.meanwhile()
            guard still() else { return false }
            self.typeIn(text, erasing)
            return true
        }
        world.copy = { self.copied.append($0) }
        world.now = { self.now }
        world.after = { _, then in self.later.append(then); return Watch {} }
        world.lock = notes
        world.apps = notes
        return world
    }()
    var now = ContinuousClock.now
    private var later: [@MainActor () -> Void] = []

    init(_ text: String = "", front: @escaping () -> pid_t = { 7 }, secure: @escaping () -> Bool = { false }) {
        field = FakeField(text)
        self.front = front
        self.secure = secure
    }

    /// Pilot's own keys: Deletes, then a paste.
    func typeIn(_ text: String, _ erasing: Int) {
        for _ in 0..<erasing { field.delete() }
        deletes += erasing
        if !text.isEmpty { field.put(text) }
        touches?.own += erasing + (text.isEmpty ? 0 : 1)
    }

    /// His own keys and clicks.
    func hand(_ text: String) { field.put(text); touches?.hand += text.count }
    func press() { touches?.hand += 1; touches?.returns += 1 }
    func click(at location: Int) { field.caret = NSRange(location: location, length: 0); touches?.clicks += 1 }

    /// What waits half a second runs, but not the ten minutes' end.
    func settle() async {
        let now = later
        later = []
        for (index, then) in now.enumerated() where index % 2 == 0 || now.count == 1 { then() }
        for _ in 0..<200 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(20))
    }
}

/// Dictation's last take, changed after it was typed (dictation clean-up T4, T5, T6): over made-up apps, no key posted, no
/// clipboard read and no other app asked.
@MainActor
@Suite("Dictation last take")
struct DictationLastTakeTests {
    final class Front { var pid: pid_t = 7, secure = false }

    /// "Meet at 3 on Monday." typed after "Hi. " into an app that shares its text, or one that shares none.
    @MainActor
    struct Typed {
        let app: FakeApp, last: DictationLastTake, front = Front()
        var id: UUID? { last.current?.id }
        static let said = "um, meet at 3 on Monday", take = "Meet at 3 on Monday.", fixed = "Meet at 3 on Tuesday."

        /// `lands`: what the app made of the paste.
        init(before: String = "Hi. ", _ take: String = take, shares: Bool = true, takesKeys: Bool? = nil, lands: String? = nil, hasClipboard: Bool = false) async {
            let front = front
            app = FakeApp(before, front: { front.pid }, secure: { front.secure })
            app.shares = shares
            app.takesKeys = takesKeys
            last = DictationLastTake(world: app.world)
            last.typed(take, said: Self.said, into: 7, hasClipboard: hasClipboard)
            app.typeIn(lands ?? take, 0)
            await app.settle()
        }

        /// Nothing in the field moved, and the new text is on the clipboard.
        func refuses(_ why: DictationLastTake.Why, _ text: String = fixed) async -> Bool {
            let value = app.field.value, caret = app.field.caret, deletes = app.deletes
            let outcome = await last.change(to: text, take: id)
            return outcome == .copied(why) && app.field.value == value && app.field.caret == caret && app.deletes == deletes
                && app.copied == (text.isEmpty ? [] : [text])
        }
    }

    // MARK: An app that shares its text

    @Test("The take alone is changed: untouched, typed on after it, the cursor moved; Undo puts it back")
    func changed() async {
        let rig = await Typed()
        #expect(await rig.last.change(to: Typed.fixed, take: rig.id) == .changed)
        #expect(rig.app.field.value == "Hi. Meet at 3 on Tuesday." && rig.app.field.caret.location == 25)
        #expect(await rig.last.undo() == .changed && rig.app.field.value == "Hi. Meet at 3 on Monday.")

        rig.app.hand(" Bring cake.")
        #expect(await rig.last.change(to: Typed.fixed, take: rig.id) == .changed)
        #expect(rig.app.field.value == "Hi. Meet at 3 on Tuesday. Bring cake." && rig.app.field.caret.location == 37)

        rig.app.click(at: 2)
        #expect(await rig.last.change(to: "Meet at 4.", take: rig.id) == .changed)
        #expect(rig.app.field.value == "Hi. Meet at 4. Bring cake." && rig.app.field.caret == NSRange(location: 2, length: 0))
        #expect(rig.app.copied.isEmpty && rig.app.deletes == 0)
    }

    @Test("Scratch that takes the take alone away, and Undo brings it back while nothing was touched")
    func scratched() async {
        let rig = await Typed()
        #expect(await rig.last.change(to: "", take: rig.id) == .changed && rig.app.field.value == "Hi. ")
        // The tip's Undo is a click, though not one into the app.
        rig.app.touches?.clicks += 1
        #expect(await rig.last.undo(clicked: true) == .changed && rig.app.field.value == "Hi. Meet at 3 on Monday.")
        #expect(await rig.last.change(to: "", take: rig.id) == .changed)
        rig.app.hand("No.")
        #expect(await rig.last.undo() == .copied(.edited) && rig.app.field.value == "Hi. No." && rig.app.copied == [Typed.take])
    }

    @Test("Nothing is touched when his words changed, the text stands there twice, or another field or app has the keyboard")
    func refused() async {
        var rig = await Typed()
        rig.app.field.caret = NSRange(location: 12, length: 1)
        rig.app.hand("5")
        #expect(await rig.refuses(.edited))

        rig = await Typed()
        rig.app.hand(" " + Typed.take)
        #expect(await rig.refuses(.twice))

        // It stood there twice, and the one that was his take is gone.
        rig = await Typed(before: "Meet at 3 on Monday. ")
        rig.app.field.caret = NSRange(location: 21, length: 20)
        rig.app.hand("x")
        #expect(await rig.refuses(.twice))

        rig = await Typed()
        rig.app.field.isFocused = false
        #expect(await rig.refuses(.otherField))

        rig = await Typed()
        rig.front.pid = 8
        #expect(await rig.refuses(.otherApp))

        // Said in another app, though the take's own is in front by now.
        rig = await Typed()
        #expect(await rig.last.change(to: Typed.fixed, take: rig.id, spoken: 8) == .copied(.otherApp))

        // A newer take took its place while the command was written down.
        #expect(await rig.last.change(to: Typed.fixed, take: UUID()) == .copied(.noTake) && rig.app.field.value == "Hi. Meet at 3 on Monday.")
    }

    @Test("The same text twice, but his take still where it went: that one is changed")
    func twin() async {
        let rig = await Typed(before: "Meet at 3 on Monday. ")
        #expect(await rig.last.change(to: Typed.fixed, take: rig.id) == .changed)
        #expect(rig.app.field.value == "Meet at 3 on Monday. Meet at 3 on Tuesday.")
    }

    @Test("Sent, by a Return or gone from an empty field: nothing touched or copied; a password field the same")
    func sent() async {
        for shares in [true, false] {
            let rig = await Typed(shares: shares)
            rig.app.press()
            #expect(await rig.last.change(to: Typed.fixed, take: rig.id) == .sent)
            #expect(rig.app.copied.isEmpty && rig.app.field.value == "Hi. Meet at 3 on Monday.")
        }
        var rig = await Typed()
        rig.app.field.value = ""
        rig.app.click(at: 0)
        #expect(await rig.last.change(to: Typed.fixed, take: rig.id) == .sent && rig.app.field.value.isEmpty)

        for shares in [true, false] {
            rig = await Typed(shares: shares)
            rig.front.secure = true
            #expect(await rig.last.change(to: Typed.fixed, take: rig.id) == .password)
            #expect(rig.app.copied.isEmpty && rig.app.field.value == "Hi. Meet at 3 on Monday.")
        }
    }

    @Test("No Delete where the take is not at the cursor: a paste that went nowhere, one the app rewrote, a list, an app of its own kind")
    func noDeletes() async {
        // Mail's list of mails, which shares no text and takes a Delete for the mail.
        #expect(await Typed(shares: false, takesKeys: false, lands: "").refuses(.unread))
        for takesKeys in [true, false] {
            #expect(await Typed(takesKeys: takesKeys, lands: "Meet at 3 on Monday…").refuses(.edited))
            #expect(await Typed(takesKeys: takesKeys, lands: "").refuses(.edited))
        }
        #expect(await Typed(shares: false, hasClipboard: true).refuses(.clipboard))

        for bundle in ["com.madda.ghostex.host", "com.mitchellh.ghostty", "com.apple.Terminal"] {
            #expect(DictationLastTake.takesKeys(bundle, role: nil) && DictationLastTake.takesKeys(bundle, role: "AXTextArea"))
            #expect(!DictationLastTake.takesKeys(bundle, role: "AXOutline") && !DictationLastTake.takesKeys(bundle, role: "AXWebArea"))
        }
        #expect(!DictationLastTake.takesKeys("com.apple.mail", role: nil) && !DictationLastTake.takesKeys(nil, role: "AXTextArea"))
    }

    @Test("A key, a switch or a password field while Pilot saves the clipboard: none of its keys go out, and the cursor is back")
    func lastMoment() async {
        for (why, act) in [(.touched, { $0.app.touches?.clicks += 1 }), (.otherApp, { $0.front.pid = 8 })] as [(DictationLastTake.Why, (Typed) -> Void)] {
            for shares in [true, false] {
                let rig = await Typed(shares: shares)
                rig.app.field.takesWrites = false
                rig.app.meanwhile = { act(rig) }
                #expect(await rig.refuses(why), "\(why), \(shares)")
            }
        }
        for shares in [true, false] {
            var rig = await Typed(shares: shares)
            rig.app.field.takesWrites = false
            rig.app.meanwhile = { [app = rig.app] in app.hand("x") }
            #expect(await rig.last.change(to: "", take: rig.id) == .copied(.touched) && rig.app.deletes == 0)
            // Over a selection his own key took the take: it stays as he left it.
            #expect(rig.app.field.value == (shares ? "Hi. x" : "Hi. Meet at 3 on Monday.x") && rig.app.field.caret.location == rig.app.field.value.count)

            rig = await Typed(shares: shares)
            rig.app.field.takesWrites = false
            rig.app.meanwhile = { [front = rig.front] in front.secure = true }
            #expect(await rig.last.change(to: Typed.fixed, take: rig.id) == .password)
            #expect(rig.app.field.value == "Hi. Meet at 3 on Monday." && rig.app.field.caret.length == 0 && rig.app.copied.isEmpty)
        }
    }

    @Test("The keys go out once the clipboard is saved, or not at all; his copy comes back either way")
    func gate() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("his words", forType: .string)
        for goes in [true, false] {
            var posted: [KeyEvent] = [], later: [() -> Void] = [], ready: [String?] = []
            let went = SnippetPaster(pasteboard: board, post: { posted += $0 }, later: { later.append($1) }).paste("made up", erasing: 2) {
                ready.append(board.string(forType: .string))
                return goes
            }
            #expect(went == goes && ready == ["made up"] && posted.filter { $0.kind == .keyDown }.count == (goes ? 3 : 0))
            later.forEach { $0() }
            #expect(board.string(forType: .string) == "his words")
        }
        let deleted = SnippetPaster(pasteboard: board, post: { _ in Issue.record("a Delete went out") }).paste("", erasing: 3) { false }
        #expect(!deleted)
    }

    @Test("Only a click on the tip is forgiven: with none counted, or one more elsewhere, nothing is")
    func forgiven() async {
        let rig = await Typed(shares: false)
        rig.last.forgiveClick()
        rig.app.touches?.clicks += 1
        #expect(await rig.refuses(.touched))
        rig.app.copied = []
        rig.app.touches?.clicks += 1
        rig.last.forgiveClick()
        #expect(await rig.refuses(.touched))
    }

    @Test("Changed into words that stand there already, it is told apart by its place alone")
    func twinAfter() async {
        let rig = await Typed(before: "Ok. ")
        #expect(await rig.last.change(to: "Ok.", take: rig.id) == .changed && rig.app.field.value == "Ok. Ok.")
        // His take is the one that goes.
        rig.app.field.caret = NSRange(location: 3, length: 4)
        rig.app.hand("")
        rig.app.click(at: 3)
        #expect(await rig.refuses(.twice, "No."))
    }

    @Test("An app that takes no write gets a paste over the take, and his cursor goes back")
    func pasted() async {
        let rig = await Typed()
        rig.app.field.takesWrites = false
        rig.app.hand(" Ok")
        #expect(await rig.last.change(to: Typed.fixed, take: rig.id) == .changed)
        #expect(rig.app.field.value == "Hi. Meet at 3 on Tuesday. Ok" && rig.app.deletes == 0)
        await rig.app.settle()
        #expect(rig.app.field.caret.location == 28)
        #expect(await rig.last.change(to: "", take: rig.id) == .changed && rig.app.field.value == "Hi.  Ok" && rig.app.deletes == 1)
    }

    // MARK: Ghostex, which shares none

    @Test("By keys: Deletes for the end that differs alone, never more than the take has; Undo the same way back")
    func retyped() async {
        let rig = await Typed(shares: false)
        #expect(await rig.last.change(to: Typed.fixed, take: rig.id) == .changed)
        #expect(rig.app.field.value == "Hi. Meet at 3 on Tuesday." && rig.app.deletes == "Monday.".count)
        #expect(await rig.last.undo() == .changed && rig.app.field.value == "Hi. Meet at 3 on Monday.")
        rig.app.deletes = 0
        #expect(await rig.last.change(to: "", take: rig.id) == .changed)
        #expect(rig.app.field.value == "Hi. " && rig.app.deletes == Typed.take.count)
        #expect(await rig.last.undo() == .changed && rig.app.field.value == "Hi. Meet at 3 on Monday.")

        for (old, new) in [("a", "b"), ("one two", "one"), ("", "x"), ("same", "same"), ("x\ny", "x z")] {
            #expect(DictationLastTake.retyping(old, as: new).map { $0.deletes <= old.count } == true)
        }
        // An app may count these otherwise: no Delete is sent.
        #expect(DictationLastTake.retyping("ok 👍🏽", as: "ok") == nil && DictationLastTake.retyping("cafe\u{301}", as: "tea") == nil)
    }

    @Test("By keys: refused after a key, a click, an app switch, another tab, with the tap off, and for a long take")
    func untouchedOnly() async {
        let touch: [(DictationLastTake.Why, (Typed) -> Void)] = [
            (.touched, { $0.app.touches?.hand += 1 }),
            (.touched, { $0.app.touches?.clicks += 1 }),
            (.touched, { $0.app.touches?.others += 1 }),
            (.touched, { $0.app.touches?.own += 1 }),
            (.touched, { $0.app.touches = nil }),
            (.touched, { $0.app.notes.post(name: NSWorkspace.didActivateApplicationNotification, object: nil) }),
            (.otherApp, { $0.front.pid = 8 }),
            (.otherWindow, { $0.app.title = "Another tab" }),
        ]
        for (index, (why, act)) in touch.enumerated() {
            let rig = await Typed(shares: false)
            act(rig)
            #expect(await rig.refuses(why), "case \(index)")
        }
        #expect(await Typed(shares: false).refuses(.long, String(repeating: "a", count: 601)))
        #expect(await Typed(shares: false).refuses(.long, "a\nb\nc\nd"))
        #expect(await Typed(String(repeating: "a", count: 601), shares: false).refuses(.long))
        // A mark a program spins before its title is no other tab.
        let rig = await Typed(shares: false)
        rig.app.title = "✳ Notes"
        #expect(await rig.last.change(to: Typed.fixed, take: rig.id) == .changed)
    }

    @Test("Held ten minutes and dropped at a screen lock")
    func held() async {
        let rig = await Typed()
        rig.app.now += .seconds(599)
        #expect(rig.last.current != nil)
        rig.app.now += .seconds(1)
        #expect(rig.last.current == nil)
        #expect(await rig.last.change(to: Typed.fixed, take: rig.id) == .copied(.noTake))

        let locked = await Typed()
        locked.app.notes.post(name: ScreenEvents.locked, object: nil)
        #expect(locked.last.current == nil)
    }

    // MARK: Through dictation

    /// One take from press to its text.
    private func say(_ rig: PilotDictationTests.Rig, _ text: String, _ answer: DictateAnswer) async {
        rig.pilot.toggle()
        rig.pilot.toggle()
        rig.helper.last.heard(.typed(answer))
        rig.helper.last.heard(.text(text))
        rig.helper.last.ended(0)
        await rig.last.settle()
    }

    private func brief(_ rig: PilotDictationTests.Rig) throws -> DictateBrief {
        try JSONDecoder().decode(DictateBrief.self, from: Data(try #require(rig.helper.last.run.sent.first).utf8))
    }

    @Test("A command said in the next take changes the last; refused, it offers to type the words; after a Return they are typed as said")
    func command() async throws {
        let rig = try PilotDictationTests.Rig().onDisk()
        await say(rig, "um, meet at 3 on Monday", .init(typed: "Meet at 3 on Monday."))
        let words = "Correct what I just said with Tuesday."
        await say(rig, words, .init(typed: words, change: "Meet at 3 on Tuesday."))
        #expect(try brief(rig).last == "Meet at 3 on Monday.")
        #expect(rig.last.field.value == "Meet at 3 on Tuesday." && rig.pasted.count == 1)
        #expect(rig.tips.last == "Your last dictation is changed" && rig.button?.title == "Undo")
        #expect(rig.takes.takes[0].text == words && rig.takes.takes[0].typed == "Meet at 3 on Tuesday.")
        rig.last.touches?.clicks += 1
        rig.button?.run()
        await rig.last.settle()
        #expect(rig.last.field.value == "Meet at 3 on Monday.")

        rig.last.field.caret = NSRange(location: 8, length: 1)
        rig.last.hand("5")
        await say(rig, words, .init(typed: words, change: "Meet at 3 on Tuesday."))
        #expect(rig.last.field.value == "Meet at 5 on Monday." && rig.last.copied == ["Meet at 3 on Tuesday."])
        #expect(rig.button?.title == "Type it instead")
        rig.last.field.caret = NSRange(location: 20, length: 0)
        rig.button?.run()
        #expect(rig.pasted.last == words)

        rig.last.press()
        rig.last.field.value = ""
        rig.last.field.caret = NSRange()
        await say(rig, "Scratch that.", .init(typed: "Scratch that.", change: ""))
        #expect(rig.last.field.value == "Scratch that.")
    }

    @Test("Put back what I said, and Paste last take: from memory, then from Recent takes; never into a password field")
    func keys() async throws {
        let rig = try PilotDictationTests.Rig().onDisk()
        await rig.pilot.putBackSaid()
        rig.pilot.pasteLast()
        #expect(rig.tips == ["You haven't dictated anything to put back yet", "You haven't dictated anything to paste yet"])

        await say(rig, "um, meet at 3", .init(typed: "Meet at 3"))
        await rig.pilot.putBackSaid()
        #expect(rig.last.field.value == "um, meet at 3")
        rig.last.press()
        rig.pilot.pasteLast()
        #expect(rig.pasted.last == "um, meet at 3")
        rig.pilot.last.drop()
        rig.pilot.pasteLast()
        #expect(rig.pasted.last == "Meet at 3")
        rig.secure = true
        let count = rig.pasted.count
        rig.pilot.pasteLast()
        #expect(rig.pasted.count == count)
    }

    @Test("A space goes before a second take typed straight after a first that ended on a letter or a mark")
    func space() async throws {
        let rig = try PilotDictationTests.Rig().onDisk()
        await say(rig, "One.", .init(typed: "One."))
        await say(rig, "Two", .init(typed: "Two"))
        #expect(rig.pasted == ["One.", " Two"])
        // The space is no part of the take: Scratch that leaves it.
        #expect(rig.pilot.last.current?.text == "Two")
        await say(rig, "comma three", .init(typed: ", three"))
        #expect(rig.pasted.last == ", three")
        await say(rig, "new line", .init(typed: "\n"))
        await say(rig, "Four", .init(typed: "Four"))
        #expect(rig.pasted.last == "Four")
        rig.last.touches?.hand += 1
        await say(rig, "Five", .init(typed: "Five"))
        #expect(rig.pasted.last == "Five")
        rig.pilot.cleansUp = false
        await say(rig, "Six", .init(typed: "Six"))
        #expect(rig.pasted.last == "Six")
    }

    // MARK: The key tap's counts

    @Test("The tap counts keys that reach the app, his Returns and Pilot's own apart; what Hyper takes is none")
    func counts() throws {
        var tap = HyperTap(layer: HyperLayer(layerKey: .rightCommand))
        tap.isBound = { _ in true }
        func press(_ code: Int64, _ flags: CGEventFlags = [], own: Bool = false) throws {
            let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true))
            event.flags = flags
            if own { event.setIntegerValueField(.eventSourceUserData, value: HyperTap.ownEventMark) }
            _ = tap.handle(type: .keyDown, event: event)
        }
        try press(KeyCode.c)
        try press(KeyCode.returnKey, .maskShift)
        #expect(tap.keyTouches == .init(hand: 2))
        try press(KeyCode.returnKey)
        try press(KeyCode.v, .maskCommand, own: true)
        #expect(tap.keyTouches == .init(hand: 3, returns: 1, own: 1))
        _ = tap.route(KeyEvent(kind: .flagsChanged, keyCode: LayerKey.rightCommand.keyCode, flags: 0x100010))
        try press(KeyCode.c, CGEventFlags(rawValue: 0x100010))
        #expect(tap.keyTouches.hand == 3, "a bind's key never reached the app")
        tap.touched()
        #expect(tap.keyTouches.hand == 4 && tap.touchesNow() == nil, "no tap, no counts to trust")
        // For Show desktop: his last key was Command-Tab, its switcher's arrows with it; the next key or bind ends that.
        tap = HyperTap(layer: HyperLayer(layerKey: .rightCommand)) // nothing bound: a bound Command-Tab is the bind's
        #expect(tap.switcher == .closed)
        try press(KeyCode.tab, .maskCommand)
        try press(KeyCode.rightArrow, .maskCommand)
        try press(KeyCode.v, .maskCommand, own: true)
        #expect(tap.switcher == .open && tap.handKeys() == nil)
        try press(KeyCode.c, .maskCommand)
        #expect(tap.switcher == .closed)
        // It switches as Command comes up, told once, and Command held again at once changes nothing. A password field on or
        // off after it does not make it a new one (review 4), nor does a side button.
        let letGo = Mutex(0)
        tap.onSwitcherLetGo = { letGo.withLock { $0 += 1 } }
        func command(_ flags: CGEventFlags) throws {
            let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(KeyCode.leftCommand), keyDown: true))
            (event.type, event.flags) = (.flagsChanged, flags)
            _ = tap.handle(type: .flagsChanged, event: event)
        }
        func commandTab() throws {
            try command(.maskCommand)
            try press(KeyCode.tab, .maskCommand)
            #expect(tap.switcher == .open, "still held")
            try command([])
            #expect(tap.switcher == .letGo)
        }
        try commandTab()
        try command(.maskCommand)
        try command([])
        #expect(tap.switcher == .letGo && letGo.withLock { $0 } == 1)
        tap.setSecureInput(true)
        tap.setSecureInput(false)
        #expect(tap.switcher == .closed)
        try commandTab()
        #expect(!tap.mouseButton(4, isDown: true) && tap.switcher == .closed)
    }
}
