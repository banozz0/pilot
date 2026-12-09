import AppKit
import PilotCore
import SwiftUI

/// Hyper+Space's Ask AI answered in the menu (Sven, 2026-12-09: "ai be able to work in the launcher … not open in its
/// pannel"): Return on the Ask AI row keeps the menu open and the answer streams where the rows were, under the search
/// line, which keeps the question, selected, so typing replaces it with a follow-up. One conversation with the AI chat
/// (AIChatPanel.shared's model): its runner, its `pilot` rows and their Allow question, drawn by AIChatTranscript from
/// the first turn the menu sent. Return asks the follow-up, Escape (or the line emptied) goes back to the rows and stops
/// an answer still coming, ⌘Return hands the conversation to the chat panel, ⌘C copies the last answer. The menu closed
/// any other way leaves a running answer going, as the panel does; the chat panel shows it.
@MainActor
struct MenuAsk {
    /// The conversation shown: the AI chat's own (AIChatPanel.shared's model).
    let chat: AIChatModel
    /// The first turn the menu shows: earlier ones of a chat not yet reset stay the panel's.
    var from: Int
    /// The search line as it was when the last question went, so Return on it unchanged asks nothing twice.
    var asked: String

    /// Sends `question` from the menu `model` and shows its answer there; false when the menu should hand it to the chat
    /// panel as before: no question, the settings process, or the chat still answering another.
    static func start(_ question: String, in model: MenuModel, panel: NSPanel?) -> Bool {
        let chat = AIChatPanel.shared
        guard chat.ask(fromMenu: question) else { return false }
        chat.model.inMenu = true
        // The question just sent is the last turn (a chat past its idle time started over first); the line keeps "ask …" too.
        model.ask = MenuAsk(chat: chat.model, from: max(chat.model.turns.count - 1, 0),
                            asked: model.nav.query.trimmingCharacters(in: .whitespacesAndNewlines))
        HUD.selectSearch(in: panel)
        mlog.notice("menu: Ask AI answers in the menu")
        return true
    }

    /// The menu stops showing the answer: back to the rows, searched again for the line as it now stands (`search`), or
    /// the menu closing. `stop` stops an answer still coming.
    static func leave(_ model: MenuModel, stop: Bool, search: Bool = true) {
        guard let ask = model.ask else { return }
        model.ask = nil
        if stop { ask.chat.stop() }
        ask.chat.inMenu = false
        if search { model.onQuery?(model.nav.query) }
    }

    /// The line changed while the answer shows: the rows under it are not searched; emptied, it goes back to them.
    static func typed(_ model: MenuModel) {
        if model.nav.query.isEmpty { leave(model, stop: true) }
    }

    /// Every key while the answer shows: none reaches the rows hidden under it. False for the field's own (typing, Space,
    /// ← and →, ⌫, ⌘A, ⌘V); ⌘C is the answer's, since the field holds only the question.
    static func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags, in model: MenuModel, panel: NSPanel?,
                    toChat: () -> Void) -> Bool {
        guard let ask = model.ask else { return false }
        if code == 8, flags.intersection([.command, .option, .control, .shift]) == .command {
            if let text = ask.lastAnswer { SystemModule.copy(text, tip: "Answer copied") }
            return true
        }
        switch PilotMenu.key(code, flags, numbers: true) {
        case .return:
            let question = model.nav.query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard question != ask.asked, AIChatPanel.shared.ask(fromMenu: question) else { return true }
            // A chat past its idle time started over: its turns begin again at the follow-up.
            model.ask?.from = min(ask.from, max(ask.chat.turns.count - 1, 0))
            model.ask?.asked = question
            HUD.selectSearch(in: panel)
            mlog.notice("menu: Ask AI follow-up")
        case .commandReturn:
            mlog.notice("menu: Ask AI continues in the chat")
            leave(model, stop: false, search: false)
            toChat()
            AIChatPanel.shared.show()
        case .escape:
            mlog.notice("menu: Ask AI back to the rows\(ask.chat.running ? ", answer stopped" : "", privacy: .public)")
            leave(model, stop: true)
        case .left, .right, .space, .deleteBackward, nil: return false
        // The rows' keys (moving, Tab's kinds, Cmd+K, ⌘1 to ⌘9, the Files view's) act on nothing shown.
        default: return true
        }
        return true
    }

    /// The last answer the menu shows, else what has come of the one streaming.
    var lastAnswer: String? {
        if chat.running { return chat.streaming.isEmpty ? nil : chat.streaming }
        return chat.turns.dropFirst(from).last { $0.role == .assistant }?.text
    }

    var footer: [KeyHint] {
        if chat.running { return [("⌘↵", "continue in chat"), ("Esc", "stop")] }
        return [("↵", "ask"), ("⌘↵", "continue in chat"), ("⌘C", "copy"), ("Esc", "back")]
    }
}

/// The answer where the menu's rows were: the chat's turns from the menu's first, as the AI chat draws them (markdown,
/// the `pilot` rows, the Allow question on one, Copy under each answer), scrolling inside the menu's tallest list.
struct MenuAskView: View {
    let ask: MenuAsk

    var body: some View {
        AIChatTranscript(model: ask.chat, inset: EdgeInsets(top: 12, leading: 18, bottom: 14, trailing: 18), from: ask.from, counts: false) {
            EmptyView()
        }
    }
}
