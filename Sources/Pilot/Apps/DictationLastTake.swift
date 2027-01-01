import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Clipboard
import os
import PilotCore

private let takeLog = Logger(subsystem: "dev.banozz.pilot", category: "dictation")

/// The take Pilot typed last, in memory alone, ten minutes at most and never past a screen lock, and the one way to change
/// it after (dictation clean-up T4, T5): a command said in the next take, Put back what I said, an AI's answer, Undo.
///
/// The change lands only where the take still is. An app that shares its text through Accessibility has the take selected,
/// read back and written over, that text alone. Ghostex and the terminals, where a Delete can only reach typed text, get
/// Deletes for the end that differs and a paste of the new end, only while no key, click or switch came since the paste,
/// their window and title are the same, and the take is short enough that no prompt folds it. Any other app, and any doubt,
/// touches nothing and copies the new text.
@MainActor
final class DictationLastTake {
    /// What a change came to. The caller says it to him.
    enum Outcome: Equatable {
        case changed
        /// Nothing touched; the new text is on the clipboard, unless it is empty.
        case copied(Why)
        /// He sent the take, or it is gone from its field: nothing touched or copied.
        case sent
        /// A password field has the keyboard: nothing touched or copied.
        case password
    }

    enum Why: String {
        case noTake = "there is nothing dictated to change"
        case otherApp = "another app is in front"
        case otherField = "the cursor is in another field"
        case otherWindow = "another window or tab is in front"
        case edited = "the text has changed since"
        case twice = "the same text is there twice"
        case touched = "you typed or clicked since"
        case long = "the text is too long to change here"
        case clipboard = "it contains something you copied"
        case unread = "Pilot can't change text in this app"
        case failed = "the app did not accept the change"
    }

    struct Take {
        /// New for each paste and each change, so a command said against an older one never reaches this one.
        let id = UUID()
        /// As it stands in the field, the space before it left out.
        var text: String
        /// His own words.
        var said: String
        let pid: pid_t
        let at: ContinuousClock.Instant
        /// Some of it came from his clipboard: never handed to the helper or an AI.
        var hasClipboard = false
        /// The counts once Pilot's own keys for it went through; nil while the key tap can't tell.
        fileprivate var touches: HyperTap.Touches?
        fileprivate var window: TakeWindow?
        fileprivate var way = Way.none(.unread)
        /// Where it went in the field, and whether the same text stood there elsewhere.
        fileprivate var range: NSRange?
        fileprivate var isAlone = true
        /// The field's length after a change that emptied the take: Undo writes there only while it is the same.
        fileprivate var length: Int?
        /// Nothing was typed after it, so his cursor stands at its end.
        fileprivate var isLast = true
        /// The text before the last change, for Undo.
        fileprivate(set) var before: String?
    }

    /// How a change reaches the take, known once the app has it.
    fileprivate enum Way {
        case field(any TakeField), keys
        case none(Why)
    }

    /// Everything outside Pilot, so a test can stand in for it.
    @MainActor struct World {
        var front: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        var secure: () -> Bool = { IsSecureEventInputEnabled() }
        /// HyperTap.touchesNow, set by Engine; nil refuses every change by keys.
        var touches: () -> HyperTap.Touches? = { nil }
        var window: @MainActor () async -> TakeWindow? = { await SelectionEdit.offMain { TakeWindow.focused() } }
        var field: @MainActor () async -> (any TakeField)? = { await SelectionEdit.offMain { AXTakeField.focused() } }
        /// The app in front is one that takes Deletes and a paste, with the keyboard where he types.
        var takesKeys: @MainActor () async -> Bool = {
            await SelectionEdit.offMain { DictationLastTake.takesKeys(NSWorkspace.shared.frontmostApplication?.bundleIdentifier, role: AXTakeField.role()) }
        }
        /// Deletes, then the text pasted, in this same turn of the main thread. `still` is asked right before the keys go
        /// out, once the clipboard is saved, however long that took; false sends none.
        var type: (String, _ erasing: Int, _ still: @escaping () -> Bool) -> Bool = {
            SnippetPaster(post: { Post.events($0, own: true) }).paste($0, erasing: $1, while: $2)
        }
        var copy: (String) -> Void = { PasteBack.copy($0, to: .general) }
        var now: () -> ContinuousClock.Instant = { .now }
        var after: Watch.After = Watch.after
        /// Tells of a screen lock, and of another app coming to the front.
        var lock: NotificationCenter = DistributedNotificationCenter.default()
        var apps: NotificationCenter = NSWorkspace.shared.notificationCenter
    }

    /// What Claude Code's and Codex's prompts still show word for word: a longer paste folds into one mark, which a single
    /// Delete takes whole.
    static let limit = (characters: 600, lines: 3)
    static let keep = Duration.seconds(600)
    /// How long after its paste a take is looked for: PasteBack.after and a little.
    static let settle: TimeInterval = 0.6

    var world: World
    private var held: Take?
    private var watches: [Watch] = []
    private var isChanging = false

    init(world: World = World()) { self.world = world }

    /// The take while a change may still reach it.
    var current: Take? {
        guard let held, world.now() - held.at < Self.keep else { return nil }
        return held
    }

    /// `text` is about to be pasted into `pid`, in this same turn of the main thread.
    func typed(_ text: String, said: String, into pid: pid_t?, hasClipboard: Bool = false) {
        drop()
        guard let pid, !text.isEmpty else { return }
        hold(Take(text: text, said: said, pid: pid, at: world.now(), hasClipboard: hasClipboard, touches: Self.expected(world.touches(), erasing: 0, text)))
        watches = [
            Watch.observing(ScreenEvents.locked, on: world.lock) { [weak self] _ in MainActor.assumeIsolated { self?.drop() } },
            Watch.observing(NSWorkspace.didActivateApplicationNotification, on: world.apps) { [weak self] _ in
                MainActor.assumeIsolated { self?.held?.touches = nil }
            },
            world.after(Self.keep.inSeconds) { [weak self] in self?.drop() },
        ]
    }

    func drop() {
        held = nil
        watches.forEach { $0.cancel() }
        watches = []
    }

    /// A click on Pilot's own tip or pill, the one click since: it touched no app.
    func forgiveClick() {
        guard let was = held?.touches, let now = world.touches(), now.clicks == was.clicks + 1 else { return }
        held?.touches?.clicks += 1
    }

    /// Whether a space goes before `next`, typed straight after this take with nothing touched since.
    func wantsSpace(before next: String, into pid: pid_t?) -> Bool {
        guard let take = current, take.isLast, take.pid == pid, let touches = take.touches, touches == world.touches(),
              let last = take.text.unicodeScalars.last, let first = next.unicodeScalars.first else { return false }
        return !CharacterSet.whitespacesAndNewlines.contains(last) && !"([{“‘/".unicodeScalars.contains(last)
            && !CharacterSet.whitespacesAndNewlines.contains(first) && !".,;:!?)]}”’%".unicodeScalars.contains(first)
    }

    /// The text before the last change, back in its place; copied when it can't be. `clicked`: from Pilot's own tip.
    func undo(clicked: Bool = false) async -> Outcome {
        guard let take = current, let before = take.before else { return .copied(.noTake) }
        if clicked { forgiveClick() }
        let outcome = await change(to: before, take: take.id)
        return outcome == .sent ? copied(before, .edited) : outcome
    }

    /// `text` in place of the take `id`, every check made now. `spoken`: the app a command was said in, which must be the
    /// take's own.
    func change(to text: String, take id: UUID?, spoken: pid_t? = nil) async -> Outcome {
        guard !world.secure() else { return .password }
        guard let take = current, take.id == id, !isChanging else { return copied(text, .noTake) }
        guard world.front() == take.pid, spoken ?? take.pid == take.pid else { return copied(text, .otherApp) }
        guard text != take.text else { return .changed }
        if let was = take.touches, let now = world.touches(), was.returns != now.returns { return .sent }
        isChanging = true
        defer { isChanging = false }
        let outcome: Outcome, way: String
        switch take.way {
        case .field(let field): (outcome, way) = (await change(take, to: text, in: field), "in its field")
        case .keys: (outcome, way) = (await retype(take, as: text), "by keys")
        case .none(let why): (outcome, way) = (copied(text, why), "no way in")
        }
        takeLog.notice("pilot dictation: last take \(String(describing: outcome), privacy: .public), \(take.text.count) characters to \(text.count), \(way, privacy: .public)")
        return outcome
    }

    // MARK: By Accessibility

    private func change(_ take: Take, to text: String, in field: any TakeField) async -> Outcome {
        let old = take.text, range = take.range, isAlone = take.isAlone, length = take.length
        let touches = world.touches(), isUntouched = touches != nil && take.touches == touches
        let edit = await SelectionEdit.offMain { field.replace(old, with: text, at: range, isAlone: isAlone, isUntouched: isUntouched, length: length) }
        switch edit {
        case .done(let range, let length, let isAlone):
            // Its place is known again, from a moment no key came in.
            follow(take, text, touches: touches == world.touches() ? touches : nil, isLast: isUntouched, range: range, length: length, isAlone: isAlone)
            return .changed
        case .gone: return .sent
        case .refused(let why): return copied(text, why)
        case .selected(let range, let caret, let isAlone):
            // The app takes no write: the paste goes over the take, still selected, as his own ⌘V would.
            let erasing = text.isEmpty ? 1 : 0, after = Self.expected(touches, erasing: erasing, text)
            guard world.type(text, erasing, { [self] in after != nil && world.touches() == touches && world.front() == take.pid && !world.secure() }) else {
                // Left selected, his next key would take it; one that came already has.
                await SelectionEdit.offMain { if field.selection == range, field.selected == old { _ = field.select(caret) } }
                return world.secure() ? .password : copied(text, world.front() == take.pid ? .touched : .otherApp)
            }
            follow(take, text, touches: after, isLast: isUntouched, range: NSRange(location: range.location, length: text.utf16.count), length: nil, isAlone: isAlone)
            _ = world.after(Self.settle) { [weak self] in
                // His caret where it was, unless he has gone on since.
                guard let self, let after, after == self.world.touches() else { return }
                Task { await SelectionEdit.offMain { _ = field.select(NSRange(caret, after: range, became: text.utf16.count)) } }
            }
            return .changed
        }
    }

    // MARK: By keys

    private func retype(_ take: Take, as text: String) async -> Outcome {
        // A picture's path he copied may stand there as one mark.
        guard !take.hasClipboard else { return copied(text, .clipboard) }
        guard Self.isShort(take.text), Self.isShort(text), let (deletes, tail) = Self.retyping(take.text, as: text) else { return copied(text, .long) }
        guard let was = take.touches, was == world.touches() else { return copied(text, .touched) }
        guard let window = take.window, await world.window() == window else { return copied(text, .otherWindow) }
        guard world.type(tail, deletes, { [self] in
            was == world.touches() && held?.id == take.id && held?.touches == was && world.front() == take.pid && !world.secure()
        }) else { return world.secure() ? .password : copied(text, world.front() == take.pid ? .touched : .otherApp) }
        follow(take, text, touches: Self.expected(was, erasing: deletes, tail), isLast: true)
        return .changed
    }

    static func isShort(_ text: String) -> Bool {
        text.count <= limit.characters && text.split(separator: "\n", omittingEmptySubsequences: false).count <= limit.lines
    }

    /// How many Deletes take `old`'s differing end away, and what to paste then; nil when an app may count a character there
    /// otherwise than Pilot does (an emoji, a letter with its accent apart), or a Delete could reach what stands before the take.
    static func retyping(_ old: String, as new: String) -> (deletes: Int, tail: String)? {
        let same = zip(old, new).prefix { $0 == $1 }.count, end = old.dropFirst(same)
        guard end.count <= old.count, end.count == end.unicodeScalars.count, end.count == end.utf16.count else { return nil }
        return (end.count, String(new.dropFirst(same)))
    }

    /// Whether an app is changed by keys, the focused element's `role` nil when it does not say: Ghostex and the terminals,
    /// where what has the keyboard is a prompt. Anywhere else a Delete may take a mail, a file or a note, and in a list it
    /// may there too.
    nonisolated static func takesKeys(_ bundle: String?, role: String?) -> Bool {
        guard let bundle, SameApp.ghostex.contains(bundle) || AppRole.terminalApps.contains(bundle) else { return false }
        return ![kAXListRole, kAXTableRole, kAXOutlineRole, kAXBrowserRole, kAXRowRole, kAXCellRole, kAXButtonRole, kAXImageRole, "AXLink", "AXWebArea"].contains(role)
    }

    // MARK: Keeping it

    /// The counts `touches` become once Pilot's Deletes and its one ⌘V went through.
    private static func expected(_ touches: HyperTap.Touches?, erasing: Int, _ text: String) -> HyperTap.Touches? {
        var touches = touches
        touches?.own += erasing + (text.isEmpty ? 0 : 1)
        return touches
    }

    private func hold(_ take: Take) {
        held = take
        _ = world.after(Self.settle) { [weak self] in Task { await self?.find(take.id) } }
    }

    /// The window and the field the take went into, once the app has it.
    private func find(_ id: UUID) async {
        guard let take = held, take.id == id, world.front() == take.pid, !world.secure() else { return }
        let here = await world.window(), box = await world.field(), byKeys = await world.takesKeys(), text = take.text
        let spot = await SelectionEdit.offMain { box?.spot(of: text) }
        guard held?.id == id, world.front() == take.pid else { return }
        held?.window = here
        if let spot { held?.range = spot.range; held?.isAlone = spot.isAlone }
        // Text it shares without the take in it: the app wrote something else, or the paste went nowhere.
        held?.way = if let box { spot == nil ? .none(.edited) : byKeys ? .keys : .field(box) } else { byKeys ? .keys : .none(.unread) }
    }

    /// The take after a change, the same take still.
    private func follow(_ take: Take, _ text: String, touches: HyperTap.Touches?, isLast: Bool, range: NSRange? = nil, length: Int? = nil, isAlone: Bool = true) {
        guard held?.id == take.id else { return }
        var next = Take(text: text, said: take.said, pid: take.pid, at: take.at, hasClipboard: take.hasClipboard, touches: touches)
        next.window = take.window
        next.way = take.way
        next.range = range
        next.isAlone = isAlone
        next.length = length
        next.isLast = take.isLast && isLast
        next.before = take.text
        held = next
    }

    private func copied(_ text: String, _ why: Why) -> Outcome {
        if !text.isEmpty { world.copy(text) }
        return .copied(why)
    }
}

/// The window in front and its title: a tab that changed under the same window has another. The marks a program spins before
/// its title are left out.
struct TakeWindow: Equatable, @unchecked Sendable {
    let element: AXUIElement
    let title: String

    init(element: AXUIElement, title: String) {
        self.element = element
        self.title = String(title.drop { !$0.isLetter && !$0.isNumber })
    }

    static func == (a: TakeWindow, b: TakeWindow) -> Bool { CFEqual(a.element, b.element) && a.title == b.title }

    static func focused() -> TakeWindow? {
        guard let window = AXFront.focusedWindow() else { return nil }
        AXUIElementSetMessagingTimeout(window, AXTimeout.seconds)
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title) == .success, let title = title as? String else { return nil }
        return TakeWindow(element: window, title: title)
    }
}

/// A text field in another app, asked off the main thread alone. Ranges are UTF-16, as Accessibility counts.
protocol TakeField: Sendable {
    /// It has the keyboard now.
    var isFocused: Bool { get }
    var text: String? { get }
    var selection: NSRange? { get }
    var selected: String? { get }
    func select(_ range: NSRange) -> Bool
    /// `text` over the selection; false when the app refused.
    func write(_ text: String) -> Bool
}

enum TakeEdit: Equatable {
    /// Written: where the new text stands, the field's length, and whether it stands nowhere else.
    case done(NSRange, Int, Bool)
    /// The field is empty: the take was sent.
    case gone
    case refused(DictationLastTake.Why)
    /// The take is selected, with the keyboard in its field, but the app takes no write; the caret was at the second range,
    /// and the new text would stand nowhere else.
    case selected(NSRange, NSRange, Bool)
}

extension TakeField {
    /// Where `take` stands just after its paste: right before the caret, else its one place in the field.
    func spot(of take: String) -> (range: NSRange, isAlone: Bool)? {
        guard let whole = text, let caret = selection else { return nil }
        let places = whole.places(of: take)
        let mine = places.first { NSMaxRange($0) == caret.location && caret.length == 0 } ?? (places.count == 1 ? places[0] : nil)
        return mine.map { ($0, places.count == 1) }
    }

    /// `new` over `old`, only where the selection then reads `old` word for word; else nothing is written and his caret is
    /// back where it was. `range`: where it stood last; `isAlone`: the text stood nowhere else then; `isUntouched`: no key or
    /// click came since; `length`: the field's, for an emptied take.
    func replace(_ old: String, with new: String, at range: NSRange?, isAlone: Bool, isUntouched: Bool, length: Int?) -> TakeEdit {
        guard isFocused else { return .refused(.otherField) }
        guard let whole = text, let caret = selection else { return .refused(.failed) }
        let place: NSRange
        if old.isEmpty {
            guard isUntouched, let range, length == whole.utf16.count, NSMaxRange(range) <= whole.utf16.count else { return .refused(.edited) }
            place = range
        } else {
            let places = whole.places(of: old)
            if isUntouched, let range, places.contains(range) { place = range } else {
                if places.isEmpty { return whole.allSatisfy(\.isWhitespace) ? .gone : .refused(.edited) }
                // Text that stood there twice may have lost the copy that was his take.
                guard places.count == 1, isAlone else { return .refused(.twice) }
                place = places[0]
            }
        }
        guard select(place), (selected ?? "") == old, selection == place else {
            _ = select(caret)
            return .refused(.failed)
        }
        if write(new) {
            // Some apps say yes and change a moment later.
            for wait in [0, 50_000, 100_000, 150_000] as [useconds_t] {
                if wait > 0 { usleep(wait) }
                guard let now = text, now != whole else { continue }
                _ = select(NSRange(caret, after: place, became: new.utf16.count))
                // Its place reads the new text, whatever he typed elsewhere in that moment.
                let written = NSRange(location: place.location, length: new.utf16.count), now16 = now as NSString
                guard NSMaxRange(written) <= now16.length, now16.substring(with: written) == new else { return .refused(.failed) }
                return .done(written, now16.length, now.places(of: new).count == 1)
            }
        }
        guard isFocused, text == whole, selected == old, !old.isEmpty else {
            _ = select(caret)
            return .refused(.failed)
        }
        return .selected(place, caret, (whole as NSString).replacingCharacters(in: place, with: new).places(of: new).count == 1)
    }
}

extension NSRange {
    /// `caret` once the text at `place` became `length` long.
    init(_ caret: NSRange, after place: NSRange, became length: Int) {
        if NSMaxRange(caret) <= place.location, caret.location < place.location { self = caret } else if caret.location >= NSMaxRange(place) {
            self.init(location: caret.location - place.length + length, length: caret.length)
        } else {
            self.init(location: place.location + length, length: 0)
        }
    }
}

extension String {
    /// Every place `other` stands word for word, as whole words: "No" is not in "Nothing".
    func places(of other: String) -> [NSRange] {
        guard !other.isEmpty else { return [] }
        let whole = self as NSString, word = CharacterSet.alphanumerics
        func isWord(_ at: Int) -> Bool {
            at >= 0 && at < whole.length && Unicode.Scalar(whole.character(at: at)).map(word.contains) == true
        }
        var places: [NSRange] = [], from = 0
        while from < whole.length {
            let found = whole.range(of: other, options: .literal, range: NSRange(location: from, length: whole.length - from))
            guard found.location != NSNotFound else { break }
            let end = NSMaxRange(found)
            if !(isWord(found.location - 1) && isWord(found.location)), !(isWord(end - 1) && isWord(end)) { places.append(found) }
            from = found.location + 1
        }
        return places
    }
}

/// The focused text field through Accessibility.
struct AXTakeField: TakeField, @unchecked Sendable {
    let element: AXUIElement
    /// A longer text is left alone: reading it whole costs too much.
    static let longest = 200_000

    /// The front app's, when it shares its text and lets its selection be set.
    static func focused() -> AXTakeField? {
        guard let element = AXFront.focusedElement(), (SelectionEdit.characterCount(element) ?? 0) <= longest else { return nil }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextRangeAttribute as CFString, &settable) == .success, settable.boolValue else { return nil }
        return AXTakeField(element: element)
    }

    /// What the front app says has the keyboard; nil when it does not.
    static func role() -> String? {
        guard let element = AXFront.focusedElement() else { return nil }
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success ? role as? String : nil
    }

    var isFocused: Bool { SelectionEdit.isFocused(element) }

    var text: String? {
        guard (SelectionEdit.characterCount(element) ?? 0) <= Self.longest else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    var selection: NSRange? { SelectionEdit.selectedRange(element).map { NSRange(location: $0.location, length: $0.length) } }
    var selected: String? { SelectionEdit.selectedText(element) }

    func select(_ range: NSRange) -> Bool {
        var range = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &range) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    func write(_ text: String) -> Bool {
        AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }
}
