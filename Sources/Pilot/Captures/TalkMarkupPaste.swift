import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Clipboard
import PilotCore

/// A Talk and mark up session's result on its way out: onto the clipboard and into its list as one copy, then pasted where
/// the text cursor is, the words first and the pictures after in their numbers' order. Never Return, so nothing is ever
/// sent; never into a password field, nor into another app than the one in front as the session ended.
@MainActor
struct TalkMarkupPaste {
    let words: String
    let pictures: [Data]
    var pasteboard = NSPasteboard.general
    /// Into the clipboard's list; whether it was kept.
    var keep: (ClipItem) -> Bool = { ClipboardHistory.shared.keep($0) }

    /// What has the keyboard, as far as a paste cares.
    enum Field: Sendable { case files, text, none }

    /// Whose keyboard it is: Pilot's terminal drop, a text of Pilot's own (Accessibility never asks Pilot about itself), or
    /// the app in front.
    enum Place: Equatable {
        case drop, own(NSTextView), app(pid_t)

        @MainActor static var now: Place? {
            if TerminalDrop.shared.hasKeyboard { return .drop }
            if let own = NSApp.keyWindow?.firstResponder as? NSTextView { return .own(own) }
            return NSWorkspace.shared.frontmostApplication.map { .app($0.processIdentifier) }
        }
    }

    /// `target`: the place that had the keyboard as the session ended, the only one it is pasted into.
    func deliver(to target: Place?) async {
        do {
            let whole = try await Task.detached(priority: .userInitiated) { [words, pictures] in try MarkedClip.whole(words: words, pictures: pictures) }.value
            PasteBack.copy([whole], to: pasteboard)
        } catch { TalkMarkup.log.error("talk and mark up: not copied: \(error.localizedDescription, privacy: .public)") }
        let kept = keep(MarkedClip.item(words: words, pictures: pictures))
        if ScreenEvents.isLocked() || ScreenEvents.isAsleep() { return tell("Your screen was off, so nothing was pasted.", kept) }
        if IsSecureEventInputEnabled() { return tell("A password field has the keyboard, so nothing was pasted.", kept) }
        guard let target, Place.now == target else { return tell("You moved somewhere else, so nothing was pasted.", kept) }
        let files = { (try? TerminalPaste.files(MarkedClip.pastes(words: words, pictures: pictures, terminal: true))) ?? [] }
        let unwritten = "The pictures could not be written for the terminal, so nothing was pasted."
        let steps = MarkedClip.pastes(words: words, pictures: pictures, terminal: false)
        switch target {
        case .drop:
            let files = files()
            guard !files.isEmpty else { return tell(unwritten, kept) }
            for step in files { TerminalDrop.shared.surface?.paste(step.text) }
            return
        case .own(let text):
            guard text.isEditable else { return tell("There is no text box to paste into.", kept) }
            return paste(steps, kept, while: { Place.now == target })
        case .app: break
        }
        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        let bundle = front.bundleIdentifier, pid = front.processIdentifier
        let field = await SelectionEdit.offMain { Self.field(bundle, pid) }
        let still: @MainActor () -> Bool = { !IsSecureEventInputEnabled() && Place.now == target }
        guard field != .none, still() else { return tell("There is no text box to paste into.", kept) }
        let pastes = field == .files ? files() : steps
        guard !pastes.isEmpty else { return tell(unwritten, kept) }
        paste(pastes, kept, while: still)
        TalkMarkup.log.notice("talk and mark up: pasted into \(bundle ?? "?", privacy: .public), \(field == .files ? "pictures as files" : "in \(pastes.count) steps", privacy: .public)")
    }

    /// One Cmd+V a step, each asked for first: once he clicked elsewhere, the rest stays out.
    private func paste(_ pastes: [PanelRows.Paste], _ kept: Bool, while still: @escaping @MainActor () -> Bool) {
        var moved = false
        PasteSteps(pasteboard: pasteboard, post: { MainActor.assumeIsolated {
            if moved { return }
            if still() { return Post.key(KeyCode.v, .cmd) }
            moved = true
            tell("You moved somewhere else, so only a part was pasted.", kept)
        } }).run(pastes)
    }

    private func tell(_ why: String, _ kept: Bool) {
        HUD.tip(why + (kept ? " It is the first item in your clipboard list." : " It is on your clipboard."), seconds: 5)
    }

    /// Ghostex and the terminals take a picture as its file; any other app must have a text box in focus. Read off the main
    /// thread: its kind alone, never its text.
    nonisolated private static func field(_ bundle: String?, _ pid: pid_t) -> Field {
        if let bundle, SameApp.ghostex.contains(bundle) || AppRole.terminalApps.contains(bundle) {
            return DictationLastTake.takesKeys(bundle, role: AXTakeField.role()) ? .files : .none
        }
        if let known = field(AXFront.focusedElement()) { return known }
        // An app built on Chromium says nothing about its page until it is asked to.
        let app = AXUIElementCreateApplication(pid), wake = "AXManualAccessibility" as CFString
        AXUIElementSetMessagingTimeout(app, AXTimeout.seconds)
        guard AXUIElementSetAttributeValue(app, wake, kCFBooleanTrue) == .success else { return .none }
        defer { AXUIElementSetAttributeValue(app, wake, kCFBooleanFalse) }
        for _ in 0..<10 {
            usleep(100_000)
            if let known = field(AXFront.focusedElement()) { return known }
        }
        return .none
    }

    /// Nil when the element does not say: none, or a page or window that has not named what is in focus in it.
    nonisolated private static func field(_ element: AXUIElement?) -> Field? {
        guard let element, let role = AXMenu.string(element, kAXRoleAttribute) else { return nil }
        if AXMenu.string(element, kAXSubroleAttribute) == kAXSecureTextFieldSubrole { return Field.none }
        if [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) { return .text }
        var settable = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success, settable.boolValue { return .text }
        return ["AXWebArea", kAXWindowRole, kAXGroupRole, kAXApplicationRole].contains(role) ? nil : Field.none
    }
}
